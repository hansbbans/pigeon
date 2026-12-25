import assert from 'node:assert/strict';
import { test, type TestContext } from 'node:test';
import { JSDOM } from 'jsdom';
import type { SaveOutcome } from '../src/core/save';
import { SAVING_TOAST, toastFor, type ToastMessage } from '../src/core/toast';
import { currentCard, showSaveToast, TOAST_HOST_ID } from '../src/page/toast';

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
	assert.deepEqual(queued, { tone: 'waiting', text: 'Not sent yet. Pigeon could not be reached. Pigeon will retry (2 waiting).', durationMs: 6_000 });
	assert.equal(toastFor({ status: 'queued', queued: 1, message: 'Pigeon took too long to answer' }).text, 'Not sent yet. Pigeon took too long to answer. Pigeon will retry (1 waiting).');
	assert.equal(toastFor({ status: 'queued', queued: 1, message: ' ' }).text, 'Not sent yet. Pigeon will retry (1 waiting).');

	assert.deepEqual(toastFor({ status: 'needsSignIn', queued: 1 }), { tone: 'waiting', text: 'Sign in to Pigeon. Your save is waiting.', durationMs: 6_000 });
	assert.equal(
		toastFor({ status: 'needsAccess', queued: 3, origin: 'https://pigeon.hanscho.com' }).text,
		'Allow Save to Pigeon to reach pigeon.hanscho.com. 3 saves are waiting.',
	);
});

test('toastFor: a stored origin that is not a URL is shown as it is instead of throwing', () => {
	assert.equal(toastFor({ status: 'needsAccess', queued: 1, origin: 'not a url' }).text, 'Allow Save to Pigeon to reach not a url. Your save is waiting.');
});

test('toastFor: failures give the reason', () => {
	assert.deepEqual(toastFor({ status: 'failed', message: 'URL is too long' }), { tone: 'error', text: "Couldn't save: URL is too long", durationMs: 6_000 });
	assert.deepEqual(toastFor({ status: 'unsupported' }), { tone: 'error', text: "Couldn't save: only web pages and links can be saved.", durationMs: 6_000 });
});

test('toastFor: a failure without a message still reads as a sentence', () => {
	assert.equal(toastFor({ status: 'failed', message: '  ' }).text, "Couldn't save.");
});

// --- The card in the page ---------------------------------------------------

function page(t: TestContext) {
	const dom = new JSDOM('<!doctype html><html><head><style>div { color: red; }</style></head><body><p>Article</p></body></html>', { url: 'https://example.com/a' });
	// Closing the page cancels outstanding dismiss timers, including the
	// 90-second saving indicator when a result has already replaced it.
	t.after(() => dom.window.close());
	return dom.window;
}

function inject(window: ReturnType<typeof page>, message: ToastMessage) {
	showSaveToast(message, window.document);
}

const hosts = (window: ReturnType<typeof page>) => window.document.querySelectorAll(`#${TOAST_HOST_ID}`);
const cardText = (window: ReturnType<typeof page>) => currentCard(window.document)?.querySelector('[data-pigeon-text]')?.textContent;

test('showSaveToast: shows the message in a closed shadow root on <html>, announced to screen readers', (t) => {
	const window = page(t);
	inject(window, { tone: 'success', text: 'Saved to Pigeon', durationMs: 3_000 });
	assert.equal(hosts(window).length, 1);
	assert.equal(cardText(window), 'Saved to Pigeon');
	// The page's scripts can't read the card, and the body's styles can't hide or move it.
	assert.equal(hosts(window)[0].shadowRoot, null);
	assert.equal(hosts(window)[0].parentElement, window.document.documentElement);
	const card = currentCard(window.document)!;
	assert.equal(card.getAttribute('role'), 'status');
	assert.equal(card.getAttribute('data-tone'), 'success');
	// The page's own text is untouched.
	assert.equal(window.document.querySelector('p')!.textContent, 'Article');
});

test('showSaveToast: errors are alerts', (t) => {
	const window = page(t);
	inject(window, { tone: 'error', text: "Couldn't save.", durationMs: 6_000 });
	assert.equal(currentCard(window.document)!.getAttribute('role'), 'alert');
});

test('showSaveToast: the result replaces "Saving…" instead of stacking a second card', (t) => {
	const window = page(t);
	inject(window, SAVING_TOAST);
	assert.equal(cardText(window), 'Saving to Pigeon…');
	inject(window, { tone: 'success', text: 'Saved to Pigeon', durationMs: 3_000 });
	assert.equal(hosts(window).length, 1);
	assert.equal(cardText(window), 'Saved to Pigeon');
});

test('showSaveToast: text from the server is shown as text, never as markup', (t) => {
	const window = page(t);
	inject(window, { tone: 'error', text: "Couldn't save: <img src=x onerror=alert(1)>", durationMs: 6_000 });
	assert.equal(currentCard(window.document)!.querySelector('img'), null);
	assert.equal(cardText(window), "Couldn't save: <img src=x onerror=alert(1)>");
});

test('showSaveToast: goes away after its duration', (t) => {
	t.mock.timers.enable({ apis: ['setTimeout'] });
	const window = page(t);
	inject(window, { tone: 'success', text: 'Saved to Pigeon', durationMs: 30 });
	assert.equal(hosts(window).length, 1);
	t.mock.timers.tick(29);
	assert.equal(currentCard(window.document)!.hasAttribute('data-hiding'), false);
	t.mock.timers.tick(1);
	assert.equal(currentCard(window.document)!.hasAttribute('data-hiding'), true);
	t.mock.timers.tick(400);
	assert.equal(hosts(window).length, 0);
});

test('showSaveToast: an earlier card\'s timer does not remove the newer card', (t) => {
	t.mock.timers.enable({ apis: ['setTimeout'] });
	const window = page(t);
	inject(window, { tone: 'success', text: 'First', durationMs: 30 });
	inject(window, { tone: 'success', text: 'Second', durationMs: 2_000 });
	t.mock.timers.tick(30);
	assert.equal(currentCard(window.document)!.hasAttribute('data-hiding'), false);
	t.mock.timers.tick(400);
	assert.equal(hosts(window).length, 1);
	assert.equal(cardText(window), 'Second');
});

test('showSaveToast: clicking the card dismisses it', (t) => {
	t.mock.timers.enable({ apis: ['setTimeout'] });
	const window = page(t);
	inject(window, { tone: 'waiting', text: 'Not sent yet.', durationMs: 6_000 });
	currentCard(window.document)!.click();
	assert.equal(currentCard(window.document)!.hasAttribute('data-hiding'), true);
	t.mock.timers.tick(400);
	assert.equal(hosts(window).length, 0);
});

test('showSaveToast: works on a page without a body (an XHTML or framed document)', (t) => {
	const window = page(t);
	window.document.body?.remove();
	showSaveToast({ tone: 'success', text: 'Saved to Pigeon', durationMs: 3_000 }, window.document);
	assert.equal(window.document.querySelectorAll(`#${TOAST_HOST_ID}`).length, 1);
});

test('showSaveToast: a message that lands late ("Saving…" after the result) is dropped', (t) => {
	const window = page(t);
	const base = Date.now() + 1_000_000;
	showSaveToast({ tone: 'success', text: 'Saved to Pigeon', durationMs: 3_000 }, window.document, base + 2);
	showSaveToast(SAVING_TOAST, window.document, base + 1);
	assert.equal(cardText(window), 'Saved to Pigeon');
	showSaveToast(SAVING_TOAST, window.document, base + 3);
	assert.equal(cardText(window), 'Saving to Pigeon…');
});

test('showSaveToast: styles go through a constructed sheet where the browser has one (CSP can\'t block it)', (t) => {
	const window = page(t);
	// jsdom has no constructable stylesheets; stand in for the browser's.
	const adopted: unknown[] = [];
	class FakeSheet {
		css = '';
		replaceSync(css: string) {
			this.css = css;
		}
	}
	(window as unknown as { CSSStyleSheet: unknown }).CSSStyleSheet = FakeSheet;
	Object.defineProperty(window.ShadowRoot.prototype, 'adoptedStyleSheets', {
		configurable: true,
		get: () => adopted,
		set: (sheets: unknown[]) => adopted.splice(0, adopted.length, ...sheets),
	});
	inject(window, { tone: 'success', text: 'Saved to Pigeon', durationMs: 3_000 });
	assert.equal(adopted.length, 1);
	assert.match((adopted[0] as FakeSheet).css, /data-pigeon-card/);
	assert.equal((currentCard(window.document)!.getRootNode() as ShadowRoot).querySelector('style'), null);
});
