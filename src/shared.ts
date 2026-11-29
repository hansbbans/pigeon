/** Shared, dependency-free Worker utilities (Web APIs only). */

export const FEED_TITLE_SQL = `COALESCE(NULLIF(f.custom_title, ''), f.display_name)`;

const textEncoder = new TextEncoder();

export async function sha256Hex(input: string | Uint8Array): Promise<string> {
	const bytes = typeof input === 'string' ? textEncoder.encode(input) : input;
	const digest = await crypto.subtle.digest('SHA-256', bytes as BufferSource);
	return [...new Uint8Array(digest)].map((byte) => byte.toString(16).padStart(2, '0')).join('');
}

/** Compares every byte regardless of where the first difference is. */
export function constantTimeEqual(a: string, b: string): boolean {
	const left = new TextEncoder().encode(a);
	const right = new TextEncoder().encode(b);
	const length = Math.max(left.length, right.length);
	let diff = left.length ^ right.length;
	for (let i = 0; i < length; i++) {
		diff |= (left[i] ?? 0) ^ (right[i] ?? 0);
	}
	return diff === 0;
}

export function isRecord(value: unknown): value is Record<string, unknown> {
	return typeof value === 'object' && value !== null && !Array.isArray(value);
}

export function errorMessage(error: unknown): string {
	return error instanceof Error ? error.message : String(error);
}

export function clampedLimit(value: string | null, fallback: number, max: number): number {
	const parsed = Number.parseInt(value ?? '', 10);
	return Number.isFinite(parsed) ? Math.min(Math.max(parsed, 1), max) : fallback;
}

export function chunkValues<T>(values: readonly T[], size: number): T[][] {
	const chunks: T[][] = [];
	for (let i = 0; i < values.length; i += size) chunks.push(values.slice(i, i + size));
	return chunks;
}

export interface JsonArrayBatch {
	offset: number;
	length: number;
	json: string;
}

/**
 * Splits a list of JSON-serializable values into byte-bounded JSON array strings
 * for SQLite `json_each(?)` queries, keeping each parameter under D1's limit.
 */
export function batchJsonArrayByBytes<T>(
	values: readonly T[],
	options?: { maxBytes?: number; errorMessage?: string; startOffset?: number },
): JsonArrayBatch[] {
	const maxBytes = options?.maxBytes ?? 900_000;
	const overflowMessage = options?.errorMessage ?? 'Identifier exceeds database parameter limit';
	const startOffset = options?.startOffset ?? 0;
	const batches: JsonArrayBatch[] = [];
	let start = startOffset;
	let entries: string[] = [];
	let bytes = 2;
	for (let index = startOffset; index < values.length; index += 1) {
		const entry = JSON.stringify(values[index]);
		const entryBytes = textEncoder.encode(entry).byteLength;
		if (entryBytes + 2 > maxBytes) throw new Error(overflowMessage);
		if (entries.length > 0 && bytes + 1 + entryBytes > maxBytes) {
			batches.push({ offset: start, length: entries.length, json: `[${entries.join(',')}]` });
			start = index;
			entries = [];
			bytes = 2;
		}
		bytes += entryBytes + (entries.length > 0 ? 1 : 0);
		entries.push(entry);
	}
	if (entries.length > 0) {
		batches.push({ offset: start, length: entries.length, json: `[${entries.join(',')}]` });
	}
	return batches;
}

/** Thrown by boundedBytes when a body exceeds its limit. */
export class PayloadTooLarge extends Error {}

export function cancelBody(source: Response | Request): void {
	void source.body?.cancel().catch(() => undefined);
}

/**
 * Reads a request or response body as bytes, failing fast with PayloadTooLarge
 * past `limit` (declared or counted) and with an Error once `signal` aborts.
 */
export async function boundedBytes(
	source: Response | Request,
	limit: number,
	signal?: AbortSignal,
): Promise<Uint8Array> {
	if (signal?.aborted) {
		cancelBody(source);
		throw new Error('Request deadline exceeded');
	}
	const declared = Number(source.headers.get('Content-Length'));
	if (Number.isFinite(declared) && declared > limit) {
		cancelBody(source);
		throw new PayloadTooLarge();
	}
	if (!source.body) return new Uint8Array(0);
	const reader = source.body.getReader();
	const chunks: Uint8Array[] = [];
	let count = 0;
	let rejectAbort: (reason: unknown) => void = () => {};
	const abort = signal ? new Promise<never>((_, reject) => { rejectAbort = reject; }) : null;
	const onAbort = () => {
		void reader.cancel().catch(() => undefined);
		rejectAbort(new Error('Request deadline exceeded'));
	};
	signal?.addEventListener('abort', onAbort, { once: true });
	try {
		if (signal?.aborted) throw new Error('Request deadline exceeded');
		while (true) {
			const { done, value } = abort ? await Promise.race([reader.read(), abort]) : await reader.read();
			if (signal?.aborted) throw new Error('Request deadline exceeded');
			if (done) break;
			count += value.byteLength;
			if (count > limit) {
				await reader.cancel();
				throw new PayloadTooLarge();
			}
			chunks.push(value);
		}
	} finally {
		signal?.removeEventListener('abort', onAbort);
		reader.releaseLock();
	}
	const bytes = new Uint8Array(count);
	let offset = 0;
	for (const chunk of chunks) {
		bytes.set(chunk, offset);
		offset += chunk.byteLength;
	}
	return bytes;
}

export async function boundedText(source: Response | Request, limit: number, signal?: AbortSignal): Promise<string> {
	return new TextDecoder().decode(await boundedBytes(source, limit, signal));
}

/** JSON API response headers: no caching, no sniffing. */
export function jsonHeaders(): Record<string, string> {
	return {
		'Content-Type': 'application/json; charset=utf-8',
		'Cache-Control': 'no-store',
		'X-Content-Type-Options': 'nosniff',
	};
}

export function jsonResponse(body: unknown, status = 200): Response {
	return Response.json(body, { status, headers: jsonHeaders() });
}

/** `{ error, code?, ...extra }` JSON error response. */
export function failure(error: string, status: number, code?: string, extra: Record<string, unknown> = {}): Response {
	return jsonResponse({ error, ...(code ? { code } : {}), ...extra }, status);
}

export function methodError(allow: string): Response {
	return new Response('Method not allowed', {
		status: 405,
		headers: { Allow: allow, 'Cache-Control': 'no-store' },
	});
}
