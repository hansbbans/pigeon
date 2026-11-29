import * as assert from 'node:assert/strict';
import { test } from 'node:test';
import { AUTH_STORAGE_KEY } from '../src/browser-app-client';
import { createBrowserHarness, createDeferred, flushBrowserTasks, waitForBrowserCondition } from './helpers/browser-app-client-harness';

const ACCOUNT_STORAGE_KEY = 'pigeon.browser.auth.account';
type Call = { method: string; input: string; auth?: string; remember?: string | null };

function sessionBody(token: string, accountHash = 'account-hash') {
	return Response.json({ token, accountHash, expiresAt: '2026-12-29T00:00:00.000Z' });
}

function emptyLibrary(input: string): Response | null {
	if (input === '/reader/api/0/subscription/list') return Response.json({ subscriptions: [] });
	if (input === '/reader/api/0/tag/list') return Response.json({ tags: [] });
	if (input === '/reader/api/0/unread-count') return Response.json({ unreadcounts: [] });
	if (input.startsWith('/reader/api/0/stream/') || input.startsWith('/api/v1/')) return Response.json({ items: [], itemRefs: [] });
	return null;
}

function recorder(handle: (call: Call) => Response | Promise<Response> | null) {
	const calls: Call[] = [];
	const fetchImpl = async (input: string, init?: { method?: string; body?: FormData; headers?: Record<string, string> }) => {
		const call: Call = { method: init?.method ?? 'GET', input, auth: init?.headers?.Authorization, remember: init?.body?.get('remember') as string | null };
		calls.push(call);
		return (await handle(call)) ?? emptyLibrary(input) ?? new Response('Not found', { status: 404 });
	};
	return { calls, fetchImpl };
}

function isSignedIn(elements: Map<string, { classList: { contains(name: string): boolean } }>) {
	return elements.get('reader-shell')!.classList.contains('hidden') === false && elements.get('login-screen')!.classList.contains('hidden');
}

test('a tab without a token signs in from the remembered cookie', async () => {
	const { calls, fetchImpl } = recorder(({ input, method }) => input === '/app/session/restore' && method === 'POST' ? sessionBody('ws1.restored', 'acct') : null);
	const { elements, storage } = await createBrowserHarness({ sessionRoutes: 'native', fetchImpl });
	await waitForBrowserCondition(() => isSignedIn(elements));
	await flushBrowserTasks();

	assert.equal(storage.get(AUTH_STORAGE_KEY), 'ws1.restored');
	assert.equal(storage.get(ACCOUNT_STORAGE_KEY), 'acct');
	assert.equal(calls[0].input, '/app/session/restore');
	const apiCalls = calls.filter((call) => call.input.startsWith('/reader/') || call.input.startsWith('/api/'));
	assert.ok(apiCalls.length > 0);
	assert.ok(apiCalls.every((call) => call.auth === 'GoogleLogin auth=pigeon/ws1.restored'));
});

test('without a remembered cookie the login screen stays, with no error', async () => {
	for (const answer of [() => new Response('Unauthorized', { status: 401 }), () => { throw new Error('network down'); }]) {
		const { calls, fetchImpl } = recorder(({ input }) => input === '/app/session/restore' ? answer() : null);
		const { elements, storage } = await createBrowserHarness({ sessionRoutes: 'native', fetchImpl });
		await flushBrowserTasks();
		assert.deepEqual(calls.map((call) => `${call.method} ${call.input}`), ['POST /app/session/restore']);
		assert.equal(isSignedIn(elements), false);
		assert.equal(elements.get('login-error')!.textContent, '');
		assert.equal(storage.has(AUTH_STORAGE_KEY), false);
	}
});

test('an expired tab token falls back to the remembered cookie', async () => {
	const { calls, fetchImpl } = recorder(({ input }) => {
		if (input === '/app/session') return new Response('Unauthorized', { status: 401 });
		if (input === '/app/session/restore') return sessionBody('ws1.fresh');
		return null;
	});
	const { elements, storage } = await createBrowserHarness({ sessionRoutes: 'native', storedToken: 'ws1.expired', fetchImpl });
	await waitForBrowserCondition(() => isSignedIn(elements));
	assert.deepEqual(calls.slice(0, 2).map((call) => `${call.method} ${call.input}`), ['GET /app/session', 'POST /app/session/restore']);
	assert.equal(storage.get(AUTH_STORAGE_KEY), 'ws1.fresh');
});

test('sign-in sends the "keep me signed in" choice and keeps the account hash', async () => {
	for (const remember of [true, false]) {
		const { calls, fetchImpl } = recorder(({ input }) => {
			if (input === '/app/session/restore') return new Response('Unauthorized', { status: 401 });
			if (input === '/app/session/login') return sessionBody('ws1.login', 'acct-login');
			return null;
		});
		const { elements, storage } = await createBrowserHarness({ sessionRoutes: 'native', fetchImpl });
		await flushBrowserTasks();
		(elements.get('remember-input') as unknown as { checked: boolean }).checked = remember;
		await elements.get('login-form')!.dispatch('submit');
		await waitForBrowserCondition(() => isSignedIn(elements));
		const login = calls.find((call) => call.input === '/app/session/login')!;
		assert.equal(login.method, 'POST');
		assert.equal(login.remember, remember ? '1' : '0');
		assert.equal(storage.get(AUTH_STORAGE_KEY), 'ws1.login');
		assert.equal(storage.get(ACCOUNT_STORAGE_KEY), 'acct-login');
	}
});

test('a wrong password shows the error and stores nothing', async () => {
	const { fetchImpl } = recorder(({ input }) => input.startsWith('/app/session/') ? new Response('Incorrect password', { status: 401 }) : null);
	const { elements, storage } = await createBrowserHarness({ sessionRoutes: 'native', fetchImpl });
	await flushBrowserTasks();
	await elements.get('login-form')!.dispatch('submit');
	assert.equal(elements.get('login-error')!.textContent, 'Incorrect password.');
	assert.equal(storage.has(AUTH_STORAGE_KEY), false);
});

test('a restore that answers after a manual sign-in is ignored', async () => {
	const restore = createDeferred<Response>();
	const { fetchImpl } = recorder(({ input }) => {
		if (input === '/app/session/restore') return restore.promise;
		if (input === '/app/session/login') return sessionBody('ws1.manual');
		return null;
	});
	const { elements, storage } = await createBrowserHarness({ sessionRoutes: 'native', fetchImpl });
	await elements.get('login-form')!.dispatch('submit');
	await waitForBrowserCondition(() => isSignedIn(elements));
	restore.resolve(sessionBody('ws1.late'));
	await flushBrowserTasks();
	assert.equal(storage.get(AUTH_STORAGE_KEY), 'ws1.manual');

	const failing = createDeferred<Response>();
	const second = recorder(({ input }) => {
		if (input === '/app/session/restore') return failing.promise;
		if (input === '/app/session/login') return sessionBody('ws1.manual');
		return null;
	});
	const harness = await createBrowserHarness({ sessionRoutes: 'native', fetchImpl: second.fetchImpl });
	await harness.elements.get('login-form')!.dispatch('submit');
	await waitForBrowserCondition(() => isSignedIn(harness.elements));
	failing.resolve(new Response('Unauthorized', { status: 401 }));
	await flushBrowserTasks();
	assert.equal(isSignedIn(harness.elements), true);
});

test('sign-out and "Clear saved session" forget the remembered cookie', async () => {
	for (const button of ['logout-button', 'clear-session-button']) {
		const { calls, fetchImpl } = recorder(({ input }) => {
			if (input === '/app/session/restore') return sessionBody('ws1.restored');
			if (input === '/app/session/logout') return new Response(null, { status: 204 });
			return null;
		});
		const { elements, storage } = await createBrowserHarness({ sessionRoutes: 'native', fetchImpl });
		await waitForBrowserCondition(() => isSignedIn(elements));
		await elements.get(button)!.dispatch('click');
		await flushBrowserTasks();
		assert.ok(calls.some((call) => call.method === 'POST' && call.input === '/app/session/logout'), button);
		assert.equal(storage.has(AUTH_STORAGE_KEY), false);
		assert.equal(storage.has(ACCOUNT_STORAGE_KEY), false);
		assert.equal(isSignedIn(elements), false);
	}
});

test('a "session expired" sign-out keeps the cookie so the next visit can restore', async () => {
	const { calls, fetchImpl } = recorder(({ input }) => {
		if (input === '/app/session/restore') return sessionBody('ws1.restored');
		if (input === '/reader/api/0/subscription/list') return new Response('Unauthorized', { status: 401 });
		return null;
	});
	const { elements } = await createBrowserHarness({ sessionRoutes: 'native', fetchImpl });
	await waitForBrowserCondition(() => elements.get('login-error')!.textContent === 'Session expired.');
	assert.equal(calls.some((call) => call.input === '/app/session/logout'), false);
});

test('local data is keyed by the server account hash, not the rotating session token', async () => {
	const offlineHashes: string[] = [];
	const offlineTools = {
		accountHash: async (token: string) => `token-hash:${token}`,
		hasAccount: async (hash: string) => { offlineHashes.push(hash); return false; },
		create: async () => { throw new Error('not opened'); },
	};
	const { fetchImpl } = recorder(({ input }) => input === '/app/session/restore' ? sessionBody('ws1.restored', 'stable-account') : null);
	const { elements } = await createBrowserHarness({ sessionRoutes: 'native', offlineTools, fetchImpl });
	await waitForBrowserCondition(() => isSignedIn(elements));
	await waitForBrowserCondition(() => offlineHashes.length > 0);
	assert.deepEqual(offlineHashes, ['stable-account']);
});
