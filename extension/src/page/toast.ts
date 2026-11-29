/**
 * The "Saved to Pigeon" card in the page. Bundled as toast.js (entry
 * `toast-inject.ts`) and injected into the tab, like extract.js.
 *
 * The card lives in a shadow root on its own element, so the page's CSS can't
 * restyle it and its CSS can't leak into the page. Styles go through CSSOM
 * (`adoptedStyleSheets`, `style.setProperty`), which a page's Content Security
 * Policy does not block, unlike a `<style>` element or a style attribute.
 */

import type { ToastMessage } from '../core/toast';

export const TOAST_HOST_ID = 'pigeon-save-toast';
const FADE_MS = 180;

/**
 * The shadow root is closed, so the page's scripts can't read what the card
 * says; the extension keeps its own reference here. toast.js is injected once
 * per page, so this map lives as long as the extension's isolated world. After
 * an extension reload the old host has no entry and is replaced.
 */
const roots = new WeakMap<Element, ShadowRoot>();

/** The newest message shown in this page. Injections can land out of order; an older one is dropped. */
let newestSeq = -Infinity;

/** The card currently shown in `doc`, if any (for the tests). */
export function currentCard(doc: Document): HTMLElement | null {
	const host = doc.getElementById(TOAST_HOST_ID);
	return (host && roots.get(host)?.querySelector<HTMLElement>('[data-pigeon-card]')) || null;
}

/**
 * Shows `message`, replacing whatever card is up. `seq` orders messages: one
 * older than the newest shown (a "Saving…" injection that lands after the
 * result) is ignored.
 */
export function showSaveToast(message: ToastMessage, doc: Document, seq?: number): void {
	const view = doc.defaultView;
	if (!view) return;
	if (seq !== undefined) {
		if (seq <= newestSeq) return;
		newestSeq = seq;
	}

	let host = doc.getElementById(TOAST_HOST_ID);
	let card = currentCard(doc);
	if (!host || !card) {
		host?.remove();
		host = doc.createElement('pigeon-save-toast');
		host.id = TOAST_HOST_ID;
		const pin: Array<[string, string]> = [
			['all', 'initial'],
			['position', 'fixed'],
			['top', '16px'],
			['right', '16px'],
			['z-index', '2147483647'],
			['display', 'block'],
		];
		for (const [property, value] of pin) host.style.setProperty(property, value, 'important');

		const root = host.attachShadow({ mode: 'closed' });
		roots.set(host, root);
		const css = `
			[data-pigeon-card] {
				--surface: #ffffff; --text: #1c1c1e; --border: #e4e4e7;
				--success: #15803d; --waiting: #b45309; --error: #c4382b; --progress: #6e6e73;
				display: flex; align-items: center; gap: 10px;
				max-width: min(360px, calc(100vw - 32px)); box-sizing: border-box;
				padding: 10px 14px 10px 12px;
				background: var(--surface); color: var(--text);
				border: 1px solid var(--border); border-radius: 8px;
				box-shadow: 0 6px 24px rgba(0, 0, 0, 0.14), 0 1px 3px rgba(0, 0, 0, 0.08);
				font: 500 13px/1.35 -apple-system, BlinkMacSystemFont, "Segoe UI", system-ui, sans-serif;
				cursor: default; user-select: none;
				animation: pigeon-in 160ms ease-out;
				transition: opacity 180ms ease-in, transform 180ms ease-in;
			}
			@media (prefers-color-scheme: dark) {
				[data-pigeon-card] {
					--surface: #2a2a2d; --text: #e8e8ea; --border: #2e2e31;
					--success: #4ade80; --waiting: #f0b429; --error: #ff8a7a; --progress: #8e8e94;
					box-shadow: 0 6px 24px rgba(0, 0, 0, 0.5);
				}
			}
			[data-pigeon-card][data-hiding] { opacity: 0; transform: translateY(-4px); }
			[data-pigeon-icon] {
				flex: none; width: 18px; height: 18px; border-radius: 50%;
				display: grid; place-items: center;
				font: 700 11px/1 -apple-system, BlinkMacSystemFont, system-ui, sans-serif;
				color: var(--surface); background: var(--progress);
			}
			[data-tone="success"] [data-pigeon-icon] { background: var(--success); }
			[data-tone="waiting"] [data-pigeon-icon] { background: var(--waiting); }
			[data-tone="error"] [data-pigeon-icon] { background: var(--error); }
			[data-tone="progress"] [data-pigeon-icon] {
				background: transparent; box-sizing: border-box;
				border: 2px solid var(--border); border-top-color: var(--progress);
				animation: pigeon-spin 800ms linear infinite;
			}
			@keyframes pigeon-in { from { opacity: 0; transform: translateY(-4px); } }
			@keyframes pigeon-spin { to { transform: rotate(360deg); } }
			@media (prefers-reduced-motion: reduce) {
				[data-pigeon-card] { animation: none; transition: opacity 180ms linear; }
				[data-pigeon-card][data-hiding] { transform: none; }
				[data-tone="progress"] [data-pigeon-icon] { animation-duration: 2400ms; }
			}
		`;
		const SheetConstructor = (view as unknown as { CSSStyleSheet?: typeof CSSStyleSheet }).CSSStyleSheet;
		let adopted = false;
		if (SheetConstructor && 'adoptedStyleSheets' in root) {
			try {
				const sheet = new SheetConstructor();
				sheet.replaceSync(css);
				root.adoptedStyleSheets = [sheet];
				adopted = true;
			} catch {
				adopted = false;
			}
		}
		if (!adopted) {
			const style = doc.createElement('style');
			style.textContent = css;
			root.append(style);
		}

		card = doc.createElement('div');
		card.setAttribute('data-pigeon-card', '');
		const icon = doc.createElement('span');
		icon.setAttribute('data-pigeon-icon', '');
		icon.setAttribute('aria-hidden', 'true');
		const text = doc.createElement('span');
		text.setAttribute('data-pigeon-text', '');
		card.append(icon, text);
		root.append(card);
		// On <html>, not <body>: a transformed or filtered body would become the
		// containing block for a fixed element, and a hidden body would hide it.
		doc.documentElement.append(host);
	}

	// Each call bumps the generation, so a timer from an earlier card can't remove this one.
	const generation = String(Number(host.getAttribute('data-generation') ?? '0') + 1);
	host.setAttribute('data-generation', generation);
	const shownHost = host;
	const shownCard = card;

	shownCard.removeAttribute('data-hiding');
	shownCard.setAttribute('data-tone', message.tone);
	shownCard.setAttribute('role', message.tone === 'error' ? 'alert' : 'status');
	shownCard.setAttribute('aria-live', message.tone === 'error' ? 'assertive' : 'polite');
	shownCard.title = 'Dismiss';
	const icon = shownCard.querySelector('[data-pigeon-icon]');
	if (icon) icon.textContent = message.tone === 'success' ? '✓' : message.tone === 'progress' ? '' : '!';
	const text = shownCard.querySelector('[data-pigeon-text]');
	if (text) text.textContent = message.text;

	const dismiss = () => {
		if (shownHost.getAttribute('data-generation') !== generation) return;
		shownCard.setAttribute('data-hiding', '');
		view.setTimeout(() => {
			if (shownHost.getAttribute('data-generation') === generation) shownHost.remove();
		}, FADE_MS);
	};
	shownCard.onclick = dismiss;
	view.setTimeout(dismiss, message.durationMs);
}
