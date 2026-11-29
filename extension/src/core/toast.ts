/**
 * The card shown in the page after a save: what it says for each outcome.
 * The badge says the same in its tooltip; the card is for when the toolbar
 * icon is out of sight (Ardia, Arc and others fold it into a sidebar or menu).
 */

import { waiting } from './badge';
import type { SaveOutcome } from './save';

export type ToastTone = 'progress' | 'success' | 'waiting' | 'error';

export interface ToastMessage {
	tone: ToastTone;
	text: string;
	/** How long the card stays before it fades. */
	durationMs: number;
}

const SUCCESS_MS = 3_000;
const PROBLEM_MS = 6_000;
/**
 * Longer than the slowest save: 20 s of extraction, then up to two requests of
 * 25 s each (the article, then the bare link). A card the result never
 * replaced (the worker was stopped) still goes away.
 */
const PROGRESS_MS = 90_000;

export const SAVING_TOAST: ToastMessage = { tone: 'progress', text: 'Saving to Pigeon…', durationMs: PROGRESS_MS };

export function toastFor(outcome: SaveOutcome): ToastMessage {
	switch (outcome.status) {
		case 'saved':
			return { tone: 'success', text: outcome.withContent ? 'Saved to Pigeon' : 'Link saved. Pigeon will fetch the article.', durationMs: SUCCESS_MS };
		case 'queued': {
			const reason = sentence(outcome.message);
			return { tone: 'waiting', text: `Not sent yet.${reason ? ` ${reason}` : ''} Pigeon will retry (${outcome.queued} waiting).`, durationMs: PROBLEM_MS };
		}
		case 'needsSignIn':
			return { tone: 'waiting', text: `Sign in to Pigeon. ${waitingSentence(outcome.queued)}`, durationMs: PROBLEM_MS };
		case 'needsAccess':
			return { tone: 'waiting', text: `Allow Save to Pigeon to reach ${hostOf(outcome.origin)}. ${waitingSentence(outcome.queued)}`, durationMs: PROBLEM_MS };
		case 'unsupported':
			return { tone: 'error', text: "Couldn't save: only web pages and links can be saved.", durationMs: PROBLEM_MS };
		case 'failed': {
			const reason = outcome.message.trim();
			return { tone: 'error', text: reason ? `Couldn't save: ${reason}` : "Couldn't save.", durationMs: PROBLEM_MS };
		}
	}
}

/** The origin's host for display; never throws (a bad stored origin is shown as it is). */
function hostOf(origin: string): string {
	try {
		return new URL(origin).host;
	} catch {
		return origin;
	}
}

/** Trimmed, ending in a full stop. */
function sentence(text: string): string {
	const trimmed = text.trim();
	return !trimmed || /[.!?]$/.test(trimmed) ? trimmed : `${trimmed}.`;
}

/** "Your save is waiting." when it is the only one, else the count. */
function waitingSentence(count: number): string {
	return count <= 1 ? 'Your save is waiting.' : waiting(count);
}
