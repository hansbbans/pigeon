// Server performance benchmark: runs the Worker's request handlers in-process
// against a file-backed SQLite copy shaped like production (column order from
// 04-storage/SCHEMA.sql, ~8,000 stories with ~45 KB bodies, 57 feeds), and
// prints the median time and query count per endpoint.
//
//   npm run perf:bench --            # reuse /tmp/pigeon-perf-bench.sqlite
//   npm run perf:bench -- --rebuild  # regenerate the database
//   npm run perf:bench -- --plans    # also print each query's plan
//
// Local SQLite reads from the OS cache; D1's cost is mostly cold page reads
// (production: a full items scan took 363 ms cold, 12 ms warm). So compare
// runs of this script with each other, and judge a change by its plans and the
// rows it touches, not by local milliseconds. Article bodies sit before the
// read/starred/date columns in each row, so a query that reads those columns
// from the table rather than from an index touches the body's pages too.
import { existsSync, readFileSync, rmSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';
import { performance } from 'node:perf_hooks';
import { ensureDatabaseSchema } from '../../src/migrations';
import { handleGreaderRequest } from '../../src/greader';
import { handleNativeApiRequest } from '../../src/native-api';
import { handleRecommendations, RecommendationSessions } from '../../src/recommendations';
import { generateApiToken } from '../../src/api-auth';
import { SqliteD1 } from '../helpers/sqlite-d1';

const DB_PATH = '/tmp/pigeon-perf-bench.sqlite';
const PASSWORD = 'perf-bench-password';
const BASE_URL = 'https://pigeon.example';
const FEEDS = 57;
const ITEMS = 8_000;
const UNREAD_SHARE = 0.37;
const STARRED = 6;
const BODY_BYTES = 45_000;
const RUNS = 7;
const args = new Set(process.argv.slice(2));

function seededRandom(seed: number): () => number {
	let state = seed >>> 0;
	return () => {
		state = (state * 1_664_525 + 1_013_904_223) >>> 0;
		return state / 2 ** 32;
	};
}

function buildDatabase(): void {
	rmSync(DB_PATH, { force: true });
	const database = new DatabaseSync(DB_PATH);
	database.exec('PRAGMA journal_mode = WAL');
	database.exec(readFileSync(new URL('../../04-storage/SCHEMA.sql', import.meta.url), 'utf8'));
	const random = seededRandom(42);
	const words = 'the of and to in is that for it as was with be by on not he this are or his from at which but have an they you were her she there one all we their'.split(' ');
	const paragraph = (length: number) => {
		let text = '';
		while (text.length < length) text += `${words[Math.floor(random() * words.length)]} `;
		return text;
	};
	database.exec('BEGIN');
	const insertFeed = database.prepare(`INSERT INTO feeds (feed_key, display_name, source_type, source_url, is_active, category)
		VALUES (?, ?, ?, ?, 1, ?)`);
	for (let index = 0; index < FEEDS; index += 1) {
		const rss = index % 3 !== 0;
		insertFeed.run(`feed-${index}`, `Feed ${index}`, rss ? 'rss' : 'email', rss ? `https://example.com/${index}.xml` : null,
			index % 4 === 0 ? 'Tech' : index % 4 === 1 ? 'News' : index % 4 === 2 ? 'Culture' : 'Misc');
	}
	const insertItem = database.prepare(`INSERT INTO items (
		id, feed_key, from_name, from_email, subject, html_content, text_content, original_url, message_id, received_at,
		content_size, is_read, is_starred, word_count
	) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`);
	const now = Date.parse('2026-12-05T12:00:00.000Z');
	const unreadFrom = Math.floor(ITEMS * (1 - UNREAD_SHARE));
	const itemFeeds: number[] = [];
	for (let index = 0; index < ITEMS; index += 1) {
		// Older stories first, so the unread ones are the newest third.
		const feed = Math.floor(random() * FEEDS);
		itemFeeds.push(feed);
		const receivedAt = new Date(now - (ITEMS - index) * 30 * 60_000).toISOString();
		const text = paragraph(BODY_BYTES / 3);
		const html = `<div><h1>Story ${index}</h1><p>${paragraph(BODY_BYTES / 3)}</p><img src="https://example.com/${index}.jpg"><p>${paragraph(BODY_BYTES / 3)}</p></div>`;
		const starred = index % Math.floor(ITEMS / STARRED) === 7 ? 1 : 0;
		insertItem.run(`item-${index}`, `feed-${feed}`, `Author ${feed}`, `author${feed}@example.com`, `Story ${index}: ${paragraph(40)}`,
			html, text, `https://example.com/story/${index}`, `<${index}@example.com>`, receivedAt,
			html.length + text.length, index >= unreadFrom ? 0 : 1, starred, 1_500);
	}
	// Reading history on half of the feeds, so For You has a qualifying pool
	// of about 1,000 stories (production: a few hundred).
	const insertEvent = database.prepare(`INSERT INTO engagement_events (id, event_key, item_id, feed_key, event_type, client_family, duration_seconds, occurred_at)
		VALUES (?, ?, ?, ?, ?, 'pigeon', ?, ?)`);
	let event = 0;
	for (let index = 0; index < unreadFrom; index += 1) {
		if (itemFeeds[index] % 2 !== 0) continue;
		const feedKey = `feed-${itemFeeds[index]}`;
		for (const type of index % 5 === 0 ? ['explicit_open', 'active_reading', 'star'] : ['explicit_open', 'active_reading']) {
			event += 1;
			insertEvent.run(`event-${event}`, `key-${event}`, `item-${index}`, feedKey, type, type === 'active_reading' ? 240 : null,
				new Date(now - (ITEMS - index) * 30 * 60_000 + 60_000).toISOString());
		}
	}
	database.exec('COMMIT');
	database.close();
}

interface Scenario {
	name: string;
	run(env: BenchEnv): Promise<Response>;
}

interface BenchEnv {
	API_PASSWORD: string;
	BASE_URL: string;
	DB: SqliteD1;
	RECOMMENDATIONS: { getByName(name: string): { fetch(request: Request): Promise<Response> } };
}

let authorization = '';
const sessions = new RecommendationSessions();

function greader(path: string, params: Record<string, string | string[]>, method: 'GET' | 'POST' = 'GET') {
	const search = new URLSearchParams();
	for (const [key, value] of Object.entries(params)) {
		for (const entry of Array.isArray(value) ? value : [value]) search.append(key, entry);
	}
	return (env: BenchEnv) => handleGreaderRequest(method === 'GET'
		? new Request(`${BASE_URL}/reader/api/0/${path}?${search}`, { headers: { Authorization: authorization } })
		: new Request(`${BASE_URL}/reader/api/0/${path}`, {
			method: 'POST',
			headers: { Authorization: authorization, 'Content-Type': 'application/x-www-form-urlencoded' },
			body: search,
		}), env as never);
}

function native(path: string, init: RequestInit = {}) {
	return (env: BenchEnv) => {
		const headers = new Headers(init.headers);
		headers.set('Authorization', authorization);
		return handleNativeApiRequest(new Request(`${BASE_URL}${path}`, { ...init, headers }), env as never);
	};
}

/** What the iOS app does today: every For You page, bodies included, one after another. */
async function forYouEveryPage(env: BenchEnv): Promise<Response> {
	let continuation: string | null = null;
	let requests = 0;
	let bytes = 0;
	do {
		const params = new URLSearchParams({ view: 'for-you' });
		if (continuation) params.set('continuation', continuation);
		const response = await handleRecommendations(new Request(`${BASE_URL}/api/v1/recommendations?${params}`), env as never, sessions);
		const body = await response.arrayBuffer();
		bytes += body.byteLength;
		continuation = (JSON.parse(new TextDecoder().decode(body)) as { continuation: string | null }).continuation;
		requests += 1;
	} while (continuation);
	return new Response(null, { headers: { 'x-bytes': String(bytes), 'x-requests': String(requests) } });
}

const READ = 'user/-/state/com.google/read';
const scenarios: Scenario[] = [
	{ name: 'greader ids: reading list, unread', run: greader('stream/items/ids', { s: 'user/-/state/com.google/reading-list', xt: READ, n: '50', xs: 'saved' }) },
	{ name: 'greader ids: starred, unread', run: greader('stream/items/ids', { s: 'user/-/state/com.google/starred', xt: READ, n: '50', xs: 'saved' }) },
	{ name: 'greader ids: starred', run: greader('stream/items/ids', { s: 'user/-/state/com.google/starred', n: '50', xs: 'saved' }) },
	{ name: 'greader ids: folder, unread', run: greader('stream/items/ids', { s: 'user/-/label/Tech', xt: READ, n: '50', xs: 'saved' }) },
	{ name: 'greader ids: folder, all', run: greader('stream/items/ids', { s: 'user/-/label/Tech', n: '50', xs: 'saved' }) },
	{ name: 'greader ids: one feed', run: greader('stream/items/ids', { s: 'feed/3', n: '50' }) },
	{ name: 'greader ids: reading list, 1000', run: greader('stream/items/ids', { s: 'user/-/state/com.google/reading-list', n: '1000', xs: 'saved' }) },
	{ name: 'greader contents: 50 bodies', run: greader('stream/items/contents', { i: Array.from({ length: 50 }, (_, index) => String(ITEMS - index)) }, 'POST') },
	{ name: 'greader unread-count', run: greader('unread-count', { output: 'json', xs: 'saved' }) },
	{ name: 'native library: first page', run: native('/api/v1/library?limit=200') },
	{ name: 'native sync: first page', run: native('/api/v1/sync?limit=200') },
	{ name: 'native For You: first page', run: (env) => handleRecommendations(new Request(`${BASE_URL}/api/v1/recommendations?view=for-you`), env as never, sessions) },
	{ name: 'For You refresh: every page', run: forYouEveryPage },
	{ name: 'For You refresh: content=none', run: (env) => handleRecommendations(new Request(`${BASE_URL}/api/v1/recommendations?view=for-you&content=none`), env as never, sessions) },
	{ name: 'browser list: all unread', run: native('/api/v1/browser/articles?stream=all&filter=unread&limit=50') },
	{ name: 'browser list: starred unread', run: native('/api/v1/browser/articles?stream=starred&filter=unread&limit=50') },
	{ name: 'browser list: folder unread', run: native('/api/v1/browser/articles?stream=user%2F-%2Flabel%2FTech&filter=unread&limit=50') },
	{ name: 'browser list: folder all', run: native('/api/v1/browser/articles?stream=user%2F-%2Flabel%2FTech&filter=all&limit=50') },
	{ name: 'browser count: today unread', run: native('/api/v1/browser/articles/count?stream=all&filter=unread&since=2026-12-05T05:00:00.000Z&before=2026-12-06T05:00:00.000Z') },
];

async function main(): Promise<void> {
	if (args.has('--rebuild') || !existsSync(DB_PATH)) {
		const started = performance.now();
		buildDatabase();
		console.log(`built ${DB_PATH} in ${Math.round(performance.now() - started)} ms`);
	}
	const database = new DatabaseSync(DB_PATH);
	const executed: string[] = [];
	const db = new SqliteD1(database);
	const prepare = db.prepare.bind(db);
	db.prepare = (sql: string) => {
		executed.push(sql);
		return prepare(sql);
	};
	const env: BenchEnv = {
		API_PASSWORD: PASSWORD,
		BASE_URL,
		DB: db,
		RECOMMENDATIONS: {
			getByName: () => ({ fetch: (request: Request) => handleRecommendations(request, env as never, sessions) }),
		},
	};
	await ensureDatabaseSchema(env as never);
	authorization = `GoogleLogin auth=pigeon/${await generateApiToken(PASSWORD)}`;

	const only = [...args].find((arg) => arg.startsWith('--only='))?.slice(7);
	console.log('scenario'.padEnd(36), 'median ms'.padStart(10), 'min ms'.padStart(8), 'requests'.padStart(9), 'queries'.padStart(8), 'status'.padStart(7), 'bytes'.padStart(9));
	for (const scenario of scenarios) {
		if (only && !scenario.name.includes(only)) continue;
		const timings: number[] = [];
		let status = 0;
		let bytes = 0;
		let requests = 1;
		let queries: string[] = [];
		for (let run = 0; run < RUNS; run += 1) {
			executed.length = 0;
			const started = performance.now();
			const response = await scenario.run(env);
			const body = await response.arrayBuffer();
			timings.push(performance.now() - started);
			status = response.status;
			// Multi-request scenarios report their total in x-bytes.
			bytes = Number(response.headers.get('x-bytes') ?? body.byteLength);
			requests = Number(response.headers.get('x-requests') ?? 1);
			queries = [...executed];
		}
		timings.sort((left, right) => left - right);
		console.log(scenario.name.padEnd(36), timings[Math.floor(RUNS / 2)].toFixed(2).padStart(10), timings[0].toFixed(2).padStart(8),
			String(requests).padStart(9), String(queries.length).padStart(8), String(status).padStart(7), String(bytes).padStart(9));
		if (args.has('--plans')) {
			for (const sql of new Set(queries)) {
				if (!/^\s*(SELECT|WITH)/i.test(sql)) continue;
				try {
					const plan = database.prepare(`EXPLAIN QUERY PLAN ${sql}`).all(...new Array((sql.match(/\?/g) ?? []).length).fill(null)) as { detail: string }[];
					console.log(`    ${sql.replace(/\s+/g, ' ').slice(0, 140)}`);
					for (const row of plan) console.log(`      ${row.detail}`);
				} catch (error) {
					console.log(`    (plan failed: ${(error as Error).message})`);
				}
			}
		}
	}
}

await main();
