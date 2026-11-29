/**
 * Bundled as toast.js and injected into the tab with scripting.executeScript.
 * Exposes one function in the extension's isolated world; the background
 * script calls it next with the message to show.
 */
import type { ToastMessage } from '../core/toast';
import { showSaveToast } from './toast';

(globalThis as { __pigeonShowToast?: (message: ToastMessage) => void }).__pigeonShowToast = (message) => showSaveToast(message, document);
