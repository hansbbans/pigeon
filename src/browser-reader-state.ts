type Value = string | number | boolean;
interface Row { key: string; value: Value; revision: number }
interface Edit { key: string; value: Value; baseRevision: number }
interface Pending extends Edit { submitted?: Edit }
interface Page { cursor: number; hasMore: boolean; changes: Row[]; current: Row[]; missing: string[] }
interface ReaderAdapter {
	account: string;
	storage: { getItem(key: string): string | null; setItem(key: string, value: string): void };
	active(): boolean;
	online(): boolean;
	exchange(request: { cursor: number; edits: Edit[] }): Promise<Page>;
	apply(settings: Record<string, Value>): void;
	storageError?(): void;
}

// Serialized into the browser. The small outbox is separate so a scroll
// never serializes the entire position history. Neither store holds a token.
export function createBrowserReaderState(ui: ReaderAdapter) {
	const prefix = 'pigeon.browser.reader-state.v1.' + ui.account;
	const queueKey = prefix + '.pending';
	const fields = ['theme', 'font', 'fontSize', 'lineHeight', 'width', 'margins', 'markRead', 'showReadingTime'];
	const isPosition = (key: string) => /^position:[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(key);
	let memoryOnly = false;
	function read<T>(key: string, fallback: T): T {
		try {
			const raw = !memoryOnly && ui.storage.getItem(key);
			return raw ? JSON.parse(raw) : fallback;
		} catch { return fallback; }
	}
	function save(key: string, value: unknown) {
		try { ui.storage.setItem(key, JSON.stringify(value)); }
		catch { memoryOnly = true; ui.storageError?.(); }
	}
	let cache = read<{ cursor: number; rows: Record<string, Row> }>(prefix, { cursor: 0, rows: {} });
	let pending = read<Record<string, Pending>>(queueKey, {});
	let running: Promise<void> | undefined;
	const value = (key: string) => pending[key]?.value ?? cache.rows[key]?.value;
	function apply() {
		const settings: Record<string, Value> = {};
		for (const field of fields) if (value(field) !== undefined) settings[field] = value(field);
		if (Object.keys(settings).length) ui.apply(settings);
	}
	apply();

	function edit(key: string, next: Value) {
		if (!ui.active() || (!fields.includes(key) && !isPosition(key))) return;
		pending = read(queueKey, pending);
		if (value(key) === next) return;
		const prior = pending[key];
		pending[key] = {
			key, value: next, baseRevision: prior?.baseRevision ?? cache.rows[key]?.revision ?? 0,
			submitted: prior?.submitted,
		};
		save(queueKey, pending);
	}

	async function exchange() {
		while (ui.active() && ui.online()) {
			pending = read(queueKey, pending);
			// Persist the exact submitted edit before sending. If the server
			// commits and the response is lost, that retry learns the revision
			// the next local change needs, even after closing the tab.
			const edits = Object.values(pending).slice(0, 32).map(item =>
				item.submitted ??= { key: item.key, value: item.value, baseRevision: item.baseRevision });
			if (edits.length) save(queueKey, pending);
			const cursor = cache.cursor;
			const page = await ui.exchange({ cursor, edits });
			if (!ui.active() || !Number.isSafeInteger(page.cursor) || page.cursor < cursor
				|| (page.hasMore && page.cursor === cursor) || !Array.isArray(page.current)
				|| !Array.isArray(page.missing) || !Array.isArray(page.changes)) return;
			const replies = new Map(page.current.map(item => [item.key, item]));
			if (edits.some(item => !replies.has(item.key) && !page.missing.includes(item.key))) return;

			// Another tab, or a finger still on this page, can change the queue
			// during a request. Never clear a later edit with an earlier reply.
			cache = read(prefix, cache);
			pending = read(queueKey, pending);
			for (const item of [...page.changes, ...page.current]) {
				if (!fields.includes(item.key) && !isPosition(item.key)) continue;
				if (item.revision > (cache.rows[item.key]?.revision ?? 0)) cache.rows[item.key] = item;
			}
			for (const sent of edits) {
				const local = pending[sent.key];
				if (local?.submitted?.value !== sent.value || local.baseRevision !== sent.baseRevision) continue;
				const reply = replies.get(sent.key);
				if (!reply) delete cache.rows[sent.key];
				if (!reply || local.value === sent.value) delete pending[sent.key];
				else {
					local.baseRevision = reply.revision;
					delete local.submitted;
				}
			}
			cache.cursor = Math.max(cache.cursor, page.cursor);
			save(prefix, cache);
			if (edits.length) save(queueKey, pending);
			apply();
			if (!page.hasMore && !Object.keys(pending).length) return;
		}
	}
	function sync() {
		// Network outages, older Workers and expired sessions leave the outbox
		// in place. The app retries at the next edit, refresh or reconnect.
		return running ??= exchange().catch(() => {}).finally(() => { running = undefined; });
	}
	return { value, edit, sync };
}
