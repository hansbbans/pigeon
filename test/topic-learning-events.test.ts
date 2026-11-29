import * as assert from 'node:assert/strict';
import { test } from 'node:test';

import { loadTopicLearningEvents } from '../src/recommendations';
import { fallbackSavedTitle, SAVED_FEED_KEY } from '../src/saved-items';
import { createSchemaDatabase } from './helpers/sqlite-d1';

const AFTER_CUTOFF = '2026-11-20T09:00:00.000Z';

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
	const insertEvent = (itemId: string, eventType: string, options: { at?: string; client?: string; duration?: number } = {}) => {
		events += 1;
		state.database.prepare(
			`INSERT INTO engagement_events (id, event_key, item_id, feed_key, event_type, client_family, duration_seconds, occurred_at)
			 VALUES (?, ?, ?, (SELECT feed_key FROM items WHERE id = ?), ?, ?, ?, ?)`,
		).run(`event-${events}`, `key-${events}`, itemId, itemId, eventType, options.client ?? 'pigeon', options.duration ?? null,
			options.at ?? new Date(Date.parse(AFTER_CUTOFF) + events * 1_000).toISOString());
	};
	return { ...state, insertItem, insertEvent, env: { DB: state.db } as never };
}

function byType(events: Awaited<ReturnType<typeof loadTopicLearningEvents>>, eventType: string): string[] {
	return events.filter((event) => event.eventType === eventType).map((event) => event.itemId).sort();
}

test('a lone read from a Pigeon app with no sign of reading is a skip, carrying only its headline', async () => {
	const state = setup();
	state.insertItem('skipped', { title: 'Crypto exchange fees rise', text: 'Body the reader never saw.' });
	state.insertEvent('skipped', 'read');
	state.insertItem('short-look', { title: 'Short look' });
	state.insertEvent('short-look', 'read');
	state.insertEvent('short-look', 'active_reading', { duration: 4 });
	state.insertEvent('short-look', 'active_reading', { duration: 5 });

	const events = await loadTopicLearningEvents(state.env);
	assert.deepEqual(byType(events, 'skip'), ['short-look', 'skipped']);
	const skipped = events.find((event) => event.itemId === 'skipped');
	assert.equal(skipped?.title, 'Crypto exchange fees rise');
	assert.equal(skipped?.text, null);
});

test('reads that are not skips: Reeder, before the cutoff, opened, read for 10 seconds, linked, starred, marked unread, saved, or bulk', async () => {
	const state = setup();
	const notSkips: Array<[string, () => void]> = [
		['reeder', () => state.insertEvent('reeder', 'read', { client: 'reeder_classic' })],
		['before-cutoff', () => state.insertEvent('before-cutoff', 'read', { at: '2026-11-16T12:00:00.000Z' })],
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
	// Mark above, mark older and mark-all style batches stamp every row with one time.
	state.insertItem('bulk-1');
	state.insertItem('bulk-2');
	state.insertEvent('bulk-1', 'read', { at: '2026-11-21T08:00:00.000Z' });
	state.insertEvent('bulk-2', 'read', { at: '2026-11-21T08:00:00.000Z' });

	const events = await loadTopicLearningEvents(state.env);
	assert.deepEqual(byType(events, 'skip'), []);
	assert.deepEqual(byType(events, 'star'), ['starred']);
	assert.deepEqual(byType(events, 'outbound_link'), ['linked']);
});

test('every saved link is a save, dated when it was saved; a bare URL title without text waits for extraction', async () => {
	const state = setup();
	state.insertItem('extracted', { feed: SAVED_FEED_KEY, title: 'How sourdough fermentation works',
		text: 'Wild yeast and bacteria.', receivedAt: '2026-10-01T10:00:00.000Z', state: 'done' });
	const pendingUrl = 'https://example.com/2026/bread-notes';
	state.insertItem('pending', { feed: SAVED_FEED_KEY, title: fallbackSavedTitle(pendingUrl), url: pendingUrl, state: 'pending' });
	const textOnlyUrl = 'https://example.com/untitled';
	state.insertItem('text-only', { feed: SAVED_FEED_KEY, title: fallbackSavedTitle(textOnlyUrl), url: textOnlyUrl,
		text: 'Notes on rye flour.', state: 'done' });
	state.insertItem('feed-article', { title: 'Not a save' });

	const events = await loadTopicLearningEvents(state.env);
	assert.deepEqual(byType(events, 'save'), ['extracted', 'text-only']);
	const extracted = events.find((event) => event.itemId === 'extracted');
	assert.equal(extracted?.occurredAt, '2026-10-01T10:00:00.000Z');
	assert.equal(extracted?.title, 'How sourdough fermentation works');
	assert.equal(extracted?.text, 'Wild yeast and bacteria.');
	const textOnly = events.find((event) => event.itemId === 'text-only');
	assert.equal(textOnly?.title, null, 'the URL fallback title is not a topic');
	assert.equal(textOnly?.text, 'Notes on rye flour.');
});
