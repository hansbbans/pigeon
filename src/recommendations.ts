import { loadActiveStories } from './followed-stories';
import { articleMatcher, cleanExcerpt } from './story-matching';
import { digestSections, groupCoverage, placeDiscovery, semanticInterests, storyKind, storyURL, type Discovery } from './discovery';
import { scope } from './recommendation-feedback';
import { ENGAGEMENT_EVENT_TYPES, READER_OPENED_READ_METADATA } from './engagement';
import { scoreRecommendation, type ScoringEventType, type SignalSummary } from './scoring';
import { googleReaderItemId } from './item-identity';
import { fallbackSavedTitle, notSavedFeedSql, SAVED_FEED_KEY } from './saved-items';
import {
	buildTopicProfile,
	MAX_TOPIC_EXCERPT_CHARS,
	scoreTopicPool,
	scoreTopics,
	type TopicLearningEvent,
} from './topic-matching';
import { loadMonitoredTopics, SAVE_RESET_META_KEY } from './topic-preferences';
import { htmlToBoundedText, MAX_RSS_TEXT_CONTENT_SIZE } from './preview-text';
import { batchJsonArrayByBytes, chunkValues, clampedLimit } from './shared';
import type { Env } from './types';
import { ARTICLE_AUTHOR_SQL } from './article-author';
import { paywallFlag } from './paywall';
import { readingLengthFields, type ReadingLengthFields } from './reading-length';
import { apiTimestamp } from './timestamps';

export type RecommendationView = 'for-you' | 'unread' | 'starred';

interface RecommendationCandidate {
	rowid: number;
	id: string;
	feed_key: string;
	source: string;
	title: string;
	author: string | null;
	original_url: string | null;
	received_at: string;
	is_read: number;
	is_starred: number;
	word_count: number | null;
	media_kind: string | null;
	duration_seconds: number | null;
	content_version: number;
	is_paywalled: number | null;
}

interface RecommendationContentRow {
	id: string;
	html_content: string;
	text_content: string | null;
	content_pruned_at: string | null;
}

interface SignalRow {
	item_id: string | null;
	feed_key: string | null;
	event_type: string;
	count: number;
	duration_seconds: number | null;
	max_scroll_depth: number | null;
}

const VALID_VIEWS: readonly RecommendationView[] = ['for-you', 'unread', 'starred'];

const CANDIDATE_POOL_SIZE = 100;
// Freshness alone tops out at 50. For You requires evidence of relevance.
export const FOR_YOU_SCORE_THRESHOLD = 50;
const PER_FEED_CANDIDATE_LIMIT = 25;
const MAX_RECOMMENDATION_CANDIDATES = 1_100;
const MAX_SIGNAL_HISTORY_ROWS = 2_000;
const MAX_TOPIC_HISTORY_ROWS = 600;
// Topic matching only consumes the first MAX_TOPIC_EXCERPT_CHARS of text. Keep
// enough source for markup-heavy entries to reach that excerpt without parsing
// an entire article for every candidate in a recommendation request.
const MAX_TOPIC_HTML_SOURCE_SIZE = MAX_TOPIC_EXCERPT_CHARS * 4;
const MAX_IN_QUERY_BIND_PARAMS = 100;
const TOPIC_LEARNING_EVENT_TYPES = ['more_like_this', 'star', 'not_interested', 'unstar', 'outbound_link'] as const;
// Skips and saves have their own windows so a run of J presses cannot push
// stars and "more like this" out of the topic history.
const MAX_TOPIC_SKIP_ROWS = 200;
const MAX_TOPIC_SAVE_ROWS = 30;
const MAX_TOPIC_READ_ROWS = 200;
// A save's headline carries most of its topic weight; a short excerpt of its
// body is enough and keeps the profile inside the Free plan's CPU budget.
const MAX_TOPIC_SAVE_TEXT_CHARS = 400;
// Skips decay with a 45-day time constant, so older ones barely count; the
// window keeps the skip query's cost flat as reads pile up.
const LEARNING_WINDOW_MS = 180 * 86_400_000;
// Any of these on an article means it was not passed over on its headline.
const NOT_A_SKIP_EVENT_TYPES = ['explicit_open', 'star', 'outbound_link', 'more_like_this', 'not_interested', 'unread'] as const;
const SKIP_MAX_READING_SECONDS = 10;

interface RankedRecommendation {
	id: string;
	feedKey: string;
	source: string;
	title: string;
	receivedAt: string;
	score: number;
	sampleCount: number;
	explanation: string;
	matchedTopics?: string[];
	topicStrength?: number;
}

function compareCandidateRecency(left: RecommendationCandidate, right: RecommendationCandidate): number {
	return right.received_at.localeCompare(left.received_at) || left.id.localeCompare(right.id);
}

function compareRankedRecency(left: RankedRecommendation, right: RankedRecommendation): number {
	return right.receivedAt.localeCompare(left.receivedAt) || left.id.localeCompare(right.id);
}

function isScoringEventType(value: string): value is ScoringEventType {
	return (ENGAGEMENT_EVENT_TYPES as readonly string[]).includes(value);
}

function parseView(raw: string | null): RecommendationView {
	return VALID_VIEWS.includes(raw as RecommendationView) ? (raw as RecommendationView) : 'for-you';
}

function parseLimit(raw: string | null, defaultLimit = 30): number {
	return clampedLimit(raw, defaultLimit, 50);
}

interface RecommendationSnapshotEntry {
	discovery?: Pick<Discovery, 'exploring' | 'section'> & { coverage?: { id: string }[] };
	id: string;
	score: number;
	confidence: number;
	sampleCount: number;
	explanation: string;
	learningState: string;
	matchedTopics: string[];
	topicStrength: number;
}

interface RecommendationSnapshot {
	now: string;
	entries: RecommendationSnapshotEntry[];
	expiresAt: number;
	bytes: number;
}

const MAX_SESSION_BYTES = 8_000_000;
const MAX_SESSIONS = 8;
const SESSION_TTL_MS = 5 * 60_000;
const SESSION_STORAGE_PREFIX = 'recommendations:snapshots:';
const SESSION_INDEX_KEY = `${SESSION_STORAGE_PREFIX}index`;
// Even non-ASCII JSON remains below the SQLite DO's 2 MB value limit.
const SESSION_CHUNK_CHARS = 200_000;
const MAX_SESSION_CHUNKS = Math.ceil(MAX_SESSION_BYTES / SESSION_CHUNK_CHARS);
const SNAPSHOT_ID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
type SessionStorage = Pick<DurableObjectStorage, 'kv' | 'transactionSync'>;
interface StoredSession {
	id: string;
	expiresAt: number;
	bytes: number;
	parts: number;
}

function snapshotPayload(snapshot: Pick<RecommendationSnapshot, 'now' | 'entries'>): string {
	return JSON.stringify({ now: snapshot.now, entries: snapshot.entries });
}

function validSnapshotEntry(value: unknown): value is RecommendationSnapshotEntry {
	if (!value || typeof value !== 'object') return false;
	const entry = value as RecommendationSnapshotEntry;
	return typeof entry.id === 'string' && typeof entry.explanation === 'string'
		&& typeof entry.learningState === 'string'
		&& [entry.score, entry.confidence, entry.sampleCount, entry.topicStrength]
			.every((number) => typeof number === 'number' && Number.isFinite(number))
		&& Array.isArray(entry.matchedTopics) && entry.matchedTopics.every((topic) => typeof topic === 'string')
		&& (entry.discovery === undefined || (entry.discovery && typeof entry.discovery === 'object'
			&& (entry.discovery.section === undefined || typeof entry.discovery.section === 'string')
			&& (entry.discovery.exploring === undefined || entry.discovery.exploring === true)
			&& (entry.discovery.coverage === undefined || (Array.isArray(entry.discovery.coverage) && entry.discovery.coverage.length <= 4
				&& entry.discovery.coverage.every(row => typeof row?.id === 'string' && Object.keys(row).length === 1)))))
		&& Object.keys(entry).length === (entry.discovery === undefined ? 8 : 9);
}

/** Per-object, bounded metadata only. Article bodies never enter this store. */
export class RecommendationSessions {
	private snapshots = new Map<string, RecommendationSnapshot>();
	private persisted = new Map<string, StoredSession>();
	private bytes = 0;

	constructor(private readonly options: {
		clock?: () => number;
		ttlMs?: number;
		maxSessions?: number;
		maxBytes?: number;
		storage?: SessionStorage;
	} = {}) {
		if (options.storage) this.restore();
	}

	private get now(): number { return (this.options.clock ?? Date.now)(); }
	private get maxBytes(): number { return this.options.maxBytes ?? MAX_SESSION_BYTES; }
	private get maxSessions(): number { return this.options.maxSessions ?? MAX_SESSIONS; }
	private get ttlMs(): number { return this.options.ttlMs ?? SESSION_TTL_MS; }

	private chunkKey(id: string, part: number): string {
		return `${SESSION_STORAGE_PREFIX}${id}:${part}`;
	}

	private restore(): void {
		const storage = this.options.storage!;
		const index = storage.kv.get<{ version: number; sessions: StoredSession[] }>(SESSION_INDEX_KEY);
		if (index === undefined) return;
		if (!index || index.version !== 1 || !Array.isArray(index.sessions)
			|| index.sessions.length > this.maxSessions
			|| index.sessions.some((record) => !record || !SNAPSHOT_ID_PATTERN.test(record.id)
				|| !Number.isSafeInteger(record.expiresAt) || !Number.isSafeInteger(record.bytes)
				|| record.bytes <= 0 || record.bytes > this.maxBytes
				|| !Number.isSafeInteger(record.parts) || record.parts < 1 || record.parts > MAX_SESSION_CHUNKS)
			|| new Set(index.sessions.map((record) => record.id)).size !== index.sessions.length
			|| index.sessions.reduce((sum, record) => sum + record.bytes, 0) > this.maxBytes) {
			// Invalid/version-incompatible metadata cannot be used as a cursor.
			// This namespace has at most 8 * 40 chunks and one manifest.
			storage.transactionSync(() => {
				for (const [key] of storage.kv.list({ prefix: SESSION_STORAGE_PREFIX, limit: MAX_SESSIONS * MAX_SESSION_CHUNKS + 1 })) {
					storage.kv.delete(key);
				}
				storage.kv.put(SESSION_INDEX_KEY, { version: 1, sessions: [] });
			});
			return;
		}
		this.persisted = new Map(index.sessions.map((record) => [record.id, record]));
		for (const record of index.sessions) {
			if (record.expiresAt <= this.now || record.expiresAt > this.now + this.ttlMs) continue;
			const chunks: string[] = [];
			let chars = 0;
			for (let part = 0; part < record.parts; part += 1) {
				const chunk = storage.kv.get<unknown>(this.chunkKey(record.id, part));
				if (typeof chunk !== 'string' || chunk.length > SESSION_CHUNK_CHARS) break;
				chars += chunk.length;
				if (chars > record.bytes) break;
				chunks.push(chunk);
			}
			if (chunks.length !== record.parts) continue;
			const payload = chunks.join('');
			if (new TextEncoder().encode(payload).byteLength !== record.bytes) continue;
			try {
				const snapshot = JSON.parse(payload) as RecommendationSnapshot;
				if (typeof snapshot.now !== 'string' || !Number.isFinite(Date.parse(snapshot.now))
					|| !Array.isArray(snapshot.entries) || snapshot.entries.length > MAX_RECOMMENDATION_CANDIDATES
					|| !snapshot.entries.every(validSnapshotEntry)
					|| snapshotPayload(snapshot) !== payload) continue;
				this.snapshots.set(record.id, { ...snapshot, bytes: record.bytes, expiresAt: record.expiresAt });
				this.bytes += record.bytes;
			} catch { /* Corrupt snapshots expire through the normal 410 recovery. */ }
		}
		this.persist(this.snapshots);
	}

	private persist(next: Map<string, RecommendationSnapshot>): void {
		const storage = this.options.storage;
		if (!storage) return;
		const removed = [...this.persisted.values()].filter((record) => !next.has(record.id));
		const added = [...next].filter(([id]) => !this.persisted.has(id));
		if (!removed.length && !added.length) return;
		const records = new Map(this.persisted);
		storage.transactionSync(() => {
			for (const record of removed) {
				for (let part = 0; part < record.parts; part += 1) storage.kv.delete(this.chunkKey(record.id, part));
				records.delete(record.id);
			}
			for (const [id, snapshot] of added) {
				const payload = snapshotPayload(snapshot);
				const parts = Math.ceil(payload.length / SESSION_CHUNK_CHARS);
				for (let part = 0; part < parts; part += 1) {
					storage.kv.put(this.chunkKey(id, part), payload.slice(part * SESSION_CHUNK_CHARS, (part + 1) * SESSION_CHUNK_CHARS));
				}
				records.set(id, { id, parts, bytes: snapshot.bytes, expiresAt: snapshot.expiresAt });
			}
			storage.kv.put(SESSION_INDEX_KEY, { version: 1, sessions: [...records.values()] });
		});
		this.persisted = records;
	}

	private prune(): void {
		const next = new Map([...this.snapshots].filter(([, snapshot]) => snapshot.expiresAt > this.now));
		if (next.size === this.snapshots.size) return;
		this.persist(next);
		this.snapshots = next;
		this.bytes = [...next.values()].reduce((sum, snapshot) => sum + snapshot.bytes, 0);
	}

	create(now: string, ranked: RecommendationSnapshotEntry[]): string | null {
		this.prune();
		if (ranked.length > MAX_RECOMMENDATION_CANDIDATES) return null;
		const entries = ranked.map(({ id, score, confidence, sampleCount, explanation, learningState, matchedTopics, topicStrength, discovery }) =>
			({ id, score, confidence, sampleCount, explanation, learningState, matchedTopics, topicStrength,
				...(discovery ? { discovery: { ...discovery, coverage: discovery.coverage?.map(({ id }) => ({ id })) } } : {}) }));
		const bytes = new TextEncoder().encode(snapshotPayload({ now, entries })).byteLength;
		if (bytes > this.maxBytes || this.maxSessions < 1) return null;
		const next = new Map(this.snapshots);
		let nextBytes = this.bytes;
		while (next.size >= this.maxSessions || nextBytes + bytes > this.maxBytes) {
			const oldest = next.keys().next().value as string | undefined;
			if (!oldest) return null;
			nextBytes -= next.get(oldest)!.bytes;
			next.delete(oldest);
		}
		const id = crypto.randomUUID();
		next.set(id, { now, entries, bytes, expiresAt: this.now + this.ttlMs });
		// Commit new metadata and evictions before exposing the cursor. Failed
		// transactions leave both memory and existing persisted sessions intact.
		this.persist(next);
		this.snapshots = next;
		this.bytes = nextBytes + bytes;
		return id;
	}

	get(id: string): RecommendationSnapshot | undefined {
		this.prune();
		return this.snapshots.get(id);
	}
}

// Direct/local callers reuse sessions for the same environment. Production
// passes the Durable Object's own store, keeping account/object state separate.
const defaultSessions = new WeakMap<object, RecommendationSessions>();
function sessionsForEnvironment(env: Env): RecommendationSessions {
	let sessions = defaultSessions.get(env);
	if (!sessions) {
		sessions = new RecommendationSessions();
		defaultSessions.set(env, sessions);
	}
	return sessions;
}

function parseContinuation(raw: string | null): { id: string; offset: number } | 'legacy' | null {
	if (raw === null) return null;
	const legacy = /^v1:([1-9]\d*):(.+)$/.exec(raw);
	if (legacy && Number(legacy[1]) <= MAX_RECOMMENDATION_CANDIDATES
		&& /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{3})?Z$/.test(legacy[2])
		&& Number.isFinite(Date.parse(legacy[2]))
		&& new Date(legacy[2]).toISOString().replace('.000Z', 'Z') === legacy[2].replace('.000Z', 'Z')) return 'legacy';
	const match = /^v2:([0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}):([1-9]\d*)$/.exec(raw);
	const offset = Number(match?.[2]);
	if (!match || !Number.isSafeInteger(offset) || offset >= MAX_RECOMMENDATION_CANDIDATES) {
		throw new Error('Invalid recommendation continuation');
	}
	return { id: match[1], offset };
}

function expiredContinuation(): Response {
	return Response.json({
		error: 'Recommendation continuation expired; reload recommendations',
		code: 'recommendation_continuation_expired',
	}, { status: 410 });
}

const PER_ITEM_EVENT_CAPS: Record<ScoringEventType, number> = {
	explicit_open: 1,
	active_reading: 1,
	scroll_depth: 1,
	outbound_link: 1,
	star: 1,
	unstar: 1,
	more_like_this: 1,
	not_interested: 1,
	read: 1,
	unread: 1,
	bulk_mark_all_read: 0,
};

function evidenceForRow(eventType: ScoringEventType, count: number, durationSeconds: number, maxScrollDepth: number): number {
	if (eventType === 'bulk_mark_all_read') return 0;
	if (eventType === 'active_reading') return durationSeconds >= 15 ? 1 : 0;
	if (eventType === 'scroll_depth') return maxScrollDepth >= 0.25 ? 1 : 0;
	return Math.min(Math.max(count, 0), PER_ITEM_EVENT_CAPS[eventType]);
}

function addSignal(
	map: Map<string, SignalSummary>,
	key: string,
	row: SignalRow,
	eventType: ScoringEventType,
): void {
	const maxCount = PER_ITEM_EVENT_CAPS[eventType];
	const signals = map.get(key) ?? {};
	const count = Math.min(Math.max(Number(row.count) || 0, 0), maxCount);
	signals[eventType] = Math.min((signals[eventType] ?? 0) + count, maxCount);
	if (eventType === 'active_reading') {
		signals.activeReadingSeconds = (signals.activeReadingSeconds ?? 0) + Math.min(Math.max(Number(row.duration_seconds) || 0, 0), 300);
	}
	if (eventType === 'scroll_depth') {
		signals.maxScrollDepth = Math.max(signals.maxScrollDepth ?? 0, Math.min(Math.max(Number(row.max_scroll_depth) || 0, 0), 1));
	}
	signals.evidenceCount = Math.min(24, (signals.evidenceCount ?? 0) + evidenceForRow(
		eventType,
		Number(row.count) || 0,
		Number(row.duration_seconds) || 0,
		Number(row.max_scroll_depth) || 0,
	));
	map.set(key, signals);
}

async function loadItemSignals(
	env: Env,
	feedKeys: string[],
): Promise<Map<string, SignalSummary>> {
	const itemSignals = new Map<string, SignalSummary>();
	if (feedKeys.length === 0) {
		return itemSignals;
	}

	const uniqueFeedKeys = [...new Set(feedKeys)];
	const signalPages = await Promise.all(
		chunkValues(uniqueFeedKeys, MAX_IN_QUERY_BIND_PARAMS).map((feedKeyChunk) => {
			const placeholders = feedKeyChunk.map(() => '?').join(',');
			return env.DB.prepare(
				`WITH recent_feed_events AS (
					SELECT item_id, feed_key, event_type, duration_seconds, scroll_depth
					  FROM engagement_events
					 WHERE event_type <> 'bulk_mark_all_read'
					   AND (event_type NOT IN ('not_interested','more_like_this') OR metadata_json IS NULL)
					   AND feed_key IN (${placeholders})
					 ORDER BY occurred_at DESC, id DESC
					 LIMIT ${MAX_SIGNAL_HISTORY_ROWS}
				)
				SELECT item_id, feed_key, event_type, COUNT(*) AS count,
				       SUM(COALESCE(duration_seconds, 0)) AS duration_seconds,
				       MAX(COALESCE(scroll_depth, 0)) AS max_scroll_depth
				  FROM recent_feed_events
				 GROUP BY item_id, feed_key, event_type`,
			)
				.bind(...feedKeyChunk)
				.all<SignalRow>();
		}),
	);

	for (const row of signalPages.flatMap((page) => page.results)) {
		if (!isScoringEventType(row.event_type) || row.event_type === 'bulk_mark_all_read') {
			continue;
		}
		if (row.item_id) {
			addSignal(itemSignals, row.item_id, row, row.event_type);
		}
	}

	return itemSignals;
}

interface TopicLearningRow {
	reading_seconds: number | null;
	expected_seconds: number | null;
	item_id: string | null;
	event_type: string;
	occurred_at: string;
	title: string | null;
	text_source: string | null;
	text_source_is_html: number;
}

function boundPlainText(value: string | null): string | null {
	const normalized = (value ?? '').replace(/\s+/g, ' ').trim().slice(0, MAX_RSS_TEXT_CONTENT_SIZE);
	return normalized || null;
}

const TOPIC_TEXT_SOURCE_SQL = (alias: string) => `CASE WHEN NULLIF(TRIM(${alias}.text_content), '') IS NULL
			            THEN substr(COALESCE(${alias}.html_content, ''), 1, ${MAX_TOPIC_HTML_SOURCE_SIZE})
			            ELSE substr(${alias}.text_content, 1, ${MAX_TOPIC_EXCERPT_CHARS})
			       END AS text_source,
			       CASE WHEN NULLIF(TRIM(${alias}.text_content), '') IS NULL THEN 1 ELSE 0 END AS text_source_is_html`;

function topicText(row: Pick<TopicLearningRow, 'text_source' | 'text_source_is_html'>): string | null {
	return row.text_source_is_html === 1 ? htmlToBoundedText(row.text_source ?? '') : boundPlainText(row.text_source);
}

function isFallbackSavedTitle(title: string | null, url: string | null): boolean {
	if (!title || !url) return false;
	try {
		return title === fallbackSavedTitle(url);
	} catch {
		return false;
	}
}

/**
 * Item-level events the topic profile learns from: deliberate feedback, skips,
 * saves and meaningful reads.
 *
 * A skip is a read the web reader made by itself for a story the reader moved
 * to (tagged READER_OPENED_READ_METADATA), in the last 180 days, outside Read
 * It Later, with no open, star, link, "more like this", "not interested" or
 * unread, and under 10 seconds of reading: passed over on its headline. It
 * carries only the headline.
 *
 * A save is a Read It Later item whose extraction is done, dated when it was
 * saved: until then its title is link text ("here") or the URL. Only its
 * extracted plain text is read, never HTML, to keep CPU low. A title that is
 * still the URL fallback is not a topic, whichever event brings the item in.
 */
export async function loadTopicLearningEvents(env: Env, now: string): Promise<TopicLearningEvent[]> {
	// An ISO timestamp the Worker made itself, so it is safe to inline.
	const windowStart = new Date(Date.parse(now) - LEARNING_WINDOW_MS).toISOString();
	const eventTypes = TOPIC_LEARNING_EVENT_TYPES.map((eventType) => `'${eventType}'`).join(', ');
	const notSkipTypes = NOT_A_SKIP_EVENT_TYPES.map((eventType) => `'${eventType}'`).join(', ');
	// One statement for all sources: For You runs close to D1's
	// per-request query budget. Every value here is a constant, so nothing is bound.
	const { results } = await env.DB.prepare(
		`WITH recent_topic_events AS (
			SELECT e.item_id, CASE WHEN e.metadata_json = '${scope('less_like_this')}' THEN 'less_like_this' ELSE e.event_type END AS event_type, e.occurred_at
			  FROM engagement_events e
			 WHERE e.event_type IN (${eventTypes})
			   AND (e.metadata_json IS NULL OR e.metadata_json = '${scope('less_like_this')}')
			 ORDER BY e.occurred_at DESC, e.id DESC
			 LIMIT ${MAX_TOPIC_HISTORY_ROWS}
		), recent_skips AS (
			SELECT r.item_id, MAX(r.occurred_at) AS occurred_at
			  FROM engagement_events r
			  JOIN items si ON si.id = r.item_id
			 WHERE r.occurred_at >= '${windowStart}'
			   AND r.event_type = 'read'
			   AND r.metadata_json = '${READER_OPENED_READ_METADATA}'
			   AND si.feed_key <> '${SAVED_FEED_KEY}'
			   AND NOT EXISTS (
			     SELECT 1 FROM engagement_events x
			      WHERE x.item_id = r.item_id AND x.event_type IN (${notSkipTypes}))
			   AND COALESCE((
			     SELECT SUM(x.duration_seconds) FROM engagement_events x
			      WHERE x.item_id = r.item_id AND x.event_type = 'active_reading'), 0) < ${SKIP_MAX_READING_SECONDS}
			 GROUP BY r.item_id
			 ORDER BY occurred_at DESC, r.item_id
			 LIMIT ${MAX_TOPIC_SKIP_ROWS}
		), recent_saves AS (
			SELECT id, received_at
			  FROM items
			 WHERE feed_key = '${SAVED_FEED_KEY}' AND extraction_state = 'done'
			   AND julianday(received_at) > COALESCE((SELECT julianday(value) FROM _meta WHERE key = '${SAVE_RESET_META_KEY}'), 0)
			 ORDER BY received_at DESC, id
			 LIMIT ${MAX_TOPIC_SAVE_ROWS}
		), meaningful_reads AS (
			SELECT r.item_id, MAX(r.occurred_at) AS occurred_at, SUM(r.duration_seconds) AS seconds
			  FROM engagement_events r
			 WHERE r.event_type = 'active_reading' AND r.occurred_at >= '${windowStart}'
			   AND NOT EXISTS (SELECT 1 FROM engagement_events x WHERE x.item_id = r.item_id AND x.event_type = 'not_interested' AND (x.metadata_json IS NULL OR x.metadata_json = '${scope('less_like_this')}'))
			   AND NOT EXISTS (SELECT 1 FROM recent_topic_events e WHERE e.item_id = r.item_id)
			   AND NOT EXISTS (SELECT 1 FROM recent_saves s WHERE s.id = r.item_id)
			 GROUP BY r.item_id
			HAVING SUM(duration_seconds) >= 15
			 ORDER BY occurred_at DESC, item_id
			 LIMIT ${MAX_TOPIC_READ_ROWS}
		)
			SELECT e.item_id, e.event_type, e.occurred_at, i.subject AS title,
			       CASE WHEN i.feed_key = '${SAVED_FEED_KEY}' THEN i.original_url END AS original_url,
			       ${TOPIC_TEXT_SOURCE_SQL('i')}, NULL AS reading_seconds, NULL AS expected_seconds
			  FROM recent_topic_events e
			  LEFT JOIN items i ON i.id = e.item_id
		UNION ALL
			SELECT s.item_id, 'skip', s.occurred_at, i.subject, NULL, NULL, 0, NULL, NULL
			  FROM recent_skips s
			  JOIN items i ON i.id = s.item_id
		UNION ALL
			SELECT v.id, 'save', v.received_at, i.subject, i.original_url,
			       substr(i.text_content, 1, ${MAX_TOPIC_SAVE_TEXT_CHARS}), 0, NULL, NULL
			  FROM recent_saves v
			  JOIN items i ON i.id = v.id
		UNION ALL
			SELECT r.item_id, 'active_reading', r.occurred_at, i.subject,
			       CASE WHEN i.feed_key = '${SAVED_FEED_KEY}' THEN i.original_url END,
			       ${TOPIC_TEXT_SOURCE_SQL('i')}, r.seconds,
			       CASE WHEN i.media_kind = 'video' THEN i.duration_seconds ELSE i.word_count * 60.0 / 230 END
			  FROM meaningful_reads r
			  JOIN items i ON i.id = r.item_id`,
	).all<TopicLearningRow & { original_url: string | null }>();

	return results.flatMap((row): TopicLearningEvent[] => {
		if (!row.item_id) return [];
		if (row.event_type === 'skip') {
			return [{ itemId: row.item_id, eventType: 'skip', occurredAt: row.occurred_at, title: row.title, text: null }];
		}
		// original_url is selected only for Read It Later items.
		const title = isFallbackSavedTitle(row.title, row.original_url) ? null : row.title;
		const text = topicText(row);
		if (row.event_type === 'save' && !title && !text) return [];
		const event = { itemId: row.item_id, eventType: row.event_type, occurredAt: row.occurred_at, title, text };
		if (row.event_type !== 'active_reading') return [event];
		// A substantial fraction of a short piece counts too. Unknown lengths
		// use elapsed time alone. No amount of dwell is worth a star (8).
		const seconds = row.reading_seconds ?? 0;
		const substantial = row.expected_seconds && row.expected_seconds > 0 && seconds >= row.expected_seconds * 0.7;
		return [{ ...event, readingWeight: substantial ? 4 : seconds >= 60 ? 3 : seconds >= 30 ? 2 : 1 }];
	});
}

interface CandidateExcerptRow {
	digest_html?: string | null;
	id: string;
	text_source: string | null;
	text_source_is_html: number;
}

async function loadCandidateExcerpts(env: Env, itemIds: string[], digestIds: Set<string>): Promise<Map<string, string>> {
	const excerpts = new Map<string, string>();
	const uniqueItemIds = [...new Set(itemIds)];
	if (uniqueItemIds.length === 0) return excerpts;

	const pages = await Promise.all(
		[false, true].flatMap(digest => chunkValues(uniqueItemIds.filter(id => digestIds.has(id) === digest), MAX_IN_QUERY_BIND_PARAMS)
			.map(itemIdChunk => ({ itemIdChunk, digest }))).map(({ itemIdChunk, digest }) => {
			const placeholders = itemIdChunk.map(() => '?').join(',');
			return env.DB.prepare(
				`SELECT id,
				        ${digest ? 'substr(html_content, 1, ' + MAX_TOPIC_HTML_SOURCE_SIZE + ') AS digest_html,' : ''}
				        CASE WHEN NULLIF(TRIM(text_content), '') IS NULL
				             THEN substr(COALESCE(html_content, ''), 1, ${MAX_TOPIC_HTML_SOURCE_SIZE})
				             ELSE substr(text_content, 1, ${digest ? MAX_RSS_TEXT_CONTENT_SIZE : MAX_TOPIC_EXCERPT_CHARS})
				        END AS text_source,
				        CASE WHEN NULLIF(TRIM(text_content), '') IS NULL THEN 1 ELSE 0 END AS text_source_is_html
				   FROM items
				  WHERE id IN (${placeholders})`,
			)
				.bind(...itemIdChunk)
				.all<CandidateExcerptRow>();
		}),
	);
	for (const row of pages.flatMap((page) => page.results)) {
		const source = row.text_source ?? '';
		// RSS text is whitespace-normalized at ingestion. Prefer the original
		// structure when available, falling back to plain-text newsletter breaks.
		if (row.digest_html && /<(?:h[1-4]|li)\b/i.test(row.digest_html)) {
			const marked = row.digest_html.replace(/<(?:h[1-4]|li)\b/gi, ' §§§ $&');
			const structured = htmlToBoundedText(marked)?.replaceAll('§§§', '\n\n');
			if (structured && digestSections(structured).length) {
				excerpts.set(row.id, structured);
				continue;
			}
		}
		excerpts.set(row.id, row.text_source_is_html ? htmlToBoundedText(source) ?? '' : source);
	}
	return excerpts;
}

/** Every view leaves out Read It Later items: they live only in their own section. */
function candidateWhere(view: RecommendationView): string {
	return `AND ${notSavedFeedSql('f.source_type')} ${candidateViewWhere(view)}`;
}

function candidateViewWhere(view: RecommendationView): string {
	return view === 'for-you'
		? `AND i.is_read = 0
		   AND NOT EXISTS (
		     SELECT 1 FROM engagement_events excluded
		      WHERE excluded.item_id = i.id AND excluded.event_type = 'not_interested'
			        AND COALESCE(excluded.metadata_json,'') NOT IN ('${scope('less_like_this')}', '${scope('mute_source')}')
			   )
			   AND NOT EXISTS (
			     SELECT 1 FROM engagement_events muted
			      WHERE muted.feed_key = i.feed_key AND muted.event_type = 'not_interested'
			        AND muted.metadata_json = '${scope('mute_source')}'
		   )`
		: view === 'unread'
			? 'AND i.is_read = 0'
			: 'AND i.is_starred = 1';
}

const CANDIDATE_COLUMNS = `i.rowid, i.id, i.feed_key,
	COALESCE(f.custom_title, f.display_name) AS source,
	${ARTICLE_AUTHOR_SQL} AS author, i.subject AS title, i.original_url,
	i.received_at, i.is_read, i.is_starred,
	i.word_count, i.media_kind, i.duration_seconds, i.content_version, i.is_paywalled`;

export async function loadRecommendationCandidates(
	env: Env,
	view: RecommendationView,
	limit: number,
): Promise<RecommendationCandidate[]> {
	const where = candidateWhere(view);
	const poolLimit = Math.max(limit, CANDIDATE_POOL_SIZE);
	const initial = await env.DB.prepare(
		`SELECT ${CANDIDATE_COLUMNS}
		   FROM items i
		   JOIN feeds f ON f.feed_key = i.feed_key
		  WHERE f.is_active = 1 ${where}
		  ORDER BY i.received_at DESC, i.rowid DESC
		  LIMIT ?`,
	)
		.bind(poolLimit)
		.all<RecommendationCandidate>();

	if (view !== 'for-you' || initial.results.length < CANDIDATE_POOL_SIZE) return datedCandidates(initial.results);

	// A correlated, indexed top-25 lookup per feed. Expand only rowids so even
	// long article IDs cannot overflow a JSON cell. Round-robin before LIMIT
	// gives quiet feeds a first pick without one D1 statement per publisher.
	const slices = await env.DB.prepare(
		`SELECT ${CANDIDATE_COLUMNS}, slot.key AS feed_rank
		   FROM feeds f
		   CROSS JOIN json_each((
		     SELECT json_group_array(candidate_row) FROM (
		       SELECT i.rowid AS candidate_row FROM items i
		        WHERE i.feed_key = f.feed_key ${candidateViewWhere(view)}
		        ORDER BY i.received_at DESC, i.rowid DESC LIMIT ${PER_FEED_CANDIDATE_LIMIT}
		     )
		   )) slot
		   CROSS JOIN items i ON i.rowid = slot.value
		  WHERE f.is_active = 1 AND ${notSavedFeedSql('f.source_type')}
		  ORDER BY slot.key, i.received_at DESC, i.rowid DESC
		  LIMIT ${MAX_RECOMMENDATION_CANDIDATES}`,
	).all<RecommendationCandidate & { feed_rank: number }>();
	const unique = new Map<string, RecommendationCandidate>();
	for (const item of slices.results) if (item.feed_rank === 0) unique.set(item.id, item);
	for (const item of initial.results) unique.set(item.id, item);
	for (const item of slices.results) unique.set(item.id, item);
	return datedCandidates([...unique.values()].slice(0, MAX_RECOMMENDATION_CANDIDATES));
}

/**
 * Candidates with ISO 8601 UTC received_at values. The app decodes receivedAt
 * as an ISO 8601 date and ranking reads it as freshness, so a legacy SQLite
 * datetime is converted and an item without a readable time is left out.
 */
function datedCandidates(candidates: RecommendationCandidate[]): RecommendationCandidate[] {
	return candidates.flatMap((candidate) => {
		const receivedAt = apiTimestamp(candidate.received_at);
		if (!receivedAt) return [];
		return [receivedAt === candidate.received_at ? candidate : { ...candidate, received_at: receivedAt }];
	});
}

// Edition snapshots keep read stories in place. Recheck the source and date
// without applying the unread filter or loading article bodies.
export async function loadEditionMetadata(env: Env, ids: string[]) {
	const { results } = await env.DB.prepare(
		`SELECT ${CANDIDATE_COLUMNS}
		   FROM json_each(?) requested JOIN items i ON i.id = requested.value
		   JOIN feeds f ON f.feed_key = i.feed_key
		  WHERE f.is_active = 1 AND ${notSavedFeedSql('f.source_type')}`,
	).bind(JSON.stringify(ids)).all<RecommendationCandidate>();
	return new Map(datedCandidates(results).map(row => [row.id, row]));
}

async function loadRecommendationContent(
	env: Env,
	itemIds: string[],
): Promise<Map<string, { html: string; text: string | null; isBodyPruned: boolean }>> {
	const content = new Map<string, { html: string; text: string | null; isBodyPruned: boolean }>();
	if (itemIds.length === 0) {
		return content;
	}

	const uniqueItemIds = [...new Set(itemIds)];
	const pages = await Promise.all(
		chunkValues(uniqueItemIds, MAX_IN_QUERY_BIND_PARAMS).map((itemIdChunk) => {
			const placeholders = itemIdChunk.map(() => '?').join(',');
			return env.DB.prepare(
				`SELECT id, html_content, text_content, content_pruned_at
				   FROM items
				  WHERE id IN (${placeholders})`,
			)
				.bind(...itemIdChunk)
				.all<RecommendationContentRow>();
		}),
	);

	for (const row of pages.flatMap((page) => page.results)) {
		content.set(row.id, { html: row.html_content, text: row.text_content, isBodyPruned: row.content_pruned_at != null });
	}
	return content;
}

interface RecommendationPageRow extends RecommendationCandidate, RecommendationContentRow {
	ordinal: number;
	eligible_count: number;
}

function snapshotMembershipPages(entries: RecommendationSnapshotEntry[], offset: number): Array<{ offset: number; length: number; membership: string }> {
	return batchJsonArrayByBytes(
		entries.map((entry) => entry.id),
		{ startOffset: offset, errorMessage: 'Recommendation identifier exceeds database parameter limit' },
	).map(({ offset: batchOffset, length, json }) => ({ offset: batchOffset, length, membership: json }));
}

async function loadForYouPage(env: Env, entries: RecommendationSnapshotEntry[], offset: number, limit: number) {
	const items: Array<RecommendationSnapshotEntry & ReadingLengthFields & {
		readerId: string; feedKey: string; source: string; author: string | null; title: string;
		originalURL: string | null; receivedAt: string; isRead: boolean; isStarred: boolean;
		html: string; text: string | null; isBodyPruned: boolean; isPaywalled: boolean;
	}> = [];
	let nextOffset = offset;
	let hasMore = false;
	const membershipPages = snapshotMembershipPages(entries, offset);
	for (let pageIndex = 0; pageIndex < membershipPages.length; pageIndex += 1) {
		const page = membershipPages[pageIndex];
		const capacity = limit - items.length;
		// One row read owns eligibility, metadata, and body. A deletion between
		// earlier ranking/count reads and this statement cannot create a phantom
		// story with an empty body. JSON ordinals preserve the snapshot's order.
		const { results } = await env.DB.prepare(
			`WITH eligible_ids AS (
				SELECT CAST(snapshot_item.key AS INTEGER) AS ordinal, i.id
				FROM json_each(?) snapshot_item
				JOIN items i ON i.id = snapshot_item.value
				JOIN feeds f ON f.feed_key = i.feed_key
				WHERE f.is_active = 1 ${candidateWhere('for-you')}
			 )
			 SELECT eligible_ids.ordinal, ${CANDIDATE_COLUMNS}, i.html_content, i.text_content, i.content_pruned_at,
			        (SELECT COUNT(*) FROM eligible_ids) AS eligible_count
			 FROM eligible_ids
			 JOIN items i ON i.id = eligible_ids.id
			 JOIN feeds f ON f.feed_key = i.feed_key
			 ORDER BY eligible_ids.ordinal
			 LIMIT ?`,
		).bind(page.membership, capacity).all<RecommendationPageRow>();
		for (const row of results) {
			const entry = entries[page.offset + row.ordinal];
			// Ranking already left out undated items; this guards a row rewritten since.
			const receivedAt = apiTimestamp(row.received_at);
			if (!receivedAt) continue;
			items.push({ ...entry, readerId: googleReaderItemId(row.rowid), feedKey: row.feed_key, source: row.source,
				author: row.author, title: row.title, originalURL: row.original_url, receivedAt,
				isRead: row.is_read === 1, isStarred: row.is_starred === 1,
				html: row.html_content, text: row.text_content, isBodyPruned: row.content_pruned_at != null,
				isPaywalled: paywallFlag(row.is_paywalled, row.html_content),
				...readingLengthFields(row) });
		}
		if (results.length === capacity) {
			nextOffset = page.offset + results.at(-1)!.ordinal + 1;
			// Tail membership uses the same SQL snapshot, so undoing a read
			// between the earlier count and this page cannot hide unseen stories.
			hasMore = results[0].eligible_count > capacity || pageIndex + 1 < membershipPages.length;
			break;
		}
		nextOffset = page.offset + page.length;
	}
	// Only IDs survive in the snapshot. Re-check alternate coverage too, so
	// a read, deletion or source mute on an earlier page takes effect here.
	const ids = items.flatMap(item => item.discovery?.coverage?.map(row => row.id) ?? []);
	if (ids.length) {
		const alternatives = new Map<string, NonNullable<Discovery['coverage']>[number]>();
		for (const { json } of batchJsonArrayByBytes(ids, { errorMessage: 'Coverage identifier exceeds database parameter limit' })) {
			const { results } = await env.DB.prepare(
				`SELECT i.id, COALESCE(f.custom_title, f.display_name) AS source, i.original_url AS url
				   FROM json_each(?) requested JOIN items i ON i.id = requested.value
				   JOIN feeds f ON f.feed_key = i.feed_key
				  WHERE f.is_active = 1 ${candidateWhere('for-you')}`,
			).bind(json).all<{ id: string; source: string; url: string | null }>();
			for (const row of results) alternatives.set(row.id, {
				id: row.id, source: row.source.slice(0, 120), url: storyURL(row.url) ? row.url : null,
			});
		}
		for (const item of items) if (item.discovery?.coverage) {
			const coverage = item.discovery.coverage.flatMap(({ id }) => alternatives.get(id) ?? []);
			item.discovery = { ...item.discovery, coverage: coverage.length ? coverage : undefined };
		}
	}
	return { items, nextOffset, hasMore };
}

async function continueRecommendations(env: Env, sessions: RecommendationSessions, cursor: { id: string; offset: number }, limit: number): Promise<Response> {
	const snapshot = sessions.get(cursor.id);
	if (!snapshot) return expiredContinuation();
	if (cursor.offset >= snapshot.entries.length) {
		return Response.json({ error: 'Invalid recommendation continuation', code: 'invalid_recommendation_continuation' }, { status: 400 });
	}
	// The total is advisory across concurrent changes. Actual page membership
	// and its continuation come from the same atomic row read below.
	const eligiblePages = await Promise.all(chunkValues(snapshot.entries.map((entry) => entry.id), MAX_IN_QUERY_BIND_PARAMS).map((ids) =>
		env.DB.prepare(`SELECT i.id FROM items i JOIN feeds f ON f.feed_key = i.feed_key
		 WHERE f.is_active = 1 ${candidateWhere('for-you')} AND i.id IN (${ids.map(() => '?').join(',')})`)
			.bind(...ids).all<{ id: string }>()));
	const eligible = new Set(eligiblePages.flatMap((page) => page.results.map((row) => row.id)));
	const page = await loadForYouPage(env, snapshot.entries, cursor.offset, limit);
	return Response.json({
		generatedAt: snapshot.now, view: 'for-you', totalCount: eligible.size,
		continuation: page.hasMore ? `v2:${cursor.id}:${page.nextOffset}` : null,
		items: page.items,
	});
}

// Shared with the offline evaluator, which supplies only previously observed
// candidates and reconstructs history as of each list session.
export async function rankCandidates(
	env: Env, candidates: RecommendationCandidate[], view: RecommendationView, limit: number, now: string,
	format: 'recommendations' | 'edition' = 'recommendations',
) {
	const [itemSignals, history, monitoredTopics, preferences, stories] = await Promise.all([
		loadItemSignals(env, candidates.map((candidate) => candidate.feed_key)),
		loadTopicLearningEvents(env, now),
		loadMonitoredTopics(env),
		env.DB.prepare(
			`SELECT e.metadata_json AS preference, i.original_url AS url
			   FROM engagement_events e LEFT JOIN items i ON i.id = e.item_id
			  WHERE e.metadata_json IN (?, ?)
			  ORDER BY e.event_type, e.occurred_at DESC LIMIT 101`,
		).bind(scope('more_analysis'), scope('already_known')).all<{ preference: string; url: string | null }>(),
		// Daily Edition applies its own follow boost when assembling the edition.
		view === 'for-you' && format === 'recommendations' ? loadActiveStories(env) : [],
	]);
	const longForm = preferences.results.some(row => row.preference === scope('more_analysis'));
	const known = new Set(preferences.results.filter(row => row.preference === scope('already_known')).map(row => storyURL(row.url)).filter(Boolean));
	if (view === 'for-you' && known.size) candidates = candidates.filter(item => !known.has(storyURL(item.original_url)));
	const topicProfile = buildTopicProfile(history, now);
	const hasTopicSignals = stories.length > 0 || monitoredTopics.length > 0 || topicProfile.entries.size > 0;
	const topicItemIds = !hasTopicSignals
		? []
		: view === 'for-you'
			? candidates.map((candidate) => candidate.id)
			: candidates.slice().sort(compareCandidateRecency).slice(0, limit).map((candidate) => candidate.id);
	const digestIds = new Set(candidates.filter(candidate =>
		/\b(?:digest|roundup|briefing|newsletter|weekly|links|highlights)\b/i.test(candidate.title)).map(c => c.id));
	const excerptsById = await loadCandidateExcerpts(env, topicItemIds, digestIds);
	const articles = candidates.map(candidate => {
		const text = excerptsById.get(candidate.id) ?? null;
		const sections = text && digestIds.has(candidate.id) ? digestSections(text) : [];
		// Avoid mixing unrelated sections into a single, inflated topic score.
		return { itemId: candidate.id, title: candidate.title, text: sections.length ? null : text, sections };
	});
	const topics = scoreTopicPool(articles, monitoredTopics, topicProfile);
	const semantic = history.length ? semanticInterests(articles, history, now) : undefined;
	const explore = new Set<string>();
	const hasInterests = [...topicProfile.entries.values()].some(entry => entry.weight > 0);
	const ranked = candidates.map((candidate, index) => {
		const candidateItemSignals = itemSignals.get(candidate.id) ?? {};
		const article = articles[index];
		let topic = topics[index];
		let affinity = semantic?.(article);
		let section: string | undefined;
		if (article.sections.length) {
			let best = Math.max(0, topic.learnedBoost + topic.monitoredBoost + (affinity?.boost ?? 0));
			for (const part of article.sections) {
				const unit = { ...part, itemId: candidate.id };
				const match = scoreTopics(unit, monitoredTopics, topicProfile);
				const similar = semantic?.(unit);
				const strength = match.learnedBoost + match.monitoredBoost + (similar?.boost ?? 0);
				if (strength <= best || match.monitoredBoost < topics[index].monitoredBoost) continue;
				best = strength;
				topic = match;
				affinity = similar;
				section = part.title ?? undefined;
			}
		}
		let followedStoryTitle: string | undefined;
		if (stories.length && !candidate.is_read) {
			const matches = articleMatcher(candidate.title, cleanExcerpt(excerptsById.get(candidate.id) ?? ''));
			followedStoryTitle = stories.find(story => matches(story.terms))?.title;
			if (followedStoryTitle) {
				topic = {
					...topic, monitoredMatches: [followedStoryTitle, ...topic.monitoredMatches],
					monitoredBoost: Math.min(45, topic.monitoredBoost + 40),
				};
			}
		}
		const kind = storyKind(section ?? candidate.title, candidate.word_count);
		const analysis = kind === 'analysis' || kind === 'research';
		const analysisBoost = longForm && analysis && (candidate.word_count ?? 0) >= 800 ? 12 : 0;
		const semanticBoost = affinity?.boost ?? 0;
		const itemSampleCount = candidateItemSignals.evidenceCount ?? 0;
		const hasTopicEvidence = semanticBoost !== 0 || topic.monitoredMatches.length > 0
			|| topic.learnedMatches.length > 0
			|| topic.learnedNegativeMatches.length > 0;
		const scoring = scoreRecommendation({
			receivedAt: candidate.received_at,
			now,
			isStarred: candidate.is_starred === 1,
			itemSignals: candidateItemSignals,
			kind, semanticBoost, analysisBoost,
			// Each item/event kind contributes at most one confidence sample. Reading
			// heartbeats contribute duration, not repeated evidence.
			sampleCount: itemSampleCount > 0
				? itemSampleCount
				: hasTopicEvidence
					? Math.min(24, topic.evidenceCount + (topic.monitoredMatches.length > 0 ? 1 : 0))
					: analysisBoost ? 1 : 0,
			topic,
		});

		if (semanticBoost > 0 && !topic.learnedMatches.length && !topic.monitoredMatches.length && !candidate.is_starred && !itemSampleCount) {
			scoring.explanation = `Related to your interest in ${affinity!.label}.`;
		} else if (analysisBoost && !hasTopicEvidence) {
			scoring.explanation = 'You asked for more long-form analysis.';
		}
		if (section) scoring.explanation = `In this issue, “${section}”. ${scoring.explanation}`;
		if (followedStoryTitle) scoring.explanation = `Matches a story you follow: ${followedStoryTitle}.`;
		if (view === 'for-you' && !section && scoring.score + 6 > FOR_YOU_SCORE_THRESHOLD && hasInterests && !candidate.is_starred && !itemSampleCount
			&& !topic.monitoredMatches.length && topic.learnedBoost >= 0 && topic.learnedBoost < 4
			&& semanticBoost === 0 && (candidate.word_count ?? 0) >= 800 && kind !== 'flash' && kind !== 'news'
			&& !topic.learnedNegativeMatches.length && !topic.learnedMatches.length) {
			explore.add(candidate.id);
		}
		const discovery: Discovery | undefined = section ? { section } : undefined;

		return {
			id: candidate.id,
			readerId: googleReaderItemId(candidate.rowid),
			feedKey: candidate.feed_key,
			source: candidate.source,
			author: candidate.author,
			title: candidate.title,
			originalURL: candidate.original_url,
			receivedAt: candidate.received_at,
			isRead: candidate.is_read === 1,
			isStarred: candidate.is_starred === 1,
			...readingLengthFields(candidate),
			matchedTopics: [...new Set([...topic.monitoredMatches, ...topic.learnedMatches])],
			topicStrength: topic.monitoredBoost + Math.max(topic.learnedBoost, 0),
			...scoring,
			...(discovery ? { discovery } : {}),
		};
	});

	ranked.sort((left, right) => {
		if (view === 'for-you' && right.score !== left.score) {
			return right.score - left.score;
		}
		return compareRankedRecency(left, right);
	});
	// Editions apply followed-story boosts before grouping the entire pool,
	// including fresh stories below the For You threshold.
	if (view !== 'for-you' || format === 'edition') return ranked;
	const grouped = groupCoverage(ranked.filter(item => item.score > FOR_YOU_SCORE_THRESHOLD || explore.has(item.id)));
	const qualified = grouped.filter(item => item.score > FOR_YOU_SCORE_THRESHOLD);
	const reserve = grouped.filter(item => item.score <= FOR_YOU_SCORE_THRESHOLD);
	placeDiscovery(qualified, explore, now, reserve);
	return [...qualified, ...ranked.filter(item => item.score <= FOR_YOU_SCORE_THRESHOLD)];
}

export async function handleRecommendations(request: Request, env: Env, sessions = sessionsForEnvironment(env)): Promise<Response> {
	const url = new URL(request.url);
	const view = parseView(url.searchParams.get('view'));
	const limit = parseLimit(url.searchParams.get('limit'), view === 'for-you' ? 50 : 30);
	// content=none: For You's whole qualifying pool in one response, with each
	// story's contentVersion and stored paywall flag, and no bodies. Clients
	// that cache bodies then fetch only new or changed ones
	// (stream/items/contents) instead of every page.
	const bodiless = view === 'for-you' && url.searchParams.get('content') === 'none';
	let cursor: ReturnType<typeof parseContinuation> = null;
	try {
		// content=none answers with the whole pool, so it has no pages to continue.
		if (view === 'for-you' && !bodiless) cursor = parseContinuation(url.searchParams.get('continuation'));
	} catch {
		return Response.json({ error: 'Invalid recommendation continuation', code: 'invalid_recommendation_continuation' }, { status: 400 });
	}
	if (cursor === 'legacy') return expiredContinuation();
	if (cursor) return continueRecommendations(env, sessions, cursor, limit);
	const now = new Date().toISOString();
	const candidates = await loadRecommendationCandidates(env, view, limit);

	if (candidates.length === 0) {
		return Response.json({ generatedAt: now, view, ...(bodiless ? { content: 'none' } : {}),
			...(view === 'for-you' ? { continuation: null, totalCount: 0 } : {}), items: [] });
	}

	const ranked = await rankCandidates(env, candidates, view, limit, now);
	const storedPaywallFlags = new Map(candidates.map((candidate) => [candidate.id, candidate.is_paywalled]));

	// Qualify before paging; never fill a page with weak exploration picks.
	if (view === 'for-you') {
		const qualified = ranked.filter((item) => item.score > FOR_YOU_SCORE_THRESHOLD);
		if (bodiless) {
			// The whole pool without bodies (at most MAX_RECOMMENDATION_CANDIDATES
			// items) is smaller than one 50-story page with bodies.
			const versions = new Map(candidates.map((candidate) => [candidate.id, String(candidate.content_version)]));
			return Response.json({
				generatedAt: now, view, content: 'none', continuation: null, totalCount: qualified.length,
				items: qualified.map((item) => {
					// Left out while unknown, so a client keeps the flag of a body it holds.
					const stored = storedPaywallFlags.get(item.id);
					return {
						...item,
						contentVersion: versions.get(item.id)!,
						...(stored == null ? {} : { isPaywalled: stored === 1 }),
					};
				}),
			});
		}
		const page = await loadForYouPage(env, qualified, 0, limit);
		let continuation: string | null = null;
		if (page.hasMore) {
			const sessionId = sessions.create(now, qualified);
			if (!sessionId) {
				return Response.json({ error: 'Recommendation snapshot is too large', code: 'recommendation_snapshot_too_large' }, { status: 503 });
			}
			continuation = `v2:${sessionId}:${page.nextOffset}`;
		}
		return Response.json({ generatedAt: now, view, continuation, totalCount: qualified.length, items: page.items });
	}
	const selected = ranked.slice(0, limit);
	const contentById = await loadRecommendationContent(
		env,
		selected.map((item) => item.id),
	);

	return Response.json({
		generatedAt: now,
		view,
		items: selected.map((item) => {
			const content = contentById.get(item.id);
			return {
				...item,
				html: content?.html ?? '',
				text: content?.text ?? null,
				isBodyPruned: content?.isBodyPruned ?? false,
				isPaywalled: paywallFlag(storedPaywallFlags.get(item.id), content?.html),
			};
		}),
	});
}
