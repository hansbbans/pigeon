import { storyURL } from './discovery';
import { ensureDatabaseSchema } from './migrations';
import { htmlToBoundedText } from './preview-text';
import { boundedText, failure, FEED_TITLE_SQL, isRecord, jsonResponse, methodError } from './shared';
import { apiTimestamp } from './timestamps';
import { extractTopicFeatures } from './topic-matching';
import type { Env } from './types';

const DAY = 86_400_000;
const PEER_WINDOW = 14 * DAY;
const EXCERPT = 4_000;
const POOL_LIMIT = 250;
// D1 allows five compound SELECT terms. Two bounds per window use ten binds.
const WINDOWS_PER_QUERY = 5;

interface Attribution {
	itemId: string;
	title: string;
	source: string;
	originalURL: string | null;
	publishedAt: string;
}

interface Development extends Attribution {
	text: string;
	kind: 'perspective' | 'update' | 'fact';
}

interface WhatsNewBadge {
	baselineItemId: string;
	baselineTitle: string;
	baselineReadAt: string;
	newDevelopmentsCount: number;
	repeatedCount: number;
	isMostlyRepeated: boolean;
}

interface Row {
	id: string;
	title: string;
	source: string;
	original_url: string | null;
	published_at: string | null;
	received_at: string;
	body: string;
	read_at?: string;
	known?: number;
}

const COLUMNS = `i.id, i.subject AS title, ${FEED_TITLE_SQL} AS source, i.original_url,
	i.received_at, i.published_at,
	COALESCE(NULLIF(trim(substr(i.text_content, 1, ${EXCERPT + 1})), ''), substr(i.html_content, 1, ${EXCERPT * 2})) AS body`;
const ACTIVE = 'JOIN feeds f ON f.feed_key = i.feed_key AND f.is_active = 1';
const CONFIRMED = `FROM engagement_events e WHERE e.item_id = i.id
	AND e.event_type IN ('explicit_open','active_reading','star','outbound_link','more_like_this')`;
const STATUS_READ = `i.is_read = 1 AND (NOT EXISTS (
	SELECT 1 FROM engagement_events e WHERE e.item_id = i.id AND e.event_type = 'bulk_mark_all_read'
) OR EXISTS (
	SELECT 1 FROM engagement_events e WHERE e.item_id = i.id AND e.event_type = 'read'
))`;

// Limit the metadata first. A bulk mark can affect thousands of rows at once
// and must neither count as a read nor displace the articles actually opened.
async function priorReads(db: D1Database, now: number) {
	const since = new Date(now - 21 * DAY).toISOString();
	const { results } = await db.prepare(
		`WITH history AS MATERIALIZED (
			SELECT i.id, CASE WHEN ${STATUS_READ} THEN COALESCE(s.updated_at, i.received_at) END AS fallback,
			       (SELECT MAX(e.occurred_at) ${CONFIRMED}) AS confirmed
			  FROM items i ${ACTIVE}
			  LEFT JOIN item_statuses s ON s.item_id = i.id AND s.account_id = 'default'
			 WHERE i.received_at >= ? AND i.content_pruned_at IS NULL
		), reads AS (
			SELECT id, confirmed, COALESCE(confirmed, fallback) AS read_at
			  FROM history
			 WHERE julianday(COALESCE(confirmed, fallback)) BETWEEN julianday(?) AND julianday(?)
			 ORDER BY confirmed IS NOT NULL DESC, julianday(read_at) DESC, id LIMIT ${POOL_LIMIT}
		)
		SELECT ${COLUMNS}, r.read_at FROM reads r JOIN items i ON i.id = r.id ${ACTIVE}
		 ORDER BY r.confirmed IS NOT NULL DESC, julianday(r.read_at) DESC, r.id`,
	).bind(since, since, new Date(now).toISOString()).all<Row>();
	return results.map(article);
}

const WRAPPER = /\b(?:unsubscribe|subscribe|view (?:this (?:email )?)?in (?:your )?browser|sponsored by|advertisement|manage (?:your )?preferences|all rights reserved)\b/i;
const PERSPECTIVE = /\b(?:disagre\w*|however|critics?|argues?|counter\w*|skeptical|in contrast|warns?|meanwhile)\b/i;
const UPDATE = /\b(?:announced|released|launched|updated|pricing|benchmarks?|now available|reported|confirmed|ships)\b/i;

const MONTH = /^(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:tember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)$/i;
const BROAD = new Set(['ai', 'ml', 'news', 'weekly', 'daily', 'research', 'analysis', 'report', 'tech']);

export function extractStorySentences(body: string): string[] {
	// Keep block boundaries so a stand-alone newsletter link cannot swallow
	// the first sentence of the next paragraph during boilerplate filtering.
	const marked = body.replace(/<br\b|<\/(?:p|li|div|h[1-6])>|\n\s*\n/gi, ' ¶ $&');
	const text = htmlToBoundedText(marked) ?? '';
	const parts = text.slice(0, EXCERPT).split(/\s*¶\s*|(?<=[.!?])\s+/);
	if (text.length > EXCERPT && !/[.!?]$/.test(parts.at(-1) ?? '')) parts.pop();
	return parts.map(s => s.trim()).filter(s => s.length >= 40 && s.length <= 320 &&
		!WRAPPER.test(s) && !/^(?:https?:\/\/|www\.)\S+$/i.test(s));
}

function words(text: string) {
	return new Set([...extractTopicFeatures({ title: text })].filter(token => !token.includes(' ')));
}

// Numbered headings describe the format, not the subject. Drop them from
// both topic and model matching, but keep the original text for attribution.
const NUMBERED_LABEL = /\b(?:(?:lesson|round|question|chapter|section|phase|stage|tier|level|grade|item|point|rule|tip|reason|way|thing|fact|myth|slide|chart|figure|table|page|volume|vol|edition|no|num|number|top|best|rank|ranking|list|part|step|day|week|month|year|issue|episode|season)[\s#.-]*\d+(?:\.\d+)*|\d+\s+(?:ways|tips|reasons|things))\b/gi;

function storyText(text: string) {
	// "Atlas v12" and "Atlas version 12" become "Atlas 12". A bare
	// number cannot become a product unless a specific name precedes it.
	return text.slice(0, 400).replace(NUMBERED_LABEL, ' ').replace(/\b(?:version|v)[\s.-]*(?=\d)/gi, ' ');
}

function article(row: Row) {
	const receivedAt = apiTimestamp(row.received_at)!;
	const credit: Attribution = {
		itemId: row.id, title: row.title, source: row.source, originalURL: row.original_url,
		publishedAt: apiTimestamp(row.published_at) ?? receivedAt,
	};
	const parts = extractStorySentences(row.body);
	const title = storyText(row.title);
	const lead = storyText(parts.join(' '));
	const features = extractTopicFeatures({ title, text: lead });
	const headline = words(title);
	const terms = new Set([...features].filter(f => !f.includes(' ')));
	const names = new Set<string>();
	const products = new Set<string>();
	const productTerms = new Set<string>();
	for (const text of [title, lead]) {
		const tokens = text.match(/[\p{L}\d]+(?:[.-]\d+)*/gu) ?? [];
		for (let i = 0; i < tokens.length; i++) {
			const token = tokens[i];
			if (/^\p{Lu}/u.test(token) && /^\p{Lu}/u.test(tokens[i + 1] ?? '')) {
				const pair = (token + ' ' + tokens[i + 1]).toLowerCase();
				if (features.has(pair) && !pair.split(' ').some(word => BROAD.has(word))) names.add(pair);
			}
			// Keep short model numbers lost by topic filtering. Normalize GPT-5
			// and GPT 5 together, without treating March 14 as a product.
			const previous = tokens[i - 1];
			if (/^\p{L}.*\d/u.test(token)) {
				products.add(token.toLowerCase().replace('-', ''));
				for (const term of words(token)) productTerms.add(term);
			}
			if (/^\d/.test(token) && /^\p{Lu}/u.test(previous ?? '') && !MONTH.test(previous)
				&& !BROAD.has(previous.toLowerCase())) {
				const prefix = words(previous);
				if (prefix.size) products.add((previous + token).toLowerCase());
				for (const term of prefix) productTerms.add(term);
			}
		}
	}
	return {
		credit, url: storyURL(row.original_url), received: Date.parse(receivedAt), readAt: apiTimestamp(row.read_at),
		known: !!row.known, headline, features, terms, names, products, productTerms, parts, sentences: undefined as Sentence[] | undefined,
	};
}
type Article = ReturnType<typeof article>;

function overlap(a: Set<string>, b: Set<string>) {
	if (a.size > b.size) return overlap(b, a);
	let count = 0;
	for (const token of a) if (b.has(token)) count++;
	return count;
}

function sameStory(a: Article, b: Article): boolean {
	if (a.url && a.url === b.url) return true;
	const shared = overlap(a.terms, b.terms);
	const product = overlap(a.products, b.products);
	if (!product && a.products.size && b.products.size) return false;
	// Atlas corroborates X7, but cannot corroborate its own identifier in "Atlas 12".
	if (product && [...a.terms].some(term => b.terms.has(term) && !BROAD.has(term)
		&& !a.productTerms.has(term) && !b.productTerms.has(term))) return true;
	if (shared < 2) return false;
	const titles = overlap(a.headline, b.headline);
	if (overlap(a.names, b.names) && (titles >= 2 || shared >= 4)) return true;
	const phrases = overlap(a.features, b.features) - shared;
	if (shared >= 7 && phrases >= 4 && shared >= 0.75 * Math.min(a.terms.size, b.terms.size)) return true;
	return titles >= 3 && phrases >= 1 && (titles >= 0.75 * Math.max(a.headline.size, b.headline.size)
		|| shared >= 5 && shared >= 0.55 * Math.min(a.terms.size, b.terms.size));
}

interface Sentence {
	text: string;
	terms: Set<string>;
	numbers: string;
	kind: Development['kind'];
}

function sentences(item: Article): Sentence[] {
	return item.sentences ??= item.parts.flatMap((text): Sentence[] => {
		const terms = words(text);
		if (terms.size < 3) return [];
		const numbers = text.match(/[$£€]?\d+(?:[.,]\d+)*%?/g)?.join(' ') ?? '';
		const kind = PERSPECTIVE.test(text) ? 'perspective' : UPDATE.test(text) ? 'update' : 'fact';
		return [{ text, terms, numbers, kind }];
	});
}

// Compare sentences individually, never against a bag of an entire story's
// vocabulary. A changed price or measurement can be the only new information.
class Coverage {
	private readonly byWord = new Map<string, Sentence[]>();
	private readonly exact = new Set<string>();
	private readonly numbers = new Set<string>();

	add(sentence: Sentence) {
		if (this.exact.has(sentence.text)) return;
		this.exact.add(sentence.text);
		if (sentence.numbers) this.numbers.add(sentence.numbers);
		for (const word of sentence.terms) {
			const list = this.byWord.get(word) ?? [];
			list.push(sentence);
			this.byWord.set(word, list);
		}
	}

	similarity(sentence: Sentence): number {
		if (this.exact.has(sentence.text)) return 1;
		// Skip the common-word lists entirely for a previously unseen set
		// of figures, particularly in long benchmark and pricing tables.
		if (sentence.numbers && !this.numbers.has(sentence.numbers)) return 0;
		const hits = new Map<Sentence, number>();
		let best = 0;
		for (const word of sentence.terms) {
			for (const prior of this.byWord.get(word) ?? []) {
				if (sentence.numbers && sentence.numbers !== prior.numbers) continue;
				const count = (hits.get(prior) ?? 0) + 1;
				hits.set(prior, count);
				best = Math.max(best, 2 * count / (sentence.terms.size + prior.terms.size));
			}
		}
		return best;
	}
}

function compare(reads: Article[], coverage: Article[]) {
	const known = new Coverage();
	for (const read of reads) for (const sentence of sentences(read)) known.add(sentence);
	const repeatedItems: Attribution[] = [];
	const candidates: { item: Article; sentence: Sentence; score: number }[] = [];
	for (const item of coverage) {
		const lines = sentences(item);
		if (!lines.length) continue;
		const fresh = lines.flatMap(sentence => {
			const similarity = known.similarity(sentence);
			if (similarity >= 0.72) return [];
			const concrete = sentence.numbers || [...sentence.terms].some(word => MONTH.test(word));
			const score = 1 - similarity + (concrete ? 0.4 : 0) + (sentence.kind === 'fact' ? 0 : 0.35);
			return [{ item, sentence, score }];
		});
		if (!fresh.length) {
			repeatedItems.push(item.credit);
		} else {
			for (const sentence of lines) known.add(sentence);
		}
		candidates.push(...fresh);
	}

	const newDevelopments: Development[] = [];
	const picked = new Coverage();
	const sources = new Set<string>();
	candidates.sort((a, b) => b.score - a.score);
	// Give different sources a first pass, then fill remaining slots.
	for (const diversify of [true, false]) {
		for (const { item, sentence } of candidates) {
			if (newDevelopments.length === 5) break;
			if (diversify && sources.has(item.credit.source)) continue;
			if (picked.similarity(sentence) >= 0.6) continue;
			sources.add(item.credit.source);
			picked.add(sentence);
			newDevelopments.push({ ...item.credit, text: sentence.text, kind: sentence.kind });
		}
	}
	const contributingCount = new Set(newDevelopments.map(bullet => bullet.itemId)).size;
	return { newDevelopments, contributingCount, repeatedItems };
}

async function peerPool(db: D1Database, targets: Article[], now: number) {
	if (!targets.length) return [];
	// Windows ending at the same instant can share the newest 250 rows.
	// Limit each distinct window before fetching the union of article bodies.
	const windows = new Map<number, number>();
	for (const { received } of targets) {
		const from = Math.max(now - 21 * DAY, received - PEER_WINDOW);
		const to = Math.min(now, received + PEER_WINDOW);
		windows.set(to, Math.min(from, windows.get(to) ?? from));
	}
	const windowQuery = `SELECT * FROM (
		SELECT i.rowid FROM items i ${ACTIVE}
		 WHERE i.received_at BETWEEN ? AND ? AND i.content_pruned_at IS NULL AND i.is_read = 0
		   AND NOT EXISTS (SELECT 1 ${CONFIRMED})
		 ORDER BY i.received_at DESC, i.rowid DESC LIMIT ${POOL_LIMIT}
	)`;
	const bounds = [...windows].map(([to, from]) => [new Date(from).toISOString(), new Date(to).toISOString()]);
	const union = (count: number) => Array(count).fill(windowQuery).join(' UNION ALL ');
	// Keep small batches in one statement. For larger batches, combine only
	// row IDs so overlapping windows fetch each body once in global order.
	let peerIds: string;
	let params: string[];
	if (bounds.length <= WINDOWS_PER_QUERY) {
		peerIds = union(bounds.length);
		params = bounds.flat();
	} else {
		const ids = new Set<number>();
		for (let i = 0; i < bounds.length; i += WINDOWS_PER_QUERY) {
			const chunk = bounds.slice(i, i + WINDOWS_PER_QUERY);
			const { results } = await db.prepare(union(chunk.length)).bind(...chunk.flat()).all<{ rowid: number }>();
			for (const row of results) ids.add(row.rowid);
		}
		peerIds = 'SELECT value FROM json_each(?)';
		params = [JSON.stringify([...ids])];
	}
	const pool = await db.prepare(
		`SELECT ${COLUMNS} FROM items i ${ACTIVE}
		  WHERE i.rowid IN (${peerIds})
		  ORDER BY i.received_at DESC, i.rowid DESC`,
	).bind(...params).all<Row>();
	return pool.results.map(article);
}

async function deltas(db: D1Database, ids: string[]) {
	const { results } = await db.prepare(
		`SELECT ${COLUMNS}, (EXISTS (SELECT 1 ${CONFIRMED}) OR (${STATUS_READ})) AS known
		   FROM items i ${ACTIVE} WHERE i.id IN (SELECT value FROM json_each(?))`,
	).bind(JSON.stringify(ids)).all<Row>();
	if (!results.length) return [];
	const targets = results.map(article);
	const now = Date.now();
	const history = await priorReads(db, now);
	const matches = targets.map(target => {
		// A read target is known even outside the history cap, but cannot be its own baseline.
		const reads = history.filter(read => read.credit.itemId !== target.credit.itemId && sameStory(target, read));
		const first = reads[0];
		if (target.known) reads.push(target);
		return { target, reads, first };
	});
	const peers = await peerPool(db, matches.filter(m => m.first).map(m => m.target), now);
	// Several badges can refer to the very same story. Compare its sentences
	// once per request, preserving the chronological attribution order.
	const comparisons = new Map<string, ReturnType<typeof compare>>();
	return matches.map(({ target, reads, first }) => {
		const itemId = target.credit.itemId;
		if (!first) return { itemId, hasPriorReading: false, baseline: null, newDevelopments: [],
			contributingCount: 0, repeatedCount: 0, repeatedItems: [], summaryLine: null, isMostlyRepeated: false };
		const { title, source, originalURL } = first.credit;
		const baseline = { itemId: first.credit.itemId, title, source, originalURL, readAt: first.readAt! };
		const known = new Set(reads.map(r => r.credit.itemId));
		const after = Date.parse(baseline.readAt);
		const coverage = peers.filter(p => Math.abs(p.received - target.received) <= PEER_WINDOW)
			.slice(0, POOL_LIMIT)
			.filter(p => p.credit.itemId !== itemId && p.received > after && sameStory(target, p));
		if (!known.has(itemId)) coverage.push(target);
		coverage.sort((a, b) => a.received - b.received || a.credit.itemId.localeCompare(b.credit.itemId));
		const key = JSON.stringify([[...known], coverage.map(p => p.credit.itemId)]);
		const result = comparisons.get(key) ?? compare(reads, coverage);
		comparisons.set(key, result);
		const { newDevelopments, contributingCount, repeatedItems } = result;
		const count = newDevelopments.length;
		const repeatedCount = repeatedItems.length;
		return { itemId, hasPriorReading: true, baseline, newDevelopments, contributingCount, repeatedCount,
			repeatedItems: repeatedItems.slice(-20).reverse(),
			summaryLine: count ? `${count} new development${count === 1 ? '' : 's'} since you read ${source}.`
				: `No new developments found since you read ${source}.`,
			isMostlyRepeated: repeatedItems.some(i => i.itemId === itemId) };
	});
}

async function batchIds(request: Request): Promise<string[] | null> {
	try {
		const payload: unknown = JSON.parse(await boundedText(request, 64 * 1024));
		if (!isRecord(payload) || !Array.isArray(payload.itemIds)) return null;
		const ids = payload.itemIds;
		if (ids.length < 1 || ids.length > 50 || !ids.every(id => typeof id === 'string' && id.trim())) return null;
		return [...new Set(ids)];
	} catch { return null; }
}

export async function handleWhatsNew(request: Request, env: Env): Promise<Response> {
	const path = new URL(request.url).pathname;
	if (path === '/api/v1/whats-new/batch') {
		if (request.method !== 'POST') return methodError('POST');
		const ids = await batchIds(request);
		if (!ids) return failure('Expected 1 to 50 item IDs', 400);
		await ensureDatabaseSchema(env);
		const items: Record<string, WhatsNewBadge> = Object.create(null);
		for (const delta of await deltas(env.DB, ids)) {
			if (!delta.baseline) continue;
			items[delta.itemId] = {
				baselineItemId: delta.baseline.itemId, baselineTitle: delta.baseline.title,
				baselineReadAt: delta.baseline.readAt, newDevelopmentsCount: delta.newDevelopments.length,
				repeatedCount: delta.repeatedCount, isMostlyRepeated: delta.isMostlyRepeated,
			};
		}
		return jsonResponse({ items });
	}
	const match = /^\/api\/v1\/items\/([^/]+)\/whats-new$/.exec(path);
	if (!match) return new Response('Not found', { status: 404 });
	if (request.method !== 'GET') return methodError('GET');
	let id: string;
	try { id = decodeURIComponent(match[1]); } catch { return failure('Item not found', 404); }
	await ensureDatabaseSchema(env);
	const [delta] = await deltas(env.DB, [id]);
	if (!delta) return failure('Item not found', 404);
	const { isMostlyRepeated, ...detail } = delta;
	return jsonResponse(detail);
}
