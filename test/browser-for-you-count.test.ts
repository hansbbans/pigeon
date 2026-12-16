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
function poolEntry(database: DatabaseSync, n: number) {
	const row = database.prepare('SELECT rowid, is_read, received_at FROM items WHERE id = ?').get('today-' + n) as
		{ rowid: number; is_read: number; received_at: string };
	return {
		readerId: 'tag:google.com,2005:reader/item/' + row.rowid.toString(16).padStart(16, '0'),
		id: 'today-' + n, feedKey: 'today-source', source: 'Today source', title: 'Story ' + n, author: 'Writer',
		receivedAt: row.received_at, contentVersion: '0', isRead: row.is_read === 1, isStarred: false,
		score: 50, explanation: 'Matches your interests', matchedTopics: ['reading'],
	};
}

async function openWithPool(options?: { readIds?: number[]; now?: () => number }) {
	const requests: string[] = [];
	let db!: DatabaseSync;
	const browser = await createStatefulArticleBrowser({
		policy: 'manual',
		now: options?.now,
		seed: (database) => {
			db = database;
			for (const n of options?.readIds ?? []) database.prepare('UPDATE items SET is_read = 1 WHERE id = ?').run('today-' + n);
		},
		fetchOverride: async (input, _init, next) => {
			if (!input.startsWith('/api/v1/recommendations?')) return next();
			requests.push(input);
			const items = [1, 2, 3].map((n) => poolEntry(db, n));
			return Response.json({ generatedAt: '2026-10-12T12:00:00Z', view: 'for-you', content: 'none', continuation: null, totalCount: items.length, items });
		},
	});
	return { ...browser, requests };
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
	// Read on another device: this browser does not know yet.
	browser.database.exec("UPDATE items SET is_read = 1 WHERE id = 'today-1'");
	now += 5 * 60 * 1000;
	browser.harness.setVisibility('hidden');
	browser.harness.setVisibility('visible');
	browser.harness.flushForYouCountTimer();
	await flushBrowserTasks();
	assert.equal(browser.requests.length, 1, 'back after 5 minutes: the pool is still fresh');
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
