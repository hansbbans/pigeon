import { sha256Hex } from './shared';

const UUID_REGEX = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const GOOGLE_ITEM_PREFIX = 'tag:google.com,2005:reader/item/';
const HEX_ITEM_ID_REGEX = /^[0-9a-fA-F]{16}$/;
const NUMERIC_ITEM_ID_REGEX = /^\d+$/;

function parsePositiveSafeInteger(value: string, radix: 10 | 16): number | null {
	const parsed = Number.parseInt(value, radix);
	return Number.isSafeInteger(parsed) && parsed > 0 ? parsed : null;
}

export function parseGoogleReaderItemRowid(itemId: string): number | null {
	const hexCandidate = itemId.startsWith(GOOGLE_ITEM_PREFIX)
		? itemId.slice(GOOGLE_ITEM_PREFIX.length)
		: itemId;
	if (HEX_ITEM_ID_REGEX.test(hexCandidate)) {
		return parsePositiveSafeInteger(hexCandidate, 16);
	}
	if (!itemId.startsWith(GOOGLE_ITEM_PREFIX) && NUMERIC_ITEM_ID_REGEX.test(itemId)) {
		return parsePositiveSafeInteger(itemId, 10);
	}
	return null;
}

export function hasStoredItemId(id: string | null): boolean {
	return id !== null && UUID_REGEX.test(id);
}

export async function createCanonicalItemUuid(params: {
	feedKey: string;
	id: string | null;
	messageId?: string | null;
	subject: string;
	fromEmail: string | null;
	receivedAt: string;
}): Promise<string> {
	if (hasStoredItemId(params.id)) {
		return params.id!;
	}

	// Derive a deterministic UUID v8 from available identifiers
	const source = [
		params.messageId || '',
		params.feedKey,
		params.subject,
		params.receivedAt,
		params.fromEmail || '',
	].join('\x00');

	const raw = (await sha256Hex(source)).slice(0, 32);
	const variantByte = ((Number.parseInt(raw.slice(16, 18), 16) & 0x3f) | 0x80)
		.toString(16)
		.padStart(2, '0');
	const hex = `${raw.slice(0, 12)}8${raw.slice(13, 16)}${variantByte}${raw.slice(18)}`;
	return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20, 32)}`;
}

/** The long-form Google Reader item ID the sync API returns as `readerId`. */
export function googleReaderItemId(rowid: number): string {
	return `${GOOGLE_ITEM_PREFIX}${rowid.toString(16).padStart(16, '0')}`;
}

/**
 * Loads one item addressed by a URL path segment: the item UUID or any Google
 * Reader item id form (long tag, 16 hex digits, decimal), percent-encoded.
 * `columns` is trusted SQL from the caller. Null when the id is malformed or unknown.
 */
export async function findItemByAnyId<T>(db: D1Database, rawId: string, columns: string): Promise<T | null> {
	let id: string;
	try {
		id = decodeURIComponent(rawId);
	} catch {
		return null;
	}
	if (hasStoredItemId(id)) return db.prepare(`SELECT ${columns} FROM items WHERE id = ?`).bind(id).first<T>();
	const rowid = parseGoogleReaderItemRowid(id);
	if (rowid === null) return null;
	return db.prepare(`SELECT ${columns} FROM items WHERE rowid = ?`).bind(rowid).first<T>();
}
