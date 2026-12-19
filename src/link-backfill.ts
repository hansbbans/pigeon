import { extractArticleLinks, MAX_LINK_HTML } from './link-extraction';
import type { RefreshQueryBudget } from './rss-fetcher';
import { notSavedFeedSql, SAVED_FEED_KEY } from './saved-items';
import { batchJsonArrayByBytes } from './shared';

export interface LinkItem {
	id: string;
	feedKey: string;
	html: string;
	receivedAt: string;
	contentVersion?: number;
	feedSiteUrl?: string | null;
	itemOriginalUrl?: string | null;
}

export async function storeExtractedLinksForItem(db: D1Database, item: LinkItem): Promise<number> {
	return (await storeItemLinks(db, [item])).inserted;
}

/** Write the markers atomically with all links, including for articles with no links. */
export async function storeItemLinks(db: D1Database, items: LinkItem[], budget?: RefreshQueryBudget) {
	if (!items.length || (budget && !budget.reserve(2))) return { scanned: 0, inserted: 0 };
	const articles = items.map(item => ({
		id: item.id, feed: item.feedKey, time: item.receivedAt, version: item.contentVersion ?? 0,
		links: extractArticleLinks(item).map(link => ({ ...link, id: crypto.randomUUID() })),
	}));
	const batches = articles.some(article => article.links.length) ? batchJsonArrayByBytes(articles) : [];
	if (!batches.length) budget?.refund(1);
	if (batches.length > 1 && budget && !budget.reserve(batches.length - 1)) {
		// Still make progress in a tight cron budget. Never mark an unwritten batch scanned.
		batches.splice(1);
		articles.length = batches[0].length;
	}
	// An RSS refresh can replace the body between a scan and these writes.
	// Guard both links and markers so a delayed scan cannot restore stale links.
	const currentItem = `JOIN items i ON i.id = a.value ->> 'id' AND i.content_version = a.value ->> 'version'`;
	const writes = batches.map(({ json }) => db.prepare(
		`INSERT OR IGNORE INTO item_links
		 (id, item_id, feed_key, canonical_url, raw_url, domain, anchor_text, context_snippet, is_sponsored, received_at)
		 SELECT l.value ->> 'id', a.value ->> 'id', a.value ->> 'feed',
		        l.value ->> 'canonicalUrl', l.value ->> 'rawUrl', l.value ->> 'domain',
		        l.value ->> 'anchorText', l.value ->> 'contextSnippet', l.value ->> 'isSponsored', a.value ->> 'time'
		 FROM json_each(?) a ${currentItem}, json_each(a.value, '$.links') l`,
	).bind(json));
	writes.push(db.prepare(
		`INSERT OR REPLACE INTO item_link_scans (item_id, scanned_at)
		 SELECT i.id, ? FROM json_each(?) a ${currentItem}`,
	).bind(new Date().toISOString(), JSON.stringify(articles.map(({ id, version }) => ({ id, version })))));
	const results = await db.batch(writes);
	const inserted = results.slice(0, -1).reduce((sum, result) => sum + result.meta.changes, 0);
	return { inserted, scanned: results.at(-1)!.meta.changes };
}

export async function runItemLinkBackfill(db: D1Database, budget: RefreshQueryBudget): Promise<number> {
	const now = Date.now();
	return scanRecentItems(db, new Date(now - 30 * 86_400_000).toISOString(), new Date(now).toISOString(), 15, 200_000, budget);
}

/** Rank a small set of sizes first. Only fetch bodies that fit, newest first. */
export async function scanRecentItems(
	db: D1Database, since: string, until: string, limit: number, characters: number, budget?: RefreshQueryBudget,
): Promise<number> {
	if (budget && !budget.reserve(3)) return 0;
	const { results } = await db.prepare(
		`WITH candidates AS (
		   SELECT items.id, items.received_at, MIN(LENGTH(items.html_content), ?) AS size
		   FROM items JOIN feeds f ON f.feed_key = items.feed_key
		   WHERE items.received_at BETWEEN ? AND ? AND items.content_pruned_at IS NULL
		     AND f.is_active = 1 AND ${notSavedFeedSql('f.source_type')} AND f.feed_key <> ?
		     AND NOT EXISTS (SELECT 1 FROM item_link_scans s WHERE s.item_id = items.id)
		   ORDER BY items.received_at DESC, items.id LIMIT ?
		 ), sized AS (
		   SELECT id, SUM(size) OVER (ORDER BY received_at DESC, id) AS total FROM candidates
		 )
		 SELECT i.id, i.content_version AS contentVersion, i.feed_key AS feedKey, i.received_at AS receivedAt, i.original_url AS itemOriginalUrl,
		        f.site_url AS feedSiteUrl, SUBSTR(i.html_content, 1, ?) AS html
		 FROM sized JOIN items i ON i.id = sized.id JOIN feeds f ON f.feed_key = i.feed_key
		 WHERE sized.total <= ?`,
	).bind(MAX_LINK_HTML, since, until, SAVED_FEED_KEY, limit, MAX_LINK_HTML, characters).all<LinkItem>();
	budget?.refund(2);
	if (!results.length) return 0;
	return (await storeItemLinks(db, results, budget)).scanned;
}
