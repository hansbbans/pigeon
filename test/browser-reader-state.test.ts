import * as assert from 'node:assert/strict';
import { test } from 'node:test';
import { createBrowserReaderState } from '../src/browser-reader-state';
import { createStatefulArticleBrowser, flushBrowserTasks, waitForBrowserCondition } from './helpers/browser-app-client-harness';

const article = '37de4077-95d9-47c8-b762-f81aef6e057c';
const key = 'position:' + article;
const row = (key: string, value: string | number | boolean, revision: number) => ({ key, value, revision });
const preferences = { theme: 'app', font: 'system', fontSize: 18, lineHeight: 1.6, width: 720, margins: 24,
	density: 'comfortable', imagePolicy: 'ask', shortcuts: { next: 'j', previous: 'k', read: 'm', star: 's' } };
const readingTools = {
	readPreferences: () => ({ ...preferences }), savePreferences: (next: unknown) => next,
	frameCSS: () => '', frameTheme: () => 'light',
	async applyImagePolicy(html: string) { return { html, images: [], blockedCount: 0 }; },
};
function seed(db: import('node:sqlite').DatabaseSync) {
	db.exec('PRAGMA foreign_keys = OFF');
	db.prepare("UPDATE items SET id = ? WHERE id = 'today-3'").run(article);
	db.exec('PRAGMA foreign_keys = ON');
}

function fixture() {
	const data = new Map<string, string>();
	const storage = { getItem: (key: string) => data.get(key) ?? null, setItem: (key: string, value: string) => { data.set(key, value); } };
	const sent: any[] = [];
	const applied: Record<string, unknown> = {};
	let online = true;
	let active = true;
	let answer: (edits: any[]) => any = () => ({ cursor: 0, changes: [], missing: [], current: [], hasMore: false });
	const open = (account = 'one') => createBrowserReaderState({
		account, storage, active: () => active, online: () => online,
		async exchange(request) { sent.push(request); return answer(request.edits); },
		apply(changes) { Object.assign(applied, changes); },
	});
	return { open, sent, applied, data, stop() { active = false; }, offline() { online = false; }, connect() { online = true; },
		respond(fn: typeof answer) { answer = fn; } };
}

test('web queues offline, reopens per account, and an old Worker or partial response cannot lose edits', async () => {
	const f = fixture();
	f.offline();
	const a = f.open();
	a.edit('theme', 'dark');
	a.edit(key, 0.77);
	a.edit(key, 0.51);
	await a.sync();
	assert.equal(f.sent.length, 0);
	const b = f.open();
	assert.equal(b.value(key), 0.51);
	assert.equal(f.open('two').value(key), undefined);
	f.connect();
	f.respond(() => { throw new Error('404'); });
	await b.sync();
	f.respond(() => ({ cursor: 999, changes: [], current: [], missing: [], hasMore: false }));
	await b.sync();
	const c = f.open();
	f.respond(() => ({ cursor: 2, changes: [], current: [row('theme', 'dark', 1), row(key, 0.51, 2)], missing: [], hasMore: false }));
	await c.sync();
	assert.deepEqual(f.sent[2], { cursor: 0, edits: [
		{ key: 'theme', value: 'dark', baseRevision: 0 }, { key, value: 0.51, baseRevision: 0 },
	] });
	await c.sync();
	assert.deepEqual(f.sent[3], { cursor: 2, edits: [] });
});

test('web accepts a conflict, preserves a newer edit made in flight and merges other devices without echoing them', async () => {
	const f = fixture();
	const store = f.open();
	store.edit(key, 0.8);
	store.edit('theme', 'dark');
	f.respond(() => {
		store.edit(key, 0.42);
		f.respond(() => ({ changes: [row(key, 0.42, 12)], current: [row(key, 0.42, 12)], missing: [], cursor: 12, hasMore: false }));
		return { changes: [row('showReadingTime', false, 7)], cursor: 7, hasMore: true, missing: [],
			current: [row('theme', 'sepia', 8), row(key, 0.8, 11)] };
	});
	await store.sync();
	assert.deepEqual(f.sent[1], { cursor: 7, edits: [{ key, value: 0.42, baseRevision: 11 }] });
	assert.equal(f.applied.theme, 'sepia');
	assert.equal(f.applied.showReadingTime, false);
	assert.equal(f.open().value(key), 0.42);
	assert.equal(f.sent.length, 2);
});

test('web ignores late session replies and never imports one account into another', async () => {
	const f = fixture();
	const store = f.open();
	f.respond(() => { f.stop(); return { changes: [row('width', 900, 1)], current: [], missing: [], cursor: 1, hasMore: false }; });
	await store.sync();
	assert.deepEqual(f.applied, {});
	assert.equal(f.data.size, 0);
});

test('a lost reply followed by another page turn replays the first write before advancing its base', async () => {
	const f = fixture();
	const first = f.open();
	first.edit(key, 0.3);
	f.respond(() => { throw new Error('Committed, reply lost'); });
	await first.sync();
	first.edit(key, 0.4);
	const next = f.open();
	f.respond(() => {
		f.respond(() => ({ changes: [], current: [row(key, 0.4, 2)], cursor: 2, missing: [], hasMore: false }));
		return { changes: [row(key, 0.3, 1)], current: [row(key, 0.3, 1)], cursor: 1, missing: [], hasMore: false };
	});
	await next.sync();
	assert.deepEqual(f.sent.map(request => request.edits[0]), [
		{ key, value: 0.3, baseRevision: 0 }, { key, value: 0.3, baseRevision: 0 },
		{ key, value: 0.4, baseRevision: 1 },
	]);
	assert.equal(next.value(key), 0.4);
});

test('the web reader uses the UUID, restores once, ignores restoration and sends only explicit preferences', async t => {
	const requests: any[] = [];
	const { database, harness } = await createStatefulArticleBrowser({
		readingTools, seed,
		frameHeight: 1000, viewportHeight: 200,
		fetchOverride: async (path, init, next) => {
			if (path !== '/api/v1/reader-state') return next();
			const body = JSON.parse(String(init.body));
			requests.push(body);
			const changes = body.cursor ? [] : [row(key, 0.5, 3), row('width', 560, 4), row('showReadingTime', false, 5)];
			return Response.json({ changes, current: body.edits.map((e: any, i: number) => row(e.key, e.value, 6 + i)),
				cursor: 5, hasMore: false, missing: [] });
		},
	});
	t.after(async () => { await flushBrowserTasks(); harness.elements.get('logout-button')!.dispatch('click'); database.close(); });
	await waitForBrowserCondition(() => harness.getReaderFrameScrollTop() === 400, 100);
	assert.equal(harness.elements.get('reading-width')!.value, '560');
	assert.equal((harness.elements.get('show-reading-time') as any).checked, false);
	assert.deepEqual(requests[0], { cursor: 0, edits: [] });
	harness.dispatchReaderFrameScroll(400);
	harness.elements.get('refresh-view-button')!.dispatch('click');
	await flushBrowserTasks();
	assert.equal(requests.flatMap(request => request.edits).length, 0);
	harness.dispatchReaderFrameScroll(200);
	harness.elements.get('reading-theme')!.value = 'sepia';
	harness.elements.get('reading-settings-form')!.dispatch('submit');
	harness.elements.get('refresh-view-button')!.dispatch('click');
	await waitForBrowserCondition(() => requests.some(r => r.edits.length > 0), 100);
	assert.deepEqual(requests.flatMap(request => request.edits), [
		{ key, value: 0.25, baseRevision: 3 }, { key: 'theme', value: 'sepia', baseRevision: 0 },
	]);
});

test('restoring across the progress threshold leaves an unread story alone until the reader moves', async t => {
	const { database, harness, mutations } = await createStatefulArticleBrowser({
		readingTools, seed, frameHeight: 1000, viewportHeight: 200, policy: 'progress',
		fetchOverride: async (path, _init, next) => path === '/api/v1/reader-state'
			? Response.json({ changes: [row(key, 0.8, 3)], current: [], cursor: 3, hasMore: false, missing: [] })
			: next(),
	});
	t.after(async () => { await flushBrowserTasks(); harness.elements.get('logout-button')!.dispatch('click'); database.close(); });
	await waitForBrowserCondition(() => harness.getReaderFrameScrollTop() === 640, 100);
	harness.dispatchReaderFrameScroll(640);
	await flushBrowserTasks();
	assert.deepEqual(mutations, []);
	harness.dispatchReaderFrameScroll(690);
	await waitForBrowserCondition(() => mutations.length === 1, 100);
	assert.equal(mutations[0].itemId, '3');
});
