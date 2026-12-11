import * as assert from 'node:assert/strict';
import { test } from 'node:test';

import { generateApiToken } from '../src/api-auth';
import { READER_OPENED_READ_METADATA } from '../src/engagement';
import { handleGreaderRequest } from '../src/greader';
import { loadTopicLearningEvents } from '../src/recommendations';
import { fallbackSavedTitle, SAVED_FEED_KEY } from '../src/saved-items';
import { createSchemaDatabase } from './helpers/sqlite-d1';

const NOW = '2026-12-01T12:00:00.000Z';
const RECENT = '2026-11-30T12:00:00.000Z';

function setup() {
	const state = createSchemaDatabase();
	state.database.exec(`
		INSERT INTO feeds (feed_key, display_name, source_type) VALUES ('blog', 'Blog', 'rss');
		INSERT INTO feeds (feed_key, display_name, source_type) VALUES ('${SAVED_FEED_KEY}', 'Read It Later', 'saved');
	`);
	let events = 0;
	const insertItem = (id: string, options: { feed?: string; title?: string; text?: string | null; url?: string;
		receivedAt?: string; state?: string | null } = {}) => {
		state.database.prepare(
			`INSERT INTO items (id, feed_key, subject, html_content, text_content, original_url, message_id, received_at, extraction_state)
			 VALUES (?, ?, ?, '', ?, ?, ?, ?, ?)`,
		).run(id, options.feed ?? 'blog', options.title ?? `Headline ${id}`, options.text ?? null, options.url ?? null,
			`message-${id}`, options.receivedAt ?? '2026-11-19T00:00:00.000Z', options.state ?? null);
	};
	/** Reads default to the web's "moved here and marked read on open" tag; pass `tagged: false` for any other read. */
	const insertEvent = (itemId: string, eventType: string, options: { at?: string; client?: string; duration?: number; tagged?: boolean } = {}) => {
		events += 1;
		const metadata = eventType === 'read' && options.tagged !== false ? READER_OPENED_READ_METADATA : null;
		state.database.prepare(
			`INSERT INTO engagement_events (id, event_key, item_id, feed_key, event_type, client_family, duration_seconds, metadata_json, occurred_at)
			 VALUES (?, ?, ?, (SELECT feed_key FROM items WHERE id = ?), ?, ?, ?, ?, ?)`,
		).run(`event-${events}`, `key-${events}`, itemId, itemId, eventType, options.client ?? 'pigeon', options.duration ?? null,
			metadata, options.at ?? new Date(Date.parse(RECENT) + events * 1_000).toISOString());
	};
	return { ...state, insertItem, insertEvent, env: { DB: state.db } as never };
}

function byType(events: Awaited<ReturnType<typeof loadTopicLearningEvents>>, eventType: string): string[] {
	return events.filter((event) => event.eventType === eventType).map((event) => event.itemId).sort();
}

test('a tagged read with no sign of reading is a skip, carrying only its headline', async () => {
	const state = setup();
	state.insertItem('skipped', { title: 'Crypto exchange fees rise', text: 'Body the reader never saw.' });
	state.insertEvent('skipped', 'read');
	state.insertItem('short-look', { title: 'Short look' });
	state.insertEvent('short-look', 'read');
	state.insertEvent('short-look', 'active_reading', { duration: 4 });
	state.insertEvent('short-look', 'active_reading', { duration: 5 });

	const events = await loadTopicLearningEvents(state.env, NOW);
	assert.deepEqual(byType(events, 'skip'), ['short-look', 'skipped']);
	const skipped = events.find((event) => event.itemId === 'skipped');
	assert.equal(skipped?.title, 'Crypto exchange fees rise');
	assert.equal(skipped?.text, null);
});

test('reads that are not skips: untagged (manual, bulk, offline, Reeder), old, opened, read for 10 seconds, linked, starred, marked unread, or saved', async () => {
	const state = setup();
	const notSkips: Array<[string, () => void]> = [
		['untagged', () => state.insertEvent('untagged', 'read', { tagged: false })],
		['reeder', () => state.insertEvent('reeder', 'read', { client: 'reeder_classic', tagged: false })],
		['too-old', () => state.insertEvent('too-old', 'read', { at: '2026-05-01T12:00:00.000Z' })],
		['opened', () => { state.insertEvent('opened', 'read'); state.insertEvent('opened', 'explicit_open'); }],
		['read-ten-seconds', () => {
			state.insertEvent('read-ten-seconds', 'read');
			state.insertEvent('read-ten-seconds', 'active_reading', { duration: 6 });
			state.insertEvent('read-ten-seconds', 'active_reading', { duration: 4 });
		}],
		['linked', () => { state.insertEvent('linked', 'read'); state.insertEvent('linked', 'outbound_link'); }],
		['starred', () => { state.insertEvent('starred', 'read'); state.insertEvent('starred', 'star'); }],
		['more-like-this', () => { state.insertEvent('more-like-this', 'read'); state.insertEvent('more-like-this', 'more_like_this'); }],
		['rejected', () => { state.insertEvent('rejected', 'read'); state.insertEvent('rejected', 'not_interested'); }],
		['kept-for-later', () => { state.insertEvent('kept-for-later', 'read'); state.insertEvent('kept-for-later', 'unread'); }],
	];
	for (const [id, record] of notSkips) {
		state.insertItem(id);
		record();
	}
	state.insertItem('archived-save', { feed: SAVED_FEED_KEY, title: 'Archived save', text: 'Saved text.' });
	state.insertEvent('archived-save', 'read');

	const events = await loadTopicLearningEvents(state.env, NOW);
	assert.deepEqual(byType(events, 'skip'), []);
	assert.deepEqual(byType(events, 'star'), ['starred']);
	assert.deepEqual(byType(events, 'outbound_link'), ['linked']);
});

test('several stories passed over in one write are each a skip', async () => {
	const state = setup();
	state.insertItem('passed-1');
	state.insertItem('passed-2');
	state.insertEvent('passed-1', 'read', { at: RECENT });
	state.insertEvent('passed-2', 'read', { at: RECENT });
	assert.deepEqual(byType(await loadTopicLearningEvents(state.env, NOW), 'skip'), ['passed-1', 'passed-2']);
});

test('edit-tag tags only the reads of stories the Pigeon reader opened itself', async () => {
	const state = setup();
	for (const id of ['moved-to', 'bulk-neighbour', 'reeder-read']) state.insertItem(id);
	const rowid = (id: string) => String((state.database.prepare('SELECT rowid FROM items WHERE id = ?').get(id) as { rowid: number }).rowid);
	const password = 'test-password';
	const env = { DB: state.db, BASE_URL: 'https://pigeon.example', API_PASSWORD: password } as never;
	const auth = `GoogleLogin auth=pigeon/${await generateApiToken(password)}`;
	const editTag = (form: URLSearchParams, client: string | null) => handleGreaderRequest(new Request('https://pigeon.example/reader/api/0/edit-tag', {
		method: 'POST', body: form,
		headers: { Authorization: auth, 'Content-Type': 'application/x-www-form-urlencoded', ...(client ? { 'X-Pigeon-Client': client } : {}) },
	}), env);

	const web = new URLSearchParams([['i', rowid('moved-to')], ['i', rowid('bulk-neighbour')], ['a', 'user/-/state/com.google/read'],
		['pigeon_opened', rowid('moved-to')], ['pigeon_opened', 'not-an-id']]);
	assert.equal((await editTag(web, 'pigeon-web/1')).status, 200);
	const reeder = new URLSearchParams([['i', rowid('reeder-read')], ['a', 'user/-/state/com.google/read'], ['pigeon_opened', rowid('reeder-read')]]);
	assert.equal((await editTag(reeder, null)).status, 200);

	const tags = state.database.prepare(
		"SELECT item_id, client_family, metadata_json FROM engagement_events WHERE event_type = 'read' ORDER BY item_id",
	).all().map((row) => ({ ...row }));
	assert.deepEqual(tags, [
		{ item_id: 'bulk-neighbour', client_family: 'pigeon', metadata_json: null },
		{ item_id: 'moved-to', client_family: 'pigeon', metadata_json: READER_OPENED_READ_METADATA },
		{ item_id: 'reeder-read', client_family: 'other', metadata_json: null },
	]);
	assert.deepEqual(byType(await loadTopicLearningEvents(state.env, NOW), 'skip'), ['moved-to']);
});

test('a saved link is a save once extracted, dated when it was saved; link text and URL titles are not topics', async () => {
	const state = setup();
	state.insertItem('extracted', { feed: SAVED_FEED_KEY, title: 'How sourdough fermentation works',
		text: 'Wild yeast and bacteria.', receivedAt: '2026-10-01T10:00:00.000Z', state: 'done' });
	const pendingUrl = 'https://example.com/2026/bread-notes';
	state.insertItem('pending', { feed: SAVED_FEED_KEY, title: fallbackSavedTitle(pendingUrl), url: pendingUrl, state: 'pending' });
	const textOnlyUrl = 'https://example.com/untitled';
	state.insertItem('text-only', { feed: SAVED_FEED_KEY, title: fallbackSavedTitle(textOnlyUrl), url: textOnlyUrl,
		text: 'Notes on rye flour.', state: 'done' });
	state.insertItem('feed-article', { title: 'Not a save' });
	// The link text stands in as a title until extraction, and may be "here".
	state.insertItem('link-text', { feed: SAVED_FEED_KEY, title: 'this thread', url: 'https://example.com/t/1', state: 'pending' });
	state.insertItem('failed', { feed: SAVED_FEED_KEY, title: 'here', url: 'https://example.com/paywalled', state: 'failed' });
	state.insertEvent('pending', 'star');

	const events = await loadTopicLearningEvents(state.env, NOW);
	assert.deepEqual(byType(events, 'save'), ['extracted', 'text-only']);
	const extracted = events.find((event) => event.itemId === 'extracted');
	assert.equal(extracted?.occurredAt, '2026-10-01T10:00:00.000Z');
	assert.equal(extracted?.title, 'How sourdough fermentation works');
	assert.equal(extracted?.text, 'Wild yeast and bacteria.');
	const textOnly = events.find((event) => event.itemId === 'text-only');
	assert.equal(textOnly?.title, null, 'the URL fallback title is not a topic');
	assert.equal(textOnly?.text, 'Notes on rye flour.');
	const starredPending = events.find((event) => event.itemId === 'pending' && event.eventType === 'star');
	assert.equal(starredPending?.title, null, 'a star on a pending save does not learn its URL as a headline');
});

test('reading aggregates before qualification and cannot evict explicit feedback', async () => {
	const state = setup();
	for (const id of ['short', 'long', 'liked', 'negative']) state.insertItem(id);
	state.insertEvent('liked', 'star', { at: '2026-11-20T00:00:00.000Z' });
	state.insertEvent('short', 'active_reading', { duration: 14.9 });
	for (const duration of [7, 8]) state.insertEvent('long', 'active_reading', { duration });
	for (let i = 0; i < 601; i++) state.insertEvent('liked', 'active_reading', { duration: 15 });
	state.insertEvent('negative', 'not_interested');
	state.insertEvent('negative', 'active_reading', { duration: 60 });
	const events = await loadTopicLearningEvents(state.env, NOW);
	assert.deepEqual(byType(events, 'star'), ['liked']);
	assert.deepEqual(byType(events, 'active_reading'), ['long']);
});

test('reset forgets old saves, preserves their articles, and learns subsequent saves', async () => {
	const state = setup();
	const { handlePersonalization } = await import('../src/personalization-api');
	const saved = { feed: SAVED_FEED_KEY, state: 'done' };
	state.insertItem('old', { ...saved, receivedAt: '2025-01-01 00:00:00' });
	const learn = async () => byType(await loadTopicLearningEvents(state.env, new Date().toISOString()), 'save');
	assert.deepEqual(await learn(), ['old']);
	const reset = () => handlePersonalization(new Request('https://test/api/v1/personalization?all=1', { method: 'DELETE' }), state.env);
	await reset();
	await reset();
	assert.deepEqual(await learn(), []);
	assert.ok(state.database.prepare("SELECT 1 FROM items WHERE id = 'old'").get());
	state.insertItem('new', { ...saved, receivedAt: new Date(Date.now() + 60_000).toISOString() });
	assert.deepEqual(await learn(), ['new']);
});

test('reading rewards duration and substantial completion, with a ceiling below a star', async () => {
	const state = setup();
	for (const [id, duration] of [['weak', 15], ['medium', 30], ['long', 60], ['idle', 3600], ['text', 30], ['video', 30]] as const) {
		state.insertItem(id);
		state.insertEvent(id, 'active_reading', { duration });
	}
	state.database.exec("UPDATE items SET word_count=115 WHERE id='text'; UPDATE items SET media_kind='video', duration_seconds=40 WHERE id='video'");
	const reads = await loadTopicLearningEvents(state.env, NOW);
	assert.deepEqual(Object.fromEntries(reads.map(e => [e.itemId, e.readingWeight])), {
		weak: 1, medium: 2, long: 3, idle: 3, text: 4, video: 4,
	});
});

test('rejection still vetoes positive reading after it falls outside the explicit topic window', async () => {
	const state = setup();
	state.insertItem('rejected');
	state.insertItem('newer');
	state.insertEvent('rejected', 'active_reading', { duration: 60 });
	state.insertEvent('rejected', 'not_interested');
	for (let i = 0; i < 600; i++) state.insertEvent('newer', 'star');
	const events = await loadTopicLearningEvents(state.env, NOW);
	assert.deepEqual(byType(events, 'not_interested'), []);
	assert.deepEqual(byType(events, 'active_reading'), []);
});
