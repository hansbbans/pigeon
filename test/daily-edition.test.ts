import * as assert from 'node:assert/strict';
import { test } from 'node:test';

import { generateApiToken } from '../src/api-auth';
import { handleDailyEdition } from '../src/daily-edition';
import app from '../src/index';
import { saveMonitoredTopics } from '../src/topic-preferences';
import { createSchemaDatabase } from './helpers/sqlite-d1';

const base = 'https://pigeon.example/api/v1/edition';

async function setup() {
	const { database, db } = createSchemaDatabase();
	const forwarded: Request[] = [];
	const env = {
		DB: db, API_PASSWORD: 'edition-test',
		RECOMMENDATIONS: {
			getByName(name: string) {
				assert.equal(name, 'default');
				return { fetch(request: Request) {
					forwarded.push(request);
					return handleDailyEdition(request, env as never);
				} };
			},
		},
	};
	const token = await generateApiToken(env.API_PASSWORD);
	const request = (path = '', method = 'GET', body?: string) => app.fetch(new Request(base + path, {
		method, body, headers: { Authorization: `GoogleLogin auth=pigeon/${token}`, Cookie: 'session=test' },
	}), env as never);
	async function edition(query = '') {
		const response = await request(query);
		assert.equal(response.status, 200);
		return response.json();
	}
	async function complete(params?: object) {
		const response = await request('/complete', 'POST', JSON.stringify(params));
		assert.equal(response.status, 200);
		return response.json();
	}
	const received = new Date(Date.now() - 60_000).toISOString();
	function add(id: string, options: {
		feed?: string; title?: string; url?: string; words?: number | null; seconds?: number; at?: string; read?: boolean;
	} = {}) {
		const { feed = id, title = `Story ${id}`, url = `https://example.org/${id}`, words = 660, seconds, at = received, read = false } = options;
		database.prepare('INSERT OR IGNORE INTO feeds (feed_key, display_name) VALUES (?, ?)').run(feed, `Source ${feed}`);
		database.prepare(`INSERT INTO items
			(id, feed_key, subject, original_url, html_content, received_at, word_count, media_kind, duration_seconds, is_read)
			VALUES (?, ?, ?, ?, 'private body', ?, ?, ?, ?, ?)`)
			.run(id, feed, title, url, at, words, seconds == null ? 'text' : 'video', seconds ?? null, Number(read));
	}
	return { database, env, forwarded, request, edition, complete, add };
}

function core({ sections }: { sections: { lead: any; worthKnowing: any[]; unexpected: any } }) {
	return [sections.lead, ...sections.worthKnowing, sections.unexpected].filter(Boolean);
}

for (const personalized of [false, true]) {
	for (const [budget, min, max, cap] of [[5, 5, 7, 2], [15, 12, 18, 4], [30, 24, 34, 8]]) {
		test(`${personalized ? 'personalized' : 'cold-start'} edition fits ${budget} minutes and spreads stories across sources`, async () => {
			const { env, add, edition } = await setup();
			if (personalized) await saveMonitoredTopics(env as never, ['Astronomy']);
			for (let i = 0; i < 18; i++) {
				add(`a${i}`, { feed: i < 8 ? 'prolific' : `source${i}`, title: `Astronomy observation ${i}` });
			}
			add('z', { title: 'Traditional pottery of the Andes', words: 690 });
			add('weekend', { words: 1900 });
			add('movie', { seconds: 940 });
			const result = await edition(`?budget=${budget}`);
			const stories = core(result);
			assert.equal(result.budgetMinutes, budget);
			assert.ok(result.estimatedMinutes >= min && result.estimatedMinutes <= max);
			assert.equal(result.estimatedMinutes, stories.length * 3);
			assert.equal(result.totalCount, stories.length);
			assert.equal(result.completedCount, 0);
			assert.equal(result.isCaughtUp, false);
			assert.ok(result.sections.worthKnowing.length <= cap);
			assert.ok(stories.every(s => !s.isRead));
			assert.equal(new Set(stories.map(s => s.feedKey)).size, stories.length);
			assert.equal(result.sections.forLater.length, budget === 5 ? 1 : 2);
			if (budget === 5) assert.equal(result.sections.unexpected, null);
			else {
				assert.equal(result.sections.unexpected.discovery.exploring, true);
				assert.equal(result.sections.forLater.find((s: any) => s.id === 'movie').estimatedMinutes, 16);
			}
			if (personalized) {
				assert.deepEqual(result.sections.lead.matchedTopics, ['Astronomy']);
				assert.ok(result.sections.worthKnowing.every((s: any) => s.matchedTopics.includes('Astronomy')));
				if (budget > 5) assert.equal(result.sections.unexpected.id, 'z');
			}
		});
	}
}

test('the two-story cap also applies when only one feed publishes', async () => {
	const { add, edition } = await setup();
	for (let i = 0; i < 10; i++) add(String(i), { feed: 'one', words: 200 });
	assert.equal((await edition('?budget=30')).totalCount, 2);
});

for (const budget of [15, 30]) {
	test(`the ${budget}-minute edition shares the two-story feed cap with For Later`, async () => {
		const { add, edition } = await setup();
		add('brief', { feed: 'one' });
		for (let i = 0; i < 3; i++) add(`long${i}`, { feed: 'one', words: 8800 });
		add('alternative', { feed: 'two', words: 8800, at: new Date(Date.now() - 3_600_000).toISOString() });

		const result = await edition(`?budget=${budget}`);
		const stories = core(result);
		assert.deepEqual(stories.map(s => s.id), ['brief']);
		assert.equal(result.totalCount, stories.length);
		assert.equal(result.sections.forLater.length, 2);
		const all = [...stories, ...result.sections.forLater];
		for (const feed of new Set(all.map(s => s.feedKey))) {
			assert.ok(all.filter(s => s.feedKey === feed).length <= 2, `too many stories from ${feed}`);
		}
	});
}

test('the 24-hour counts include read articles but exclude saved, inactive, older and future articles', async () => {
	const { database, add, edition } = await setup();
	add('new');
	add('read', { feed: 'new', read: true });
	add('read-only', { read: true });
	add('old', { at: new Date(Date.now() - 25 * 3_600_000).toISOString(), read: true });
	add('future', { at: new Date(Date.now() + 60_000).toISOString(), read: true });
	add('inactive');
	add('saved');
	database.exec("UPDATE feeds SET is_active = 0 WHERE feed_key = 'inactive'; UPDATE feeds SET source_type = 'saved' WHERE feed_key = 'saved'");
	const result = await edition();
	assert.equal(result.totalNewArticles, 3);
	assert.equal(result.totalSources, 2);
	assert.deepEqual(core(result).map(s => s.id), ['new']);
});

test('empty snapshots stay caught up until refreshed, independently for each date and budget', async () => {
	const { add, edition, complete } = await setup();
	const empty = await edition();
	assert.equal(empty.date, empty.generatedAt.slice(0, 10));
	assert.equal(empty.budgetMinutes, 15);
	assert.equal(empty.isCaughtUp, true);
	assert.equal(empty.totalCount, 0);
	assert.deepEqual(empty.sections, { lead: null, worthKnowing: [], unexpected: null, forLater: [] });
	add('today');
	assert.deepEqual(await edition(), empty);
	assert.equal((await edition('?budget=5')).totalCount, 1);
	const dated = await edition('?date=2024-02-29');
	assert.equal(dated.date, '2024-02-29');
	assert.ok((await complete()).completedAt);
	const fresh = await edition('?refresh=1');
	assert.equal(fresh.completedAt, null);
	assert.equal(fresh.sections.lead.id, 'today');
	assert.equal(fresh.totalNewArticles, 1);
	add('tomorrow');
	assert.equal((await edition('?refresh=true')).totalNewArticles, 2);
	assert.deepEqual(await edition('?date=2024-02-29'), dated);
});

test('reads, stars, bylines, title, length and source change live without replacing the picks', async () => {
	const { database, add, edition } = await setup();
	add('a', { words: null });
	add('b', { words: 100 });
	add('c', { seconds: 20 });
	const first = await edition();
	assert.deepEqual(core(first).map(s => s.estimatedMinutes), [3, 2, 1]);
	assert.equal(first.estimatedMinutes, 6);
	add('new');
	database.exec(`UPDATE items SET is_read = 1, is_starred = 1, word_count = 880, is_paywalled = 1,
		subject = 'Updated', from_name = 'Alice', original_url = 'https://new.example/article' WHERE id = 'a';
		UPDATE feeds SET custom_title = 'Renamed' WHERE feed_key = 'a'`);
	const second = await edition();
	assert.deepEqual(core(second).map(s => s.id), ['a', 'b', 'c']);
	assert.equal(second.generatedAt, first.generatedAt);
	assert.equal(second.totalNewArticles, 3);
	assert.equal(second.completedCount, 1);
	assert.equal(second.estimatedMinutes, 7);
	assert.equal(second.isCaughtUp, false);
	const lead = second.sections.lead;
	assert.ok(lead.readerId && lead.isRead && lead.isStarred && lead.isPaywalled);
	assert.equal(lead.source, 'Renamed');
	assert.equal(lead.title, 'Updated');
	assert.equal(lead.author, 'Alice');
	assert.equal(lead.originalURL, 'https://new.example/article');
	assert.equal(lead.readingMinutes, 4);
	assert.equal(lead.wordCount, 880);
	assert.equal(lead.mediaKind, 'text');
	database.exec("UPDATE items SET is_read = 1 WHERE id IN ('b', 'c')");
	const done = await edition();
	assert.equal(done.completedCount, 3);
	assert.equal(done.completedAt, null);
	assert.equal(done.isCaughtUp, true);
	assert.deepEqual(core(await edition('?refresh=1')).map(s => s.id), ['new']);
});

test('active follows boost a story, coverage is grouped once and only identifiers are saved', async () => {
	const { database, add, edition } = await setup();
	add('a', { title: 'A silvery moon' });
	add('b', { title: 'Glacier research in Iceland', url: 'https://science.example/ice' });
	add('c', { title: 'Ice research', url: 'https://science.example/ice?utm_campaign=test' });
	database.exec(`INSERT INTO followed_stories (id, title, query_terms_json, status, created_at, updated_at) VALUES
		('one', 'Glacier watch', '["glacier","iceland"]', 'active', '2026', '2026'),
		('two', 'Moon watch', '["moon"]', 'resolved', '2026', '2026')`);
	const first = await edition();
	const lead = first.sections.lead;
	assert.equal(lead.id, 'b');
	assert.equal(lead.followedStoryTitle, 'Glacier watch');
	assert.equal(lead.explanation.match(/Glacier watch/g)?.length, 1);
	assert.ok(lead.score > first.sections.unexpected.score);
	assert.equal(first.sections.unexpected.followedStoryTitle, undefined);
	assert.equal(first.totalCount, 2);
	assert.deepEqual(lead.discovery.coverage, [{ id: 'c', source: 'Source c', url: 'https://science.example/ice?utm_campaign=test' }]);
	const payload = database.prepare('SELECT payload_json FROM daily_editions').get()!.payload_json as string;
	assert.doesNotMatch(payload, /private body|science.example|Source c|Glacier research/);
	database.exec(`DELETE FROM followed_stories;
		UPDATE items SET original_url = 'https://other.example/new' WHERE id = 'c';
		UPDATE feeds SET custom_title = 'Other' WHERE feed_key = 'c'`);
	const live = await edition();
	assert.equal(live.sections.lead.followedStoryTitle, lead.followedStoryTitle);
	assert.deepEqual(live.sections.lead.discovery.coverage, [{ id: 'c', source: 'Other', url: 'https://other.example/new' }]);
	database.exec("UPDATE feeds SET is_active = 0 WHERE feed_key IN ('a','c')");
	const partial = await edition();
	assert.deepEqual(partial.sections.lead.discovery.coverage, []);
	assert.equal(partial.totalCount, 1);
	database.exec("DELETE FROM items WHERE id = 'b'");
	add('new');
	const removed = await edition();
	assert.equal(removed.sections.lead, null);
	assert.equal(removed.totalCount, 0);
	assert.equal(removed.isCaughtUp, true);
});

test('completion is idempotent, marks only remaining core stories and skips no-op item writes', async () => {
	const { database, add, edition, complete } = await setup();
	for (const id of ['a', 'b', 'c', 'd', 'e', 'f']) add(id);
	add('long', { words: 2200 });
	const key = { date: '2025-12-19', budget: 15 };
	const query = '?date=2025-12-19&budget=15';
	const first = await edition(query);
	assert.ok(first.sections.unexpected);
	database.exec(`UPDATE items SET is_read = 1 WHERE id = 'a';
		CREATE TABLE writes (id TEXT);
		CREATE TRIGGER count_writes AFTER UPDATE OF is_read ON items BEGIN INSERT INTO writes VALUES (NEW.id); END`);
	const done = await complete(key);
	assert.ok(done.completedAt);
	assert.equal(done.isCaughtUp, true);
	assert.equal(done.completedCount, 1);
	assert.deepEqual(done, await edition(query));
	const mark = { ...key, markItemsRead: true };
	const read = await complete(mark);
	assert.equal(read.completedAt, done.completedAt);
	assert.equal(read.completedCount, first.totalCount);
	assert.equal(read.sections.forLater[0].isRead, false);
	assert.deepEqual(await complete(mark), read);
	const written = database.prepare('SELECT id FROM writes ORDER BY id').all().map(row => row.id);
	assert.deepEqual(written, core(first).map(s => s.id).filter(id => id !== 'a').sort());
});

test('routes require auth, strip credentials, validate methods and fail closed without a binding', async () => {
	const { request, forwarded, env } = await setup();
	for (const [path, method, wrong] of [['', 'GET', 'POST'], ['/complete', 'POST', 'GET']]) {
		assert.equal((await app.fetch(new Request(base + path, { method }), env as never)).status, 401);
		const response = await request(path, wrong);
		assert.equal(response.status, 405);
		assert.equal(response.headers.get('Allow'), method);
		assert.equal((await request(path, method)).status, 200);
	}
	assert.equal(forwarded.length, 2);
	for (const req of forwarded) {
		assert.equal(req.headers.has('authorization'), false);
		assert.equal(req.headers.has('cookie'), false);
	}
	Reflect.deleteProperty(env, 'RECOMMENDATIONS');
	assert.equal((await request()).status, 503);
	assert.equal((await request('/complete', 'POST')).status, 503);
});

test('rejects malformed or oversized input without creating or completing an edition', async () => {
	const { request, database } = await setup();
	for (const query of ['budget=', 'budget=4', 'budget=5.0', 'budget=15min', 'date=', 'date=2025-02-29', 'date=2026-1-01', 'refresh=yes']) {
		assert.equal((await request('?' + query)).status, 400, query);
	}
	for (const body of ['{', 'null', '[]', '{"budget":"15"}', '{"budget":null}', '{"budget":7}', '{"date":3}',
		'{"date":"2025-04-31"}', '{"markItemsRead":1}', '{"unknown":0}', ' '.repeat(4097) + '{}']) {
		assert.equal((await request('/complete', 'POST', body)).status, 400);
	}
	assert.equal((await request('/complete', 'POST')).status, 404);
	assert.equal(database.prepare('SELECT COUNT(*) AS n FROM daily_editions').get()!.n, 0);
});

test('a five-minute edition can include discovery when a short monitored lead leaves room', async () => {
	const { add, env, edition } = await setup();
	await saveMonitoredTopics(env as never, ['Robotics']);
	add('robot', { title: 'Robotics', words: 330 });
	add('music', { title: 'Notes on jazz', words: 660 });
	const result = await edition('?budget=5');
	assert.equal(result.sections.lead.id, 'robot');
	assert.equal(result.sections.unexpected.id, 'music');
	assert.equal(result.estimatedMinutes, 5);
});

test('a late first load cannot replace a snapshot that another request already finished', async () => {
	const { add, env, edition, complete } = await setup();
	add('a');
	const batch = env.DB.batch.bind(env.DB);
	let winner;
	env.DB.batch = async statements => {
		env.DB.batch = batch;
		add('b');
		await edition();
		winner = await complete();
		return batch(statements);
	};
	const late = await edition();
	assert.equal(late.totalCount, 2);
	assert.ok(late.completedAt);
	assert.deepEqual(late, winner);
	assert.deepEqual(await edition(), winner);
});

test('completion skips deactivated feeds and rolls back when an item write fails', async () => {
	const { database, add, edition, complete, env } = await setup();
	add('a');
	add('b');
	await edition();
	database.exec(`UPDATE feeds SET is_active = 0 WHERE feed_key = 'b';
		CREATE TRIGGER fail_write BEFORE UPDATE OF is_read ON items BEGIN SELECT RAISE(ABORT, 'write failed'); END`);
	const post = new Request(base + '/complete', { method: 'POST', body: '{"markItemsRead":true}' });
	await assert.rejects(handleDailyEdition(post, env as never), /write failed/);
	assert.equal((await edition()).completedAt, null);
	database.exec('DROP TRIGGER fail_write');
	const result = await complete({ markItemsRead: true });
	assert.equal(result.completedCount, 1);
	assert.equal(database.prepare("SELECT is_read FROM items WHERE id = 'b'").get()!.is_read, 0);
});
