import * as assert from 'node:assert/strict';
import { test, type TestContext } from 'node:test';
import { build } from 'esbuild';
import { Miniflare, convertV4MiniflareOptions } from 'miniflare';

import { generateApiToken } from '../src/api-auth';
import { handleNativeApiRequest } from '../src/native-api';
import { extractStorySentences, handleWhatsNew } from '../src/whats-new';
import { createSchemaDatabase, SqliteD1 } from './helpers/sqlite-d1';

const password = 'local-test-password';
const batchPath = '/api/v1/whats-new/batch';
const detailPath = (id: string) => '/api/v1/items/' + encodeURIComponent(id) + '/whats-new';
const ago = (hours: number) => new Date(Date.now() - hours * 3_600_000).toISOString();
const announcement = 'On Monday, Meridian announced the Atlas X7 processor for portable workstations.';
const pricing = 'Meridian confirmed pricing starts at $499 for the Atlas X7 developer kit.';
const benchmark = 'Independent benchmarks show a 38% improvement in battery life under load.';
const disagreement = 'However, analysts disagree that these scores will translate to faster games.';

function fixture(t: TestContext) {
	const { database } = createSchemaDatabase();
	t.after(() => database.close());
	const limits = { queries: 0, maxQueries: 100 };
	const env = { DB: new SqliteD1(database, limits), API_PASSWORD: password,
		RECOMMENDATIONS: { getByName(name: string) {
			assert.equal(name, 'default');
			return { fetch(request: Request) {
				assert.equal(request.headers.has('authorization'), false);
				assert.equal(request.headers.has('cookie'), false);
				return handleWhatsNew(request, env as never);
			} };
		} },
	};
	function article(id: string, hours: number, body: string, options: {
		title?: string; read?: boolean; html?: boolean; inactive?: boolean; pruned?: boolean; url?: string; published?: string;
	} = {}) {
		database.prepare('INSERT INTO feeds(feed_key, display_name, is_active) VALUES (?, ?, ?)')
			.run(id, 'Source ' + id, options.inactive ? 0 : 1);
		database.prepare(`INSERT INTO items(id, feed_key, subject, text_content, html_content, received_at,
			is_read, original_url, content_pruned_at, published_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`)
			.run(id, id, options.title ?? 'Meridian Atlas X7 news', options.html ? null : body, options.html ? body : '',
				ago(hours), Number(!!options.read), options.url ?? 'https://example.org/' + id, options.pruned ? ago(1) : null, options.published ?? null);
	}
	function event(id: string, type: string, hours: number) {
		const key = crypto.randomUUID();
		const timestamp = ago(hours);
		database.prepare('INSERT INTO engagement_events(id, event_key, item_id, event_type, occurred_at) VALUES (?, ?, ?, ?, ?)')
			.run(key, key, id, type, timestamp);
		return timestamp;
	}
	async function request(path: string, method = 'GET', body?: string, auth = true, binding = true) {
		const headers = new Headers({ cookie: 'session=test' });
		if (auth) headers.set('authorization', 'GoogleLogin auth=pigeon/' + await generateApiToken(password));
		return handleNativeApiRequest(new Request('https://pigeon.example' + path, { method, headers, body }),
			(binding ? env : { ...env, RECOMMENDATIONS: undefined }) as never);
	}
	async function detail(id: string) {
		const response = await request(detailPath(id));
		assert.equal(response.status, 200);
		return response.json();
	}
	async function batch(itemIds: string[]) {
		const response = await request(batchPath, 'POST', JSON.stringify({ itemIds }));
		assert.equal(response.status, 200);
		return (await response.json()).items;
	}
	return { database, article, event, request, detail, batch, limits };
}

test('without a prior read there is no delta, including when the target itself is read', async t => {
	const { article, detail, event } = fixture(t);
	article('only', 1, announcement, { read: true });
	event('only', 'explicit_open', 0.5);
	assert.deepEqual(await detail('only'), {
		itemId: 'only', hasPriorReading: false, baseline: null, newDevelopments: [],
		contributingCount: 0, repeatedCount: 0, repeatedItems: [], summaryLine: null,
	});
});

test('compares all prior reads, credits new facts to the first coverage and lists repeats newest first', async t => {
	const { article, event, detail, batch } = fixture(t);
	const oldFact = 'Meridian began developing the chip at its California laboratory in 2021.';
	article('earlier', 100, oldFact, { read: true });
	event('earlier', 'star', 95);
	article('monday', 80, announcement, { read: true, title: 'Meridian unveils Atlas X7 processor' });
	event('monday', 'explicit_open', 76);
	const readAt = event('monday', 'active_reading', 74);
	article('before-read', 75, 'This sentence should be excluded because it predates the read.');
	article('wire', 65, announcement);
	const published = ago(62);
	const title = 'Atlas X7 developer pricing';
	article('price/kit', 60, announcement + ' ' + pricing, { title, published });
	article('lab', 50, '<style>hidden</style><p>Subscribe to our newsletter for more coverage.</p>' +
		'<p>' + benchmark.replace('%', '&#37;') + '</p><p>https://example.com/long/tracking/path/that/should/not/appear</p>',
		{ html: true, title: 'Meridian Atlas X7 tested in the lab' });
	article('analyst', 40, oldFact + ' ' + disagreement, { title: 'A second opinion on Atlas X7' });
	article('syndicated', 30, pricing);
	const result = await detail('price/kit');
	assert.equal(result.hasPriorReading, true);
	assert.deepEqual(result.baseline, { itemId: 'monday', title: 'Meridian unveils Atlas X7 processor',
		source: 'Source monday', readAt, originalURL: 'https://example.org/monday' });
	assert.equal(result.contributingCount, 3);
	assert.equal(result.repeatedCount, 2);
	assert.deepEqual(result.repeatedItems.map(i => i.itemId), ['syndicated', 'wire']);
	assert.ok(result.summaryLine);
	assert.equal(result.newDevelopments.length, 3);
	assert.deepEqual(result.newDevelopments.find(i => i.itemId === 'price/kit'), {
		text: pricing, kind: 'update', itemId: 'price/kit', source: 'Source price/kit',
		title, publishedAt: published, originalURL: 'https://example.org/price/kit',
	});
	for (const [id, text, kind] of [['lab', benchmark, 'update'], ['analyst', disagreement, 'perspective']]) {
		const bullet = result.newDevelopments.find(i => i.itemId === id);
		assert.equal(bullet.text, text);
		assert.equal(bullet.kind, kind);
		assert.equal(bullet.originalURL, 'https://example.org/' + id);
		assert.equal(bullet.source, 'Source ' + id);
	}
	const badges = await batch(['price/kit', 'wire', 'missing', 'price/kit']);
	assert.deepEqual(badges['price/kit'], { baselineItemId: 'monday', baselineTitle: result.baseline.title,
		baselineReadAt: readAt, newDevelopmentsCount: 3, repeatedCount: 2, isMostlyRepeated: false });
	assert.equal(badges.wire.isMostlyRepeated, true);
	assert.equal(Object.keys(badges).length, 2);
});

test('bulk-only marks, inactive and pruned reads, and expired history never establish prior reading', async t => {
	const { article, event, detail, batch } = fixture(t);
	article('bulk', 10, announcement, { read: true });
	event('bulk', 'bulk_mark_all_read', 9);
	article('hidden', 9, announcement, { read: true, inactive: true });
	article('gone', 9, announcement, { read: true, pruned: true });
	article('expired', 24 * 23, announcement, { read: true });
	event('expired', 'explicit_open', 24 * 22);
	article('current', 1, pricing);
	assert.equal((await detail('current')).hasPriorReading, false);
	assert.deepEqual(await batch(['current', 'hidden']), {});
	const readAt = event('bulk', 'outbound_link', 5);
	assert.equal((await detail('current')).baseline.readAt, readAt);
});

test('generic topics and different product versions do not match, canonical links and status timestamps do', async t => {
	const { database, article, detail, batch } = fixture(t);
	article('read', 48, 'Apple released its new AI model for summarizing emails on mobile phones.',
		{ title: 'Apple launches AI model Atlas X6', url: 'https://www.example.org/story?utm_source=rss', read: true });
	database.prepare("UPDATE item_statuses SET updated_at = ? WHERE item_id = 'read'").run(ago(36));
	article('unrelated', 10, 'Apple opened a new AI research laboratory to study marine ecosystems.', { title: 'Apple launches AI laboratory' });
	article('other', 9, 'Apple released its new AI model for summarizing emails on mobile phones.', { title: 'Apple launches AI model Atlas X8' });
	article('same', 2, disagreement, { title: 'Critics push back', url: 'https://example.org/story#new' });
	assert.equal((await detail('other')).hasPriorReading, false);
	const badges = await batch(['unrelated', 'other', 'same']);
	assert.deepEqual(Object.keys(badges), ['same']);
	assert.equal(badges.same.baselineItemId, 'read');
});

test('value changes survive high overlap, repeats and developments are capped, batch queries stay bounded', async t => {
	const { article, event, detail, batch, limits } = fixture(t);
	article('base', 460, pricing, { read: true });
	event('base', 'more_like_this', 450);
	article('too-early', 440, disagreement);
	const ids = Array.from({ length: 50 }, (_, i) => 'item' + i);
	for (const [i, id] of ids.entries()) article(id, 51 - i, i < 8 ? pricing.replace('499', String(510 + i)) : pricing);
	const delta = await detail(ids[0]);
	assert.equal(delta.repeatedCount, 42);
	assert.equal(delta.repeatedItems.length, 20);
	assert.equal(delta.repeatedItems[0].itemId, ids.at(-1));
	assert.equal(delta.newDevelopments.length, 5);
	assert.ok(delta.newDevelopments.every(b => b.text.includes('$51')));
	limits.queries = 0;
	assert.equal(Object.keys(await batch(ids)).length, 50);
	assert.ok(limits.queries <= 4);
});

test('both routes require credentials, validate methods and handle a missing binding or item', async t => {
	const { article, request } = fixture(t);
	article('inactive', 0, announcement, { inactive: true });
	for (const [path, method, wrong] of [[detailPath('missing'), 'GET', 'POST'], [batchPath, 'POST', 'GET']]) {
		assert.equal((await request(path, method, undefined, false)).status, 401);
		assert.equal((await request(path, method, undefined, true, false)).status, 503);
		const response = await request(path, wrong);
		assert.equal(response.status, 405);
		assert.equal(response.headers.get('Allow'), method);
	}
	for (const id of ['missing', 'inactive']) assert.equal((await request(detailPath(id))).status, 404);
	for (const body of ['{', 'null', '{}', '[1]', ...[[], 'id', [null], [' '], Array(51).fill('a'), ['a'.repeat(100_000)]]
		.map(itemIds => JSON.stringify({ itemIds }))]) {
		assert.equal((await request(batchPath, 'POST', body)).status, 400);
	}
});

test('the public Worker forwards both requests through a real local RecommendationEngine binding', async t => {
	async function bundle(entry: string) {
		const result = await build({ entryPoints: [entry], bundle: true, write: false, format: 'esm',
			external: ['cloudflare:*'], target: 'es2022' });
		return result.outputFiles[0].text;
	}
	const runtime = { modules: true, compatibilityDate: '2024-12-01' } as const;
	const mf = new Miniflare(convertV4MiniflareOptions({ workers: [
		{ ...runtime, name: 'pigeon', script: await bundle('src/index.ts'), bindings: { API_PASSWORD: password },
			durableObjects: { RECOMMENDATIONS: { className: 'RecommendationEngine', scriptName: 'pigeon-recommendations', useSQLite: true } } },
		{ ...runtime, name: 'pigeon-recommendations', script: await bundle('src/recommendation-worker.ts'), d1Databases: ['DB'],
			durableObjects: { RECOMMENDATIONS: { className: 'RecommendationEngine', useSQLite: true } } },
	] }));
	t.after(() => mf.dispose());
	const db = await mf.getD1Database('DB', 'pigeon-recommendations');
	const { database } = createSchemaDatabase();
	t.after(() => database.close());
	const tables = database.prepare("SELECT sql FROM sqlite_schema WHERE type = 'table' AND name NOT LIKE 'sqlite_%'").all();
	const version = database.prepare("SELECT value FROM _meta WHERE key = 'schema_version'").get()!.value;
	await db.batch([
		...tables.map(row => db.prepare(String(row.sql))),
		db.prepare("INSERT INTO _meta VALUES ('schema_version', ?)").bind(version),
		db.prepare("INSERT INTO feeds(feed_key,display_name) VALUES ('feed','Meridian News')"),
		db.prepare(`INSERT INTO items(id, feed_key, subject, html_content, received_at, is_read)
			VALUES ('a', 'feed', 'Atlas X7 launch', ?, ?, 1), ('b', 'feed', 'Atlas X7 follow-up', ?, ?, 0)`)
			.bind(announcement, ago(18), pricing, ago(1)),
	]);
	const headers = { authorization: 'GoogleLogin auth=pigeon/' + await generateApiToken(password) };
	const url = 'https://pigeon.example';
	const detail = await mf.dispatchFetch(url + detailPath('b'), { headers });
	assert.equal(detail.status, 200);
	assert.equal((await detail.json()).newDevelopments[0].text, pricing);
	const batch = await mf.dispatchFetch(url + batchPath, { headers, method: 'POST', body: JSON.stringify({ itemIds: ['a', 'b'] }) });
	assert.equal(batch.status, 200);
	assert.equal((await batch.json()).items.b.baselineItemId, 'a');
});

test('matching calendar dates and broad title-case phrases are insufficient evidence', async t => {
	const { article, event, batch } = fixture(t);
	article('base', 72, 'Apple is planning to release a new virtual assistant on March 14.', { title: 'Apple AI News', read: true });
	event('base', 'explicit_open', 70);
	article('unrelated', 32, 'On March 14, researchers in Toronto found a new treatment for diabetes.', { title: 'Medical advances' });
	article('topic', 31, 'The first medical scanner prototype uses artificial intelligence to detect fractures.', { title: 'Apple AI Research' });
	assert.deepEqual(await batch(['unrelated', 'topic']), {});
});

test('different headlines can share the same specific lead and unique facts stay attributed', async t => {
	const { article, event, detail } = fixture(t);
	const lead = 'A rare lunar eclipse crossed northern Argentina during a record drought.';
	const fact = 'Local photographers gathered in the valley to watch the moon turn red.';
	article('base', 48, lead, { title: 'An unusual view', read: true });
	event('base', 'explicit_open', 45);
	article('later', 20, lead + ' ' + fact, { title: 'Argentina in pictures' });
	const delta = await detail('later');
	assert.equal(delta.hasPriorReading, true);
	assert.equal(delta.newDevelopments.length, 1);
	assert.equal(delta.newDevelopments[0].text, fact);
	assert.equal(delta.newDevelopments[0].kind, 'fact');
});

test('the latest confirmed read takes precedence over a newer status-only read', async t => {
	const { article, event, detail, database } = fixture(t);
	for (const [id, hours] of [['a', 72], ['b', 48], ['c', 24]] as const) article(id, hours, announcement, { read: true });
	event('b', 'active_reading', 42);
	event('a', 'star', 50);
	const readAt = event('a', 'explicit_open', 38);
	database.prepare("UPDATE item_statuses SET updated_at=? WHERE item_id='c'").run(ago(23));
	article('item', 2, pricing);
	const delta = await detail('item');
	assert.equal(delta.baseline.itemId, 'a');
	assert.equal(delta.baseline.readAt, readAt);
	assert.equal(delta.repeatedCount, 0);
});

test('short product codes match with a specific name, even when it is the only shared topic token', async t => {
	const { article, event, detail } = fixture(t);
	article('base', 76, 'The manufacturer unveiled a new desktop processor during its keynote.', { title: 'Atlas X7 announced', read: true });
	event('base', 'explicit_open', 72);
	article('follow', 12, benchmark, { title: 'Atlas X7 tested' });
	const delta = await detail('follow');
	assert.equal(delta.baseline?.itemId, 'base');
	assert.equal(delta.newDevelopments[0].text, benchmark);
});

test('sentence extraction drops newsletter wrappers, scripts, short lines, oversized lines and truncated fragments', () => {
	const content = [
		'<head><style>Some lengthy text inside a style tag that should never appear.</style></head>',
		'<p>View in browser</p><p>Sponsored by The Large Data Analysis Company.</p>',
		'<p>Short title.</p><p>' + 'Fluff '.repeat(70) + '.</p>',
		'<script>Some lengthy text inside a script tag that should never appear.</script>',
		'<p>' + pricing + '</p><p>' + disagreement + '</p>',
		'<p>Unsubscribe from our weekly digest about tech news.</p>',
		'<p>' + 'x'.repeat(3400) + '</p>',
	].join('');
	assert.deepEqual(extractStorySentences(content), [pricing, disagreement]);
	const cut = 'A'.repeat(3899) + '. ' + 'Meridian planned to open the laboratory in California and employ engineers '.repeat(3);
	assert.deepEqual(extractStorySentences(cut), []);
});
