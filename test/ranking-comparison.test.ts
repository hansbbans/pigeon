import * as assert from 'node:assert/strict';
import { test } from 'node:test';
import { compareSessions } from './bench/ranking';

test('replay cannot use a later star, later save or a read before the impression', async () => {
	const date = (hour: number) => new Date(Date.UTC(2026, 10, 1, hour)).toISOString();
	const items = ['alpha', 'beta', 'save'].map((id, i) => ({
		id, feed_key: i === 2 ? 'pigeon:saved' : 'blog', subject: i === 1 ? 'Galaxies' : 'Sourdough',
		received_at: date([1, 2, 6][i]), html_content: '', extraction_state: i === 2 ? 'done' : null,
	}));
	const impressions = [4, 8].flatMap(hour => ['alpha', 'beta'].map((item_id, position) => ({
		item_id, session_id: String(hour), view: 'for-you', position, occurred_at: date(hour), client_family: 'pigeon_web',
	})));
	const events = [
		{ id: '1', item_id: 'alpha', event_type: 'active_reading', duration_seconds: 10, occurred_at: date(3) },
		{ id: '2', item_id: 'alpha', event_type: 'active_reading', duration_seconds: 5, occurred_at: date(4) },
		{ id: '3', item_id: 'alpha', event_type: 'star', duration_seconds: null, occurred_at: date(5) },
		{ id: '4', item_id: 'alpha', event_type: 'active_reading', duration_seconds: 15, occurred_at: date(8) },
	];
	const report = await compareSessions({ items, impressions, events });
	assert.equal(report.sessions, 2);
	assert.equal(report.qualified, 1);
	assert.equal(report.meaningfulReads, 1);
	assert.equal(report.ranked.readsAt10, 1);
	assert.equal(report.ranked.firstPicks, 1);
	assert.equal(report.recency.firstPicks, 0);
	assert.equal(report.displayed.firstPicks, 1);
});

test('a second impression takes attribution even when filtering to a single view', async () => {
	const item = { id: 'a', subject: 'Sourdough', feed_key: 'feed', received_at: '2026-12-01T00:00:00.000Z', html_content: '' };
	const impressions = ['for-you', 'today'].map((view, index) => ({
		item_id: 'a', session_id: view, view, position: 0, occurred_at: '2026-12-01T12:0' + index + ':00.000Z', client_family: 'pigeon_ios',
	}));
	const events = [{ id: 'e', item_id: 'a', event_type: 'active_reading', duration_seconds: 30, occurred_at: '2026-12-01T12:02:00.000Z' }];
	const snapshot = { items: [item], impressions, events };
	assert.equal((await compareSessions(snapshot, 'for-you')).meaningfulReads, 0);
	assert.equal((await compareSessions(snapshot)).meaningfulReads, 1);
});
