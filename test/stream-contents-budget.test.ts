// stream/contents returns bodies for up to 1,000 stories a page. Article bodies
// dominate the Worker's CPU time (the Free plan allows 10 ms a request), so a
// page stops once its bodies reach the same budget as a sync page, and its
// continuation resumes right after the last story it sent.
import * as assert from 'node:assert/strict';
import { test } from 'node:test';

import { generateApiToken } from '../src/api-auth';
import { handleGreaderRequest } from '../src/greader';
import { parseGoogleReaderItemRowid } from '../src/item-identity';
import { SYNC_PAGE_BODY_BUDGET } from '../src/sync-api';
import { createSchemaDatabase } from './helpers/sqlite-d1';

const PASSWORD = 'stream-contents-budget-password';
const BASE_URL = 'https://pigeon.example';
const READ = 'user/-/state/com.google/read';

/** Unread stories, newest first by rowid; `bodies[i]` is story i's html length. */
function fixture(bodies: number[]) {
	const { database, db } = createSchemaDatabase();
	database.prepare(
		`INSERT INTO feeds (feed_key, display_name, source_type, source_url, is_active)
		 VALUES ('long-reads', 'Long Reads', 'rss', 'https://feeds.example.com/long.xml', 1)`,
	).run();
	const insert = database.prepare(
		`INSERT INTO items (id, feed_key, subject, html_content, message_id, received_at, is_read)
		 VALUES (?, 'long-reads', ?, ?, ?, ?, 0)`,
	);
	for (const [index, length] of bodies.entries()) {
		const html = `<p>${'x'.repeat(Math.max(length - 7, 0))}</p>`;
		insert.run(`item-${index}`, `Story ${index}`, html, `message-${index}`, new Date(Date.UTC(2026, 11, 1, 0, index)).toISOString());
	}
	// Records how many rowids each body-size lookup asked for.
	const sizeLookups: number[] = [];
	const prepare = db.prepare.bind(db);
	db.prepare = (sql: string) => {
		const statement = prepare(sql);
		if (sql.includes('AS html_size')) {
			const bind = statement.bind.bind(statement);
			statement.bind = (...values: unknown[]) => {
				sizeLookups.push((JSON.parse(String(values[0])) as number[]).length);
				return bind(...values);
			};
		}
		return statement;
	};
	return { database, sizeLookups, env: { API_PASSWORD: PASSWORD, BASE_URL, DB: db } as never };
}

async function get(env: never, path: string, params: Record<string, string>, pigeon = false): Promise<Response> {
	const headers = new Headers({ Authorization: `GoogleLogin auth=pigeon/${await generateApiToken(PASSWORD)}` });
	if (pigeon) headers.set('X-Pigeon-Client', 'web');
	return handleGreaderRequest(new Request(`${BASE_URL}/reader/api/0/${path}?${new URLSearchParams(params)}`, { headers }), env);
}

interface ContentsPage {
	items: Array<{ id: string; summary?: { content: string }; content: { content: string } }>;
	continuation?: string;
	bodyBudgetReached?: boolean;
}

/** Follows stream/contents continuations to the end; returns each page's item ids. */
async function allPages(env: never, params: Record<string, string>, pigeon = false): Promise<string[][]> {
	const pages: string[][] = [];
	let continuation = '';
	do {
		const response = await get(env, 'stream/contents/reading-list', { ...params, ...(continuation ? { c: continuation } : {}) }, pigeon);
		assert.equal(response.status, 200);
		const page = await response.json() as ContentsPage;
		pages.push(rowids(page));
		continuation = page.continuation ?? '';
		assert.ok(pages.length <= 50, 'continuations must make progress');
	} while (continuation);
	return pages;
}

/** Rowids of a page's items, as strings ("tag:google.com,2005:reader/item/…" ids decoded). */
const rowids = (page: ContentsPage) => page.items.map((item) => String(parseGoogleReaderItemRowid(item.id)));
const newestFirst = (count: number) => Array.from({ length: count }, (_, index) => String(count - index));

test('stream/contents stops before the story that would take its bodies past the page budget', async () => {
	// 60 KB bodies: three fit a Pigeon client's page, the fourth would not.
	const { database, env } = fixture(Array(10).fill(60_000));
	const pages = await allPages(env, { n: '1000', xt: READ }, true);
	assert.deepEqual(pages.map((page) => page.length), [3, 3, 3, 1]);
	assert.deepEqual(pages.flat(), newestFirst(10));
	database.close();
});

test('stream/contents tells Pigeon clients, and only them, when the budget cut a page short', async () => {
	const { database, env } = fixture(Array(5).fill(60_000));
	const cut = await (await get(env, 'stream/contents/reading-list', { n: '1000', xt: READ }, true)).json() as ContentsPage;
	assert.equal(cut.bodyBudgetReached, true);
	const thirdParty = await (await get(env, 'stream/contents/reading-list', { n: '1000', xt: READ })).json() as ContentsPage;
	assert.equal(thirdParty.bodyBudgetReached, undefined);
	// A page that ends because it reached n, or the stream's end, is not cut short.
	const full = await (await get(env, 'stream/contents/reading-list', { n: '2', xt: READ }, true)).json() as ContentsPage;
	assert.equal(full.items.length, 2);
	assert.equal(full.bodyBudgetReached, undefined);
	const last = await (await get(env, 'stream/contents/reading-list', { n: '1000', xt: READ, c: cut.continuation! }, true)).json() as ContentsPage;
	assert.deepEqual(rowids(last), ['2', '1']);
	assert.equal(last.continuation, undefined);
	assert.equal(last.bodyBudgetReached, undefined);
	database.close();
});

test('stream/contents counts the second copy of each body it sends a third-party reader', async () => {
	// Third-party readers get each body in summary and content, so a 60 KB
	// story costs 120 KB of the page and only one fits.
	const { database, env } = fixture(Array(4).fill(60_000));
	const response = await get(env, 'stream/contents/reading-list', { n: '1000', xt: READ });
	const page = await response.json() as ContentsPage;
	assert.equal(page.items.length, 1);
	assert.equal(page.items[0].summary?.content, page.items[0].content.content);
	assert.equal(typeof page.continuation, 'string');
	assert.deepEqual((await allPages(env, { n: '1000', xt: READ })).flat(), newestFirst(4));
	database.close();
});

test('stream/contents counts both copies of a text-only story for a third-party reader', async () => {
	// With no HTML the body is rendered from the text, and sent twice.
	const { database, env } = fixture([]);
	const insert = database.prepare(
		`INSERT INTO items (id, feed_key, subject, html_content, text_content, message_id, received_at, is_read)
		 VALUES (?, 'long-reads', ?, '', ?, ?, ?, 0)`,
	);
	for (let index = 1; index <= 3; index += 1) {
		insert.run(`text-${index}`, `Text ${index}`, 'y'.repeat(60_000), `text-message-${index}`, new Date(Date.UTC(2026, 11, 1, 0, index)).toISOString());
	}
	const pages = await allPages(env, { n: '1000', xt: READ });
	assert.deepEqual(pages, [['3'], ['2'], ['1']]);
	database.close();
});

test('stream/contents sends one story larger than the whole budget on its own page', async () => {
	const { database, env } = fixture([1_000, SYNC_PAGE_BODY_BUDGET * 2, 1_000]);
	const pages = await allPages(env, { n: '1000', xt: READ }, true);
	// Newest first: story 3 (small), story 2 (oversized), story 1 (small).
	assert.deepEqual(pages, [['3'], ['2'], ['1']]);
	database.close();
});

test('stream/contents still fills the requested page when bodies are small', async () => {
	const { database, env } = fixture(Array(30).fill(2_000));
	const response = await get(env, 'stream/contents/reading-list', { n: '20', xt: READ }, true);
	const page = await response.json() as ContentsPage;
	assert.deepEqual(rowids(page), newestFirst(30).slice(0, 20));
	assert.equal(typeof page.continuation, 'string');
	const rest = await get(env, 'stream/contents/reading-list', { n: '20', xt: READ, c: page.continuation! }, true);
	const restPage = await rest.json() as ContentsPage;
	assert.deepEqual(rowids(restPage), newestFirst(30).slice(20));
	assert.equal(restPage.continuation, undefined);
	database.close();
});

test('a trimmed stream/contents page continues through stream/items/ids, as the web app does', async () => {
	const { database, env } = fixture(Array(8).fill(60_000));
	const first = await (await get(env, 'stream/contents', { s: 'user/-/state/com.google/reading-list', n: '50', xt: READ, xs: 'saved' }, true)).json() as ContentsPage;
	assert.deepEqual(rowids(first), ['8', '7', '6']);
	const ids = await get(env, 'stream/items/ids', { s: 'user/-/state/com.google/reading-list', n: '50', xt: READ, xs: 'saved', c: first.continuation! }, true);
	const body = await ids.json() as { itemRefs: Array<{ id: string }>; continuation?: string };
	assert.deepEqual(body.itemRefs.map((ref) => ref.id), ['5', '4', '3', '2', '1']);
	assert.equal(body.continuation, undefined);
	database.close();
});

test('stream/contents reads body sizes only as far as the page needs', async () => {
	// Long stories fill the budget inside the first slice of 25 sizes.
	const long = fixture(Array(300).fill(60_000));
	const page = await (await get(long.env, 'stream/contents/reading-list', { n: '1000', xt: READ }, true)).json() as ContentsPage;
	assert.equal(page.items.length, 3);
	assert.deepEqual(long.sizeLookups, [25]);
	long.database.close();

	// Short stories: slices of 25, 50 and then the remaining 45 cover all 120.
	const short = fixture(Array(120).fill(500));
	const shortPage = await (await get(short.env, 'stream/contents/reading-list', { n: '1000', xt: READ }, true)).json() as ContentsPage;
	assert.deepEqual(rowids(shortPage), newestFirst(120));
	assert.equal(shortPage.continuation, undefined);
	assert.deepEqual(short.sizeLookups, [25, 50, 45]);
	short.database.close();
});
