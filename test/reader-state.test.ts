import * as assert from 'node:assert/strict';
import { test } from 'node:test';
import { generateApiToken } from '../src/api-auth';
import app from '../src/index';
import { createSchemaDatabase } from './helpers/sqlite-d1';

const id = (n: number) => '12345678-0000-4000-8000-' + String(n).padStart(12, '0');
const position = (n = 1) => 'position:' + id(n);
const edit = (key: string, value: unknown, baseRevision = 0) => ({ key, value, baseRevision });
type Row = { key: string; value: unknown; revision: number };
type Page = { changes: Row[]; current: Row[]; missing: string[]; cursor: number; hasMore: boolean };

async function fixture(count = 1) {
	const { database, db } = createSchemaDatabase();
	database.exec("INSERT INTO feeds(feed_key, display_name) VALUES ('journal', 'Journal')");
	const insert = database.prepare(`INSERT INTO items (id, feed_key, subject, html_content, received_at)
		VALUES (?, 'journal', 'Essay', '<p>Body</p>', '2026-01-01T12:00:00Z')`);
	for (let n = 1; n <= count; n++) insert.run(id(n));
	const env = { DB: db, API_PASSWORD: 'reader-state-fixture' };
	const authorization = 'GoogleLogin auth=pigeon/' + await generateApiToken(env.API_PASSWORD);
	const fetch = (body: unknown, headers: Record<string, string> = {}, method = 'POST', path = '/api/v1/reader-state') =>
		app.fetch(new Request('https://pigeon.example' + path, {
			method, headers: { authorization, 'content-type': 'application/json', ...headers },
			body: method === 'GET' ? undefined : typeof body === 'string' ? body : JSON.stringify(body),
		}), env as never);
	const exchange = async (edits: unknown[] = [], cursor = 0) => {
		const response = await fetch({ edits, cursor });
		assert.equal(response.status, 200);
		assert.equal(response.headers.get('cache-control'), 'no-store');
		return await response.json() as Page;
	};
	return { database, fetch, exchange };
}

test('reader state authenticates before initialization and rejects malformed or unsafe edits atomically', async () => {
	const { database, fetch, exchange } = await fixture();
	database.exec('DROP TABLE IF EXISTS reader_state');
	assert.equal((await fetch({}, { authorization: '' })).status, 401);
	assert.equal(database.prepare("SELECT name FROM sqlite_master WHERE name = 'reader_state'").get(), undefined);
	assert.equal((await fetch({}, {}, 'GET')).status, 405);
	assert.equal((await fetch({}, { 'content-type': 'text/plain' })).status, 415);
	assert.equal((await fetch(' '.repeat(32_769))).status, 413);
	for (const body of [
		'bad', {}, { cursor: -1, edits: [] }, { cursor: 0.5, edits: [] },
		{ cursor: 0, edits: Array.from({ length: 33 }, (_, i) => edit(position(i), 0)) },
		{ cursor: 0, edits: [edit('theme', 'light'), edit('theme', 'dark')] },
		...[edit('token', 'no'), edit('imagePolicy', 'load'), edit('look', 'cards'), edit('theme', 'bogus'),
			edit('fontSize', 29), edit('width', 400), edit('lineHeight', '1.5'), edit('margins', -2),
			edit('showReadingTime', 1), edit('markRead', 'on'), edit('font', 'bad'), edit('constructor', 1),
			edit(position(), 1.001), edit(position(), -0.1), edit('position:1', 0.1), edit('theme', 'light', -1),
		].map(invalid => ({ cursor: 0, edits: [edit('fontSize', 22), invalid] })),
	]) assert.equal((await fetch(body)).status, 400, JSON.stringify(body));
	assert.deepEqual(await exchange(), { changes: [], current: [], missing: [], cursor: 0, hasMore: false });
});

test('a v20 database gains only reader state, with independent settings and an unchanged legacy sync stream', async () => {
	const { database, exchange, fetch } = await fixture();
	database.exec('DROP TABLE IF EXISTS reader_state');
	const sync = async () => (await fetch(null, {}, 'GET', '/api/v1/sync')).json();
	const before = await sync();
	const edits = [
		edit('theme', 'sepia'), edit('font', 'geist'), edit('fontSize', 18), edit('lineHeight', 1.55),
		edit('margins', 0), edit('width', 640), edit('markRead', 'progress'), edit('showReadingTime', false),
		edit(position(), 0.53),
	];
	const page = await exchange(edits);
	assert.deepEqual(page.changes, page.current);
	assert.deepEqual(page.changes.map(({ key, value }) => ({ key, value })), edits.map(({ key, value }) => ({ key, value })));
	assert.equal(page.hasMore, false);
	assert.deepEqual((await exchange()).changes, page.changes);
	assert.deepEqual(await sync(), before);
	assert.equal(database.prepare("SELECT value FROM _meta WHERE key = 'schema_version'").get()?.value, '20');
});

test('lost replies, offline conflicts, no-ops, rereading and concurrent settings use per-key revisions', async () => {
	const { exchange } = await fixture();
	const a = await exchange([edit(position(), 0.8)]);
	const start = a.current[0].revision;
	const b = await exchange([edit(position(), 0.25, start)], a.cursor);
	assert.ok(b.cursor > start);
	for (const stale of [edit(position(), 0.25, start), edit(position(), 0.95, start), edit(position(), 0.25, b.cursor)]) {
		const retry = await exchange([stale], b.cursor);
		assert.deepEqual(retry.current, b.current);
		assert.deepEqual(retry.changes, []);
		assert.equal(retry.cursor, b.cursor);
	}
	const c = await exchange([edit(position(), 0.7, start), edit('theme', 'light')], b.cursor);
	assert.deepEqual(c.changes.map(row => row.key), ['theme']);
	assert.equal(c.current.find(row => row.key === position())?.value, 0.25);
	assert.equal((await exchange([edit(position(), 0, b.cursor)], c.cursor)).changes[0].value, 0);
});

test('the change cursor cannot skip intervening rows, even when a write is ahead of the returned page', async () => {
	const { exchange } = await fixture(260);
	for (let n = 1; n <= 256; n += 32) await exchange(Array.from({ length: 32 }, (_, i) => edit(position(n + i), 0.1)));
	const first = await exchange([edit('markRead', 'manual')]);
	assert.ok(first.hasMore && first.cursor < first.current[0].revision);
	const seen = [...first.changes];
	let page = first;
	while (page.hasMore) {
		const next = await exchange([], page.cursor);
		assert.ok(next.cursor > page.cursor);
		seen.push(...next.changes);
		page = next;
	}
	assert.equal(new Set(seen.map(row => row.key)).size, 257);
	assert.deepEqual(seen.at(-1), first.current[0]);
});

test('deleted items and reused Google Reader row numbers cannot inherit positions', async () => {
	const { exchange, database } = await fixture();
	const a = await exchange([edit(position(), 1), edit(position(99), 0.5)]);
	assert.deepEqual(a.missing, [position(99)]);
	database.prepare('DELETE FROM items WHERE id = ?').run(id(1));
	database.prepare(`INSERT INTO items (id, feed_key, subject, html_content, received_at)
		VALUES (?, 'journal', 'Replacement', '', '2026-01-01T12:00:00Z')`).run(id(2));
	const stale = await exchange([edit(position(), 0.9, a.cursor)]);
	assert.deepEqual(stale.changes, []);
	assert.deepEqual(stale.missing, [position()]);
	const b = await exchange([edit(position(2), 0.6)], a.cursor);
	assert.ok(b.cursor > a.cursor);
	assert.equal(b.changes[0].key, position(2));
});

test('only opted-in readers get an additional stable ID on normal Google Reader content', async () => {
	const { fetch } = await fixture();
	for (const client of ['', 'pigeon-reader/1', 'pigeon-reader/2', 'pigeon-web/1']) {
		const response = await fetch('i=1', { 'x-pigeon-client': client, 'content-type': 'application/x-www-form-urlencoded' },
			'POST', '/reader/api/0/stream/items/contents');
		const { items } = await response.json() as { items: { id: string; nativeId?: string }[] };
		assert.equal(items[0].id, 'tag:google.com,2005:reader/item/0000000000000001');
		assert.equal(items[0].nativeId, ['pigeon-reader/2', 'pigeon-web/1'].includes(client) ? id(1) : undefined);
	}
});
