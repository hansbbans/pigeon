// For You's number in the web sidebar: the unread stories of its ranked pool,
// as the iOS app counts them.
import * as assert from 'node:assert/strict';
import { test } from 'node:test';
import type { DatabaseSync } from 'node:sqlite';
import {
	createStatefulArticleBrowser,
	findDescendantByClass,
	findListButtonByViewId,
	finishArticleMutation,
	flushBrowserTasks,
	waitForBrowserCondition,
} from './helpers/browser-app-client-harness';

type Browser = Awaited<ReturnType<typeof createStatefulArticleBrowser>>;

// One pool story as the recommendations Worker sends it without bodies, with
// the read flag the database holds at the time of the request.
function poolEntry(database: DatabaseSync, n: number | string) {
	const id = typeof n === 'number' ? 'today-' + n : n;
	const row = database.prepare('SELECT rowid, is_read, received_at, subject FROM items WHERE id = ?').get(id) as
		{ rowid: number; is_read: number; received_at: string; subject: string };
	return {
		readerId: 'tag:google.com,2005:reader/item/' + row.rowid.toString(16).padStart(16, '0'),
		id, feedKey: 'today-source', source: 'Today source', title: row.subject, author: 'Writer',
		receivedAt: row.received_at, contentVersion: '0', isRead: row.is_read === 1, isStarred: false,
		score: 50, explanation: 'Matches your interests', matchedTopics: ['reading'],
	};
}

// The pool the server ranks: its stories, a hold to keep an answer out while
// the page changes, and failures to send before answering. holdList keeps the
// next list refresh's answer out the same way.
type Pool = { ids: Array<number | string>; hold: boolean; release: () => void; failures: number; holdList: boolean; listHeld: boolean; releaseList: () => void };

async function openWithPool(options?: { readIds?: number[]; now?: () => number; count?: number }) {
	const requests: string[] = [];
	const pool: Pool = { ids: [1, 2, 3], hold: false, release: () => {}, failures: 0, holdList: false, listHeld: false, releaseList: () => {} };
	let db!: DatabaseSync;
	const browser = await createStatefulArticleBrowser({
		policy: 'manual',
		now: options?.now,
		count: options?.count,
		seed: (database) => {
			db = database;
			for (const n of options?.readIds ?? []) database.prepare('UPDATE items SET is_read = 1 WHERE id = ?').run('today-' + n);
		},
		fetchOverride: async (input, _init, next) => {
			if (pool.holdList && input.startsWith('/reader/api/0/stream/items/ids?')) {
				pool.holdList = false;
				const response = await next();
				pool.listHeld = true;
				await new Promise<void>((resolve) => { pool.releaseList = resolve; });
				return response;
			}
			if (!input.startsWith('/api/v1/recommendations?')) return next();
			requests.push(input);
			if (pool.failures > 0) {
				pool.failures -= 1;
				return new Response('Unavailable', { status: 503 });
			}
			// The server reads the flags when the request arrives.
			const items = pool.ids.map((n) => poolEntry(db, n));
			if (pool.hold) await new Promise<void>((resolve) => { pool.release = resolve; });
			return Response.json({ generatedAt: '2026-10-12T12:00:00Z', view: 'for-you', content: 'none', continuation: null, totalCount: items.length, items });
		},
	});
	return { ...browser, requests, pool };
}

async function addTopic(browser: Browser, topic: string) {
	browser.harness.elements.get('settings-button')!.dispatch('click');
	const panel = browser.harness.elements.get('personalization-content')!;
	await waitForBrowserCondition(() => panel.querySelectorAll('button').some((node) => node.textContent === 'Add topic'), 100);
	panel.querySelectorAll('input').find((node) => node.getAttribute('aria-label') === 'New monitored topic')!.value = topic;
	panel.querySelectorAll('button').find((node) => node.textContent === 'Add topic')!.dispatch('click');
	// The panel's buttons come back once the change is saved and For You is told.
	await waitForBrowserCondition(() => !panel.querySelectorAll('button').some((node) => node.disabled), 200);
	await flushBrowserTasks();
}

function forYouCount(browser: Browser) {
	const button = findListButtonByViewId(browser.harness.elements.get('views-list'), 'for-you');
	assert.ok(button, 'For You is in the sidebar');
	return findDescendantByClass(button, 'feed-count')?.textContent ?? '';
}

test('For You shows its unread count once the background pool loads, without opening it', async (t) => {
	const browser = await openWithPool({ readIds: [2] });
	t.after(() => browser.database.close());
	assert.equal(forYouCount(browser), '', 'no number before the pool is known');
	assert.equal(browser.requests.length, 0, 'the first list loads before For You is asked for');
	assert.equal(browser.harness.flushForYouCountTimer(), true, 'a background request waits after the first list');
	await waitForBrowserCondition(() => forYouCount(browser) === '2', 100);
	assert.equal(browser.requests.length, 1);
	assert.match(browser.requests[0], /view=for-you/);
	assert.match(browser.requests[0], /content=none/, 'the background request carries no bodies');
	assert.equal(browser.harness.elements.get('reader-title')!.textContent, 'Story 3', 'the open list and article stay put');
});

test('reading a For You story anywhere updates its count at once, without asking the server again', async (t) => {
	const browser = await openWithPool();
	t.after(() => browser.database.close());
	browser.harness.flushForYouCountTimer();
	await waitForBrowserCondition(() => forYouCount(browser) === '3', 100);
	// Story 3 is open in All items.
	await finishArticleMutation(browser.harness, 'mark-unread-button');
	assert.equal(browser.database.prepare("SELECT is_read FROM items WHERE id = 'today-3'").get()!.is_read, 1);
	assert.equal(forYouCount(browser), '2');
	await finishArticleMutation(browser.harness, 'mark-unread-button');
	assert.equal(browser.database.prepare("SELECT is_read FROM items WHERE id = 'today-3'").get()!.is_read, 0);
	assert.equal(forYouCount(browser), '3');
	assert.equal(browser.requests.length, 1);
});

test('opening For You refreshes the pool, and no background request repeats it', async (t) => {
	const browser = await openWithPool({ readIds: [1] });
	t.after(() => browser.database.close());
	findListButtonByViewId(browser.harness.elements.get('views-list'), 'for-you')!.dispatch('click');
	await waitForBrowserCondition(() => browser.harness.elements.get('articles-list')!.children.length === 3, 200);
	await waitForBrowserCondition(() => forYouCount(browser) === '2', 100);
	assert.equal(browser.requests.length, 1);
	browser.harness.flushForYouCountTimer();
	await flushBrowserTasks();
	assert.equal(browser.requests.length, 1, 'the pool For You just loaded is fresh');
});

test('the pool is fetched again only when the tab returns after 15 minutes', async (t) => {
	let now = new Date(2026, 9, 12, 12).getTime();
	const browser = await openWithPool({ now: () => now });
	t.after(() => browser.database.close());
	browser.harness.flushForYouCountTimer();
	await waitForBrowserCondition(() => forYouCount(browser) === '3', 100);
	// The ranking drops a story; only a new pool request can tell.
	browser.pool.ids = [1, 2];
	now += 5 * 60 * 1000;
	browser.harness.setVisibility('hidden');
	browser.harness.setVisibility('visible');
	browser.harness.flushForYouCountTimer();
	await flushBrowserTasks();
	assert.equal(browser.requests.length, 1, 'back after 5 minutes: the pool is still fresh');
	assert.equal(forYouCount(browser), '3');
	now += 11 * 60 * 1000;
	browser.harness.setVisibility('hidden');
	browser.harness.setVisibility('visible');
	assert.equal(browser.harness.flushForYouCountTimer(), true, 'back after 16 minutes: the pool is fetched again');
	await waitForBrowserCondition(() => forYouCount(browser) === '2', 100);
	assert.equal(browser.requests.length, 2);
});

test('no background request while the tab is hidden', async (t) => {
	const browser = await openWithPool();
	t.after(() => browser.database.close());
	browser.harness.setVisibility('hidden');
	browser.harness.flushForYouCountTimer();
	await flushBrowserTasks();
	assert.equal(browser.requests.length, 0);
	assert.equal(forYouCount(browser), '');
	browser.harness.setVisibility('visible');
	assert.equal(browser.harness.flushForYouCountTimer(), true, 'coming back schedules it');
	await waitForBrowserCondition(() => forYouCount(browser) === '3', 100);
	assert.equal(browser.requests.length, 1);
});

test('stories hidden from For You stop counting', async (t) => {
	const browser = await openWithPool();
	t.after(() => browser.database.close());
	findListButtonByViewId(browser.harness.elements.get('views-list'), 'for-you')!.dispatch('click');
	await waitForBrowserCondition(() => forYouCount(browser) === '3', 200);
	const opened = browser.harness.elements.get('reader-title')!.textContent;
	browser.harness.elements.get('not-interested-button')!.dispatch('click');
	browser.harness.elements.get('not-interested-button')!.dispatch('click');
	await waitForBrowserCondition(() => browser.harness.elements.get('reader-action-status')!.textContent === 'Preference saved: not interested.', 100);
	assert.ok(opened.startsWith('Story '));
	assert.equal(forYouCount(browser), '2');
});

test('marking everything read while the pool is loading is not undone by its answer', async (t) => {
	// 250 stories: the pool's oldest three are past the first list window, so
	// this page holds no copy of them.
	const browser = await openWithPool({ count: 250 });
	t.after(() => browser.database.close());
	browser.pool.hold = true;
	browser.harness.flushForYouCountTimer();
	await waitForBrowserCondition(() => browser.requests.length === 1, 100);
	browser.harness.elements.get('mark-all-as-read-button')!.dispatch('click');
	await waitForBrowserCondition(() => String(browser.harness.elements.get('article-query-status')!.textContent).startsWith('Marked '), 2_000);
	assert.equal(browser.database.prepare("SELECT is_read FROM items WHERE id = 'today-1'").get()!.is_read, 1);
	// The answer left before the change and still says unread.
	browser.pool.release();
	await waitForBrowserCondition(() => forYouCount(browser) !== '', 100);
	await flushBrowserTasks();
	assert.equal(forYouCount(browser), '0');
});

test('a topic change while the pool is loading drops the old answer and asks again', async (t) => {
	const browser = await openWithPool();
	t.after(() => browser.database.close());
	browser.pool.hold = true;
	browser.harness.flushForYouCountTimer();
	await waitForBrowserCondition(() => browser.requests.length === 1, 100);
	const oldAnswer = browser.pool.release;
	browser.pool.ids = [1];
	await addTopic(browser, 'reading');
	assert.equal(browser.harness.flushForYouCountTimer(), true, 'a new request is scheduled');
	await waitForBrowserCondition(() => browser.requests.length === 2, 100);
	browser.pool.release();
	await waitForBrowserCondition(() => forYouCount(browser) === '1', 100);
	oldAnswer();
	await flushBrowserTasks();
	assert.equal(forYouCount(browser), '1', 'the answer for the old topics is dropped');
});

test('muting a source outside For You asks for the pool again', async (t) => {
	const browser = await openWithPool();
	t.after(() => browser.database.close());
	browser.harness.flushForYouCountTimer();
	await waitForBrowserCondition(() => forYouCount(browser) === '3', 100);
	// Story 3 is open in All items; the server drops its source from the pool.
	browser.pool.ids = [];
	[...browser.harness.elements.values()].find((element) => element.dataset.preference === 'mute_source')!.dispatch('click');
	await waitForBrowserCondition(() => browser.harness.elements.get('reader-action-status')!.textContent === 'Source muted in For You.', 100);
	assert.equal(forYouCount(browser), '2', 'the open story stops counting at once');
	assert.equal(browser.harness.flushForYouCountTimer(), true);
	await waitForBrowserCondition(() => forYouCount(browser) === '0', 100);
	assert.equal(browser.requests.length, 2);
});

test('a failed background request waits a minute before the next try', async (t) => {
	let now = new Date(2026, 9, 12, 12).getTime();
	const browser = await openWithPool({ now: () => now });
	t.after(() => browser.database.close());
	browser.pool.failures = 1;
	browser.harness.flushForYouCountTimer();
	await waitForBrowserCondition(() => browser.requests.length === 1, 100);
	await flushBrowserTasks();
	assert.equal(forYouCount(browser), '');
	browser.harness.setVisibility('hidden');
	browser.harness.setVisibility('visible');
	assert.equal(browser.harness.flushForYouCountTimer(), false, 'no new try within the minute');
	now += 61 * 1000;
	browser.harness.setVisibility('hidden');
	browser.harness.setVisibility('visible');
	assert.equal(browser.harness.flushForYouCountTimer(), true);
	await waitForBrowserCondition(() => forYouCount(browser) === '3', 100);
	assert.equal(browser.requests.length, 2);
});

test('a list refresh that left before Mark all as read does not bring the count back', async (t) => {
	const browser = await openWithPool();
	t.after(() => browser.database.close());
	// Three stories arrive after the page loaded: it holds no copy of them.
	for (const n of [1, 2, 3]) {
		browser.database.prepare(`INSERT INTO items (id, feed_key, subject, html_content, message_id, received_at)
			VALUES (?, 'today-source', ?, '<p>Fresh</p>', ?, ?)`).run('fresh-' + n, 'Fresh ' + n, 'message-fresh-' + n, new Date(2026, 9, 14, n).toISOString());
	}
	browser.pool.ids = ['fresh-1', 'fresh-2', 'fresh-3'];
	browser.harness.flushForYouCountTimer();
	await waitForBrowserCondition(() => forYouCount(browser) === '3', 100);
	// Coming back to the tab refreshes All; that answer still says unread.
	browser.pool.holdList = true;
	browser.harness.setVisibility('hidden');
	browser.harness.setVisibility('visible');
	await waitForBrowserCondition(() => browser.pool.listHeld, 200);
	browser.harness.elements.get('mark-all-as-read-button')!.dispatch('click');
	await waitForBrowserCondition(() => String(browser.harness.elements.get('article-query-status')!.textContent).startsWith('Marked '), 2_000);
	assert.equal(browser.database.prepare("SELECT is_read FROM items WHERE id = 'fresh-1'").get()!.is_read, 1);
	await waitForBrowserCondition(() => forYouCount(browser) === '0', 100);
	browser.pool.releaseList();
	await flushBrowserTasks();
	assert.equal(forYouCount(browser), '0');
});

test('muting a source while the pool is loading still asks again', async (t) => {
	const browser = await openWithPool();
	t.after(() => browser.database.close());
	browser.pool.hold = true;
	browser.harness.flushForYouCountTimer();
	await waitForBrowserCondition(() => browser.requests.length === 1, 100);
	const oldAnswer = browser.pool.release;
	browser.pool.hold = false;
	browser.pool.ids = [];
	// Story 3 is open in All items.
	[...browser.harness.elements.values()].find((element) => element.dataset.preference === 'mute_source')!.dispatch('click');
	await waitForBrowserCondition(() => browser.harness.elements.get('reader-action-status')!.textContent === 'Source muted in For You.', 100);
	oldAnswer();
	await waitForBrowserCondition(() => forYouCount(browser) === '2', 100);
	assert.equal(browser.harness.flushForYouCountTimer(), true, 'the answer from before the mute is not taken as fresh');
	await waitForBrowserCondition(() => forYouCount(browser) === '0', 100);
	assert.equal(browser.requests.length, 2);
});
