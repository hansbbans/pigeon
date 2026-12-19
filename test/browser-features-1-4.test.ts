import * as assert from 'node:assert/strict';
import { test, type TestContext } from 'node:test';
import { generateApiToken } from '../src/api-auth';
import { handleBestLinks } from '../src/best-links';
import { handleDailyEdition } from '../src/daily-edition';
import { handleStoryRead } from '../src/followed-stories';
import { handleGreaderRequest } from '../src/greader';
import { handleNativeApiRequest } from '../src/native-api';
import { handleRecommendations } from '../src/recommendations';
import { handleWhatsNew } from '../src/whats-new';
import {
	createBrowserHarness, createDeferred, createElement, findListButtonByViewId, flushBrowserTasks, waitForBrowserCondition,
} from './helpers/browser-app-client-harness';
import { createSchemaDatabase } from './helpers/sqlite-d1';

type Element = ReturnType<typeof createElement>;
function control(container: Element, label: string) {
	const button = container.querySelectorAll('button').find(node => node.textContent === label);
	assert.ok(button, 'Missing ' + label + ' in ' + container.textContent);
	return button;
}
const unsafe = '<img src=x onerror=alert(1)>';
const articleTitle = 'Meridian Atlas X7 launch';
const news = 'Meridian confirmed pricing starts at $499 for the Atlas X7 developer kit.';
const initial = 'On Monday, Meridian announced the Atlas X7 processor for portable workstations.';
const url = 'https://example.org/a-study';

type RequestOverride = (path: string, method: string, next: () => Promise<Response>) => Response | Promise<Response> | undefined;

async function browser(t: TestContext, override?: RequestOverride, storedEntries = {}) {
	const { database, db } = createSchemaDatabase();
	const pending = new Set<Promise<Response>>();
	async function settle() {
		await flushBrowserTasks();
		while (pending.size) {
			await Promise.all([...pending]);
			await flushBrowserTasks();
		}
	}
	t.after(async () => {
		harness.elements.get('logout-button')!.dispatch('click');
		await settle();
		database.close();
	});
	const calls: { path: string; method: string; body: any }[] = [];
	const env = {
		DB: db, API_PASSWORD: 'browser-test', RECOMMENDATIONS: { getByName: () => ({ fetch(request: Request) {
			const path = new URL(request.url).pathname;
			if (path.includes('/edition')) return handleDailyEdition(request, env as never);
			if (path.includes('/stories')) return handleStoryRead(path, env as never);
			if (path.endsWith('/best-links')) return handleBestLinks(request, env as never);
			if (path.endsWith('/recommendations')) return handleRecommendations(request, env as never);
			return handleWhatsNew(request, env as never);
		} }) },
	};
	for (const [index, title, body] of [
		[1, articleTitle, initial], [2, articleTitle, initial], [3, articleTitle, initial + ' ' + news],
		[4, 'Long essay ' + unsafe, 'The full report'], [5, 'Dispatch from the ocean', 'Science at sea'],
	] as const) {
		const id = 'issue-' + index;
		database.prepare('INSERT INTO feeds (feed_key, display_name) VALUES (?, ?)').run(id, 'Journal ' + index);
		database.prepare(`INSERT INTO items (id, feed_key, subject, text_content, html_content, original_url, received_at, word_count, is_read)
			VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`).run(id, id, title, body,
			'<p>' + body + ' <a href="' + url + '">A useful study</a></p>', index === 4 ? null : url + '-' + index,
			new Date(Date.now() - (6 - index) * 3600000).toISOString(), index === 4 ? 4400 : 440, Number(index === 1));
	}
	database.prepare(`INSERT INTO engagement_events (id, event_key, item_id, event_type, occurred_at)
		VALUES ('open', 'open', 'issue-1', 'explicit_open', ?)`).run(new Date(Date.now() - 4.5 * 3600000).toISOString());
	const token = await generateApiToken(env.API_PASSWORD);
	const harness = await createBrowserHarness({
		storedAutoReadPolicy: 'manual', locationHref: 'https://pigeon.example/', storedEntries,
		fetchImpl: async (path, init) => {
			if (path === '/accounts/ClientLogin') return new Response('Auth=pigeon/' + token);
			calls.push({ path, method: init?.method || 'GET', body: typeof init?.body === 'string' ? JSON.parse(init.body) : init?.body?.get('i') });
			const next = async () => {
				const request = new Request('https://pigeon.example' + path, init as RequestInit);
				const result = path.startsWith('/api/') ? handleNativeApiRequest(request, env as never) : handleGreaderRequest(request, env as never);
				pending.add(result);
				try { return await result; } finally { pending.delete(result); }
			};
			return override?.(path, init?.method || 'GET', next) ?? next();
		},
	});
	const get = (id: string) => harness.elements.get(id)!;
	const list = get('articles-list'), reader = get('reader-copy');
	await get('login-form').dispatch('submit');
	await waitForBrowserCondition(() => get('reader-title').textContent === 'Dispatch from the ocean');
	await settle();
	const view = async (id: string) => {
		findListButtonByViewId(get('views-list'), id)!.dispatch('click');
		await settle();
		assert.doesNotMatch(list.textContent, /Could not load/);
	};
	return { settle, harness, get, view, list, reader, database, calls };
}

test('Daily Edition loads the selected budget, opens in the reader, tracks read state, saves a local issue and finishes', async t => {
	const { settle, harness, get, view, list, database, calls } = await browser(t);
	await view('edition');
	assert.ok(calls.some(c => c.path === '/api/v1/edition?budget=15'));
	assert.match(list.textContent, /The big story/);
	assert.match(list.textContent, /For later/);
	assert.match(list.textContent, /<img src=x onerror=alert\(1\)>/);
	assert.equal(list.querySelectorAll('img').length, 0);
	assert.ok(calls.some(c => c.path === '/api/v1/whats-new/batch' && c.body.itemIds.includes('issue-4')));
	control(list, '5 min').dispatch('click');
	await settle();
	assert.equal(harness.localStorageState.get('pigeon.browser.edition-budget'), '5');
	control(list, 'Refresh').dispatch('click');
	await settle();
	assert.ok(calls.some(c => c.path === '/api/v1/edition?budget=5&refresh=1'));
	const first = list.querySelectorAll('button').find(node => node.dataset.itemId)!;
	assert.equal(harness.dispatchKeydown('j'), true);
	await waitForBrowserCondition(() => get('reader-title').textContent === first.textContent);
	await get('mark-unread-button').dispatch('click');
	await waitForBrowserCondition(() => list.textContent.includes('1 of '));
	control(list, 'Save for Later').dispatch('click');
	await settle();
	assert.match(calls.find(c => c.path === '/api/v1/saved')?.body.content.html, /The full report/);
	assert.equal(database.prepare("SELECT COUNT(*) n FROM items WHERE extraction_state = 'done'").get()!.n, 1);
	control(list, 'Finish Edition').dispatch('click');
	await settle();
	assert.ok(database.prepare('SELECT completed_at FROM daily_editions WHERE budget_minutes = 5').get()!.completed_at);
	assert.equal(list.querySelectorAll('p').find(p => p.textContent === 'You’re caught up')!.hidden, false);
	assert.equal(harness.innerHtmlWrites.length, 0);
});

test('What’s New renders attributed passages and repeated coverage, ignoring late reader responses', async t => {
	const late = createDeferred<Response>();
	const { settle, list, reader } = await browser(t, path => path === '/api/v1/items/issue-5/whats-new' ? late.promise : undefined);
	list.querySelectorAll('button').find(button => button.dataset.itemId === '3')!.dispatch('click');
	await settle();
	assert.ok(reader.textContent.includes(news), reader.textContent);
	assert.match(reader.textContent, /Since you last read about this.*Journal 1/);
	assert.match(reader.textContent, /1 other article covered/);
	assert.equal(reader.querySelectorAll('details').length, 2);
	assert.equal(reader.querySelectorAll('a')[0].getAttribute('rel'), 'noopener noreferrer');
	late.resolve(Response.json({ hasPriorReading: true, baseline: { title: 'Wrong story' }, newDevelopments: [], repeatedCount: 1, repeatedItems: [] }));
	await settle();
	assert.doesNotMatch(reader.textContent, /Wrong story/);
});

test('For You asks for context using native IDs for ranked stories', async t => {
	const { view, list, database, calls } = await browser(t);
	database.exec("UPDATE items SET is_starred = 1 WHERE id = 'issue-3'");
	await view('for-you');
	assert.ok(calls.some(c => c.path === '/api/v1/whats-new/batch' && c.body.itemIds.includes('issue-3')));
	assert.match(list.textContent, /new since you read|Mostly repeated/);
});

test('Best Links opens a citation in Pigeon and persists its one-tap save across time frames', async t => {
	const { settle, get, list, view, calls } = await browser(t);
	await view('best-links');
	assert.ok(calls.some(c => c.path === '/api/v1/best-links?days=14&limit=30&minSources=2'));
	assert.match(list.textContent, /Recommended by 5 publications.*First linked by Journal 1/);
	const anchor = list.querySelectorAll('a')[0];
	assert.equal(anchor.getAttribute('href'), url);
	assert.equal(anchor.getAttribute('target'), '_blank');
	assert.equal(anchor.getAttribute('rel'), 'noopener noreferrer');
	control(list, 'Open Issue').dispatch('click');
	await waitForBrowserCondition(() => get('reader-title').textContent === articleTitle);
	const save = control(list, 'Save');
	save.dispatch('click');
	assert.equal(save.textContent, 'Saving...');
	await settle();
	assert.equal(save.textContent, 'Saved');
	assert.deepEqual(calls.find(c => c.path === '/api/v1/saved')?.body, { url });
	control(list, '7 days').dispatch('click');
	await settle();
	assert.match(list.textContent, /Saved/);
	assert.ok(calls.some(c => c.path === '/api/v1/best-links?days=7&limit=30&minSources=2'));
});

test('Best Links updates the replacement save button on failure and a successful retry', async t => {
	let response: ReturnType<typeof createDeferred<Response>>;
	const { settle, view, list, calls } = await browser(t, path => path === '/api/v1/saved' ? response.promise : undefined);
	await view('best-links');
	for (const [days, status] of [[7, 503], [30, 201]] as const) {
		response = createDeferred<Response>();
		const previous = control(list, 'Save');
		previous.dispatch('click');
		control(list, days + ' days').dispatch('click');
		await settle();
		const replacement = control(list, 'Saving...');
		assert.notEqual(replacement, previous);
		assert.equal(replacement.disabled, true);
		response.resolve(Response.json({}, { status }));
		await settle();
		assert.equal(replacement.textContent, status === 503 ? 'Save' : 'Saved');
		assert.equal(replacement.disabled, status === 201);
	}
	assert.equal(calls.filter(c => c.path === '/api/v1/saved').length, 2);
});

test('removing a Daily Edition link with referral parameters clears Saved in Best Links', async t => {
	const { settle, get, view, list, database } = await browser(t);
	database.prepare("UPDATE items SET original_url = ? WHERE id = 'issue-4'").run(url + '?ref=journal&utm_source=journal');
	await view('edition');
	control(list, 'Save for Later').dispatch('click');
	await settle();
	await view('best-links');
	assert.equal(control(list, 'Saved').disabled, true);
	await view('saved');
	get('remove-saved-button').dispatch('click');
	await settle();
	assert.equal(get('app-toast').textContent, 'Removed from Read It Later');
	await view('best-links');
	assert.equal(control(list, 'Save').disabled, false);
});

for (const originalURL of [null, url + '?utm_source=journal#section']) {
	test('removing a saved ' + (originalURL ? 'link' : 'local issue') + ' restores Save for Later in Daily Edition', async t => {
		const { settle, get, view, list, calls, database } = await browser(t);
		if (originalURL) database.prepare("UPDATE items SET original_url = ? WHERE id = 'issue-4'").run(originalURL);
		await view('edition');
		control(list, 'Save for Later').dispatch('click');
		await settle();
		const address = calls.find(c => c.path === '/api/v1/saved')?.body.url;
		if (originalURL) assert.equal(address, originalURL);
		else assert.match(address, /[?]article=4$/);
		assert.equal(control(list, 'Saved').disabled, true);
		await view('saved');
		assert.match(get('reader-title').textContent, /Long essay/);
		get('remove-saved-button').dispatch('click');
		await settle();
		assert.equal(get('app-toast').textContent, 'Removed from Read It Later');
		await view('edition');
		assert.equal(control(list, 'Save for Later').disabled, false);
	});
}

test('Pause waits for an in-flight Mark Caught Up and both changes reach the timeline', async t => {
	const release = createDeferred<void>();
	const { settle, view, list, calls, database } = await browser(t, (path, method, next) => {
		if (method === 'PATCH' && path.startsWith('/api/v1/stories/')) return release.promise.then(next);
	});
	await view('stories');
	control(list, '+ Follow Story').dispatch('click');
	const form = list.querySelectorAll('form')[0];
	form.querySelectorAll('input')[0].value = articleTitle;
	await form.dispatch('submit');
	await settle();
	control(list, articleTitle).dispatch('click');
	await settle();
	const patches = () => calls.filter(c => c.method === 'PATCH').map(c => c.body);
	control(list, 'Mark Caught Up').dispatch('click');
	await settle();
	control(list, 'Pause').dispatch('click');
	await settle();
	assert.deepEqual(patches(), [{ markViewed: true }]);
	release.resolve();
	await settle();
	assert.deepEqual(patches(), [{ markViewed: true }, { status: 'paused' }]);
	const story = database.prepare('SELECT status, last_viewed_at FROM followed_stories').get()!;
	assert.ok(story.last_viewed_at);
	assert.equal(story.status, 'paused');
	assert.match(list.textContent, /0 new updates · paused/);
	control(list, 'Resume');
});

test('a late Follow Story refreshes the list without replacing a newer draft', async t => {
	const release = createDeferred<void>();
	const { settle, view, list } = await browser(t, (path, method, next) => {
		if (path === '/api/v1/stories' && method === 'POST') return release.promise.then(next);
	});
	await view('stories');
	control(list, '+ Follow Story').dispatch('click');
	const first = list.querySelectorAll('form')[0];
	first.querySelectorAll('input')[0].value = articleTitle;
	const submission = first.dispatch('submit');
	await settle();
	control(list, '+ Follow Story').dispatch('click');
	const draft = list.querySelectorAll('form')[0];
	draft.querySelectorAll('input')[0].value = 'Ocean exploration';
	draft.querySelectorAll('input')[1].value = 'Science, ocean';
	draft.querySelectorAll('select')[0].value = 'weekly_edition';
	release.resolve();
	await submission;
	await settle();
	control(list, articleTitle);
	assert.ok(list.querySelectorAll('form')[0] === draft);
	assert.deepEqual(draft.querySelectorAll('input').map(input => input.value), ['Ocean exploration', 'Science, ocean']);
	assert.equal(draft.querySelectorAll('select')[0].value, 'weekly_edition');
	await draft.dispatch('submit');
	await settle();
	control(list, 'Ocean exploration');
	assert.equal(list.querySelectorAll('form').length, 0);
});

test('Follow Story uses the native seed, supports manual keywords, cadence, recaps, statuses and confirmed deletion', async t => {
	const { settle, get, list, view, reader, database, calls } = await browser(t);
	control(get('article-actions-menu'), 'Follow Story').dispatch('click');
	const seed = reader.querySelectorAll('form')[0];
	assert.equal(seed.querySelectorAll('input')[0].value, 'Dispatch from the ocean');
	seed.querySelectorAll('select')[0].value = 'weekly_edition';
	await seed.dispatch('submit');
	assert.deepEqual(calls.find(c => c.path === '/api/v1/stories')?.body,
		{ fromItemId: 'issue-5', title: 'Dispatch from the ocean', cadence: 'weekly_edition' });
	await view('stories');
	assert.match(list.textContent, /Weekly Edition/);
	control(list, '+ Follow Story').dispatch('click');
	const form = list.querySelectorAll('form')[0];
	form.querySelectorAll('input')[0].value = 'Processor ' + unsafe;
	form.querySelectorAll('input')[1].value = 'Meridian, Atlas X7';
	await form.dispatch('submit');
	await settle();
	assert.equal(list.querySelectorAll('img').length, 0);
	control(list, 'Processor ' + unsafe).dispatch('click');
	await settle();
	assert.match(list.textContent, /Story timeline.*origin/i);
	assert.doesNotMatch(list.textContent, /Journal 2/);
	control(list, 'Show 1 recap').dispatch('click');
	assert.match(list.textContent, /Journal 2/);
	const frequency = list.querySelectorAll('select')[0];
	frequency.value = 'release_only';
	await frequency.dispatch('change');
	for (const label of ['Mark Caught Up', 'Pause', 'Resume', 'Mark Resolved']) {
		control(list, label).dispatch('click');
		await settle();
	}
	const row = database.prepare("SELECT * FROM followed_stories WHERE title LIKE 'Processor%'").get()!;
	assert.equal(row.status, 'resolved');
	assert.equal(row.cadence, 'release_only');
	assert.ok(row.last_viewed_at);
	assert.deepEqual(JSON.parse(String(row.query_terms_json)), ['Meridian', 'Atlas X7']);
	control(list, 'Delete').dispatch('click');
	control(list, 'Confirm Delete').dispatch('click');
	await settle();
	assert.doesNotMatch(list.textContent, /Processor/);
	assert.equal(database.prepare('SELECT COUNT(*) n FROM followed_stories').get()!.n, 1);
});

test('unsafe link targets are inert and a stale edition cannot overwrite another view', async t => {
	const late = createDeferred<Response>();
	const { settle, view, list, calls } = await browser(t, path => {
		if (path.includes('/edition?')) return late.promise;
		if (path.includes('/best-links?')) return Response.json({ links: ['javascript:alert(1)', 'data:text/html,bad', 'https://u:p@bad.com']
			.map(url => ({ title: unsafe, url, domain: unsafe, firstLinkedBy: { source: unsafe }, citations: [] })) });
	}, { 'pigeon.browser.edition-budget': '30' });
	await view('edition');
	await view('best-links');
	late.resolve(Response.json({}));
	await settle();
	assert.ok(calls.some(c => c.path === '/api/v1/edition?budget=30'));
	assert.equal(list.querySelectorAll('a,img,script').length, 0);
	assert.match(list.textContent, /First linked by <img/);
});

test('a slow comparison sees the prior history before the click or automatic read is reported', async t => {
	const context = createDeferred<Response>();
	const { list, get, settle, calls } = await browser(t, path =>
		path === '/api/v1/items/issue-3/whats-new' ? context.promise : undefined);
	get('auto-read-select').value = 'opened';
	get('auto-read-select').dispatch('change');
	list.querySelectorAll('button').find(button => button.dataset.itemId === '3')!.dispatch('click');
	get('reader-frame').dispatch('load');
	const opened = () => calls.some(c => c.path === '/api/v1/engagement' && c.body.events.some((e: any) => e.itemId === '3'));
	await settle();
	assert.equal(get('reader-title').textContent, articleTitle);
	assert.equal(opened(), false);
	assert.equal(calls.some(c => c.path.endsWith('/edit-tag') && c.body === '3'), false);
	context.resolve(Response.json({ hasPriorReading: false }));
	await settle();
	assert.equal(opened(), true);
	assert.ok(calls.some(c => c.path.endsWith('/edit-tag') && c.body === '3'));
});
