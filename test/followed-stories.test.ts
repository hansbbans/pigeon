import * as assert from 'node:assert/strict';
import { test } from 'node:test';
import { generateApiToken } from '../src/api-auth';
import { handleStoryRead } from '../src/followed-stories';
import { handleNativeApiRequest } from '../src/native-api';
import { handleRecommendations } from '../src/recommendations';
import { createSchemaDatabase } from './helpers/sqlite-d1';

const ago = (minutes: number) => new Date(Date.now() - minutes * 60_000).toISOString();

async function fixture() {
	const { database, db } = createSchemaDatabase();
	database.exec(`INSERT INTO feeds (feed_key, display_name, source_type, is_active) VALUES
		('a', 'Source A', 'rss', 1), ('b', 'Source B', 'email', 1),
		('saved', 'Saved', 'saved', 1), ('inactive', 'Inactive', 'rss', 0)`);
	function add(id: string, title: string, minutes: number, body = '', feed = 'a') {
		database.prepare(`INSERT INTO items (id, subject, received_at, html_content, feed_key, original_url)
			VALUES (?, ?, ?, ?, ?, ?)`).run(id, title, ago(minutes), body, feed, 'https://example.org/' + id);
	}
	const forwarded: Request[] = [];
	const env = {
		DB: db, API_PASSWORD: 'test',
		RECOMMENDATIONS: { getByName: () => ({ fetch(request: Request) {
			forwarded.push(request);
			const path = new URL(request.url).pathname;
			return path.endsWith('/recommendations') ? handleRecommendations(request, env as never)
				: handleStoryRead(path, env as never);
		} }) },
	};
	const token = await generateApiToken(env.API_PASSWORD);
	const request = (suffix = '', method = 'GET', body?: unknown, auth = true) =>
		handleNativeApiRequest(new Request('https://example.org/api/v1/' + (suffix.startsWith('recommendations') ? suffix : 'stories' + suffix), {
			method, headers: auth ? { Authorization: 'GoogleLogin auth=pigeon/' + token, Cookie: 'session=private' } : {},
			body: typeof body === 'string' ? body : JSON.stringify(body),
		}), env as never);
	async function json(suffix = '', method = 'GET', body?: unknown) {
		const response = await request(suffix, method, body);
		assert.equal(response.status, method === 'POST' ? 201 : 200);
		return response.json();
	}
	return { database, env, forwarded, add, request, json };
}

test('manual follows, partial edits, status transitions and deletion persist', async () => {
	const { json, request } = await fixture();
	const story = await json('', 'POST', { title: '  Apple foldable phone  ', keywords: [] });
	assert.equal(story.title, 'Apple foldable phone');
	assert.ok(story.keywords.includes('foldable phone'));
	assert.equal(story.status, 'active');
	assert.equal(story.cadence, 'material_changes');
	assert.equal(story.lastViewedAt, null);
	const path = '/' + story.id;
	const changes = { title: 'Folding displays', keywords: ['OLED', 'foldable'], cadence: 'until_resolved', status: 'resolved' };
	const resolved = await json(path, 'PATCH', changes);
	assert.ok(resolved.resolvedAt);
	assert.equal((await json(path, 'PATCH', { status: 'resolved' })).resolvedAt, resolved.resolvedAt);
	const active = await json(path, 'PATCH', { status: 'active', markViewed: true });
	assert.equal(active.resolvedAt, null);
	assert.ok(active.lastViewedAt);
	assert.deepEqual(active.keywords, changes.keywords);
	assert.equal(active.title, changes.title);
	assert.equal(active.cadence, changes.cadence);
	assert.equal((await json()).stories[0].lastViewedAt, active.lastViewedAt);
	assert.deepEqual(await json(path, 'DELETE'), { deleted: story.id });
	assert.deepEqual((await json()).stories, []);
	for (const [suffix, method, body] of [[path, 'DELETE'], [path, 'PATCH', { markViewed: true }], [path + '/timeline', 'GET']]) {
		assert.equal((await request(suffix, method, body)).status, 404);
	}
});

test('seed supplies clean title and anchors, stays visible outside the window only for its own story', async () => {
	const { add, json, request } = await fixture();
	add('seed', '  Apple’s foldable   phone  ', 150_000, '<p>View in browser. Apple tests a titanium hinge made by Acme Labs.</p>');
	add('old', 'Apple foldable phone', 150_000);
	add('other', 'Apple shares surge', 3);
	add('hit', 'A foldable phone is coming', 2);
	const story = await json('', 'POST', { fromItemId: 'seed' });
	assert.equal(story.title, 'Apple’s foldable phone');
	assert.equal(story.seedItemId, 'seed');
	assert.ok(story.keywords.length >= 3 && story.keywords.length <= 6);
	assert.match(story.keywords.join(','), /foldable phone/i);
	assert.doesNotMatch(story.keywords.join(','), /view|browser/i);
	const second = await json('', 'POST', { title: 'Other story', keywords: ['Apple', 'phone'] });
	const list = await json();
	assert.equal(list.stories.find(s => s.id === second.id).totalMatchesCount, 0);
	const timeline = await json('/' + story.id + '/timeline');
	assert.deepEqual(timeline.events.map(e => e.itemId), ['seed', 'hit']);
	assert.equal(timeline.story.newUpdatesCount, 0);
	assert.deepEqual(timeline.story, list.stories.find(s => s.id === story.id));
	assert.equal((await request('', 'POST', { fromItemId: 'missing' })).status, 404);
});

test('inactive seed items are indistinguishable from missing items even with explicit keywords', async () => {
	const { add, request, json } = await fixture();
	add('hidden', 'Aurora launches', 10, '', 'inactive');
	for (const fromItemId of ['hidden', 'missing']) {
		const response = await request('', 'POST', { fromItemId, keywords: ['Aurora'] });
		assert.equal(response.status, 404);
		assert.deepEqual(await response.json(), { error: 'Item not found' });
	}
	assert.deepEqual((await json()).stories, []);
});

test('seeds need meaningful anchors or explicit keywords, even with a custom title', async () => {
	const { add, request, json } = await fixture();
	for (const title of ['The', 'Subscribe', 'Weekly newsletter', 'FOR YOU', 'CLICK HERE']) {
		add(title, title, 10, 'Subscribe to our newsletter. Read more.');
		assert.equal((await request('', 'POST', { fromItemId: title })).status, 400, title);
	}
	assert.equal((await request('', 'POST', { fromItemId: 'The', title: 'Aurora project' })).status, 400);
	assert.deepEqual((await json()).stories, []);
	const seeded = await json('', 'POST', { fromItemId: 'The', keywords: ['Aurora'] });
	assert.deepEqual(seeded.keywords, ['Aurora']);
	const manual = await json('', 'POST', { title: 'day one' });
	assert.deepEqual(manual.keywords, ['day one']);
});

test('chronological milestones, clean excerpts, attributed questions and cadence agree on both reads', async () => {
	const { add, database, json, forwarded } = await fixture();
	const story = await json('', 'POST', { title: 'Foldable phone', keywords: ['Apple', 'foldable', 'folding screen'] });
	database.prepare('UPDATE followed_stories SET created_at = ?').run(ago(11_000));
	const report = 'The supplier secured a contract for ten million titanium hinges in Taiwan.';
	add('development', 'Apple foldable contracts', 45, '<p>' + report + '</p>');
	add('origin', 'Apple tests foldable hardware', 12_000, 'Engineers are evaluating flexible substrates at a secret laboratory.');
	database.exec("UPDATE items SET is_read = 1, is_starred = 1 WHERE id = 'origin'");
	add('copy', 'Apple foldable roundup', 38, report);
	add('perspective', 'Why critics disagree on the folding screen', 35, 'Analysts argue premium pricing will keep adoption low.', 'b');
	add('release', 'Apple launches foldable device', 20, '<p>What do you think? Want to subscribe?</p><p>When will the device ship in Canada?</p><p>European pricing remains unclear despite the official announcement.</p>');
	for (const feed of ['inactive', 'saved']) add(feed, 'Apple foldable', 2, '', feed);
	add('broad', 'Apple TV news', 3);
	add('partial', 'Pineapple foldable', 3);
	const path = '/' + story.id;
	const timeline = await json(path + '/timeline');
	assert.deepEqual(timeline.events.map(e => e.milestoneKind), ['origin', 'development', 'recap', 'perspective', 'release']);
	assert.deepEqual(timeline.events.map(e => e.isNew), [false, true, true, true, true]);
	assert.equal(timeline.events[0].isRead, true);
	assert.equal(timeline.events[0].isStarred, true);
	assert.match(timeline.events[0].readerId, /^tag:google/);
	assert.equal(timeline.events[1].keyExcerpt, report);
	assert.equal(timeline.events[2].isMaterial, false);
	assert.equal(timeline.sourcesCount, 2);
	assert.equal(timeline.articlesCount, 5);
	assert.equal(timeline.materialCount, 4);
	assert.equal(timeline.recapCount, 1);
	assert.equal(timeline.openQuestions.length, 2);
	assert.deepEqual(timeline.openQuestions[0], { text: 'When will the device ship in Canada?', itemId: 'release',
		source: 'Source A', publishedAt: timeline.events.at(-1).receivedAt });
	assert.match(timeline.openQuestions[1].text, /remains unclear/);
	for (const [cadence, count] of [['material_changes', 3], ['release_only', 1], ['until_resolved', 3], ['weekly_edition', 3]]) {
		await json(path, 'PATCH', { cadence });
		const summary = (await json()).stories[0];
		assert.equal(summary.newUpdatesCount, count);
		assert.equal(summary.weeklyDigestReady, cadence === 'weekly_edition');
		assert.deepEqual((await json(path + '/timeline')).story, summary);
	}
	await json(path, 'PATCH', { markViewed: true });
	const viewed = (await json()).stories[0];
	assert.equal(viewed.newUpdatesCount, 0);
	assert.equal(viewed.weeklyDigestReady, false);
	assert.ok(forwarded.length > 1);
	for (const request of forwarded) {
		assert.equal(request.headers.has('authorization'), false);
		assert.equal(request.headers.has('cookie'), false);
	}
});

test('single anchors need a title or repeated excerpt match, with token boundaries and aliases', async () => {
	const { add, json } = await fixture();
	add('title', 'Artificial intelligence', 5);
	add('incidental', 'Unrelated', 4, 'Try AI.');
	add('double', 'Survey', 3, 'AI and artificial intelligence.');
	add('substring', 'Paid', 2, 'paid paid');
	const { id } = await json('', 'POST', { title: 'AI policy', keywords: ['AI'] });
	assert.deepEqual((await json('/' + id + '/timeline')).events.map(e => e.itemId), ['title', 'double']);
});

test('only active follows boost For You, including matches in the body', async () => {
	const { add, json } = await fixture();
	add('hit', 'Supply chain', 5, 'Apple commissions a foldable display.');
	add('unrelated', 'Apple TV', 2);
	const picks = async () => (await json('recommendations?view=for-you')).items;
	const before = (await picks()).find(e => e.id === 'hit')?.score ?? 0;
	const { id } = await json('', 'POST', { title: 'Folding devices', keywords: ['Apple', 'foldable'] });
	const [first] = await picks();
	assert.equal(first.id, 'hit');
	assert.ok(first.score > before);
	assert.equal(first.explanation, 'Matches a story you follow: Folding devices.');
	assert.ok(first.matchedTopics.includes('Folding devices'));
	for (const status of ['paused', 'resolved']) {
		await json('/' + id, 'PATCH', { status });
		assert.equal((await picks()).find(e => e.id === 'hit')?.score ?? 0, before);
	}
});

test('auth, strict input validation, atomic cap, methods and unavailable helper', async () => {
	const { request, env, json, forwarded } = await fixture();
	for (const [path, method] of [['', 'GET'], ['', 'POST'], ['/id', 'PATCH'], ['/id', 'DELETE'], ['/id/timeline', 'GET']]) {
		assert.equal((await request(path, method, undefined, false)).status, 401);
	}
	assert.equal(forwarded.length, 0);
	for (const [path, method] of [['', 'PUT'], ['/id', 'GET'], ['/id/timeline', 'POST']]) {
		assert.equal((await request(path, method)).status, 405);
	}
	assert.equal((await request('/id/unexpected')).status, 404);
	for (const body of [null, [], '{', {}, { title: 'ab' }, { title: 'x'.repeat(121) }, { fromItemId: 2 },
		{ title: 'Valid', status: 'resolved' }, ' '.repeat(16_384) + '{"title":"Valid"}']) {
		assert.equal((await request('', 'POST', body)).status, 400);
	}
	const { id } = await json('', 'POST', { title: 'First story', keywords: ['Signal'] });
	for (const body of [{ status: 'done' }, { markViewed: 'true' }, { keywords: [] }, {}, { fromItemId: 'other' }]) {
		assert.equal((await request('/' + id, 'PATCH', body)).status, 400);
	}
	for (const body of [{ cadence: 'never' }, { keywords: 'bad' }, { keywords: [1] }, { keywords: ['x'] },
		{ keywords: ['x'.repeat(61)] }, { keywords: Array(11).fill('word') }]) {
		assert.equal((await request('', 'POST', { title: 'Valid', ...body })).status, 400);
		assert.equal((await request('/' + id, 'PATCH', body)).status, 400);
	}
	const results = await Promise.all(Array.from({ length: 50 }, (_, i) => request('', 'POST', { title: 'Technology ' + i })));
	assert.equal(results.filter(r => r.status === 201).length, 49);
	assert.equal(results.filter(r => r.status === 400).length, 1);
	delete env.RECOMMENDATIONS;
	assert.equal((await request()).status, 503);
	assert.equal((await request('/id/timeline')).status, 503);
});

test('seed extraction retains names and product versions without newsletter filler', async () => {
	const { add, json } = await fixture();
	add('seed', 'New York Times challenges OpenAI GPT-5', 100, 'Subscribe to our weekly newsletter. Read more.');
	const story = await json('', 'POST', { fromItemId: 'seed', title: 'Publishing lawsuit' });
	assert.equal(story.title, 'Publishing lawsuit');
	assert.ok(story.keywords.includes('New York Times'));
	assert.ok(story.keywords.includes('GPT 5'));
	assert.doesNotMatch(story.keywords.join(','), /newsletter|subscribe|weekly/i);
});

test('release-only counts an opening announcement once while retaining the origin label', async () => {
	const { add, json, database } = await fixture();
	const { id } = await json('', 'POST', { title: 'Aurora project', keywords: ['Aurora'], cadence: 'release_only' });
	database.prepare('UPDATE followed_stories SET created_at = ?').run(ago(120));
	add('launch', 'Aurora goes live', 60);
	add('copy', 'Aurora goes live', 50, '', 'b');
	const result = await json('/' + id + '/timeline');
	assert.deepEqual(result.events.map(e => e.milestoneKind), ['origin', 'recap']);
	assert.equal(result.story.newUpdatesCount, 1);
	assert.deepEqual((await json()).stories[0], result.story);
});

test('resolved stories keep the timeline without new updates or weekly digests', async () => {
	const { add, json, database } = await fixture();
	const { id } = await json('', 'POST', { title: 'Aurora project', keywords: ['Aurora'], cadence: 'until_resolved' });
	const path = '/' + id;
	await json(path, 'PATCH', { status: 'resolved' });
	database.prepare('UPDATE followed_stories SET created_at = ?, resolved_at = ?').run(ago(11_000), ago(60));
	add('before', 'Aurora project', 90);
	add('after', 'Aurora goes live', 30);
	for (const cadence of ['until_resolved', 'weekly_edition', 'release_only', 'material_changes']) {
		await json(path, 'PATCH', { cadence });
		const result = await json(path + '/timeline');
		assert.deepEqual(result.events.map(e => e.itemId), ['before', 'after']);
		assert.equal(result.events[1].isNew, false);
		assert.equal(result.story.newUpdatesCount, 0);
		assert.equal(result.story.weeklyDigestReady, false);
		assert.deepEqual((await json()).stories[0], result.story);
	}
});

test('speculation and duplicate release coverage do not inflate release counts', async () => {
	const { add, json, database } = await fixture();
	const { id } = await json('', 'POST', { title: 'Aurora project', keywords: ['Aurora'], cadence: 'release_only' });
	database.prepare('UPDATE followed_stories SET created_at = ?').run(ago(120));
	add('start', 'Aurora project', 110);
	add('rumor', 'Aurora could be released in spring', 80);
	add('launch', 'Aurora goes live', 60, 'The observatory now offers public access to its high resolution imagery.');
	add('copy', 'Aurora goes live', 50, 'The observatory now offers public access to its high resolution imagery.', 'b');
	const result = await json('/' + id + '/timeline');
	assert.deepEqual(result.events.map(e => e.milestoneKind), ['origin', 'development', 'release', 'recap']);
	assert.equal(result.story.newUpdatesCount, 1);
});

test('the 800 item window keeps its seed and reports the latest four distinct questions', async () => {
	const { add, json, database } = await fixture();
	add('seed', 'Early prototype', 1000);
	add('old', 'Aurora prototype', 999);
	database.prepare(`WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i < 795)
		INSERT INTO items (id, subject, received_at, html_content, feed_key)
		SELECT 'filler-' || i, 'Irrelevant', ?, '', 'a' FROM n`).run(ago(50));
	for (let i = 1; i <= 5; i++) add('q' + i, 'Aurora', i, 'Who will produce version ' + i + '? Who will produce version ' + i + '?');
	const { id } = await json('', 'POST', { fromItemId: 'seed', keywords: ['Aurora'] });
	const result = await json('/' + id + '/timeline');
	assert.deepEqual(result.events.map(e => e.itemId), ['seed', 'q5', 'q4', 'q3', 'q2', 'q1']);
	assert.deepEqual(result.openQuestions.map(q => q.itemId), ['q1', 'q2', 'q3', 'q4']);
});
