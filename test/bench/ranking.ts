import { scope } from '../../src/recommendation-feedback';
// Compare displayed order, newest first and the Worker ranker on the same
// impressions. Only SELECTs reach D1. All playback state is in memory.
import { execFileSync } from 'node:child_process';
import { resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';
import { FOR_YOU_SCORE_THRESHOLD, rankCandidates } from '../../src/recommendations';
import { SAVE_RESET_META_KEY } from '../../src/topic-preferences';
import { SAVED_FEED_KEY } from '../../src/saved-items';
import { apiTimestamp } from '../../src/timestamps';
import { createSchemaDatabase } from '../helpers/sqlite-d1';

type Impression = {
	item_id: string; session_id: string; client_family: string; view: string; position: number; occurred_at: string;
};
type Item = {
	id: string; subject: string; feed_key: string; received_at: string; html_content: string;
	text_content?: string; original_url?: string; extraction_state?: string | null;
	word_count?: number; media_kind?: string; duration_seconds?: number;
};
type Event = {
	id: string; item_id: string; event_type: string; occurred_at: string;
	duration_seconds: number | null; scroll_depth?: number; metadata_json?: string;
};
type Snapshot = { items: Item[]; impressions: Impression[]; events: Event[] };

function metrics() {
	return { firstPicks: 0, readsAt10: 0, starsAt10: 0, starsBelow20: 0 };
}

export async function compareSessions({ items, impressions, events }: Snapshot, view?: string) {
	const { database, db } = createSchemaDatabase();
	const result = { sessions: 0, shown: 0, missing: 0, qualified: 0, meaningfulReads: 0, readsAboveCutoff: 0,
		displayed: metrics(), recency: metrics(), ranked: metrics() };
	try {
		const feed = database.prepare('INSERT OR IGNORE INTO feeds(feed_key,display_name) VALUES (?,?)');
		const insert = database.prepare(`INSERT INTO items(id,feed_key,subject,received_at,html_content,text_content,
			original_url,word_count,media_kind,duration_seconds,extraction_state) VALUES (?,?,?,?,?,?,?,?,?,?,?)`);
		const byId = new Map(items.map(item => [item.id, item]));
		for (const i of items) {
			feed.run(i.feed_key, i.feed_key);
			// Only enable saved-link learning when the save predates the session.
			insert.run(i.id, i.feed_key, i.subject, i.received_at, i.html_content, i.text_content ?? null,
				i.original_url ?? null, i.word_count ?? null, i.media_kind ?? null, i.duration_seconds ?? null, null);
		}
		const addEvent = database.prepare(`INSERT INTO engagement_events(id,event_key,item_id,feed_key,event_type,
			occurred_at,duration_seconds,scroll_depth,metadata_json) VALUES (?,?,?,?,?,?,?,?,?)`);
		const sessions = new Map<string, Impression[]>();
		const nextShown = new Map<Impression, number>();
		const previous = new Map<string, Impression>();
		for (const row of impressions.toSorted((a, b) => a.occurred_at.localeCompare(b.occurred_at))) {
			const prior = previous.get(row.item_id);
			if (prior) nextShown.set(prior, Date.parse(row.occurred_at));
			previous.set(row.item_id, row);
			if (view && row.view !== view) continue;
			if (!row.session_id || row.position == null || row.view === 'saved') continue;
			const key = JSON.stringify([row.client_family, row.view, row.session_id]);
			if (!sessions.has(key)) sessions.set(key, []);
			sessions.get(key)!.push(row);
		}
		const ordered = events.toSorted((a, b) => a.occurred_at.localeCompare(b.occurred_at) || a.id.localeCompare(b.id));
		const outcomes = Map.groupBy(ordered, event => event.item_id);
		const stars = new Set<string>();
		const rejected = new Set<string>();
		const muted = new Set<string>();
		const saves = items.filter(i => i.feed_key === SAVED_FEED_KEY && i.extraction_state === 'done');
		const enable = database.prepare("UPDATE items SET extraction_state = 'done' WHERE id = ? AND extraction_state IS NULL");
		let cursor = 0;
		for (const rows of sessions.values()) {
			const now = rows[0].occurred_at;
			while (cursor < ordered.length && ordered[cursor].occurred_at < now) {
				const e = ordered[cursor++];
				const item = byId.get(e.item_id);
				if (!item) continue;
				addEvent.run(e.id, e.id, e.item_id, item.feed_key, e.event_type, e.occurred_at,
					e.duration_seconds, e.scroll_depth ?? null, e.metadata_json ?? null);
				if (e.event_type === 'star') stars.add(e.item_id);
				if (e.event_type === 'unstar') stars.delete(e.item_id);
				if (e.event_type === 'not_interested') {
					if (e.metadata_json === scope('mute_source')) muted.add(item.feed_key);
					else if (e.metadata_json !== scope('less_like_this')) rejected.add(e.item_id);
				}
			}
			for (const save of saves) if (Date.parse(save.received_at) < Date.parse(now)) enable.run(save.id);
			const reads = new Set<string>();
			const liked = new Set<string>();
			const seen = new Set<string>();
			const candidates = rows.sort((a, b) => a.position - b.position).flatMap(row => {
				const id = row.item_id;
				if (seen.has(id) || rejected.has(id)) return [];
				seen.add(id);
				const item = byId.get(id);
				const received = apiTimestamp(item?.received_at);
				if (!item || !received || Date.parse(received) > Date.parse(now)) {
					result.missing++;
					return [];
				}
				if (item.feed_key === SAVED_FEED_KEY || muted.has(item.feed_key)) return [];
				const start = Date.parse(row.occurred_at);
				const end = Math.min(start + 3_600_000, nextShown.get(row) ?? Infinity);
				let seconds = 0;
				for (const e of outcomes.get(id) ?? []) {
					const at = Date.parse(e.occurred_at);
					if (at < start || at >= end) continue;
					if (e.event_type === 'active_reading') seconds += e.duration_seconds ?? 0;
					if (e.event_type === 'star' || (e.event_type === 'more_like_this' && !e.metadata_json)) liked.add(id);
				}
				if (seconds >= 15) reads.add(id);
				return [{ id, title: item.subject, received_at: received, feed_key: item.feed_key, is_starred: Number(stars.has(id)),
					word_count: item.word_count ?? null, media_kind: item.media_kind ?? null, duration_seconds: item.duration_seconds ?? null,
					rowid: seen.size, source: item.feed_key, author: null, original_url: item.original_url ?? null, content_version: 0, is_read: 0 }];
			});
			if (!candidates.length) continue;
			const ranked = await rankCandidates({ DB: db } as never, candidates, 'for-you', 50, now);
			result.sessions++;
			result.shown += candidates.length;
			const qualified = ranked.filter(i => i.score > FOR_YOU_SCORE_THRESHOLD);
			result.qualified += qualified.length;
			result.readsAboveCutoff += qualified.filter(i => reads.has(i.id)).length;
			result.meaningfulReads += reads.size;
			function measure(order: { id: string }[], counts: ReturnType<typeof metrics>) {
				for (const [rank, { id }] of order.entries()) {
					if (rank === 0 && reads.has(id)) counts.firstPicks++;
					if (rank < 10 && reads.has(id)) counts.readsAt10++;
					if (rank < 10 && liked.has(id)) counts.starsAt10++;
					if (rank >= 20 && liked.has(id)) counts.starsBelow20++;
				}
			}
			measure(candidates, result.displayed);
			measure(candidates.toSorted((a, b) => b.received_at.localeCompare(a.received_at)), result.recency);
			measure(ranked, result.ranked);
		}
		return result;
	} finally {
		database.close();
	}
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
	const { values } = parseArgs({ options: { view: { type: 'string' }, remote: { type: 'boolean' }, days: { type: 'string', default: '30' } } });
	const days = Number(values.days);
	if (!Number.isInteger(days) || days < 1 || days > 180) throw new Error('Use 1–180 days');
	function select<T>(sql: string): T[] {
		const output = execFileSync(resolve('node_modules/.bin/wrangler'), ['d1', 'execute', 'pigeon-db',
			values.remote ? '--remote' : '--local', '--json', '--command', sql], { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
		return JSON.parse(output)[0].results;
	}
	const [reset] = select<{value: string}>(`SELECT value FROM _meta WHERE key = '${SAVE_RESET_META_KEY}'`);
	const since = new Date(Math.max(Date.now() - days * 86_400_000, reset ? Date.parse(reset.value) : 0)).toISOString();
	const history = new Date(Math.max(Date.parse(since) - 180 * 86_400_000, reset ? Date.parse(reset.value) : 0)).toISOString();
	const impressions = select<Impression>(`SELECT item_id, session_id, client_family, view, position, occurred_at FROM reading_log
		WHERE event_type = 'impression' AND occurred_at >= '${since}'`);
	const events = select<Event>(`SELECT id, item_id, event_type, occurred_at, duration_seconds, scroll_depth, metadata_json
		FROM engagement_events WHERE item_id IS NOT NULL AND occurred_at >= '${history}'`);
	const items = select<Item>(`SELECT id, feed_key, subject, received_at, word_count, media_kind, duration_seconds, original_url,
		extraction_state, substr(text_content,1,8000) text_content,
		CASE WHEN nullif(trim(text_content),'') IS NULL THEN substr(html_content,1,8000) ELSE '' END html_content
		FROM items WHERE id IN (SELECT item_id FROM reading_log WHERE occurred_at >= '${since}')
		OR id IN (SELECT item_id FROM engagement_events WHERE occurred_at >= '${history}')
		OR (feed_key = '${SAVED_FEED_KEY}' AND julianday(received_at) >= julianday('${history}'))`);
	console.log('Shown stories only. Counts describe ordering before the cutoff, not predicted lift.');
	console.log(await compareSessions({ items, impressions, events }, values.view));
}
