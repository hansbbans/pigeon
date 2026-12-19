import { googleReaderItemId } from './item-identity';
import { htmlToBoundedText } from './preview-text';
import { notSavedFeedSql } from './saved-items';
import { FEED_TITLE_SQL, isRecord } from './shared';
import { analyzeArticle, articleMatcher, classifyArticle, cleanExcerpt, compileStory, extractStoryKeywords, storyTokens } from './story-matching';
import { apiTimestamp, toISO8601 } from './timestamps';
import { readBoundedJson } from './topic-preferences';
import type { Env } from './types';

const cadences = ['material_changes', 'weekly_edition', 'release_only', 'until_resolved'] as const;
export type StoryCadence = typeof cadences[number];
const statuses = ['active', 'resolved', 'paused'] as const;
const DAY_MS = 86_400_000;
const excerptSQL = `COALESCE(NULLIF(trim(substr(i.text_content, 1, 2000)), ''), substr(i.html_content, 1, 8000))`;

interface StoryRow {
	id: string;
	title: string;
	query_terms_json: string;
	seed_item_id: string | null;
	cadence: StoryCadence;
	status: typeof statuses[number];
	resolved_at: string | null;
	last_viewed_at: string | null;
	created_at: string;
	updated_at: string;
}

function storyFields(row: StoryRow) {
	return {
		id: row.id, title: row.title, keywords: JSON.parse(row.query_terms_json) as string[],
		seedItemId: row.seed_item_id, cadence: row.cadence, status: row.status,
		resolvedAt: row.resolved_at, lastViewedAt: row.last_viewed_at,
		createdAt: row.created_at, updatedAt: row.updated_at,
	};
}

const invalid = (error: string) => Response.json({ error }, { status: 400 });
const missing = () => Response.json({ error: 'Story not found' }, { status: 404 });

function normalized(value: unknown) {
	return typeof value === 'string' ? value.normalize('NFKC').replace(/\s+/gu, ' ').trim() : '';
}

export async function handleStoryMutation(request: Request, env: Env, id?: string): Promise<Response> {
	if (id && request.method === 'DELETE') {
		const removed = await env.DB.prepare('DELETE FROM followed_stories WHERE id = ? RETURNING id').bind(id).first();
		return removed ? Response.json({ deleted: id }) : missing();
	}

	let body: unknown;
	try {
		body = await readBoundedJson(request);
	} catch {
		return invalid('Expected valid JSON up to 16 KB');
	}
	const allowed = ['title', 'keywords', 'cadence', ...(id ? ['status', 'markViewed'] : ['fromItemId'])];
	if (!isRecord(body) || !Object.keys(body).length || Object.keys(body).some(key => !allowed.includes(key))) {
		return invalid('Expected story fields');
	}
	const { cadence, status, markViewed, fromItemId } = body;
	if (cadence !== undefined && !cadences.some(value => value === cadence)) return invalid('Invalid cadence');
	if (status !== undefined && !statuses.some(value => value === status)) return invalid('Invalid status');
	if (markViewed !== undefined && typeof markViewed !== 'boolean') return invalid('Invalid markViewed');
	if (fromItemId !== undefined && !normalized(fromItemId)) return invalid('Invalid fromItemId');
	let title = normalized(body.title);
	if ('title' in body && (title.length < 3 || title.length > 120)) return invalid('Expected a title of 3–120 characters');
	let keywords: string[] = [];
	if ('keywords' in body) {
		if (!Array.isArray(body.keywords) || body.keywords.length > 10 || (id && !body.keywords.length)) {
			return invalid('Expected 1–10 keywords');
		}
		keywords = body.keywords.map(normalized);
		if (keywords.some(term => term.length < 2 || term.length > 60 || !storyTokens(term).length)) {
			return invalid('Expected keywords of 2–60 characters');
		}
	}

	const now = new Date().toISOString();
	if (id) {
		// Update only supplied fields, even if another client edits the story concurrently.
		const updated = await env.DB.prepare(`UPDATE followed_stories SET
			title = COALESCE(?, title), query_terms_json = COALESCE(?, query_terms_json),
			cadence = COALESCE(?, cadence), status = COALESCE(?, status),
			resolved_at = CASE WHEN ? IS NULL THEN resolved_at WHEN ? = 'resolved' THEN COALESCE(resolved_at, ?) ELSE NULL END,
			last_viewed_at = COALESCE(?, last_viewed_at), updated_at = ?
			WHERE id = ? RETURNING *`)
			.bind(title || null, keywords.length ? JSON.stringify(keywords) : null, cadence ?? null, status ?? null,
				status ?? null, status ?? null, now, markViewed ? now : null, now, id).first<StoryRow>();
		return updated ? Response.json(storyFields(updated)) : missing();
	}

	if (typeof fromItemId === 'string') {
		const seed = await env.DB.prepare(`SELECT i.subject, ${excerptSQL} AS excerpt
			FROM items i JOIN feeds f ON f.feed_key = i.feed_key WHERE i.id = ? AND f.is_active = 1`)
			.bind(fromItemId).first<{ subject: string; excerpt: string }>();
		if (!seed) return Response.json({ error: 'Item not found' }, { status: 404 });
		const subject = htmlToBoundedText(seed.subject) ?? '';
		title ||= subject.slice(0, 120).replace(/[\uD800-\uDBFF]$/, '').trim();
		if (!keywords.length) keywords = extractStoryKeywords(subject, cleanExcerpt(seed.excerpt));
	} else if (title && !keywords.length) {
		keywords = extractStoryKeywords(title, '');
		// Only an explicitly entered manual title can stand alone as an exact phrase.
		if (!keywords.length && title.length <= 60 && storyTokens(title).length) keywords = [title];
	}
	if (!title) return invalid('A title is required');
	if (!keywords.length) return invalid('Supply at least one specific keyword');
	// Count and insert in one statement so competing creations cannot exceed the cap.
	const story = await env.DB.prepare(`INSERT INTO followed_stories
		(id, title, query_terms_json, seed_item_id, cadence, status, created_at, updated_at)
		SELECT ?, ?, ?, ?, ?, 'active', ?, ? WHERE (SELECT COUNT(*) FROM followed_stories) < 50 RETURNING *`)
		.bind(crypto.randomUUID(), title, JSON.stringify(keywords), fromItemId ?? null, cadence ?? 'material_changes', now, now)
		.first<StoryRow>();
	return story ? Response.json(storyFields(story), { status: 201 }) : invalid('Already following 50 stories');
}

export async function loadActiveStories(env: Env) {
	const rows = await env.DB.prepare(`SELECT title, query_terms_json FROM followed_stories
		WHERE status = 'active' ORDER BY updated_at DESC, id LIMIT 50`).all<Pick<StoryRow, 'title' | 'query_terms_json'>>();
	return rows.results.map(row => ({ title: row.title, terms: compileStory(JSON.parse(row.query_terms_json)) }));
}

interface ArticleRow {
	rowid: number;
	id: string;
	feed_key: string;
	source: string;
	subject: string;
	original_url: string | null;
	received_at: string;
	published_at: string | null;
	is_read: number;
	is_starred: number;
	excerpt: string;
	recent: number;
}

async function candidates(env: Env, stories: StoryRow[], now: string) {
	const cutoff = new Date(Date.parse(now) - 90 * DAY_MS).toISOString();
	const seeds = stories.map(row => row.seed_item_id).filter(Boolean);
	// Fetch the pool once for the entire list. Extra seeds are eligible only
	// for their own story and do not consume a slot in the recent pool.
	const rows = await env.DB.prepare(`WITH recent AS MATERIALIZED (
		SELECT i.rowid AS rid FROM items i JOIN feeds f ON i.feed_key = f.feed_key
		WHERE f.is_active = 1 AND ${notSavedFeedSql('f.source_type')} AND i.received_at >= ?
		ORDER BY i.received_at DESC, i.rowid DESC LIMIT 800
	), pool AS (
		SELECT rid, 1 AS recent FROM recent
		UNION ALL SELECT rowid, 0 FROM items WHERE id IN (SELECT value FROM json_each(?))
			AND rowid NOT IN (SELECT rid FROM recent)
	)
	SELECT i.rowid, i.id, i.feed_key, ${FEED_TITLE_SQL} AS source, i.subject, i.original_url,
		i.received_at, i.published_at, i.is_read, i.is_starred, ${excerptSQL} AS excerpt, pool.recent
	FROM pool JOIN items i ON pool.rid = i.rowid JOIN feeds f ON f.feed_key = i.feed_key
	ORDER BY julianday(i.received_at), i.rowid`).bind(cutoff, JSON.stringify(seeds)).all<ArticleRow>();
	return rows.results.map(row => {
		const excerpt = cleanExcerpt(row.excerpt);
		let analysis: ReturnType<typeof analyzeArticle> | undefined;
		return {
			...row, received_at: toISO8601(row.received_at),
			matches: articleMatcher(row.subject, excerpt),
			analyze: () => analysis ??= analyzeArticle(row.subject, excerpt),
		};
	});
}

function timeline(row: StoryRow, pool: Awaited<ReturnType<typeof candidates>>, generatedAt: string) {
	const story = storyFields(row);
	const terms = compileStory(story.keywords);
	const since = toISO8601(story.lastViewedAt ?? story.createdAt);
	const seen = new Set<string>();
	const matches = pool.filter(item => item.id === story.seedItemId || (item.recent && item.matches(terms)));
	let newUpdatesCount = 0;
	const events = matches.map((item, index) => {
		const { milestoneKind, keyExcerpt, isRelease } = classifyArticle(item.analyze(), seen, index === 0);
		const isMaterial = milestoneKind !== 'recap';
		const isNew = story.status !== 'resolved' && item.received_at > since;
		if (isNew && (story.cadence === 'release_only' ? isRelease : isMaterial)) newUpdatesCount++;
		return {
			itemId: item.id, readerId: googleReaderItemId(item.rowid), feedKey: item.feed_key,
			source: item.source, title: item.subject, originalURL: item.original_url, receivedAt: item.received_at,
			isRead: !!item.is_read, isStarred: !!item.is_starred, milestoneKind, keyExcerpt,
			isMaterial, isNew,
		};
	});
	const weeklyDigestReady = story.cadence === 'weekly_edition' && newUpdatesCount > 0 &&
		Date.parse(generatedAt) - Date.parse(since) >= 7 * DAY_MS;
	const materialCount = events.filter(event => event.isMaterial).length;
	const openQuestions = [];
	const asked = new Set<string>();
	questions: for (const item of matches.reverse()) {
		for (const text of item.analyze().questions) {
			if (asked.has(text.toLowerCase())) continue;
			asked.add(text.toLowerCase());
			openQuestions.push({ text, itemId: item.id, source: item.source, publishedAt: apiTimestamp(item.published_at) ?? item.received_at });
			if (openQuestions.length === 4) break questions;
		}
	}
	return {
		story: { ...story, totalMatchesCount: events.length, latestUpdateAt: events.at(-1)?.receivedAt ?? null, newUpdatesCount, weeklyDigestReady },
		generatedAt, sourcesCount: new Set(matches.map(item => item.feed_key)).size, articlesCount: events.length,
		materialCount, recapCount: events.length - materialCount, openQuestions, events,
	};
}

export const storyTimelinePath = /^\/api\/v1\/stories\/([^/]+)\/timeline$/;

export async function handleStoryRead(path: string, env: Env): Promise<Response> {
	const generatedAt = new Date().toISOString();
	const id = storyTimelinePath.exec(path)?.[1];
	if (id) {
		const row = await env.DB.prepare('SELECT * FROM followed_stories WHERE id = ?').bind(id).first<StoryRow>();
		if (!row) return missing();
		return Response.json(timeline(row, await candidates(env, [row], generatedAt), generatedAt));
	}
	const { results } = await env.DB.prepare('SELECT * FROM followed_stories ORDER BY updated_at DESC, id LIMIT 50').all<StoryRow>();
	const pool = results.length ? await candidates(env, results, generatedAt) : [];
	return Response.json({ generatedAt, stories: results.map(row => timeline(row, pool, generatedAt).story) });
}
