import * as assert from 'node:assert/strict';
import { test } from 'node:test';

import { generateApiToken, requireApiAuth } from '../src/api-auth';
import app from '../src/index';
import type { Env } from '../src/types';
import { WEB_SESSION_COOKIE, WEB_SESSION_TTL_SECONDS, issueWebSessionToken, verifyWebSessionToken } from '../src/web-session';

const PASSWORD = 'web-session-password';
const BASE_URL = 'https://pigeon.example';
const env = { API_PASSWORD: PASSWORD } as unknown as Env;

function login(fields: Record<string, string>): Request {
	const body = new FormData();
	for (const [key, value] of Object.entries(fields)) body.set(key, value);
	return new Request(`${BASE_URL}/app/session/login`, { method: 'POST', body });
}

function cookieFrom(response: Response): string | null {
	const header = response.headers.get('Set-Cookie');
	return header?.match(new RegExp(`^${WEB_SESSION_COOKIE}=([^;]*)`))?.[1] ?? null;
}

const CLIENT = { 'X-Pigeon-Client': 'pigeon-web/1' };

function withCookie(path: string, value: string, method = 'POST'): Request {
	return new Request(`${BASE_URL}${path}`, { method, headers: { ...CLIENT, Cookie: `other=1; ${WEB_SESSION_COOKIE}=${value}` } });
}

function apiRequest(token: string): Request {
	return new Request(`${BASE_URL}/feeds/subscribe`, { headers: { Authorization: `GoogleLogin auth=pigeon/${token}` } });
}

test('a web session token authenticates the API until it expires', async () => {
	const now = Date.UTC(2026, 10, 29);
	const token = await issueWebSessionToken(PASSWORD, now);
	assert.match(token, /^ws1\.\d+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/);
	assert.equal(await verifyWebSessionToken(token, PASSWORD, now), true);
	assert.equal(await verifyWebSessionToken(token, PASSWORD, now + (WEB_SESSION_TTL_SECONDS - 1) * 1000), true);
	assert.equal(await verifyWebSessionToken(token, PASSWORD, now + WEB_SESSION_TTL_SECONDS * 1000), false);
	assert.equal(await requireApiAuth(apiRequest(await issueWebSessionToken(PASSWORD)), PASSWORD), null);
});

test('a web session token is rejected after a password change or any edit', async () => {
	const token = await issueWebSessionToken(PASSWORD);
	assert.equal((await requireApiAuth(apiRequest(token), 'new-password'))?.status, 401);
	const [version, expiry, nonce, signature] = token.split('.');
	const forged = [
		`${version}.${Number(expiry) + 86_400}.${nonce}.${signature}`,
		`${version}.${expiry}.${nonce}x.${signature}`,
		`${version}.${expiry}.${nonce}.${signature.slice(0, -2)}`,
		`ws2.${expiry}.${nonce}.${signature}`,
		`${version}.${expiry}.${nonce}`,
		`${version}.-1.${nonce}.${signature}`,
		`${version}.1e12.${nonce}.${signature}`,
		'ws1....',
	];
	for (const candidate of forged) {
		assert.equal((await requireApiAuth(apiRequest(candidate), PASSWORD))?.status, 401, candidate);
	}
	assert.equal((await requireApiAuth(apiRequest(token), ''))?.status, 401);
});

test('the permanent API token keeps working next to web session tokens', async () => {
	assert.equal(await requireApiAuth(apiRequest(await generateApiToken(PASSWORD)), PASSWORD), null);
});

test('web sign-in returns an expiring token and the stable account hash', async () => {
	const response = await app.fetch(login({ Passwd: PASSWORD }), env);
	assert.equal(response.status, 200);
	assert.equal(response.headers.get('Cache-Control'), 'no-store');
	const body = await response.json() as { token: string; accountHash: string; expiresAt: string };
	assert.equal(await verifyWebSessionToken(body.token, PASSWORD), true);
	assert.notEqual(body.token, await generateApiToken(PASSWORD));
	// The same value the web app derived from the permanent token, so its offline library,
	// reading positions and notification settings carry over.
	assert.equal(body.accountHash, await generateApiToken(await generateApiToken(PASSWORD)));
	assert.equal(new Date(body.expiresAt).toISOString(), body.expiresAt);
	// Without "keep me signed in", a cookie left by an earlier remembered sign-in is cleared.
	assert.match(response.headers.get('Set-Cookie') ?? '', new RegExp(`^${WEB_SESSION_COOKIE}=;.*Max-Age=0`));
});

test('"keep me signed in" sets an HttpOnly cookie scoped to the session routes', async () => {
	const response = await app.fetch(login({ Passwd: PASSWORD, remember: '1' }), env);
	assert.equal(response.status, 200);
	const header = response.headers.get('Set-Cookie') ?? '';
	const attributes = header.split(';').map((part) => part.trim()).slice(1);
	assert.deepEqual(attributes.sort(), ['HttpOnly', `Max-Age=${WEB_SESSION_TTL_SECONDS}`, 'Path=/app/session', 'SameSite=Strict', 'Secure'].sort());
	const body = await response.json() as { token: string };
	assert.equal(cookieFrom(response), body.token);
});

test('web sign-in rejects a wrong, missing or unset password and unreadable bodies', async () => {
	for (const request of [
		login({ Passwd: 'wrong' }),
		login({}),
		new Request(`${BASE_URL}/app/session/login`, { method: 'POST', headers: { 'Content-Type': 'multipart/form-data; boundary=x' }, body: 'garbage' }),
	]) {
		const response = await app.fetch(request, env);
		assert.equal(response.status, 401);
		assert.equal(response.headers.get('Set-Cookie'), null);
	}
	const unset = await app.fetch(login({ Passwd: '' }), { API_PASSWORD: '' } as unknown as Env);
	assert.equal(unset.status, 401);
	assert.equal((await app.fetch(new Request(`${BASE_URL}/app/session/login`), env)).status, 405);
});

test('restore trades a valid cookie for a fresh token and rolls the cookie forward', async () => {
	const earlier = await issueWebSessionToken(PASSWORD, Date.now() - 20 * 86_400_000);
	const response = await app.fetch(withCookie('/app/session/restore', earlier), env);
	assert.equal(response.status, 200);
	assert.equal(response.headers.get('Cache-Control'), 'no-store');
	const body = await response.json() as { token: string; accountHash: string; expiresAt: string };
	assert.equal(await verifyWebSessionToken(body.token, PASSWORD), true);
	assert.equal(body.accountHash, await generateApiToken(await generateApiToken(PASSWORD)));
	assert.equal(cookieFrom(response), body.token);
	assert.ok(Date.parse(body.expiresAt) > Date.now() + (WEB_SESSION_TTL_SECONDS - 60) * 1000);
	assert.equal((await app.fetch(new Request(`${BASE_URL}/app/session/restore`, { method: 'GET' }), env)).status, 405);
});

test('restore refuses expired, forged, missing or permanent-token cookies and clears them', async () => {
	const expired = await issueWebSessionToken(PASSWORD, Date.now() - (WEB_SESSION_TTL_SECONDS + 1) * 1000);
	for (const value of [expired, 'ws1.9999999999.abc.def', await generateApiToken(PASSWORD), '']) {
		const response = await app.fetch(withCookie('/app/session/restore', value), env);
		assert.equal(response.status, 401, value);
		assert.match(response.headers.get('Set-Cookie') ?? '', new RegExp(`^${WEB_SESSION_COOKIE}=;.*Max-Age=0`));
	}
	const none = await app.fetch(new Request(`${BASE_URL}/app/session/restore`, { method: 'POST', headers: CLIENT }), env);
	assert.equal(none.status, 401);
	const other = await app.fetch(new Request(`${BASE_URL}/app/session/restore`, { method: 'POST', headers: { ...CLIENT, Cookie: 'other=1' } }), env);
	assert.equal(other.status, 401);
});

test('restore and sign-out refuse requests without the web client header', async () => {
	// A cross-site form can send neither a custom header nor (SameSite=Strict) the cookie.
	const token = await issueWebSessionToken(PASSWORD);
	for (const path of ['/app/session/restore', '/app/session/logout']) {
		const response = await app.fetch(new Request(`${BASE_URL}${path}`, { method: 'POST', headers: { Cookie: `${WEB_SESSION_COOKIE}=${token}` } }), env);
		assert.equal(response.status, 403, path);
		assert.equal(response.headers.get('Set-Cookie'), null, path);
	}
});

test('sign-out clears the cookie', async () => {
	const response = await app.fetch(withCookie('/app/session/logout', await issueWebSessionToken(PASSWORD)), env);
	assert.equal(response.status, 204);
	const header = response.headers.get('Set-Cookie') ?? '';
	assert.match(header, new RegExp(`^${WEB_SESSION_COOKIE}=;`));
	assert.match(header, /Max-Age=0/);
	assert.match(header, /Path=\/app\/session/);
	assert.equal((await app.fetch(new Request(`${BASE_URL}/app/session/logout`), env)).status, 405);
});

test('the GReader token endpoint never hands a web session the permanent token', async () => {
	const permanent = await generateApiToken(PASSWORD);
	const web = await issueWebSessionToken(PASSWORD);
	const ask = (token: string) => app.fetch(new Request(`${BASE_URL}/reader/api/0/token`, {
		headers: { Authorization: `GoogleLogin auth=pigeon/${token}` },
	}), env);
	assert.equal(await (await ask(web)).text(), web);
	// Reeder and other GReader clients sign in with the permanent token and still get it back.
	assert.equal(await (await ask(permanent)).text(), permanent);
});
