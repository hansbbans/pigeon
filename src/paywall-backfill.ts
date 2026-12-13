/**
 * Fills `items.is_paywalled` for articles stored before schema v19.
 *
 * Every writer of a body now stores the flag with it. Older rows have none,
 * so payloads without a body leave the flag out for them. This runs at the
 * end of the cron, newest articles first, and reads a bounded number of body
 * characters per run so it stays inside the Worker's CPU limit. The column is
 * not in the article sync trigger and the body does not change, so a filled
 * flag adds no sync event and no new body version.
 */

import { storedPaywallFlag } from './paywall';
import type { RefreshQueryBudget } from './rss-fetcher';

/** Rows whose sizes one run looks at. */
export const PAYWALL_BACKFILL_BATCH = 25;
/** Body characters one run reads; one larger body is a run of its own. */
export const PAYWALL_BACKFILL_BODY_BUDGET = 192_000;

/** Returns how many articles gained a flag. */
export async function runPaywallFlagBackfill(db: D1Database, budget: RefreshQueryBudget): Promise<number> {
	if (!budget.reserve(3)) return 0;
	// A pruned body is a placeholder and says nothing about the article.
	const { results: candidates } = await db.prepare(
		`SELECT id, LENGTH(html_content) AS size
		 FROM items
		 WHERE is_paywalled IS NULL AND content_pruned_at IS NULL
		 ORDER BY received_at DESC
		 LIMIT ?`,
	).bind(PAYWALL_BACKFILL_BATCH).all<{ id: string; size: number }>();
	if (candidates.length === 0) {
		budget.refund(2);
		return 0;
	}

	const ids: string[] = [];
	let total = 0;
	for (const candidate of candidates) {
		total += candidate.size;
		if (ids.length > 0 && total > PAYWALL_BACKFILL_BODY_BUDGET) break;
		ids.push(candidate.id);
	}

	const { results: rows } = await db.prepare(
		`SELECT id, html_content
		 FROM items
		 WHERE id IN (SELECT value FROM json_each(?))
		   AND is_paywalled IS NULL AND content_pruned_at IS NULL`,
	).bind(JSON.stringify(ids)).all<{ id: string; html_content: string }>();
	if (rows.length === 0) {
		budget.refund(1);
		return 0;
	}

	// One statement, so the run costs the three queries it reserved. A writer
	// that changed the body since the read also stored its flag, and the prune
	// replaced the body: either way this leaves the row alone.
	const flags = rows.map((row) => ({ id: row.id, f: storedPaywallFlag(row.html_content) }));
	const result = await db.prepare(
		`UPDATE items
		 SET is_paywalled = json_extract(u.value, '$.f')
		 FROM json_each(?) AS u
		 WHERE items.id = json_extract(u.value, '$.id')
		   AND items.is_paywalled IS NULL AND items.content_pruned_at IS NULL`,
	).bind(JSON.stringify(flags)).run();
	return result.meta?.changes ?? 0;
}
