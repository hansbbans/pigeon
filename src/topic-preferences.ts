import { boundedText, isRecord, PayloadTooLarge } from './shared';
import type { Env } from './types';

export const SAVE_RESET_META_KEY = 'personalization.saves_reset_at';
export const MONITORED_TOPICS_META_KEY = 'personalization.monitored_topics.v1';
export const MAX_MONITORED_TOPICS = 20;
export const MIN_MONITORED_TOPIC_LENGTH = 2;
export const MAX_MONITORED_TOPIC_LENGTH = 80;
export const MAX_PERSONALIZATION_BODY_BYTES = 16 * 1024;

interface MetaRow {
	value: string | null;
}

/** Normalize and validate the complete monitored-topic setting before writing. */
export function normalizeMonitoredTopics(value: unknown): string[] {
	if (!Array.isArray(value)) {
		throw new Error('monitoredTopics must be an array');
	}
	if (value.length > MAX_MONITORED_TOPICS) {
		throw new Error(`monitoredTopics may contain at most ${MAX_MONITORED_TOPICS} topics`);
	}

	const topics: string[] = [];
	const seen = new Set<string>();
	for (const rawTopic of value) {
		if (typeof rawTopic !== 'string') {
			throw new Error('Each monitored topic must be a string');
		}
		const normalized = rawTopic.normalize('NFKC').replace(/\s+/gu, ' ').trim();
		if (
			normalized.length < MIN_MONITORED_TOPIC_LENGTH ||
			normalized.length > MAX_MONITORED_TOPIC_LENGTH
		) {
			throw new Error(
				`Each monitored topic must contain ${MIN_MONITORED_TOPIC_LENGTH}-${MAX_MONITORED_TOPIC_LENGTH} characters`,
			);
		}
		if (!/[\p{L}\p{N}]/u.test(normalized)) {
			throw new Error('Each monitored topic must include a letter or number');
		}
		const key = normalized.toLowerCase();
		if (seen.has(key)) continue;
		seen.add(key);
		topics.push(normalized);
	}
	return topics;
}

function decodeStoredTopics(value: unknown): string[] {
	if (typeof value !== 'string' || value.length > MAX_PERSONALIZATION_BODY_BYTES) return [];
	try {
		const parsed: unknown = JSON.parse(value);
		const rawTopics = Array.isArray(parsed)
			? parsed
			: isRecord(parsed) && Array.isArray(parsed.monitoredTopics)
				? parsed.monitoredTopics
				: [];
		return normalizeMonitoredTopics(rawTopics);
	} catch {
		// A malformed old value should not make recommendations or settings
		// unavailable. The next successful PUT replaces it atomically.
		return [];
	}
}

export async function loadMonitoredTopics(env: Env): Promise<string[]> {
	const row = await env.DB.prepare(`SELECT value FROM _meta WHERE key = ?`)
		.bind(MONITORED_TOPICS_META_KEY)
		.first<MetaRow>();
	return decodeStoredTopics(row?.value);
}

export async function saveMonitoredTopics(env: Env, topics: string[]): Promise<void> {
	// Callers pass already validated values. Keep a second guard here so future
	// callers cannot accidentally persist an unbounded setting.
	const normalized = normalizeMonitoredTopics(topics);
	const value = JSON.stringify({ version: 1, monitoredTopics: normalized });
	await env.DB.prepare(
		`INSERT INTO _meta (key, value) VALUES (?, ?)
		 ON CONFLICT(key) DO UPDATE SET value = excluded.value`,
	)
		.bind(MONITORED_TOPICS_META_KEY, value)
		.run();
}

export async function readBoundedJson(request: Request): Promise<unknown> {
	let body: string;
	try {
		body = await boundedText(request, MAX_PERSONALIZATION_BODY_BYTES);
	} catch (error) {
		if (error instanceof PayloadTooLarge) throw new Error('Request body is too large');
		throw error;
	}
	try {
		return JSON.parse(body) as unknown;
	} catch {
		throw new Error('Request body must be valid JSON');
	}
}
