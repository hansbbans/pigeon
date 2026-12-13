import * as assert from 'node:assert/strict';
import { test } from 'node:test';

import { handleCronTrigger } from '../src/cron-handler';
import { handleIncomingEmail } from '../src/email-handler';
import { handleLibraryListing } from '../src/library-api';
import { PAYWALL_BACKFILL_BODY_BUDGET, runPaywallFlagBackfill } from '../src/paywall-backfill';
import { paywallFlag } from '../src/paywall';
import { buildRssItemStatements, RefreshQueryBudget } from '../src/rss-fetcher';
import type { ParsedItem } from '../src/rss-parser';
import { handleIncrementalSync } from '../src/sync-api';
import { articleSyncChanges, createSchemaDatabase, SqliteD1 } from './helpers/sqlite-d1';

const TEASER = '<p>The first few paragraphs.</p><div class="paywall" data-component-name="Paywall"><h2>Keep reading</h2></div>';
const FULL = '<p>The whole story, start to finish.</p>';
const PRUNED_STUB = '<p>This older read article is no longer stored offline.</p>';
const NOW = new Date('2026-12-13T12:00:00.000Z');

function setup() {
	const state = createSchemaDatabase();
	state.database.exec("INSERT INTO feeds (feed_key, display_name, source_type) VALUES ('blog', 'Blog', 'rss')");
	return { ...state, env: { DB: state.db } as never };
}

type State = ReturnType<typeof setup>;

/** A row as an older Worker wrote it: a body, and no stored flag unless given. */
function insertItem(state: State, id: string, html: string, options: {
	stored?: 0 | 1 | null;
	receivedAt?: string;
	isRead?: boolean;
	pruned?: boolean;
} = {}): void {
	state.database.prepare(
		`INSERT INTO items (id, feed_key, subject, html_content, message_id, received_at, is_read, content_pruned_at, is_paywalled)
		 VALUES (?, 'blog', ?, ?, ?, ?, ?, ?, ?)`,
	).run(
		id, `Title ${id}`, html, `message-${id}`, options.receivedAt ?? '2026-12-13T10:00:00.000Z',
		options.isRead ? 1 : 0, options.pruned ? '2026-12-01T00:00:00.000Z' : null, options.stored ?? null,
	);
}

function storedFlag(state: State, where = '1 = 1'): number | null {
	return (state.database.prepare(`SELECT is_paywalled FROM items WHERE ${where}`).get() as { is_paywalled: number | null }).is_paywalled;
}

async function listedArticles(state: State): Promise<Array<Record<string, unknown> & { id: string }>> {
	const response = await handleLibraryListing(new Request('https://pigeon.example/api/v1/library'), state.env, NOW);
	assert.equal(response.status, 200, await response.clone().text());
	return (await response.json() as { articles: Array<Record<string, unknown> & { id: string }> }).articles;
}

async function syncedArticles(state: State): Promise<Map<string, Record<string, unknown>>> {
	const response = await handleIncrementalSync(new Request('https://pigeon.example/api/v1/sync?limit=200'), state.env);
	const body = await response.json() as { changes: Array<{ entityType: string; entityId: string; payload: Record<string, unknown> }> };
	return new Map(body.changes.filter((change) => change.entityType === 'article').map((change) => [change.entityId, change.payload]));
}

function rssItem(content: string): ParsedItem {
	return {
		guid: 'post-1', title: 'A post', link: 'https://example.com/posts/1', pubDate: '2026-12-13T10:00:00.000Z',
		content, attachments: [],
	};
}

async function storeRss(state: State, content: string): Promise<void> {
	const statements = await buildRssItemStatements(
		state.db as never, 'blog', { link: 'https://example.com', sourceUrl: 'https://example.com/feed.xml' },
		[rssItem(content)], '2026-12-13T10:00:00.000Z', { updateExisting: true },
	);
	await state.db.batch(statements as never);
}

test('paywallFlag reports the stored flag when there is one and reads the body otherwise', () => {
	assert.equal(paywallFlag(1, FULL), true, 'a stored flag outlives the body it was read from');
	assert.equal(paywallFlag(0, TEASER), false);
	assert.equal(paywallFlag(null, TEASER), true);
	assert.equal(paywallFlag(undefined, FULL), false);
	assert.equal(paywallFlag(null, null), false);
});

test('the library listing, which sends no bodies, still says which articles are paywalled', async () => {
	const state = setup();
	insertItem(state, 'teaser', TEASER, { stored: 1 });
	insertItem(state, 'full', FULL, { stored: 0 });
	insertItem(state, 'not-computed-yet', TEASER);

	const articles = new Map((await listedArticles(state)).map((article) => [article.id, article]));
	assert.equal(articles.get('teaser')?.html, undefined, 'the listing still carries no body');
	assert.equal(articles.get('teaser')?.isPaywalled, true);
	assert.equal(articles.get('full')?.isPaywalled, false);
	assert.equal('isPaywalled' in articles.get('not-computed-yet')!, false, 'unknown is left out, never guessed as false');
	state.database.close();
});

test('a paywalled email is stored with its flag', async (context) => {
	context.mock.method(console, 'log', () => undefined);
	const state = setup();
	const deliver = (id: string, html: string) => handleIncomingEmail({
		from: 'news@example.com', to: 'pigeon@example.com',
		raw: new Blob([[
			'From: Newsletter <news@example.com>', 'To: pigeon@example.com', `Subject: ${id}`,
			'Date: Sun, 13 Dec 2026 10:00:00 +0000', `Message-ID: <${id}@example.com>`, 'MIME-Version: 1.0',
			'Content-Type: text/html; charset=UTF-8', '', `<html><body>${html}</body></html>`,
		].join('\r\n')]).stream(),
	} as unknown as ForwardableEmailMessage, {
		DB: state.db, BASE_URL: 'https://pigeon.example', ITEMS_PER_FEED: '50', API_PASSWORD: 'password',
	} as never);

	await deliver('teaser', TEASER);
	await deliver('full', FULL);
	assert.equal(storedFlag(state, "subject = 'teaser'"), 1);
	assert.equal(storedFlag(state, "subject = 'full'"), 0);

	const articles = await listedArticles(state);
	assert.equal(articles.find((article) => article.title === 'teaser')?.isPaywalled, true);
	assert.equal(articles.find((article) => article.title === 'full')?.isPaywalled, false);
	state.database.close();
});

test('an RSS item is stored with its flag, and the flag follows a changed body', async () => {
	const state = setup();
	await storeRss(state, TEASER);
	assert.equal(storedFlag(state), 1);

	await storeRss(state, FULL);
	assert.equal(storedFlag(state), 0, 'the publisher dropped the paywall');

	await storeRss(state, TEASER);
	assert.equal(storedFlag(state), 1);
	state.database.close();
});

test('an unchanged RSS refresh does not rewrite a row to fill in its flag', async () => {
	const state = setup();
	await storeRss(state, TEASER);
	// A row from before the flag was stored.
	state.database.exec('UPDATE items SET is_paywalled = NULL');
	const before = articleSyncChanges(state.database);
	const versionBefore = (state.database.prepare('SELECT content_version FROM items').get() as { content_version: number }).content_version;

	await storeRss(state, TEASER);
	assert.equal(articleSyncChanges(state.database), before, 'no sync event: clients would download the unchanged body again');
	assert.equal((state.database.prepare('SELECT content_version FROM items').get() as { content_version: number }).content_version, versionBefore);
	state.database.close();
});

test('a pruned article keeps its paywall label in every payload', async () => {
	const state = setup();
	insertItem(state, 'old-teaser', PRUNED_STUB, { stored: 1, isRead: true, pruned: true, receivedAt: '2026-12-10T10:00:00.000Z' });

	assert.equal((await syncedArticles(state)).get('old-teaser')?.isPaywalled, true, 'sync, which sends the stub body');
	assert.equal((await listedArticles(state)).find((article) => article.id === 'old-teaser')?.isPaywalled, true);
	state.database.close();
});

test('payloads with a body agree with the stored flag, and read the body when none is stored', async () => {
	const state = setup();
	insertItem(state, 'stored-teaser', TEASER, { stored: 1 });
	insertItem(state, 'stored-full', FULL, { stored: 0 });
	insertItem(state, 'unstored-teaser', TEASER);
	insertItem(state, 'unstored-full', FULL);

	const synced = await syncedArticles(state);
	assert.equal(synced.get('stored-teaser')?.isPaywalled, true);
	assert.equal(synced.get('stored-full')?.isPaywalled, false);
	assert.equal(synced.get('unstored-teaser')?.isPaywalled, true);
	assert.equal(synced.get('unstored-full')?.isPaywalled, false);
	state.database.close();
});

test('the backfill fills missing flags newest first without touching sync or body versions', async () => {
	const state = setup();
	insertItem(state, 'older-teaser', TEASER, { receivedAt: '2026-12-01T10:00:00.000Z' });
	insertItem(state, 'newer-full', FULL, { receivedAt: '2026-12-12T10:00:00.000Z' });
	insertItem(state, 'already-known', FULL, { stored: 1, receivedAt: '2026-12-13T10:00:00.000Z' });
	insertItem(state, 'pruned', PRUNED_STUB, { pruned: true, isRead: true, receivedAt: '2026-11-01T10:00:00.000Z' });
	const syncBefore = articleSyncChanges(state.database);

	const filled = await runPaywallFlagBackfill(state.db as never, new RefreshQueryBudget(50));
	assert.equal(filled, 2);
	assert.equal(storedFlag(state, "id = 'older-teaser'"), 1);
	assert.equal(storedFlag(state, "id = 'newer-full'"), 0);
	assert.equal(storedFlag(state, "id = 'already-known'"), 1, 'a stored flag is never recomputed');
	assert.equal(storedFlag(state, "id = 'pruned'"), null, 'a stub body says nothing about the article');
	assert.equal(articleSyncChanges(state.database), syncBefore, 'no client downloads a body again for a flag');
	assert.deepEqual(
		state.database.prepare('SELECT DISTINCT content_version FROM items').all().map((row) => row.content_version), [0],
		'the bodies did not change, so no client fetches them again',
	);

	assert.equal(await runPaywallFlagBackfill(state.db as never, new RefreshQueryBudget(50)), 0, 'nothing is left to do');
	state.database.close();
});

test('the backfill reads bodies within a byte budget and always makes progress', async () => {
	const state = setup();
	const large = `<p>${'a'.repeat(PAYWALL_BACKFILL_BODY_BUDGET)}</p>`;
	insertItem(state, 'huge-newest', large + TEASER, { receivedAt: '2026-12-13T10:00:00.000Z' });
	insertItem(state, 'small-older', TEASER, { receivedAt: '2026-12-12T10:00:00.000Z' });
	insertItem(state, 'small-oldest', FULL, { receivedAt: '2026-12-11T10:00:00.000Z' });

	assert.equal(await runPaywallFlagBackfill(state.db as never, new RefreshQueryBudget(50)), 1, 'one oversized body is a batch of its own');
	assert.equal(storedFlag(state, "id = 'huge-newest'"), 1);
	assert.equal(storedFlag(state, "id = 'small-older'"), null);

	assert.equal(await runPaywallFlagBackfill(state.db as never, new RefreshQueryBudget(50)), 2);
	assert.equal(storedFlag(state, "id = 'small-older'"), 1);
	assert.equal(storedFlag(state, "id = 'small-oldest'"), 0);
	state.database.close();
});

test('the backfill issues exactly the three queries it reserves, however many rows it fills', async () => {
	const state = setup();
	for (let index = 0; index < 30; index += 1) {
		insertItem(state, `item-${index}`, index % 2 ? TEASER : FULL, { receivedAt: new Date(Date.UTC(2026, 11, 1, 0, index)).toISOString() });
	}
	const limits = { maxQueries: 3, queries: 0 };
	const budget = new RefreshQueryBudget(3);

	const filled = await runPaywallFlagBackfill(new SqliteD1(state.database, limits) as never, budget);
	assert.equal(filled, 25);
	assert.equal(limits.queries, 3);
	assert.equal(budget.reserve(1), false, 'all three reserved queries were spent');
	assert.deepEqual(
		state.database.prepare('SELECT is_paywalled, COUNT(*) AS count FROM items GROUP BY is_paywalled ORDER BY is_paywalled').all().map((row) => ({ ...row })),
		[{ is_paywalled: null, count: 5 }, { is_paywalled: 0, count: 12 }, { is_paywalled: 1, count: 13 }],
	);
	state.database.close();
});

test('the cron runs the backfill', async (context) => {
	context.mock.method(console, 'log', () => undefined);
	const state = setup();
	insertItem(state, 'teaser', TEASER);
	insertItem(state, 'full', FULL);

	await handleCronTrigger({ DB: state.db } as never);
	assert.equal(storedFlag(state, "id = 'teaser'"), 1);
	assert.equal(storedFlag(state, "id = 'full'"), 0);
	state.database.close();
});

test('the backfill does nothing when the cron has no queries left', async () => {
	const state = setup();
	insertItem(state, 'teaser', TEASER);
	assert.equal(await runPaywallFlagBackfill(state.db as never, new RefreshQueryBudget(1)), 0);
	assert.equal(storedFlag(state), null);
	state.database.close();
});
