import { hasStoredItemId } from './item-identity';
import { boundedText, failure, isRecord, jsonResponse, methodError, PayloadTooLarge } from './shared';

const MAX_EDITS = 32;
const PAGE_SIZE = 200;
const POSITION = 'position:';

// Optional and isolated from the versioned article schema. Older Workers reject
// a newer global schema number. Provision this table only for the new route,
// so a rollback still reads all original data and never rewrites the sync log.
const ready = new WeakSet<D1Database>();
const table = `CREATE TABLE IF NOT EXISTS reader_state (
	revision INTEGER PRIMARY KEY AUTOINCREMENT,
	account_id TEXT NOT NULL DEFAULT 'default',
	state_key TEXT NOT NULL,
	value_json TEXT NOT NULL,
	item_id TEXT REFERENCES items(id) ON DELETE CASCADE,
	UNIQUE(account_id, state_key)
)`;

interface Edit {
	key: string;
	valueJSON: string;
	itemId: string | null;
	baseRevision: number;
}

interface StateRow {
	state_key: string;
	value_json: string;
	revision: number;
}

function revision(value: unknown): value is number {
	return typeof value === 'number' && Number.isSafeInteger(value) && value >= 0;
}

function validValue(key: string, value: unknown): boolean {
	const between = (low: number, high: number) => typeof value === 'number' && value >= low && value <= high;
	const choice = (...options: string[]) => typeof value === 'string' && options.includes(value);
	switch (key) {
		case 'theme': return choice('app', 'system', 'light', 'dark', 'dark-gray', 'sepia');
		case 'font': return choice('geist', 'allo', 'bookerly', 'serif', 'sans', 'system');
		case 'fontSize': return between(14, 28);
		case 'lineHeight': return between(1.2, 2.2);
		case 'margins': return between(0, 64);
		case 'width': return between(480, 960);
		case 'markRead': return choice('manual', 'opened', 'progress');
		case 'showReadingTime': return typeof value === 'boolean';
		default: return key.startsWith(POSITION) && hasStoredItemId(key.slice(POSITION.length)) && between(0, 1);
	}
}

function parseRequest(raw: unknown): { cursor: number; edits: Edit[] } {
	if (!isRecord(raw) || !revision(raw.cursor) || !Array.isArray(raw.edits) || raw.edits.length > MAX_EDITS) {
		throw new Error();
	}
	const seen = new Set<string>();
	const edits = raw.edits.map((edit) => {
		if (!isRecord(edit) || typeof edit.key !== 'string' || seen.has(edit.key)
			|| !revision(edit.baseRevision) || !validValue(edit.key, edit.value)) throw new Error();
		seen.add(edit.key);
		return {
			key: edit.key,
			valueJSON: JSON.stringify(edit.value),
			itemId: edit.key.startsWith(POSITION) ? edit.key.slice(POSITION.length) : null,
			baseRevision: edit.baseRevision,
		};
	});
	return { cursor: raw.cursor, edits };
}

function row({ state_key, value_json, revision }: StateRow) {
	return { key: state_key, value: JSON.parse(value_json), revision };
}

// One row per key. Replacing an observed revision assigns a fresh sequence
// even if the highest-numbered position was removed with its article. The
// comparison and write share one statement, including on concurrent retries.
const write = `WITH edits AS (
	SELECT json_extract(value, '$.key') AS state_key, json_extract(value, '$.valueJSON') AS value_json,
	       json_extract(value, '$.itemId') AS item_id, json_extract(value, '$.baseRevision') AS base
	FROM json_each(?)
)
INSERT OR REPLACE INTO reader_state (state_key, value_json, item_id)
SELECT e.state_key, e.value_json, e.item_id
FROM edits e LEFT JOIN reader_state s ON s.account_id = 'default' AND s.state_key = e.state_key
WHERE COALESCE(s.revision, 0) = e.base AND e.value_json IS NOT s.value_json
  AND (e.item_id IS NULL OR EXISTS (SELECT 1 FROM items WHERE id = e.item_id))`;

export async function handleReaderState(request: Request, db: D1Database): Promise<Response> {
	if (request.method !== 'POST') return methodError('POST');
	if (request.headers.get('content-type')?.split(';')[0].trim().toLowerCase() !== 'application/json') {
		return failure('JSON body required', 415);
	}
	let parsed: ReturnType<typeof parseRequest>;
	try {
		parsed = parseRequest(JSON.parse(await boundedText(request, 32_768)));
	} catch (error) {
		if (error instanceof PayloadTooLarge) return failure('Reader state request too large', 413);
		return failure('Expected a cursor and up to 32 distinct, valid reader edits', 400);
	}

	try {
		if (!ready.has(db)) {
			// The item index keeps article retention and saved-item deletes cheap.
			await db.batch([db.prepare(table), db.prepare('CREATE INDEX IF NOT EXISTS idx_reader_state_item ON reader_state(item_id)')]);
			ready.add(db);
		}
		const { edits, cursor } = parsed;
		const keys = edits.map(edit => edit.key);
		const page = db.prepare(`SELECT state_key, value_json, revision FROM reader_state
			WHERE account_id = 'default' AND revision > ? ORDER BY revision LIMIT ?`).bind(cursor, PAGE_SIZE + 1);
		const [changes, current] = edits.length
			? (await db.batch<StateRow>([
				db.prepare(write).bind(JSON.stringify(edits)),
				page,
				db.prepare(`SELECT state_key, value_json, revision FROM reader_state
					WHERE account_id = 'default' AND state_key IN (SELECT value FROM json_each(?)) ORDER BY revision`)
					.bind(JSON.stringify(keys)),
			])).slice(1).map(result => result.results)
			: [(await page.all<StateRow>()).results, []];
		const rows = changes.slice(0, PAGE_SIZE);
		return jsonResponse({
			changes: rows.map(row), cursor: rows.at(-1)?.revision ?? cursor, hasMore: changes.length > PAGE_SIZE,
			current: current.map(row), missing: keys.filter(key => !current.some(result => result.state_key === key)),
		});
	} catch {
		return failure('Reader state unavailable', 503);
	}
}
