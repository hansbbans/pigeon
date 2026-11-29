/**
 * Bundled as toast.js and injected into the tab with scripting.executeScript.
 * Exposes one function in the extension's isolated world; the background
 * script calls it with each message to show, injecting this file only when
 * the function is missing (once per page).
 */
import type { ToastMessage } from '../core/toast';
import { showSaveToast } from './toast';

(globalThis as { __pigeonShowToast?: (message: ToastMessage, seq: number) => void }).__pigeonShowToast = (message, seq) => showSaveToast(message, document, seq);
