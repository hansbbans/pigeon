/**
 * Web app sessions. Signing in from the web app returns a signed, expiring token instead of the
 * permanent API token (SHA-256 of the password), so the page's JavaScript never holds a credential
 * that works forever. "Keep me signed in" also stores the token in an HttpOnly cookie that only the
 * `/app/session` routes see: it is traded for a fresh token on the next visit and never
 * authenticates the API itself, so it needs no CSRF defence there.
 *
 * Tokens are `ws1.<expiry seconds>.<nonce>.<HMAC-SHA256>`, keyed by `API_PASSWORD`: no storage,
 * and changing the password signs every web session out.
 */
import { constantTimeEqual, methodError, sha256Hex } from './shared';

export const WEB_SESSION_COOKIE = '__Secure-pigeon-session';
export const WEB_SESSION_TTL_SECONDS = 30 * 24 * 60 * 60;
const COOKIE_PATH = '/app/session';
const TOKEN_VERSION = 'ws1';
const SIGNING_CONTEXT = 'pigeon-web-session';
const textEncoder = new TextEncoder();

export function isWebSessionToken(token: string): boolean {
	return token.startsWith(`${TOKEN_VERSION}.`);
}

export async function issueWebSessionToken(password: string, now = Date.now()): Promise<string> {
	return (await createWebSession(password, now)).token;
}

async function createWebSession(password: string, now: number): Promise<{ token: string; expiresAt: string }> {
	const expiry = Math.floor(now / 1000) + WEB_SESSION_TTL_SECONDS;
	const nonce = base64Url(crypto.getRandomValues(new Uint8Array(16)));
	const payload = `${TOKEN_VERSION}.${expiry}.${nonce}`;
	return { token: `${payload}.${await sign(password, payload)}`, expiresAt: new Date(expiry * 1000).toISOString() };
}

export async function verifyWebSessionToken(token: string, password: string, now = Date.now()): Promise<boolean> {
	if (!password) return false;
	const parts = token.split('.');
	if (parts.length !== 4 || parts[0] !== TOKEN_VERSION || !/^\d{1,12}$/.test(parts[1])) return false;
	if (Number(parts[1]) * 1000 <= now) return false;
	const payload = parts.slice(0, 3).join('.');
	return constantTimeEqual(parts[3], await sign(password, payload));
}

/** SHA-256 of the permanent token: the account identity the web app keys its local data by. */
async function webAccountHash(password: string): Promise<string> {
	return sha256Hex(await sha256Hex(password));
}

export async function handleWebSessionRequest(request: Request, env: { API_PASSWORD: string }, path: string): Promise<Response> {
	if (request.method !== 'POST') return methodError('POST');
	if (path === '/app/session/login') return login(request, env.API_PASSWORD);
	// Only the web app's own scripts may restore or forget a session: a cross-site form cannot set
	// a custom header, so it can neither sign the browser out nor probe the cookie.
	if (!request.headers.get('X-Pigeon-Client')) return new Response('Forbidden', { status: 403, headers: noStore() });
	if (path === '/app/session/restore') return restore(request, env.API_PASSWORD);
	if (path === '/app/session/logout') return new Response(null, { status: 204, headers: noStore(clearCookie()) });
	return new Response('Not found', { status: 404 });
}

async function login(request: Request, password: string): Promise<Response> {
	// Unauthenticated: a body that cannot be parsed must end in a 401, never an exception.
	let form: FormData | null = null;
	try {
		form = await request.formData();
	} catch {
		form = null;
	}
	const attempt = form?.get('Passwd');
	if (!password || typeof attempt !== 'string' || !attempt || !constantTimeEqual(attempt, password)) {
		return new Response('Incorrect password', { status: 401, headers: noStore() });
	}
	return sessionResponse(password, form?.get('remember') === '1');
}

async function restore(request: Request, password: string): Promise<Response> {
	const token = readCookie(request.headers.get('Cookie'), WEB_SESSION_COOKIE);
	if (!token || !(await verifyWebSessionToken(token, password))) {
		return new Response('Unauthorized', { status: 401, headers: noStore(token === null ? undefined : clearCookie()) });
	}
	// Each visit rolls the 30 days forward, so a device in regular use stays signed in.
	return sessionResponse(password, true);
}

async function sessionResponse(password: string, remember: boolean): Promise<Response> {
	const { token, expiresAt } = await createWebSession(password, Date.now());
	const body = { token, accountHash: await webAccountHash(password), expiresAt };
	// Signing in without "keep me signed in" also drops a cookie an earlier sign-in left.
	return Response.json(body, { headers: noStore(remember ? sessionCookie(token) : clearCookie()) });
}

function noStore(cookie?: string): Headers {
	const headers = new Headers({ 'Cache-Control': 'no-store' });
	if (cookie) headers.set('Set-Cookie', cookie);
	return headers;
}

function sessionCookie(token: string): string {
	return `${WEB_SESSION_COOKIE}=${token}; Max-Age=${WEB_SESSION_TTL_SECONDS}; Path=${COOKIE_PATH}; HttpOnly; Secure; SameSite=Strict`;
}

function clearCookie(): string {
	return `${WEB_SESSION_COOKIE}=; Max-Age=0; Path=${COOKIE_PATH}; HttpOnly; Secure; SameSite=Strict`;
}

function readCookie(header: string | null, name: string): string | null {
	if (!header) return null;
	for (const part of header.split(';')) {
		const separator = part.indexOf('=');
		if (separator !== -1 && part.slice(0, separator).trim() === name) return part.slice(separator + 1).trim();
	}
	return null;
}

// Every web API request verifies a token: import the key once per isolate and password.
let signingKey: { password: string; key: Promise<CryptoKey> } | null = null;

async function sign(password: string, payload: string): Promise<string> {
	if (signingKey?.password !== password) {
		signingKey = { password, key: crypto.subtle.importKey('raw', textEncoder.encode(password), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']) };
	}
	const key = await signingKey.key;
	const signature = await crypto.subtle.sign('HMAC', key, textEncoder.encode(`${SIGNING_CONTEXT}:${payload}`));
	return base64Url(new Uint8Array(signature));
}

function base64Url(bytes: Uint8Array): string {
	let binary = '';
	for (const byte of bytes) binary += String.fromCharCode(byte);
	return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}
