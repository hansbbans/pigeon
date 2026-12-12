import { isFeedback, scope, scopedFeedback, type Feedback } from './recommendation-feedback';
import { hasStoredItemId, parseGoogleReaderItemRowid } from './item-identity';
import { SAVED_FEED_KEY } from './saved-items';
import type { Env } from './types';
import { apiTimestamp } from './timestamps';
import { errorMessage, isRecord } from './shared';

const MAX_MUTATIONS_PER_REQUEST = 100;
const MAX_TOTAL_ITEM_IDS = 200;
const MAX_TITLE_LENGTH = 200;
const MAX_FOLDER_LENGTH = 80;
// Leave room under the Free-plan D1 query cap for schema checks and recovery.
const MAX_MUTATION_QUERIES = 40;
const MAX_REPORTED_WORD_COUNT = 2_000_000;

type MutationKind =
	| 'set_read'
	| 'set_starred'
	| 'set_read_batch'
	| 'feedback'
	| 'rename_feed'
	| 'move_feed'
	| 'unsubscribe_feed'
	| 'restore_feed'
	| 'set_word_count'
	| 'remove_saved';

interface ClientMutation {
	id: string;
	kind: MutationKind;
	itemIds: string[];
	value?: boolean;
	feedback?: Feedback;
	feedId?: string;
	title?: string;
	folders?: string[];
	scope?: 'single' | 'all' | 'above' | 'below' | 'older';
	wordCount?: number;
}

interface ItemTarget {
	rowid: number;
	id: string;
	feed_key: string;
}

interface FeedTarget {
	rowid: number;
	feed_key: string;
}

interface MutationReceiptRow {
	applied_at: string;
	result_json: string;
}

export async function handleMutationBatch(request: Request, env: Env): Promise<Response> {
	let body: unknown;
	try {
		body = await request.json();
	} catch {
		return Response.json({ error: 'Request body must be valid JSON' }, { status: 400 });
	}

	let mutations: ClientMutation[];
	try {
		mutations = validateMutationBatch(body);
	} catch (error) {
		return Response.json({ error: errorMessage(error) }, { status: 400 });
	}

	let receipts: Map<string, { appliedAt: string }>;
	try {
		receipts = await receiptsFor(env.DB, mutations.map((mutation) => mutation.id));
	} catch (error) {
		console.error('[Mutations] Receipt lookup failed', error);
		return Response.json({ error: 'Database unavailable' }, { status: 503 });
	}
	let queryCount = 1;
	let budgetReached = false;
	const results = [];
	for (const mutation of mutations) {
		const existing = receipts.get(mutation.id);
		if (existing) {
			results.push({ mutationId: mutation.id, status: 'already_applied', appliedAt: existing.appliedAt });
			continue;
		}
		// Every action resolves one target query, commits an atomic batch, and
		// may need one receipt lookup after a concurrent retry or failed write.
		const worstCaseQueries = mutation.kind === 'set_read' || mutation.kind === 'set_read_batch'
			|| mutation.kind === 'set_starred' || mutation.kind === 'move_feed' || mutation.kind === 'remove_saved' ? 6 : 4;
		if (budgetReached || queryCount + worstCaseQueries > MAX_MUTATION_QUERIES) {
			budgetReached = true;
			results.push({ mutationId: mutation.id, status: 'failed', error: 'Request query budget reached; retry this mutation' });
			continue;
		}

		try {
			const appliedAt = new Date().toISOString();
			const resultJSON = JSON.stringify({ mutationId: mutation.id, status: 'applied', appliedAt });
			queryCount += 1;
			const actionStatements = await mutationStatements(env, mutation, appliedAt);
			const statements = [
				env.DB.prepare(
					`INSERT INTO mutation_receipts
					 (account_id, mutation_id, mutation_kind, applied_at, result_json)
					 VALUES ('default', ?, ?, ?, ?)`,
				).bind(mutation.id, mutation.kind, appliedAt, resultJSON),
				...actionStatements,
			];
			queryCount += statements.length;
			await env.DB.batch(statements);
			results.push({ mutationId: mutation.id, status: 'applied', appliedAt });
		} catch (error) {
			// A concurrent retry may have committed the same idempotency key first.
			queryCount += 1;
			const racedReceipt = await receiptFor(env.DB, mutation.id).catch(() => null);
			if (racedReceipt) {
				results.push({ mutationId: mutation.id, status: 'already_applied', appliedAt: racedReceipt.appliedAt });
			} else {
				results.push({ mutationId: mutation.id, status: 'failed', error: errorMessage(error).slice(0, 240) });
			}
		}
	}

	return Response.json({ results });
}

function validateMutationBatch(value: unknown): ClientMutation[] {
	if (!isRecord(value) || !Array.isArray(value.mutations)) {
		throw new Error('Request body must contain a mutations array');
	}
	if (value.mutations.length === 0 || value.mutations.length > MAX_MUTATIONS_PER_REQUEST) {
		throw new Error(`mutations must contain between 1 and ${MAX_MUTATIONS_PER_REQUEST} entries`);
	}

	let totalItemIDs = 0;
	const seenIDs = new Set<string>();
	const mutations = value.mutations.map((raw, index) => {
		if (!isRecord(raw)) throw new Error(`mutations[${index}] must be an object`);
		const id = requiredString(raw.id, `mutations[${index}].id`, 200);
		if (seenIDs.has(id)) throw new Error(`mutations[${index}].id is duplicated`);
		seenIDs.add(id);
		const kind = requiredString(raw.kind, `mutations[${index}].kind`, 40) as MutationKind;
		if (!isMutationKind(kind)) throw new Error(`mutations[${index}].kind is invalid`);
		const itemIds = raw.itemIds === undefined
			? []
			: uniqueStrings(raw.itemIds, `mutations[${index}].itemIds`, 200);
		totalItemIDs += itemIds.length;

		const mutation: ClientMutation = { id, kind, itemIds };
		if (kind === 'set_read' || kind === 'set_starred' || kind === 'set_read_batch') {
			if (typeof raw.value !== 'boolean') throw new Error(`mutations[${index}].value must be boolean`);
			if (itemIds.length === 0) throw new Error(`mutations[${index}].itemIds must not be empty`);
			mutation.value = raw.value;
			mutation.scope = optionalScope(raw.scope);
		}
		if (kind === 'set_read' || kind === 'set_starred') {
			if (itemIds.length !== 1) throw new Error(`mutations[${index}].itemIds must contain one item`);
		}
		if (kind === 'feedback') {
			if (itemIds.length !== 1) throw new Error(`mutations[${index}].itemIds must contain one item`);
			if (!isFeedback(raw.feedback)) {
				throw new Error(`mutations[${index}].feedback is invalid`);
			}
			mutation.feedback = raw.feedback;
		}
		if (kind === 'remove_saved') {
			if (itemIds.length === 0) throw new Error(`mutations[${index}].itemIds must not be empty`);
			// Reader ids are rowids, and SQLite reuses the rowid of a deleted newest row:
			// a retried removal by reader id could delete a different item.
			if (!itemIds.every(hasStoredItemId)) throw new Error(`mutations[${index}].itemIds must be item ids, not reader ids`);
		}
		if (kind === 'set_word_count') {
			if (itemIds.length !== 1) throw new Error(`mutations[${index}].itemIds must contain one item`);
			if (
				typeof raw.wordCount !== 'number'
				|| !Number.isSafeInteger(raw.wordCount)
				|| raw.wordCount < 1
				|| raw.wordCount > MAX_REPORTED_WORD_COUNT
			) {
				throw new Error(`mutations[${index}].wordCount must be an integer from 1 to ${MAX_REPORTED_WORD_COUNT}`);
			}
			mutation.wordCount = raw.wordCount;
		}
		if (kind === 'rename_feed' || kind === 'move_feed' || kind === 'unsubscribe_feed' || kind === 'restore_feed') {
			mutation.feedId = requiredString(raw.feedId, `mutations[${index}].feedId`, 300);
		}
		if (kind === 'rename_feed') {
			mutation.title = requiredString(raw.title, `mutations[${index}].title`, MAX_TITLE_LENGTH).trim();
			if (!mutation.title) throw new Error(`mutations[${index}].title must not be empty`);
		}
		if (kind === 'move_feed') {
			mutation.folders = [
				...new Set(
					uniqueStrings(raw.folders ?? [], `mutations[${index}].folders`, MAX_FOLDER_LENGTH)
						.map((folder) => folder.trim())
						.filter(Boolean),
				),
			];
		}
		return mutation;
	});
	if (totalItemIDs > MAX_TOTAL_ITEM_IDS) {
		throw new Error(`mutations may reference at most ${MAX_TOTAL_ITEM_IDS} total items`);
	}
	return mutations;
}

async function mutationStatements(
	env: Env,
	mutation: ClientMutation,
	appliedAt: string,
): Promise<D1PreparedStatement[]> {
	switch (mutation.kind) {
	case 'set_read':
	case 'set_read_batch':
		return statusMutationStatements(env, mutation, 'is_read', mutation.value === true, appliedAt);
	case 'set_starred':
		return statusMutationStatements(env, mutation, 'is_starred', mutation.value === true, appliedAt);
	case 'feedback':
		return feedbackMutationStatements(env, mutation, appliedAt);
	case 'set_word_count': {
		// A client reports the extracted length of a snippet-only article.
		// Write only on change so a repeat report adds no sync event, and
		// never for videos, whose length is their duration.
		const [item] = await resolveItems(env.DB, mutation.itemIds);
		return [
			env.DB.prepare(
				`UPDATE items SET word_count = ?, content_version = content_version + 1
				 WHERE rowid = ? AND word_count IS NOT ? AND media_kind IS NOT 'video'`,
			).bind(mutation.wordCount, item.rowid, mutation.wordCount),
		];
	}
	case 'remove_saved':
		return removeSavedStatements(env, mutation);
	case 'rename_feed': {
		const feed = await resolveFeed(env.DB, mutation.feedId as string);
		return [env.DB.prepare('UPDATE feeds SET custom_title = ? WHERE feed_key = ?').bind(mutation.title, feed.feed_key)];
	}
	case 'move_feed': {
		const feed = await resolveFeed(env.DB, mutation.feedId as string);
		return [
			env.DB.prepare('DELETE FROM feed_tags WHERE feed_key = ?').bind(feed.feed_key),
			env.DB.prepare('INSERT INTO feed_tags (feed_key, label) SELECT ?, value FROM json_each(?)')
				.bind(feed.feed_key, JSON.stringify(mutation.folders ?? [])),
			env.DB.prepare('UPDATE feeds SET category = ? WHERE feed_key = ?')
				.bind(mutation.folders?.[0] ?? null, feed.feed_key),
		];
	}
	case 'unsubscribe_feed': {
		const feed = await resolveFeed(env.DB, mutation.feedId as string);
		return [env.DB.prepare('UPDATE feeds SET is_active = 0 WHERE feed_key = ?').bind(feed.feed_key)];
	}
	case 'restore_feed': {
		const feed = await resolveFeed(env.DB, mutation.feedId as string);
		return [env.DB.prepare('UPDATE feeds SET is_active = 1 WHERE feed_key = ?').bind(feed.feed_key)];
	}
	}
}

async function statusMutationStatements(
	env: Env,
	mutation: ClientMutation,
	column: 'is_read' | 'is_starred',
	value: boolean,
	appliedAt: string,
): Promise<D1PreparedStatement[]> {
	const items = await resolveItems(env.DB, mutation.itemIds);
	const rowids = items.map((item) => item.rowid);
	const rowidsJSON = JSON.stringify(rowids);
	const eventType = column === 'is_read'
		? (value ? (mutation.scope === 'single' || mutation.kind === 'set_read' ? 'read' : 'bulk_mark_all_read') : 'unread')
		: (value ? 'star' : 'unstar');
	return [
		env.DB.prepare(`UPDATE items SET ${column} = ? WHERE rowid IN (SELECT value FROM json_each(?))`)
			.bind(value ? 1 : 0, rowidsJSON),
		env.DB.prepare(
			`UPDATE item_statuses SET mutation_id = ?, updated_at = ?
			 WHERE account_id = 'default'
			   AND item_id IN (SELECT id FROM items WHERE rowid IN (SELECT value FROM json_each(?)))`,
		).bind(mutation.id, appliedAt, rowidsJSON),
		env.DB.prepare(
			`INSERT OR IGNORE INTO engagement_events
			 (id, event_key, item_id, feed_key, event_type, client_family, occurred_at)
			 SELECT json_extract(value, '$.id'), json_extract(value, '$.eventKey'),
			        json_extract(value, '$.itemId'), json_extract(value, '$.feedKey'), ?, 'pigeon', ?
			 FROM json_each(?)`,
		).bind(eventType, appliedAt, JSON.stringify(items.map((item) => ({
			id: crypto.randomUUID(),
			eventKey: `mutation:${mutation.id}:${item.id}:${eventType}`,
			itemId: item.id,
			feedKey: item.feed_key,
		})))),
	];
}

/**
 * Hard-deletes Read It Later items. The items delete trigger appends an
 * article `delete` event to sync_changes, which reaches every client; the
 * statuses and transcripts cascade. The item's engagement events go too:
 * they reference the row without a cascade. Items already gone are skipped,
 * so a client retrying under a new mutation id still succeeds.
 */
async function removeSavedStatements(env: Env, mutation: ClientMutation): Promise<D1PreparedStatement[]> {
	const items = await resolveItems(env.DB, mutation.itemIds, { skipMissing: true });
	const notSaved = items.find((item) => item.feed_key !== SAVED_FEED_KEY);
	if (notSaved) throw new Error(`Item ${notSaved.id} is not a saved item`);
	if (items.length === 0) return [];
	const ids = JSON.stringify([...new Set(items.map((item) => item.id))]);
	return [
		env.DB.prepare('DELETE FROM engagement_events WHERE item_id IN (SELECT value FROM json_each(?))').bind(ids),
		env.DB.prepare('DELETE FROM items WHERE feed_key = ? AND id IN (SELECT value FROM json_each(?))').bind(SAVED_FEED_KEY, ids),
	];
}

async function feedbackMutationStatements(
	env: Env,
	mutation: ClientMutation,
	appliedAt: string,
): Promise<D1PreparedStatement[]> {
	const [item] = await resolveItems(env.DB, mutation.itemIds);
	const feedback = mutation.feedback!;
	const scoped = feedback !== 'more_like_this' && feedback !== 'not_interested';
	const metadata = scoped ? scope(feedback) : null;
	// One reversible preference per source or account, even on rapid repeats.
	const unique = feedback === 'mute_source' || feedback === 'more_analysis';
	const predicate = feedback === 'mute_source' ? ' AND feed_key = ?' : '';
	return [
		env.DB.prepare(
			`INSERT INTO engagement_events
			 (id, event_key, item_id, feed_key, event_type, client_family, occurred_at, metadata_json)
			 SELECT ?, ?, ?, ?, ?, 'pigeon', ?, ?
			 ${unique ? 'WHERE NOT EXISTS (SELECT 1 FROM engagement_events WHERE metadata_json = ?' + predicate + ')' : ''}`,
		).bind(
			crypto.randomUUID(), `mutation:${mutation.id}:feedback`, item.id, item.feed_key,
			scoped ? scopedFeedback[feedback] : feedback, appliedAt, metadata,
			...(unique ? [metadata] : []), ...(predicate ? [item.feed_key] : []),
		),
	];
}

/** Resolves item ids or reader ids in request order; unknown ids throw unless skipMissing. */
async function resolveItems(db: D1Database, itemIDs: string[], options: { skipMissing?: boolean } = {}): Promise<ItemTarget[]> {
	const identities = itemIDs.map((id) => ({ id, rowid: parseGoogleReaderItemRowid(id) }));
	const { results } = await db.prepare(
		`SELECT items.rowid, items.id, items.feed_key
		 FROM json_each(?) AS requested
		 LEFT JOIN items ON
		   (json_extract(requested.value, '$.rowid') IS NOT NULL
		    AND items.rowid = json_extract(requested.value, '$.rowid'))
		   OR (json_extract(requested.value, '$.rowid') IS NULL
		       AND items.id = json_extract(requested.value, '$.id'))
		 ORDER BY CAST(requested.key AS INTEGER)`,
	).bind(JSON.stringify(identities)).all<ItemTarget>();
	if (options.skipMissing) return results.filter((item) => item.id);
	for (let index = 0; index < results.length; index++) {
		if (!results[index].id) throw new Error(`Unknown item ${itemIDs[index]}`);
	}
	return results;
}

async function resolveFeed(db: D1Database, feedID: string): Promise<FeedTarget> {
	const rowidMatch = feedID.match(/^feed\/(\d+)$/);
	const feed = rowidMatch
		? await db.prepare('SELECT rowid, feed_key FROM feeds WHERE rowid = ?').bind(Number(rowidMatch[1])).first<FeedTarget>()
		: await db.prepare('SELECT rowid, feed_key FROM feeds WHERE feed_key = ?').bind(feedID).first<FeedTarget>();
	if (!feed) throw new Error(`Unknown feed ${feedID}`);
	return feed;
}

async function receiptFor(db: D1Database, mutationID: string): Promise<{ appliedAt: string } | null> {
	const receipt = await db.prepare(
		`SELECT applied_at, result_json FROM mutation_receipts
		 WHERE account_id = 'default' AND mutation_id = ?`,
	)
		.bind(mutationID)
		.first<MutationReceiptRow>();
	if (!receipt) return null;
	return parseReceipt(receipt);
}

async function receiptsFor(db: D1Database, mutationIDs: string[]): Promise<Map<string, { appliedAt: string }>> {
	const { results } = await db.prepare(
		`SELECT mutation_id, applied_at, result_json FROM mutation_receipts
		 WHERE account_id = 'default' AND mutation_id IN (SELECT value FROM json_each(?))`,
	).bind(JSON.stringify(mutationIDs)).all<MutationReceiptRow & { mutation_id: string }>();
	return new Map(results.map((receipt) => [receipt.mutation_id, parseReceipt(receipt)]));
}

/**
 * The app decodes appliedAt as an ISO 8601 date. A receipt whose stored result
 * is unreadable falls back to the receipt row's own applied_at, and a receipt
 * with no readable time at all reports when this replay confirmed it.
 */
function parseReceipt(receipt: MutationReceiptRow): { appliedAt: string } {
	let stored: unknown;
	try {
		stored = (JSON.parse(receipt.result_json) as { appliedAt?: unknown } | null)?.appliedAt;
	} catch {
		stored = undefined;
	}
	const appliedAt = (typeof stored === 'string' ? apiTimestamp(stored) : null)
		?? apiTimestamp(receipt.applied_at)
		?? new Date().toISOString();
	return { appliedAt };
}

function optionalScope(value: unknown): ClientMutation['scope'] {
	if (value === undefined) return 'single';
	if (value === 'single' || value === 'all' || value === 'above' || value === 'below' || value === 'older') {
		return value;
	}
	throw new Error('mutation scope is invalid');
}

function uniqueStrings(value: unknown, name: string, maxLength: number): string[] {
	if (!Array.isArray(value)) throw new Error(`${name} must be an array`);
	const strings = value.map((entry) => requiredString(entry, name, maxLength));
	return [...new Set(strings)];
}

function requiredString(value: unknown, name: string, maxLength: number): string {
	if (typeof value !== 'string' || value.length === 0 || value.length > maxLength) {
		throw new Error(`${name} is invalid`);
	}
	return value;
}

function isMutationKind(value: string): value is MutationKind {
	return [
		'set_read',
		'set_starred',
		'set_read_batch',
		'feedback',
		'rename_feed',
		'move_feed',
		'unsubscribe_feed',
		'restore_feed',
		'set_word_count',
		'remove_saved',
	].includes(value);
}
