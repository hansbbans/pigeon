import assert from 'node:assert/strict';
import { test } from 'node:test';
import { JSDOM } from 'jsdom';
import type { SaveOutcome } from '../src/core/save';
import { SAVING_TOAST, toastFor, type ToastMessage } from '../src/core/toast';
import { showSaveToast, TOAST_HOST_ID } from '../src/page/toast';

const response = { id: 'item-1', state: 'done' } as unknown as Extract<SaveOutcome, { status: 'saved' }>['response'];

test('toastFor: a save with its article says it was saved', () => {
	const toast = toastFor({ status: 'saved', withContent: true, response });
	assert.deepEqual(toast, { tone: 'success', text: 'Saved to Pigeon', durationMs: 3_000 });
});

test('toastFor: a bare link says Pigeon will fetch the article', () => {
	const toast = toastFor({ status: 'saved', withContent: false, response });
	assert.equal(toast.tone, 'success');
	assert.equal(toast.text, 'Link saved. Pigeon will fetch the article.');
});

test('toastFor: problems stay longer and name what is waiting', () => {
	const queued = toastFor({ status: 'queued', queued: 2, message: 'Pigeon could not be reached.' });
	assert.deepEqual(queued, { tone: 'waiting', text: 'Not sent yet. Pigeon will retry (2 waiting).', durationMs: 6_000 });

	assert.deepEqual(toastFor({ status: 'needsSignIn', queued: 1 }), { tone: 'waiting', text: 'Sign in to Pigeon. Your save is waiting.', durationMs: 6_000 });
	assert.equal(
		toastFor({ status: 'needsAccess', queued: 3, origin: 'https://pigeon.hanscho.com' }).text,
		'Allow Save to Pigeon to reach pigeon.hanscho.com. 3 saves are waiting.',
	);
});

test('toastFor: failures give the reason', () => {
	assert.deepEqual(toastFor({ status: 'failed', message: 'URL is too long' }), { tone: 'error', text: "Couldn't save: URL is too long", durationMs: 6_000 });
	assert.deepEqual(toastFor({ status: 'unsupported' }), { tone: 'error', text: "Couldn't save: only web pages and links can be saved.", durationMs: 6_000 });
});

test('toastFor: a failure without a message still reads as a sentence', () => {
	assert.equal(toastFor({ status: 'failed', message: '  ' }).text, "Couldn't save.");
});

// --- The card in the page ---------------------------------------------------

function page() {
	const dom = new JSDOM('<!doctype html><html><head><style>div { color: red; }</style></head><body><p>Article</p></body></html>', { url: 'https://example.com/a' });
	return dom.window;
}

function inject(window: ReturnType<typeof page>, message: ToastMessage) {
	showSaveToast(message, window.document);
}

const hosts = (window: ReturnType<typeof page>) => window.document.querySelectorAll(`#${TOAST_HOST_ID}`);
const cardText = (window: ReturnType<typeof page>) => hosts(window)[0]?.shadowRoot?.querySelector('[data-pigeon-text]')?.textContent;
const wait = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

test('showSaveToast: shows the message in a shadow root, announced to screen readers', () => {
	const window = page();
	inject(window, { tone: 'success', text: 'Saved to Pigeon', durationMs: 3_000 });
	assert.equal(hosts(window).length, 1);
	assert.equal(cardText(window), 'Saved to Pigeon');
	const card = hosts(window)[0].shadowRoot!.querySelector('[data-pigeon-card]')!;
	assert.equal(card.getAttribute('role'), 'status');
	assert.equal(card.getAttribute('data-tone'), 'success');
	// The page's own text is untouched.
	assert.equal(window.document.querySelector('p')!.textContent, 'Article');
});

test('showSaveToast: errors are alerts', () => {
	const window = page();
	inject(window, { tone: 'error', text: "Couldn't save.", durationMs: 6_000 });
	assert.equal(hosts(window)[0].shadowRoot!.querySelector('[data-pigeon-card]')!.getAttribute('role'), 'alert');
});

test('showSaveToast: the result replaces "Saving…" instead of stacking a second card', () => {
	const window = page();
	inject(window, SAVING_TOAST);
	assert.equal(cardText(window), 'Saving to Pigeon…');
	inject(window, { tone: 'success', text: 'Saved to Pigeon', durationMs: 3_000 });
	assert.equal(hosts(window).length, 1);
	assert.equal(cardText(window), 'Saved to Pigeon');
});

test('showSaveToast: text from the server is shown as text, never as markup', () => {
	const window = page();
	inject(window, { tone: 'error', text: "Couldn't save: <img src=x onerror=alert(1)>", durationMs: 6_000 });
	const root = hosts(window)[0].shadowRoot!;
	assert.equal(root.querySelector('img'), null);
	assert.equal(cardText(window), "Couldn't save: <img src=x onerror=alert(1)>");
});

test('showSaveToast: goes away after its duration', async () => {
	const window = page();
	inject(window, { tone: 'success', text: 'Saved to Pigeon', durationMs: 30 });
	assert.equal(hosts(window).length, 1);
	await wait(400);
	assert.equal(hosts(window).length, 0);
});

test('showSaveToast: an earlier card\'s timer does not remove the newer card', async () => {
	const window = page();
	inject(window, { tone: 'success', text: 'First', durationMs: 30 });
	inject(window, { tone: 'success', text: 'Second', durationMs: 2_000 });
	await wait(400);
	assert.equal(hosts(window).length, 1);
	assert.equal(cardText(window), 'Second');
});

test('showSaveToast: clicking the card dismisses it', async () => {
	const window = page();
	inject(window, { tone: 'waiting', text: 'Not sent yet.', durationMs: 6_000 });
	const card = hosts(window)[0].shadowRoot!.querySelector('[data-pigeon-card]') as HTMLElement;
	card.click();
	await wait(400);
	assert.equal(hosts(window).length, 0);
});

test('showSaveToast: works on a page without a body (an XHTML or framed document)', () => {
	const window = new JSDOM('<!doctype html><html></html>', { url: 'https://example.com/' }).window;
	window.document.body?.remove();
	showSaveToast({ tone: 'success', text: 'Saved to Pigeon', durationMs: 3_000 }, window.document);
	assert.equal(window.document.querySelectorAll(`#${TOAST_HOST_ID}`).length, 1);
});
