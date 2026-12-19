import { groupCoverage, storyURL } from './discovery';
import { googleReaderItemId } from './item-identity';
import { readingLengthFields, type ReadingLengthFields } from './reading-length';
import {
	FOR_YOU_SCORE_THRESHOLD, loadEditionMetadata, loadRecommendationCandidates, rankCandidates,
} from './recommendations';
import { notSavedFeedSql } from './saved-items';
import { boundedText, failure, isRecord, jsonResponse, methodError } from './shared';
import { parseStrictIsoUtc } from './timestamps';
import { matchMonitoredTopics } from './topic-matching';
import type { Env } from './types';

type Budget = 5 | 15 | 30;
const limits = {
	5: { minutes: 7, worthKnowing: 2, forLater: 1 },
	15: { minutes: 18, worthKnowing: 4, forLater: 2 },
	30: { minutes: 34, worthKnowing: 8, forLater: 2 },
};

interface PickSnapshot {
	slot: 'lead' | 'worthKnowing' | 'unexpected' | 'forLater';
	id: string;
	score: number;
	explanation: string;
	matchedTopics: string[];
	followedStoryTitle?: string;
	section?: string;
	coverageIds: string[];
}

interface EditionRow {
	edition_date: string;
	budget_minutes: Budget;
	payload_json: string;
	total_new_articles: number;
	total_sources: number;
	generated_at: string;
	completed_at: string | null;
}

function readingMinutes({ mediaKind, durationSeconds, wordCount }: ReadingLengthFields): number {
	if (mediaKind === 'video' && durationSeconds != null) return Math.max(1, Math.round(durationSeconds / 60));
	return wordCount != null ? Math.max(2, Math.round(wordCount / 220)) : 3;
}

async function activeStories(env: Env) {
	const { results } = await env.DB.prepare(
		`SELECT title, query_terms_json, seed_item_id FROM followed_stories
		  WHERE status = 'active' ORDER BY updated_at DESC, id`,
	).all<{ title: string; query_terms_json: string; seed_item_id: string | null }>();
	return results.flatMap(row => {
		try {
			const terms: unknown = JSON.parse(row.query_terms_json);
			if (!Array.isArray(terms)) return [];
			return [{ title: row.title, seed: row.seed_item_id,
				terms: terms.filter((term): term is string => typeof term === 'string' && !!term.trim()) }];
		} catch {
			// One unreadable follow should not prevent the edition from loading.
			return [];
		}
	});
}

async function assemble(env: Env, budget: Budget, now: string): Promise<PickSnapshot[]> {
	const candidates = await loadRecommendationCandidates(env, 'for-you', 50);
	if (!candidates.length) return [];
	const [ranked, follows] = await Promise.all([
		rankCandidates(env, candidates, 'for-you', 50, now, 'edition'),
		activeStories(env),
	]);
	const terms = [...new Set(follows.flatMap(f => f.terms))];
	const scored = ranked.map(item => {
		const matches = new Set(matchMonitoredTopics({ title: item.title, text: item.discovery?.section }, terms).map(m => m.label));
		const follow = follows.find(f => {
			if (f.seed === item.id) return true;
			const count = f.terms.filter(term => matches.has(term)).length;
			return count > 0 && count >= Math.ceil(f.terms.length / 2);
		});
		return {
			...item, minutes: readingMinutes(item), followedStoryTitle: follow?.title,
			score: follow ? Math.min(100, item.score + 40) : item.score,
			explanation: follow ? `Following “${follow.title}”. ${item.explanation}` : item.explanation,
		};
	});
	const pool = groupCoverage(scored.sort((a, b) => b.score - a.score));
	if (!pool.length) return [];
	type Story = typeof pool[number];
	const limit = limits[budget];
	const picks: PickSnapshot[] = [];
	const used = new Set<string>();
	const feeds = new Map<string, number>();
	let minutes = 0;
	const long = (s: Story) => (s.wordCount ?? 0) >= 1800 || s.minutes >= 9;
	const personal = (s: Story) => !!s.followedStoryTitle || s.matchedTopics.length > 0 || s.score > FOR_YOU_SCORE_THRESHOLD;
	const hasInterests = pool.some(personal);
	const available = (s: Story) => !used.has(s.id) && (feeds.get(s.feedKey) ?? 0) < 2;
	const fits = (s: Story) => available(s) && minutes + s.minutes <= limit.minutes;
	function add(s: Story, slot: PickSnapshot['slot']) {
		used.add(s.id);
		feeds.set(s.feedKey, (feeds.get(s.feedKey) ?? 0) + 1);
		minutes += s.minutes;
		picks.push({
			slot, id: s.id, score: s.score, matchedTopics: s.matchedTopics, followedStoryTitle: s.followedStoryTitle,
			explanation: slot === 'unexpected' ? 'A substantial read outside your usual topics.' : s.explanation,
			section: s.discovery?.section, coverageIds: s.discovery?.coverage?.map(c => c.id) ?? [],
		});
	}

	// Prefer corroboration at equal relevance. Leave oversized stories for later.
	pool.sort((a, b) => b.score - a.score
		|| Number(!!b.discovery?.coverage) - Number(!!a.discovery?.coverage)
		|| Number(long(a)) - Number(long(b)));
	const lead = pool.find(fits);
	if (lead) add(lead, 'lead');

	function discover() {
		const eligible = pool.filter(s => fits(s) && !personal(s) && !long(s) && (s.wordCount ?? 0) >= 600
			&& (budget !== 5 || minutes + s.minutes <= budget));
		return eligible.find(s => !feeds.has(s.feedKey)) ?? eligible[0];
	}
	// Reserve discovery before filling a longer edition. In a short edition
	// the reader's own interests get first use of the remaining minutes.
	const surprise = budget === 5 && hasInterests ? undefined : discover();
	if (surprise) add(surprise, 'unexpected');
	let count = 0;
	for (const perFeed of [1, 2]) {
		for (const s of pool) {
			if (count >= limit.worthKnowing || minutes >= budget) break;
			if (!fits(s) || (feeds.get(s.feedKey) ?? 0) >= perFeed || long(s)) continue;
			if (hasInterests && !personal(s)) continue;
			add(s, 'worthKnowing');
			count++;
		}
	}
	if (budget === 5 && !surprise) {
		const extra = discover();
		if (extra) add(extra, 'unexpected');
	}
	let laterCount = 0;
	for (const s of pool) {
		if (laterCount >= limit.forLater) break;
		if (!available(s) || !long(s)) continue;
		add(s, 'forLater');
		laterCount++;
	}
	return picks;
}

function lookup(env: Env, date: string, budget: Budget) {
	return env.DB.prepare('SELECT * FROM daily_editions WHERE edition_date = ? AND budget_minutes = ?').bind(date, budget);
}

async function generate(env: Env, date: string, budget: Budget, now: string, refresh: boolean) {
	// Bound the index scan by calendar day, then compare instants so older
	// SQLite timestamps and ISO timestamps with or without milliseconds agree.
	const since = new Date(Date.parse(now) - 86_400_000).toISOString();
	const tomorrow = new Date(Date.parse(now) + 86_400_000).toISOString().slice(0, 10);
	const [picks, stats] = await Promise.all([
		assemble(env, budget, now),
		env.DB.prepare(
			`SELECT COUNT(*) AS articles, COUNT(DISTINCT i.feed_key) AS sources
			   FROM items i JOIN feeds f ON i.feed_key = f.feed_key
			  WHERE f.is_active = 1 AND ${notSavedFeedSql('f.source_type')}
			    AND i.received_at >= ? AND i.received_at < ?
			    AND julianday(i.received_at) > julianday(?) AND julianday(i.received_at) <= julianday(?)`,
		).bind(since.slice(0, 10), tomorrow, since, now).first<{ articles: number; sources: number }>(),
	]);
	// Concurrent first loads must both return the winning snapshot. Only an
	// explicit refresh can replace it or clear an existing completion.
	const [, saved] = await env.DB.batch<EditionRow>([
		env.DB.prepare(
			`INSERT INTO daily_editions (edition_date, budget_minutes, payload_json, total_new_articles, total_sources, generated_at)
			 VALUES (?, ?, ?, ?, ?, ?)
			 ON CONFLICT(edition_date, budget_minutes) DO UPDATE SET
			   payload_json = excluded.payload_json, total_new_articles = excluded.total_new_articles,
			   total_sources = excluded.total_sources, generated_at = excluded.generated_at, completed_at = NULL
			 WHERE ? = 1`,
		).bind(date, budget, JSON.stringify(picks), stats!.articles, stats!.sources, now, Number(refresh)),
		lookup(env, date, budget),
	]);
	return saved.results[0];
}

async function complete(env: Env, date: string, budget: Budget, now: string, markRead: boolean) {
	const statements = [env.DB.prepare(
		`UPDATE daily_editions SET completed_at = ?
		  WHERE edition_date = ? AND budget_minutes = ? AND completed_at IS NULL`,
	).bind(now, date, budget)];
	// Read membership inside the transaction so a racing refresh cannot cause
	// us to finish one edition and mark the stories from another as read.
	if (markRead) statements.push(env.DB.prepare(
		`UPDATE items SET is_read = 1 WHERE id IN (
		   SELECT json_extract(p.value, '$.id') FROM daily_editions d, json_each(d.payload_json) p
		    WHERE d.edition_date = ? AND d.budget_minutes = ?
		      AND json_extract(p.value, '$.slot') IN ('lead', 'worthKnowing', 'unexpected')
		 ) AND is_read = 0 AND feed_key IN (
		   SELECT feed_key FROM feeds WHERE is_active = 1 AND ${notSavedFeedSql()}
		 )`,
	).bind(date, budget));
	statements.push(lookup(env, date, budget));
	const results = await env.DB.batch<EditionRow>(statements);
	return results.at(-1)!.results[0];
}

async function hydrate(env: Env, row: EditionRow) {
	const picks: PickSnapshot[] = JSON.parse(row.payload_json);
	const metadata = await loadEditionMetadata(env, picks.flatMap(p => [p.id, ...p.coverageIds]));
	const stories = picks.flatMap(pick => {
		const item = metadata.get(pick.id);
		if (!item) return [];
		const length = readingLengthFields(item);
		const minutes = readingMinutes(length);
		const coverage = pick.coverageIds.flatMap(id => {
			const other = metadata.get(id);
			return other ? [{ id, source: other.source.slice(0, 120), url: storyURL(other.original_url) ? other.original_url : null }] : [];
		});
		return [{
			slot: pick.slot,
			story: {
				id: item.id, readerId: googleReaderItemId(item.rowid), feedKey: item.feed_key, source: item.source,
				author: item.author, title: item.title, originalURL: item.original_url, receivedAt: item.received_at,
				isRead: item.is_read === 1, isStarred: item.is_starred === 1, isPaywalled: item.is_paywalled === 1,
				...length, estimatedMinutes: minutes, readingMinutes: minutes,
				score: pick.score, explanation: pick.explanation, matchedTopics: pick.matchedTopics,
				followedStoryTitle: pick.followedStoryTitle,
				discovery: { coverage, section: pick.section, exploring: pick.slot === 'unexpected' },
			},
		}];
	});
	const section = (slot: PickSnapshot['slot']) => stories.filter(s => s.slot === slot).map(s => s.story);
	const core = stories.filter(s => s.slot !== 'forLater');
	const completedCount = core.filter(s => s.story.isRead).length;
	return jsonResponse({
		date: row.edition_date, budgetMinutes: row.budget_minutes, generatedAt: row.generated_at, completedAt: row.completed_at,
		totalNewArticles: row.total_new_articles, totalSources: row.total_sources,
		estimatedMinutes: core.reduce((sum, s) => sum + s.story.estimatedMinutes, 0),
		totalCount: core.length, completedCount, isCaughtUp: completedCount >= core.length || row.completed_at !== null,
		sections: {
			lead: section('lead')[0] ?? null, worthKnowing: section('worthKnowing'),
			unexpected: section('unexpected')[0] ?? null, forLater: section('forLater'),
		},
	});
}

export async function handleDailyEdition(request: Request, env: Env): Promise<Response> {
	const url = new URL(request.url);
	const completing = url.pathname === '/api/v1/edition/complete';
	const method = completing ? 'POST' : 'GET';
	if (request.method !== method) return methodError(method);
	const now = new Date().toISOString();
	let params: Record<string, unknown>;
	if (completing) {
		try {
			const body = await boundedText(request, 4096);
			const parsed: unknown = body ? JSON.parse(body) : {};
			if (!isRecord(parsed) || Object.keys(parsed).some(key => !['date', 'budget', 'markItemsRead'].includes(key))) {
				return failure('Invalid completion parameters', 400);
			}
			params = parsed;
		} catch {
			return failure('Expected a JSON object of at most 4096 bytes', 400);
		}
		if (params.markItemsRead !== undefined && typeof params.markItemsRead !== 'boolean') {
			return failure('Invalid markItemsRead', 400);
		}
	} else {
		const { searchParams } = url;
		const budget = searchParams.get('budget') ?? '15';
		if (!['5', '15', '30'].includes(budget)) return failure('Invalid budget', 400);
		params = { date: searchParams.get('date') ?? undefined, budget: Number(budget) };
	}
	const { date = now.slice(0, 10), budget = 15 } = params;
	if (typeof date !== 'string' || !parseStrictIsoUtc(`${date}T00:00:00Z`)) return failure('Invalid date', 400);
	if (budget !== 5 && budget !== 15 && budget !== 30) return failure('Invalid budget', 400);
	if (completing) {
		const row = await complete(env, date, budget, now, params.markItemsRead === true);
		return row ? hydrate(env, row) : failure('Edition not found', 404);
	}
	const refresh = url.searchParams.get('refresh');
	if (refresh !== null && refresh !== '1' && refresh !== 'true') return failure('Invalid refresh', 400);
	const stored = refresh ? null : await lookup(env, date, budget).first<EditionRow>();
	return hydrate(env, stored ?? await generate(env, date, budget, now, !!refresh));
}
