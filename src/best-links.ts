import { scanRecentItems } from './link-backfill';
import { canonicalizeOutboundUrl } from './link-extraction';
import { notSavedFeedSql, SAVED_FEED_KEY } from './saved-items';
import { failure, FEED_TITLE_SQL, jsonResponse } from './shared';
import type { Env } from './types';

const DAY = 86_400_000;

interface Citation {
	itemId: string;
	feedKey: string;
	source: string;
	itemTitle: string;
	receivedAt: string;
	anchorText: string | null;
	contextSnippet: string | null;
}

interface RankedCitation extends Citation {
	canonicalUrl: string;
	domain: string;
	recommendationCount: number;
	score: number;
	firstLinkedAt: string;
	lastLinkedAt: string;
}

function integer(params: URLSearchParams, key: string, fallback: number, max: number): number | null {
	const values = params.getAll(key);
	if (values.length === 0) return fallback;
	const n = Number(values[0]);
	return values.length === 1 && /^\d+$/.test(values[0]) && n >= 1 && n <= max ? n : null;
}

function displayTitle(url: string, domain: string, citations: Citation[]): string {
	let best = '';
	for (const { anchorText } of citations) {
		if (!anchorText || anchorText.length <= best.length || anchorText === domain
			|| /^(?:https?:|www\.)/i.test(anchorText)
			|| /^(?:here|this|link|read more|source|click here|read here|this (?:link|article|post)|more|via|read|learn more)\W*$/i.test(anchorText)
			|| !/[\p{L}\p{N}]/u.test(anchorText)) continue;
		best = anchorText;
	}
	if (best) return best;
	let slug = new URL(url).pathname.split('/').pop() ?? '';
	try { slug = decodeURIComponent(slug); } catch { /* keep malformed escapes literal */ }
	slug = slug.replace(/\.html?$/i, '').replace(/[-_]+/g, ' ').trim();
	return slug ? (slug[0].toUpperCase() + slug.slice(1)).slice(0, 160) : domain;
}

async function savedLinks(db: D1Database): Promise<Set<string>> {
	const { results } = await db.prepare(
		`SELECT i.original_url FROM feeds f JOIN items i ON i.feed_key = f.feed_key
		 WHERE (f.source_type = 'saved' OR f.feed_key = ?) AND i.original_url IS NOT NULL`,
	).bind(SAVED_FEED_KEY).all<{ original_url: string }>();
	const saved = new Set<string>();
	for (const row of results) {
		const link = canonicalizeOutboundUrl(row.original_url);
		if (link) saved.add(link.canonicalUrl);
	}
	return saved;
}

export async function handleBestLinks(request: Request, env: Env, now = new Date()): Promise<Response> {
	const params = new URL(request.url).searchParams;
	const windowDays = integer(params, 'days', 14, 60);
	const limit = integer(params, 'limit', 30, 50);
	const minSources = integer(params, 'minSources', 2, 10);
	if (!windowDays || !limit || !minSources) {
		return failure('Expected integer days (1–60), limit (1–50) and minSources (1–10).', 400);
	}
	const generatedAt = now.toISOString();
	const since = new Date(now.getTime() - windowDays * DAY).toISOString();
	await scanRecentItems(env.DB, since, generatedAt, 50, 750_000);

	// Each publication votes once. Average affinity is worth less than one
	// additional publication, regardless of how often a feed repeats a URL.
	const { results } = await env.DB.prepare(
		`WITH affinity AS (
		   SELECT feed_key, COUNT(*) AS events
		   FROM engagement_events
		   WHERE occurred_at BETWEEN ? AND ?
		     AND event_type IN ('star', 'active_reading', 'outbound_link', 'more_like_this')
		   GROUP BY feed_key
		 ), eligible AS (
		   SELECT il.id, il.canonical_url, il.feed_key, il.received_at
		   FROM item_links il
		   JOIN items i ON i.id = il.item_id AND i.feed_key = il.feed_key
		   JOIN feeds f ON f.feed_key = il.feed_key
		   WHERE il.received_at BETWEEN ? AND ? AND il.is_sponsored = 0
		     AND f.is_active = 1 AND ${notSavedFeedSql('f.source_type')} AND f.feed_key <> ?
		 ), votes AS (
		   SELECT canonical_url, feed_key, MIN(received_at) AS earliest, MAX(received_at) AS latest
		   FROM eligible GROUP BY canonical_url, feed_key
		 ), ranked AS (
		   SELECT canonical_url, COUNT(*) AS recommendationCount, MIN(earliest) AS firstLinkedAt, MAX(latest) AS lastLinkedAt,
		          COUNT(*) + AVG(COALESCE(events * 1.0 / (events + 5), 0)) AS score
		   FROM votes LEFT JOIN affinity USING (feed_key)
		   GROUP BY canonical_url HAVING COUNT(*) >= ?
		   ORDER BY score DESC, lastLinkedAt DESC, canonical_url LIMIT ?
		 ), citations AS (
		   SELECT r.*, e.id,
		          ROW_NUMBER() OVER (PARTITION BY canonical_url ORDER BY received_at DESC, id DESC) AS newest,
		          ROW_NUMBER() OVER (PARTITION BY canonical_url ORDER BY received_at, id) AS oldest
		   FROM ranked r JOIN eligible e USING (canonical_url)
		 )
		 SELECT c.canonical_url AS canonicalUrl, il.domain, c.score, c.recommendationCount, c.firstLinkedAt, c.lastLinkedAt,
		        i.id AS itemId, il.feed_key AS feedKey, ${FEED_TITLE_SQL} AS source, SUBSTR(i.subject, 1, 200) AS itemTitle,
		        il.received_at AS receivedAt, SUBSTR(il.anchor_text, 1, 160) AS anchorText,
		        SUBSTR(il.context_snippet, 1, 280) AS contextSnippet
		 FROM citations c JOIN item_links il ON il.id = c.id
		 JOIN items i ON i.id = il.item_id JOIN feeds f ON f.feed_key = il.feed_key
		 WHERE c.newest <= 8 OR c.oldest = 1
		 ORDER BY c.score DESC, c.lastLinkedAt DESC, c.canonical_url, c.oldest`,
	).bind(new Date(now.getTime() - 30 * DAY).toISOString(), generatedAt, since, generatedAt, SAVED_FEED_KEY, minSources, limit)
		.all<RankedCitation>();

	const saved = results.length ? await savedLinks(env.DB) : new Set<string>();
	const groups = new Map<string, RankedCitation[]>();
	for (const row of results) {
		const group = groups.get(row.canonicalUrl) ?? [];
		group.push(row);
		groups.set(row.canonicalUrl, group);
	}
	const links = [...groups.values()].map(rows => {
		const { canonicalUrl, domain, recommendationCount, score, firstLinkedAt, lastLinkedAt, feedKey, source, itemId, itemTitle } = rows[0];
		const citations = rows.map(({ itemId, feedKey, source, itemTitle, receivedAt, anchorText, contextSnippet }) =>
			({ itemId, feedKey, source, itemTitle, receivedAt, anchorText, contextSnippet }));
		return {
			canonicalUrl, url: canonicalUrl, domain, title: displayTitle(canonicalUrl, domain, citations),
			recommendationCount, firstLinkedAt, lastLinkedAt,
			firstLinkedBy: { feedKey, source, itemId, itemTitle },
			isSaved: saved.has(canonicalUrl), score, citations,
		};
	});
	return jsonResponse({ generatedAt, windowDays, minSources, links });
}
