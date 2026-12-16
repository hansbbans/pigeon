import { countWordsInHtml } from './word-count';
import { extractYouTubeVideoId } from './youtube';

export { extractYouTubeVideoId };

export const AUTH_STORAGE_KEY = 'pigeon.browser.auth';
export const THEME_STORAGE_KEY = 'pigeon.browser.theme';
export const INITIAL_ITEM_ID_LIMIT = 50;
export const CONTENT_CHUNK_SIZE = 20;
// Identifies first-party clients so the server can omit the duplicate
// `summary` body and include content versions.
export const PIGEON_CLIENT_ID = 'pigeon-web/1';
export type BrowserTheme = 'light' | 'dark';

export interface BrowserAppSession {
	status: 'logged_out' | 'authenticated';
	token: string | null;
	/** Stable account identity for local data. Null for the permanent token: hash the token instead. */
	accountHash: string | null;
}

export interface BrowserSubscription {
	id: string;
	title: string;
	url?: string;
	sourceUrl?: string | null;
	iconUrl?: string;
	// 'email', 'rss' or 'saved' (the Read It Later feed).
	sourceType?: string;
	categories?: Array<{
		id: string;
		label?: string;
	}>;
}

export interface BrowserUnreadCount {
	id: string;
	count: number;
}

export interface BrowserFeedView {
	id: string;
	title: string;
	streamId: string;
	unreadCount: number;
	kind: 'all' | 'unread' | 'today' | 'last-7-days' | 'recent' | 'starred' | 'saved' | 'recommended' | 'folder' | 'feed';
	section: 'views' | 'folders' | 'feeds';
	iconUrl?: string;
	parentId?: string;
	// Read It Later: the saved feed's GReader stream id (feed/<rowid>), when it exists.
	feedStreamId?: string;
}

export interface BrowserLocalDayBounds {
	startSeconds: number;
	endSeconds: number;
}

export interface BrowserLocalDayRange extends BrowserLocalDayBounds {
	start: Date;
	end: Date;
}

export interface FolderSectionItem {
	id: string;
	// Seconds.
	published: number;
	streamId: string;
	feedTitle: string;
}

export interface FolderSection {
	// 'today', 'last-7-days', 'feed:<streamId>' or 'older'; a single feed's
	// day sections are 'today', 'yesterday' and 'earlier'.
	key: string;
	kind: 'today' | 'last-7-days' | 'feed' | 'older-header' | 'yesterday' | 'earlier';
	title: string;
	streamId?: string;
	itemIds: string[];
	hiddenCount: number;
}

export interface BrowserLoadedItem {
	id: string;
	title: string;
	published: number;
	categories?: string[];
	origin?: {
		title?: string;
		streamId?: string;
	};
	alternate?: Array<{
		href?: string;
	}>;
	summary?: {
		content?: string;
	};
	content?: {
		content?: string;
	};
	contentVersion?: string;
	isPaywalled?: boolean;
	wordCount?: number;
	// Counted locally from the body when the server has no better count.
	estimatedWordCount?: number;
	mediaKind?: 'text' | 'video';
	durationSeconds?: number;
	// Read It Later items only.
	extractionState?: 'pending' | 'done' | 'failed';
	imageUrl?: string;
	siteName?: string;
	author?: string;
	nativeId?: string;
}

export interface BrowserSavedFilters {
	status: 'unread' | 'archive';
	kind: 'all' | 'text' | 'video';
	length: 'any' | 'short' | 'medium' | 'long';
	sort: 'newest' | 'oldest' | 'shortest' | 'longest';
}

export interface BrowserArticleListEntry {
	id: string;
	title: string;
	feedTitle: string;
	published: number;
	preview: string;
	heroImageUrl: string | null;
	isPaywalled: boolean;
	isLoaded: boolean;
	readingLength: string | null;
}

/**
 * "12 min read" or "18 min video", or null when the length is unknown or is
 * 10 minutes or less (only longer items are worth flagging). Text reads at
 * 238 words per minute, rounded up, preferring the server's count (a reader
 * extraction or saved page) over the local estimate from the body.
 * Self-contained: emitted via toString().
 */
export function formatReadingLength(item: {
	wordCount?: number | null;
	estimatedWordCount?: number | null;
	mediaKind?: string | null;
	durationSeconds?: number | null;
}): string | null {
	const minimumLabelledMinutes = 11;
	if (item.mediaKind === 'video') {
		const seconds = item.durationSeconds;
		if (typeof seconds !== 'number' || !(seconds > 0)) return null;
		const minutes = Math.max(1, Math.ceil(seconds / 60));
		if (minutes < minimumLabelledMinutes) return null;
		if (minutes < 60) return `${minutes} min video`;
		const hours = Math.floor(minutes / 60);
		const rest = minutes % 60;
		return rest === 0 ? `${hours} hr video` : `${hours} hr ${rest} min video`;
	}
	const words = typeof item.wordCount === 'number' ? item.wordCount : item.estimatedWordCount;
	if (typeof words !== 'number' || !(words > 0)) return null;
	const minutes = Math.max(1, Math.ceil(words / 238));
	return minutes < minimumLabelledMinutes ? null : `${minutes} min read`;
}

/**
 * Reader mode reports Defuddle's count when the stored one looks like a feed
 * snippet: unknown, or at least 1.5x shorter than the extracted article.
 * Self-contained: emitted via toString().
 */
export function shouldReportWordCount(
	stored: number | null | undefined,
	extracted: number | null | undefined,
	mediaKind: string | null | undefined,
): boolean {
	if (mediaKind === 'video') return false;
	// The server accepts 1 to 2,000,000.
	if (typeof extracted !== 'number' || !Number.isSafeInteger(extracted) || extracted < 50 || extracted > 2_000_000) return false;
	if (typeof stored !== 'number' || stored <= 0) return true;
	return extracted >= stored * 1.5;
}

/** Saved filter and sort choices, falling back to the defaults field by field. Self-contained. */
export function normalizeSavedFilters(value: unknown): BrowserSavedFilters {
	const source = (value && typeof value === 'object' ? value : {}) as Record<string, unknown>;
	const pick = <T extends string>(raw: unknown, allowed: readonly T[]): T =>
		(allowed as readonly unknown[]).includes(raw) ? (raw as T) : allowed[0];
	return {
		status: pick(source.status, ['unread', 'archive'] as const),
		kind: pick(source.kind, ['all', 'text', 'video'] as const),
		length: pick(source.length, ['any', 'short', 'medium', 'long'] as const),
		sort: pick(source.sort, ['newest', 'oldest', 'shortest', 'longest'] as const),
	};
}

/**
 * Length in minutes (not rounded), or null when unknown: orders rows locally
 * the way the server's shortest/longest sorts do. Unlike the labels, every
 * known length counts here.
 * Self-contained: emitted via toString().
 */
export function savedLengthMinutes(item: {
	wordCount?: number | null;
	estimatedWordCount?: number | null;
	mediaKind?: string | null;
	durationSeconds?: number | null;
	extractionState?: string | null;
}): number | null {
	if (item.mediaKind === 'video') {
		const seconds = item.durationSeconds;
		return typeof seconds === 'number' && seconds > 0 ? seconds / 60 : null;
	}
	// A link that was never extracted has only a placeholder body to estimate from.
	const extracted = item.extractionState !== 'pending' && item.extractionState !== 'failed';
	const words = typeof item.wordCount === 'number' ? item.wordCount : extracted ? item.estimatedWordCount : null;
	return typeof words === 'number' && words > 0 ? words / 238 : null;
}

/**
 * Whole rounded-up reading or watch minutes for regular feed articles, or null
 * when unknown. Matches formatReadingLength, iOS ReadingLength, and SQLite's
 * saved-length buckets (238 wpm for text, ceil(duration/60) for video).
 * Self-contained: emitted via toString().
 */
export function articleLengthMinutes(item: {
	wordCount?: number | null;
	estimatedWordCount?: number | null;
	mediaKind?: string | null;
	durationSeconds?: number | null;
}): number | null {
	if (!item) return null;
	if (item.mediaKind === 'video') {
		const seconds = item.durationSeconds;
		return typeof seconds === 'number' && seconds > 0 ? Math.max(1, Math.ceil(seconds / 60)) : null;
	}
	const words = typeof item.wordCount === 'number' && item.wordCount > 0
		? item.wordCount
		: typeof item.estimatedWordCount === 'number' && item.estimatedWordCount > 0
			? item.estimatedWordCount
			: null;
	return words !== null ? Math.max(1, Math.ceil(words / 238)) : null;
}

/**
 * Whether an article matches a Type (all/text/video) and Length
 * (any/short/medium/long) filter. Unknown lengths match only 'any'.
 * Self-contained: emitted via toString().
 */
export function matchesArticleTimeBox(
	item: {
		wordCount?: number | null;
		estimatedWordCount?: number | null;
		mediaKind?: string | null;
		durationSeconds?: number | null;
	} | null | undefined,
	kind: string,
	length: string,
): boolean {
	if (kind === 'all' && length === 'any') return true;
	if (!item) return false;
	const isVideo = item.mediaKind === 'video';
	if (kind === 'video' && !isVideo) return false;
	if (kind === 'text' && isVideo) return false;
	if (length === 'any') return true;
	const minutes = articleLengthMinutes(item);
	if (minutes === null) return false;
	if (length === 'short') return minutes < 5;
	if (length === 'medium') return minutes >= 5 && minutes < 15;
	if (length === 'long') return minutes >= 15;
	return true;
}

/** Human-readable summary of active Type / Length filters, or '' when default. Self-contained. */
export function formatArticleTimeBoxSummary(kind: string, length: string): string {
	const parts: string[] = [];
	if (kind === 'text') parts.push('Text');
	else if (kind === 'video') parts.push('Video');
	if (length === 'short') parts.push('Under 5 min');
	else if (length === 'medium') parts.push('5\u201315 min');
	else if (length === 'long') parts.push('15+ min');
	return parts.join(' \u00b7 ');
}

/** "Just now", "12 min ago", "3 hr ago", "4 days ago", "2 wk ago", then a date. Self-contained. */
export function formatSavedAge(timestampSeconds: number | null | undefined, nowMs: number = Date.now()): string {
	if (!timestampSeconds || !Number.isFinite(timestampSeconds)) return '';
	const minutes = Math.floor((nowMs - timestampSeconds * 1000) / 60_000);
	if (minutes < 1) return 'Just now';
	if (minutes < 60) return minutes + ' min ago';
	const hours = Math.floor(minutes / 60);
	if (hours < 24) return hours + ' hr ago';
	const days = Math.floor(hours / 24);
	if (days === 1) return 'Yesterday';
	if (days < 7) return days + ' days ago';
	if (days < 35) return Math.floor(days / 7) + ' wk ago';
	const date = new Date(timestampSeconds * 1000);
	const sameYear = date.getFullYear() === new Date(nowMs).getFullYear();
	return date.toLocaleDateString(undefined, sameYear ? { month: 'short', day: 'numeric' } : { month: 'short', day: 'numeric', year: 'numeric' });
}

/** The list thumbnail: the lead image, else the YouTube thumbnail, else none. */
export function savedThumbnailUrl(item: { imageUrl?: string | null; alternate?: Array<{ href?: string }> }): string | null {
	const image = typeof item.imageUrl === 'string' ? item.imageUrl.trim() : '';
	if (/^https?:\/\//i.test(image)) return image;
	const videoId = extractYouTubeVideoId(item.alternate?.[0]?.href);
	return videoId ? 'https://i.ytimg.com/vi/' + videoId + '/hqdefault.jpg' : null;
}

/** The list source line: the channel for videos, the site for text, else the host. */
export function savedSourceLabel(item: {
	mediaKind?: string | null; siteName?: string | null; author?: string | null; alternate?: Array<{ href?: string }>;
}): string {
	const site = (item.siteName || '').trim();
	const author = (item.author || '').trim();
	if (item.mediaKind === 'video' && author) return author;
	if (site) return site;
	try { return new URL(item.alternate?.[0]?.href || '').hostname.replace(/^www\./, ''); } catch { return ''; }
}

/**
 * The embed URL with the IFrame API on (enablejsapi), so the transcript can
 * follow and seek the player by postMessage. `origin` is the page's own
 * origin, which YouTube uses as the target of its messages.
 */
export function createYouTubeEmbedUrl(originalUrl: string | undefined | null, origin?: string | null): string | null {
	const videoId = extractYouTubeVideoId(originalUrl);
	if (!videoId) return null;
	const safeOrigin = typeof origin === 'string' && /^https?:\/\/[A-Za-z0-9.-]+(?::\d{1,5})?$/.test(origin) ? origin : '';
	return `https://www.youtube.com/embed/${videoId}?controls=1&enablejsapi=1` + (safeOrigin ? '&origin=' + encodeURIComponent(safeOrigin) : '');
}

/**
 * Keep the article document inert by removing only elements that can create a
 * nested browsing context or execute script. The YouTube player is mounted in
 * its own top-level reader element below, so article markup cannot turn an
 * arbitrary URL into the player surface.
 */
export function sanitizeArticleHtml(articleHtml: string | undefined): string {
	if (!articleHtml) return '';

	return articleHtml
		.replace(/<(script|iframe|frame|frameset|object|embed|applet)\b[^>]*>[\s\S]*?<\/\1\s*>/gi, '')
		.replace(/<(script|iframe|frame|frameset|object|embed|applet)\b[^>]*\/?>/gi, '')
		// Attribute rules apply only inside start tags, so article text such as
		// `onSubmit = handler` or `online=true` is never rewritten. Quoted values
		// are consumed whole so a `>` or `on…=` inside them cannot end the tag early;
		// an unterminated tag or quote runs to end of input, as it does in the browser.
		.replace(/<[a-z][^\s/>]*(?:"[^"]*"|'[^']*'|[^"'>])*(?:>|["'][\s\S]*$|$)/gi, (tag) => {
			const nameLength = /^<[a-z][^\s/>]*/i.exec(tag)?.[0].length ?? 1;
			const attributes = tag.slice(nameLength).replace(
				/[\s/]+([^\s"'>/=]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+)))?/g,
				(attribute: string, name: string, doubleQuoted?: string, singleQuoted?: string, unquoted?: string) => {
					const attributeName = name.toLowerCase();
					if (attributeName.startsWith('on') || attributeName === 'srcdoc') return '';
					if (!/^(?:href|src|action|formaction|poster|xlink:href)$/.test(attributeName)) return attribute;
					// Browsers decode entities and drop tabs/newlines/leading controls before reading the scheme.
					const scheme = (doubleQuoted ?? singleQuoted ?? unquoted ?? '')
						.replace(/&#x0*([0-9a-f]+);?/gi, (_match: string, hex: string) => String.fromCharCode(Number.parseInt(hex, 16) & 0xffff))
						.replace(/&#0*([0-9]+);?/g, (_match: string, decimal: string) => String.fromCharCode(Number.parseInt(decimal, 10) & 0xffff))
						.replace(/&colon;/gi, ':')
						.replace(/&(?:tab|newline);/gi, '')
						.replace(/[\u0000-\u0020]+/g, '');
					return /^(?:javascript|vbscript|data):/i.test(scheme) ? '' : attribute;
				},
			);
			return tag.slice(0, nameLength) + attributes;
		});
}

export function createLoggedOutSession(): BrowserAppSession {
	return {
		status: 'logged_out',
		token: null,
		accountHash: null,
	};
}

export function createSessionFromToken(token: string, accountHash: string | null = null): BrowserAppSession {
	return {
		status: 'authenticated',
		token,
		accountHash,
	};
}

export function normalizeBrowserTheme(value: string | null | undefined): BrowserTheme {
	return value === 'dark' ? 'dark' : 'light';
}

export function applyUnauthorizedState(_session: BrowserAppSession): BrowserAppSession {
	return createLoggedOutSession();
}

export function sortSubscriptionsByTitle(subscriptions: BrowserSubscription[]): BrowserSubscription[] {
	return [...subscriptions].sort((left, right) => {
		const byTitle = left.title.localeCompare(right.title, undefined, {
			sensitivity: 'base',
			numeric: true,
		});
		if (byTitle !== 0) {
			return byTitle;
		}
		return left.id.localeCompare(right.id);
	});
}

/**
 * The folder "By feed" order of the offline store (src/browser-offline.ts), identical to GET /api/v1/browser/articles?sort=feed:
 * feed title with only ASCII letters case-folded, compared by code point (SQLite
 * COLLATE NOCASE over UTF-8), then feed ID, then newest first, then item ID.
 * Items lookup cannot find (not loaded yet) sort last, newest ID first.
 */
export function createFeedOrderComparator(
	lookup: (itemId: string) => { published?: number; origin?: { title?: string; streamId?: string } } | null | undefined,
): (leftId: string, rightId: string) => number {
	// A sort compares each item many times; fold each distinct title once.
	const foldedTitles = new Map<string, string>();
	const foldedTitle = (title: string | undefined) => {
		const raw = String(title ?? '');
		let folded = foldedTitles.get(raw);
		if (folded === undefined) {
			folded = raw.replace(/[A-Z]/g, (letter) => letter.toLowerCase());
			foldedTitles.set(raw, folded);
		}
		return folded;
	};
	const feedNumber = (streamId: string | undefined) => {
		const match = /^feed\/(\d+)$/.exec(streamId ?? '');
		return match ? Number(match[1]) : 0;
	};
	return (leftId, rightId) => {
		const left = lookup(leftId);
		const right = lookup(rightId);
		if (!left || !right) return left ? -1 : right ? 1 : Number(rightId) - Number(leftId);
		const a = foldedTitle(left.origin?.title);
		const b = foldedTitle(right.origin?.title);
		for (let index = 0; index < a.length && index < b.length;) {
			const x = a.codePointAt(index) as number;
			const y = b.codePointAt(index) as number;
			if (x !== y) return x - y;
			index += x > 0xffff ? 2 : 1;
		}
		return a.length - b.length || feedNumber(left.origin?.streamId) - feedNumber(right.origin?.streamId) ||
			(right.published || 0) - (left.published || 0) || Number(rightId) - Number(leftId);
	};
}

export function createArticleFrameDocument(
	articleHtml: string | undefined,
	theme: BrowserTheme = 'light',
): string {
	const articleBody =
		articleHtml && articleHtml.trim()
			? sanitizeArticleHtml(articleHtml)
			: '<p class="pigeon-empty">No article content available.</p>';
	const resolvedTheme = normalizeBrowserTheme(theme);

	return `<!doctype html>
<html lang="en" data-theme="${resolvedTheme}">
  <head>
    <meta charset="utf-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1" />
    <base target="_blank" />
    <style>
      :root {
        color-scheme: light;
        --frame-page: #ffffff;
        --frame-text: #1c1c1e;
        --frame-link: #0063d1;
        --frame-link-hover: #234d8c;
        --frame-border: #e4e4e7;
        --frame-pre: #f5f5f6;
        --frame-quote: #636366;
        --frame-muted: #8e8e93;
      }

      html[data-theme="dark"] {
        color-scheme: dark;
        --frame-page: #1f1f21;
        --frame-text: #dcdcdf;
        --frame-link: #409cff;
        --frame-link-hover: #b5cdf0;
        --frame-border: #3a3a3e;
        --frame-pre: #262629;
        --frame-quote: #b4b4b9;
        --frame-muted: #8e8e93;
      }

      html {
        background: var(--frame-page);
        scrollbar-gutter: stable both-edges;
      }

      /* Newsletters paint their own white backgrounds and dark text; in dark mode those give way. */
      html[data-theme="dark"] body {
        background: var(--frame-page) !important;
        color: var(--frame-text) !important;
      }

      /* :where() keeps this catch-all at the specificity of "html[data-theme] body", so the link and
         code rules below, also important, win by source order. */
      html[data-theme="dark"] body :where(:not(img, picture, video, svg, svg *)) {
        background-color: transparent !important;
        color: inherit !important;
        border-color: var(--frame-border) !important;
      }

      html[data-theme="dark"] body a,
      html[data-theme="dark"] body a :where(:not(img, picture, video, svg, svg *)) {
        color: var(--frame-link) !important;
      }

      html[data-theme="dark"] body pre,
      html[data-theme="dark"] body code {
        background-color: var(--frame-pre) !important;
      }

      body {
        margin: 0;
        padding: 32px 36px 48px;
        background: var(--frame-page);
        color: var(--frame-text);
        font: 16px/1.7 -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif;
        word-break: break-word;
        overflow-wrap: anywhere;
      }

      body > * {
        max-width: 46rem;
        margin-right: auto;
        margin-left: auto;
      }

      article,
      main,
      section,
      div,
      table,
      pre,
      blockquote {
        max-width: 46rem;
      }

      p,
      li,
      blockquote,
      figcaption {
        font-size: 1rem;
      }

      a {
        color: var(--frame-link);
        text-decoration: underline;
        text-decoration-thickness: 0.08em;
        text-underline-offset: 0.14em;
      }

      a:hover {
        color: var(--frame-link-hover);
      }

      img,
      video,
      iframe,
      table,
      pre {
        max-width: 100%;
      }

      img,
      video,
      iframe {
        height: auto;
      }

      pre,
      code {
        font-family: 'SFMono-Regular', Consolas, 'Liberation Mono', monospace;
      }

      pre {
        overflow-x: auto;
        padding: 16px;
        border: 1px solid var(--frame-border);
        background: var(--frame-pre);
        white-space: pre-wrap;
      }

      blockquote {
        margin: 1.25rem auto;
        padding-left: 1rem;
        border-left: 3px solid var(--frame-border);
        color: var(--frame-quote);
      }

      .pigeon-empty {
        color: var(--frame-muted);
      }
    </style>
  </head>
  <body>${articleBody}</body>
</html>`;
}

export function buildFeedViews(
	subscriptions: BrowserSubscription[],
	unreadCounts: BrowserUnreadCount[],
	// Unread items received in the local day; the server cannot derive it from
	// unread-count because it does not know the browser's time zone.
	todayUnreadCount = 0,
	// Unread items received in the last 7 local days, today included; same reason.
	lastSevenDaysUnreadCount = 0,
	// Unread stories in For You's ranked pool (the iOS count); null until the
	// browser has loaded the pool, which shows as no number (-1).
	forYouUnreadCount: number | null = null,
): BrowserFeedView[] {
	function createCategoryLabel(category: { id: string; label?: string }): string {
		if (category.label && category.label.trim()) {
			return category.label.trim();
		}

		const labelPrefix = 'user/-/label/';
		if (category.id.startsWith(labelPrefix)) {
			return category.id.slice(labelPrefix.length);
		}

		return category.id;
	}

	function sortCategories(categories: Array<{ id: string; label?: string }>): Array<{ id: string; label?: string }> {
		return [...categories].sort((left, right) => {
			const byLabel = createCategoryLabel(left).localeCompare(createCategoryLabel(right), undefined, {
				sensitivity: 'base',
				numeric: true,
			});
			if (byLabel !== 0) {
				return byLabel;
			}
			return left.id.localeCompare(right.id);
		});
	}

	// Read It Later has its own sidebar entry; it is not a feed and its items
	// stay out of All, Unread and the folder counts.
	const savedSubscription = subscriptions.find((subscription) => subscription.sourceType === 'saved');
	const savedStreamId = savedSubscription?.id;
	const feedUnreadCounts = unreadCounts.filter((entry) => entry.id.startsWith('feed/') && entry.id !== savedStreamId);
	const unreadCountById = new Map(feedUnreadCounts.map((entry) => [entry.id, entry.count]));
	const unreadCountByStreamId = new Map(unreadCounts.map((entry) => [entry.id, entry.count]));
	const savedUnreadCount = savedStreamId ? unreadCounts.find((entry) => entry.id === savedStreamId)?.count ?? 0 : 0;
	const readingListCount = unreadCounts.find((entry) => entry.id === 'user/-/state/com.google/reading-list')?.count;
	const totalUnreadCount = typeof readingListCount === 'number'
		? Math.max(0, readingListCount - savedUnreadCount)
		: feedUnreadCounts.reduce((sum, entry) => sum + entry.count, 0);
	const sortedSubscriptions = sortSubscriptionsByTitle(subscriptions.filter((subscription) => subscription.sourceType !== 'saved'));
	const folderUnreadCountById = new Map<string, number>();
	const folderViewMap = new Map<string, BrowserFeedView>();
	const feedViews: BrowserFeedView[] = [];

	for (const subscription of sortedSubscriptions) {
		const subscriptionCategories = sortCategories(
			(subscription.categories || []).filter(
				(category, index, categories) =>
					category &&
					typeof category.id === 'string' &&
					category.id.trim() &&
					categories.findIndex((candidate) => candidate?.id === category.id) === index,
			),
		);
		for (const category of subscriptionCategories) {
			folderUnreadCountById.set(
				category.id,
				(folderUnreadCountById.get(category.id) ?? 0) + (unreadCountById.get(subscription.id) ?? 0),
			);
			const existingFolderView = folderViewMap.get(category.id);
			if (!existingFolderView) {
				folderViewMap.set(category.id, {
					id: category.id,
					title: createCategoryLabel(category),
					streamId: category.id,
					unreadCount: 0,
					kind: 'folder',
					section: 'folders',
				});
			}
		}
		if (subscriptionCategories.length === 0) {
			feedViews.push({
				id: subscription.id,
				title: subscription.title,
				streamId: subscription.id,
				unreadCount: unreadCountById.get(subscription.id) ?? 0,
				kind: 'feed',
				section: 'feeds',
				...(subscription.iconUrl ? { iconUrl: subscription.iconUrl } : {}),
			});
			continue;
		}

		for (const category of subscriptionCategories) {
			feedViews.push({
				id: subscriptionCategories.length > 1 ? `${subscription.id}::${category.id}` : subscription.id,
				title: subscription.title,
				streamId: subscription.id,
				unreadCount: unreadCountById.get(subscription.id) ?? 0,
				kind: 'feed',
				section: 'folders',
				parentId: category.id,
				...(subscription.iconUrl ? { iconUrl: subscription.iconUrl } : {}),
			});
		}
	}

	for (const folderView of folderViewMap.values()) {
		folderView.unreadCount = unreadCountByStreamId.get(folderView.id) ?? folderUnreadCountById.get(folderView.id) ?? 0;
	}

	const folderViews = [...folderViewMap.values()].sort((left, right) => {
		const byTitle = left.title.localeCompare(right.title, undefined, {
			sensitivity: 'base',
			numeric: true,
		});
		if (byTitle !== 0) {
			return byTitle;
		}
		return left.id.localeCompare(right.id);
	});

	return [
		{
			id: 'all',
			title: 'All items',
			streamId: 'user/-/state/com.google/reading-list',
			unreadCount: totalUnreadCount,
			kind: 'all',
			section: 'views',
		},
		{
			id: 'unread',
			title: 'Unread',
			streamId: 'user/-/state/com.google/reading-list',
			unreadCount: totalUnreadCount,
			kind: 'unread',
			section: 'views',
		},
		{
			id: 'today',
			title: 'Today',
			streamId: 'user/-/state/com.google/reading-list',
			unreadCount: todayUnreadCount,
			kind: 'today',
			section: 'views',
		},
		{
			id: 'last-7-days',
			title: 'Last 7 Days',
			streamId: 'user/-/state/com.google/reading-list',
			unreadCount: lastSevenDaysUnreadCount,
			kind: 'last-7-days',
			section: 'views',
		},
		{
			id: 'recent',
			title: 'Recently read',
			streamId: 'user/-/state/com.google/read',
			unreadCount: 0,
			kind: 'recent',
			section: 'views',
		},
		{
			id: 'starred',
			title: 'Starred',
			streamId: 'user/-/state/com.google/starred',
			unreadCount: 0,
			kind: 'starred',
			section: 'views',
		},
		{
			id: 'saved',
			title: 'Read It Later',
			streamId: 'saved',
			unreadCount: savedUnreadCount,
			kind: 'saved',
			section: 'views',
			...(savedStreamId ? { feedStreamId: savedStreamId } : {}),
		},
		{ id: 'for-you', title: 'For You', streamId: 'for-you', unreadCount: forYouUnreadCount ?? -1, kind: 'recommended', section: 'views' },
		...folderViews,
		...feedViews,
	];
}

/**
 * `days` local calendar days ending with the day of `now`: from local midnight
 * `days - 1` days before it to the next local midnight. Calendar arithmetic, so
 * a week across a daylight-saving change is 7 local days, not 7 × 86,400 seconds.
 * Self-contained: emitted via toString().
 */
export function getLocalDayRangeBounds(now: number, days: number): BrowserLocalDayRange {
	const day = new Date(now);
	const start = new Date(day.getFullYear(), day.getMonth(), day.getDate() - (days - 1));
	const end = new Date(day.getFullYear(), day.getMonth(), day.getDate() + 1);
	return {
		start,
		end,
		startSeconds: Math.floor(start.getTime() / 1000),
		endSeconds: Math.floor(end.getTime() / 1000),
	};
}

export function getLocalDayBounds(now: Date = new Date()): BrowserLocalDayBounds {
	const bounds = getLocalDayRangeBounds(now.getTime(), 1);
	return { startSeconds: bounds.startSeconds, endSeconds: bounds.endSeconds };
}

/** Today and Last 7 Days: views defined by a window of local days. Self-contained. */
export function isTimeWindowView(view: { kind: string } | null | undefined): boolean {
	return view?.kind === 'today' || view?.kind === 'last-7-days';
}

/**
 * The window of a time-window view: Today is the local day, Last 7 Days the
 * local day and the six before it. Emitted via toString().
 */
export function getViewDayBounds(view: { kind: string } | null | undefined, now: number = Date.now()): BrowserLocalDayBounds {
	const bounds = getLocalDayRangeBounds(now, view?.kind === 'last-7-days' ? 7 : 1);
	return { startSeconds: bounds.startSeconds, endSeconds: bounds.endSeconds };
}

/**
 * A folder's loaded stories as sections: Today (since local midnight), Last 7
 * Days (the six local days before today), then one section per feed ordered by
 * its newest story, with feeds whose newest story is older than that week after
 * an "Older" header. Stories in Today and Last 7 Days appear in their feed's
 * section too. Each section shows its newest `limit` stories unless its key is
 * in `expanded`; `hiddenCount` is the rest. Self-contained: emitted via toString().
 */
export function buildFolderSections(
	items: FolderSectionItem[],
	now: number,
	options?: { todayLimit?: number; recentLimit?: number; feedLimit?: number; expanded?: ReadonlySet<string> },
): FolderSection[] {
	const todayStart = getLocalDayRangeBounds(now, 1);
	const weekStart = getLocalDayRangeBounds(now, 7).startSeconds;
	const expanded = options?.expanded;
	const newestFirst = [...items].sort((left, right) =>
		right.published - left.published || Number(right.id) - Number(left.id) || (left.id < right.id ? 1 : left.id > right.id ? -1 : 0));
	const makeSection = (key: string, kind: FolderSection['kind'], title: string, ids: string[], limit: number, streamId?: string): FolderSection => {
		const shown = expanded?.has(key) ? ids : ids.slice(0, Math.max(0, limit));
		return { key, kind, title, ...(streamId ? { streamId } : {}), itemIds: shown, hiddenCount: ids.length - shown.length };
	};

	const sections: FolderSection[] = [];
	const todayIds = newestFirst.filter((item) => item.published >= todayStart.startSeconds && item.published < todayStart.endSeconds).map((item) => item.id);
	const recentIds = newestFirst.filter((item) => item.published >= weekStart && item.published < todayStart.startSeconds).map((item) => item.id);
	if (todayIds.length > 0) sections.push(makeSection('today', 'today', 'Today', todayIds, options?.todayLimit ?? 5));
	if (recentIds.length > 0) sections.push(makeSection('last-7-days', 'last-7-days', 'Last 7 Days', recentIds, options?.recentLimit ?? 5));

	// A story whose feed is unknown keeps its own source title as its group.
	const feeds = new Map<string, { key: string; streamId: string; title: string; newest: number; ids: string[] }>();
	for (const item of newestFirst) {
		const group = item.streamId || item.feedTitle;
		let feed = feeds.get(group);
		if (!feed) {
			feed = { key: 'feed:' + group, streamId: item.streamId, title: item.feedTitle, newest: item.published, ids: [] };
			feeds.set(group, feed);
		}
		feed.ids.push(item.id);
	}
	const orderedFeeds = [...feeds.values()].sort((left, right) =>
		right.newest - left.newest ||
		left.title.localeCompare(right.title, undefined, { sensitivity: 'base', numeric: true }) ||
		(left.key < right.key ? -1 : left.key > right.key ? 1 : 0));
	let olderStarted = false;
	for (const feed of orderedFeeds) {
		if (!olderStarted && feed.newest < weekStart) {
			olderStarted = true;
			sections.push({ key: 'older', kind: 'older-header', title: 'Older', itemIds: [], hiddenCount: 0 });
		}
		sections.push(makeSection(feed.key, 'feed', feed.title, feed.ids, options?.feedLimit ?? 3, feed.streamId || undefined));
	}
	return sections;
}

/**
 * A single feed in the Cards look: its loaded stories by local day, Today,
 * Yesterday and Earlier, newest first (iOS `FeedDaySections`). Every day shows
 * `limit` stories unless its key is in `expanded`; `hiddenCount` is the rest. A
 * story dated after today (a skewed clock) counts as Today. Self-contained:
 * emitted via toString().
 */
export function buildFeedDaySections(
	items: Array<{ id: string; published: number }>,
	now: number,
	options?: { limit?: number; expanded?: ReadonlySet<string> },
): FolderSection[] {
	const todayStart = getLocalDayRangeBounds(now, 1).startSeconds;
	const yesterdayStart = getLocalDayRangeBounds(now, 2).startSeconds;
	const limit = Math.max(0, options?.limit ?? 5);
	const newestFirst = [...items].sort((left, right) =>
		right.published - left.published || Number(right.id) - Number(left.id) || (left.id < right.id ? 1 : left.id > right.id ? -1 : 0));
	const days: Array<{ key: string; kind: FolderSection['kind']; title: string; ids: string[] }> = [
		{ key: 'today', kind: 'today', title: 'Today', ids: newestFirst.filter((item) => item.published >= todayStart).map((item) => item.id) },
		{ key: 'yesterday', kind: 'yesterday', title: 'Yesterday',
			ids: newestFirst.filter((item) => item.published >= yesterdayStart && item.published < todayStart).map((item) => item.id) },
		{ key: 'earlier', kind: 'earlier', title: 'Earlier', ids: newestFirst.filter((item) => item.published < yesterdayStart).map((item) => item.id) },
	];
	return days.filter((day) => day.ids.length > 0).map((day) => {
		const shown = options?.expanded?.has(day.key) ? day.ids : day.ids.slice(0, limit);
		return { key: day.key, kind: day.kind, title: day.title, itemIds: shown, hiddenCount: day.ids.length - shown.length };
	});
}

/**
 * The kicker colour (0-7, `--kicker-1`...`--kicker-8`) of a feed or folder:
 * 64-bit FNV-1a over the key's UTF-8 bytes, the hash iOS
 * `FrontPageKickerPalette.colorIndex` uses, so it is the same on every load.
 * Self-contained: emitted via toString().
 */
export function kickerColorIndex(key: string, count: number = 8): number {
	let hash = 0xcbf29ce484222325n;
	for (const byte of new TextEncoder().encode(key)) {
		hash = ((hash ^ BigInt(byte)) * 0x100000001b3n) & 0xffffffffffffffffn;
	}
	return Number(hash % BigInt(Math.max(1, count)));
}

/**
 * Each folder's kicker colour, in the order given: a folder starts from its id's
 * hash and moves to the next free colour when another folder has it, so folders
 * do not share a colour until there are more folders than colours; the rest keep
 * their hash (iOS `ReaderHomeTiles.colorIndices`). Pass every folder, not only
 * the visible ones, so a filter never recolours one. Self-contained.
 */
export function assignFolderColorIndices(folderIds: string[], count: number = 8): number[] {
	const used = new Set<number>();
	return folderIds.map((id) => {
		let index = kickerColorIndex(id, count);
		if (used.size < count) {
			while (used.has(index)) index = (index + 1) % count;
		}
		used.add(index);
		return index;
	});
}

/**
 * The Front Page's pages (iOS `FrontPageLayout`): thirteen stories each, a lead
 * over a grid. The lead is the first story with a picture among the page's
 * first `leadWindow`, so a page opens on a picture when it has one near the
 * top; otherwise the first story leads. The rest keep the list's order.
 * `order` is every story as drawn, which is the order keys walk.
 */
export function buildFrontPagePages(
	stories: Array<{ id: string; hasImage: boolean }>,
	options: { perPage?: number; leadWindow?: number; pinnedLeads?: Set<string> } = {},
): { pages: Array<{ lead: string; grid: string[] }>; order: string[] } {
	const perPage = options.perPage ?? 13;
	const leadWindow = options.leadWindow ?? 4;
	const pages: Array<{ lead: string; grid: string[] }> = [];
	const order: string[] = [];
	for (let start = 0; start < stories.length; start += perPage) {
		const page = stories.slice(start, start + perPage);
		// A lead the reader has already seen keeps its place; otherwise an early story with a picture.
		const pinned = options.pinnedLeads ? page.findIndex((story) => options.pinnedLeads!.has(story.id)) : -1;
		const pictured = page.slice(0, leadWindow).findIndex((story) => story.hasImage);
		const leadIndex = pinned >= 0 ? pinned : pictured < 0 ? 0 : pictured;
		const lead = page[leadIndex].id;
		const grid = page.filter((_story, index) => index !== leadIndex).map((story) => story.id);
		pages.push({ lead, grid });
		order.push(lead, ...grid);
	}
	return { pages, order };
}

/** A lead's standfirst: the preview with whitespace collapsed, about `limit` characters. */
export function frontPageDeck(text: string | null | undefined, limit: number = 240): string {
	const collapsed = String(text ?? '').replace(/\s+/g, ' ').trim();
	if (collapsed.length <= limit) return collapsed;
	// Back off one code unit rather than leave a lone high surrogate at the cut.
	const end = /[\ud800-\udbff]/.test(collapsed.charAt(limit - 1)) ? limit - 1 : limit;
	return collapsed.slice(0, end).trimEnd() + '…';
}

/**
 * Newsletters often open with a logo, spacer or banner: only a picture with
 * some size and a photo-like shape earns space on the Front Page (iOS
 * `FrontPageLayout.isEditorialImage`).
 */
export function isEditorialImage(width: number, height: number, minimumWidth: number): boolean {
	if (!(width >= minimumWidth) || !(height > 0)) return false;
	const aspect = width / height;
	return aspect >= 0.6 && aspect <= 2.4;
}

export function filterItemIdsForLocalDay(
	itemIds: string[],
	loadedItemsById: Record<string, Pick<BrowserLoadedItem, 'published'>>,
	now: Date = new Date(),
): string[] {
	const bounds = getLocalDayRangeBounds(now.getTime(), 1);
	return itemIds.filter((itemId) => {
		const published = loadedItemsById[itemId]?.published;
		return (
			typeof published === 'number' &&
			Number.isFinite(published) &&
			published >= bounds.startSeconds &&
			published < bounds.endSeconds
		);
	});
}

export function limitInitialItemIds(itemIds: string[]): string[] {
	return itemIds.slice(0, INITIAL_ITEM_ID_LIMIT);
}

export function createContentLoadPlan(options: {
	itemIds: string[];
	loadedItemIds: string[];
	selectedItemId?: string | null;
}): string[] {
	const loadedIds = new Set(options.loadedItemIds);
	const plannedIds: string[] = [];

	const addId = (itemId: string | null | undefined) => {
		if (!itemId || loadedIds.has(itemId) || plannedIds.includes(itemId) || !options.itemIds.includes(itemId)) {
			return;
		}
		plannedIds.push(itemId);
	};

	addId(options.selectedItemId ?? null);

	for (const itemId of options.itemIds) {
		addId(itemId);
		if (plannedIds.length >= CONTENT_CHUNK_SIZE) {
			break;
		}
	}

	return plannedIds;
}

export function buildArticleListEntries(options: {
	itemIds: string[];
	loadedItemsById: Record<string, BrowserLoadedItem>;
}): BrowserArticleListEntry[] {
	return options.itemIds.map((itemId) => {
		const loadedItem = options.loadedItemsById[itemId];
		if (!loadedItem) {
			return {
				id: itemId,
				title: 'Loading article…',
				feedTitle: '',
				published: 0,
				preview: '',
				heroImageUrl: null,
				isPaywalled: false,
				isLoaded: false,
				readingLength: null,
			};
		}

		return {
			id: itemId,
			title: loadedItem.title,
			feedTitle: loadedItem.origin?.title ?? '',
			published: loadedItem.published,
			preview: createArticlePreview(loadedItem),
			heroImageUrl: selectArticleHeroImageUrl(loadedItem.content?.content),
			isPaywalled: loadedItem.isPaywalled === true,
			isLoaded: true,
			readingLength: formatReadingLength(loadedItem),
		};
	});
}

function createArticlePreview(loadedItem: BrowserLoadedItem): string {
	const summaryContent = loadedItem.summary?.content ?? '';
	if (summaryContent) {
		const preview = cleanArticlePreviewText(
			looksLikeHtmlPreview(summaryContent) ? stripArticlePreviewMarkup(summaryContent) : summaryContent,
		);
		if (preview) {
			return preview;
		}
	}

	const source = loadedItem.content?.content ?? '';
	return source ? cleanArticlePreviewText(stripArticlePreviewMarkup(source)) : '';
}

function looksLikeHtmlPreview(value: string): boolean {
	const trimmed = value.trim();
	return /^<[a-z][\s>]/i.test(trimmed) || /<\/(?:article|blockquote|div|h[1-6]|li|main|ol|p|section|span|table|td|tr|ul)>/i.test(value);
}

function stripArticlePreviewMarkup(value: string): string {
	// Strip tags before decoding so escaped text like `&lt;div&gt;` survives;
	// cleanArticlePreviewText decodes entities afterwards.
	return value
		.replace(/<style[\s\S]*?<\/style>/gi, ' ')
		.replace(/<script[\s\S]*?<\/script>/gi, ' ')
		.replace(/<[^>]+>/g, ' ');
}

function cleanArticlePreviewText(value: string): string {
	const decoded = decodeArticlePreviewEntities(value)
		.replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f-\u009f]/g, ' ')
		.replace(/[\u00ad\u034f\u180e\u200b\u2060\ufeff]/g, '')
		.replace(/\p{Zs}/gu, ' ')
		.replace(/\s+/g, ' ')
		.trim();

	if (decoded.length <= 280) {
		return decoded;
	}

	// Back off one code unit rather than leave a lone high surrogate at the cut.
	const end = /[\ud800-\udbff]/.test(decoded.charAt(276)) ? 276 : 277;
	return `${decoded.slice(0, end).trimEnd()}...`;
}

function decodeArticlePreviewEntities(value: string): string {
	let decoded = value;
	for (let pass = 0; pass < 2; pass += 1) {
		const next = decoded
			.replace(/&nbsp;/gi, ' ')
			.replace(/&amp;/gi, '&')
			.replace(/&quot;/gi, '"')
			.replace(/&#39;|&apos;/gi, "'")
			.replace(/&lt;/gi, '<')
			.replace(/&gt;/gi, '>')
			.replace(/&#x([0-9a-f]+);/gi, (_match, hex: string) => safePreviewCodePoint(Number.parseInt(hex, 16)))
			.replace(/&#([0-9]+);/g, (_match, decimal: string) => safePreviewCodePoint(Number.parseInt(decimal, 10)));

		if (next === decoded) {
			return decoded;
		}
		decoded = next;
	}
	return decoded;
}

function safePreviewCodePoint(value: number): string {
	if (!Number.isFinite(value) || value <= 0 || value > 0x10ffff) {
		return '';
	}

	try {
		return String.fromCodePoint(value);
	} catch {
		return '';
	}
}

export function selectArticleHeroImageUrl(articleHtml: string | undefined): string | null {
	if (!articleHtml) {
		return null;
	}

	function decodeHtmlAttribute(value: string): string {
		return value.replace(/&(#x?[0-9a-f]+|amp|apos|quot|lt|gt);/gi, (match, entity: string) => {
			const normalizedEntity = entity.toLowerCase();
			switch (normalizedEntity) {
				case 'amp':
					return '&';
				case 'apos':
					return "'";
				case 'quot':
					return '"';
				case 'lt':
					return '<';
				case 'gt':
					return '>';
				default: {
					const isHex = normalizedEntity.startsWith('#x');
					const isNumeric = normalizedEntity.startsWith('#');
					if (!isNumeric) {
						return match;
					}

					const codePoint = Number.parseInt(
						normalizedEntity.slice(isHex ? 2 : 1),
						isHex ? 16 : 10,
					);
					return Number.isFinite(codePoint) && codePoint >= 0 && codePoint <= 0x10ffff
						? String.fromCodePoint(codePoint)
						: match;
				}
			}
		});
	}

	function readImageAttributes(imageTag: string): Record<string, string> {
		const attributes: Record<string, string> = {};
		const attributePattern = /([^\s=/>]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+)))?/g;
		for (const match of imageTag.matchAll(attributePattern)) {
			const attributeName = match[1].toLowerCase();
			if (attributeName === 'img') {
				continue;
			}
			attributes[attributeName] = decodeHtmlAttribute((match[2] ?? match[3] ?? match[4] ?? '').trim());
		}
		return attributes;
	}

	function isTrackerSized(value: string | undefined): boolean {
		if (!value) {
			return false;
		}
		const numeric = Number.parseFloat(value);
		return Number.isFinite(numeric) && numeric <= 1;
	}

	function isHiddenStyle(style: string | undefined): boolean {
		if (!style) {
			return false;
		}
		// Anchor each property at a declaration boundary and require the value to end,
		// so `border-width:0`, `line-height:0`, or `opacity:0.9` are not hidden.
		return /(?:^|[;\s])(?:display\s*:\s*none|visibility\s*:\s*hidden|opacity\s*:\s*0(?:\.0+)?|(?:width|max-width|height|max-height)\s*:\s*0(?:px)?)\s*(?:!important\s*)?(?:;|$)/i.test(
			style,
		);
	}
	const imageTagPattern = /<img\b[^>]*>/gi;

	for (const tagMatch of articleHtml.matchAll(imageTagPattern)) {
		const imageTag = tagMatch[0];
		const attributes = readImageAttributes(imageTag);
		if (
			'hidden' in attributes ||
			isTrackerSized(attributes.width) ||
			isTrackerSized(attributes.height) ||
			isHiddenStyle(attributes.style)
		) {
			continue;
		}

		const candidate = attributes.src?.trim() ?? '';
		if (/^(https?:)?\/\//i.test(candidate)) {
			return candidate;
		}
	}

	return null;
}

export function normalizeBrowserItemId(itemId: string): string {
	const prefix = 'tag:google.com,2005:reader/item/';
	if (itemId.startsWith(prefix)) {
		return parseInt(itemId.slice(prefix.length), 16).toString(10);
	}
	return itemId;
}

/** Short, Reeder-style time for article rows: "9:40 AM" today, "Yesterday", "Oct 30", or "Oct 30, 2025". */
export function formatArticleListTime(timestampSeconds: number | null | undefined, nowMs: number = Date.now()): string {
	if (!timestampSeconds || !Number.isFinite(timestampSeconds)) {
		return '';
	}
	const date = new Date(timestampSeconds * 1000);
	const now = new Date(nowMs);
	// Calendar boundaries, so 23- and 25-hour daylight-saving days still split at local midnight.
	const startOfToday = new Date(now.getFullYear(), now.getMonth(), now.getDate()).getTime();
	const startOfTomorrow = new Date(now.getFullYear(), now.getMonth(), now.getDate() + 1).getTime();
	const startOfYesterday = new Date(now.getFullYear(), now.getMonth(), now.getDate() - 1).getTime();
	const time = date.getTime();
	if (time >= startOfToday && time < startOfTomorrow) {
		return date.toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' });
	}
	if (time >= startOfYesterday && time < startOfToday) {
		return 'Yesterday';
	}
	const sameYear = date.getFullYear() === now.getFullYear();
	return date.toLocaleDateString(undefined, sameYear ? { month: 'short', day: 'numeric' } : { month: 'short', day: 'numeric', year: 'numeric' });
}

// Article frames are srcdoc documents, whose relative URLs resolve against the
// app page: a plain "#note" link would load the app inside the frame. Handle
// in-page links by scrolling instead. Returns true when the click was handled.
export function followInPageLink(event: any): boolean {
	const link = event?.target?.closest?.('a[href]');
	const href = (link?.getAttribute('href') || '').trim();
	if (!href.startsWith('#')) return false;
	event.preventDefault();
	let id = href.slice(1);
	try { id = decodeURIComponent(id); } catch { /* keep the raw fragment */ }
	if (!id) return true;
	const doc = link.ownerDocument;
	const target = doc.getElementById(id) || doc.getElementsByName(id)[0];
	target?.scrollIntoView?.({ block: 'start' });
	return true;
}

// A small picture inside a link is a control: a "Read guide" button, an app
// badge, a logo, a social icon. A click on it only follows the link. Small
// means drawn no taller than 120 px from a file no taller than 240 px, so a
// chart or photo squeezed into a narrow column still opens the zoom view.
// Two kinds of picture are never judged: one that has not loaded has no size,
// and one with a srcset reports a size scaled to the screen, not its file's.
// The iOS reader applies the same rule in StructuredHTMLJavaScript.swift.
export function linkedImageActsAsLink(image: any): boolean {
	if (!image?.closest?.('a[href]')) return false;
	if (!image.complete || image.hasAttribute?.('srcset')) return false;
	const fileHeight = Number(image.naturalHeight);
	const shownHeight = Number(image.getBoundingClientRect?.().height);
	return fileHeight > 0 && fileHeight <= 240 && shownHeight > 0 && shownHeight <= 120;
}

// Loads a classic script for callers that can carry on without it (reader
// mode falls back to Readability). Each call waits at most timeoutMs. A slow
// script keeps loading in the background and later calls see it; a failed one
// is retried on the next call rather than disabled for the session.
/**
 * The app moved from /app to the site root. A browser tab opened at an old /app address shows the
 * root address instead, keeping its query and hash (article links). Installed Home Screen apps keep
 * /app: older installs are scoped to it, and leaving the scope would bring back browser chrome.
 * Returns the address to show, or null to leave the address alone.
 */
export function rootAppAddress(href: string, standalone: boolean): string | null {
	if (standalone) return null;
	const url = new URL(href);
	if (url.pathname !== '/app' && url.pathname !== '/app/') return null;
	return '/' + url.search + url.hash;
}

/**
 * Browsers set up for offline reading before the move have only the '/app' registration, which
 * cannot control the root address the app now shows. Add the '/' registration (same script) so
 * offline reload keeps working without another Sync. Returns true when it registered one.
 */
export async function ensureRootServiceWorker(container: any): Promise<boolean> {
	if (!container || typeof container.getRegistrations !== 'function' || typeof container.register !== 'function') return false;
	const scopes = (await container.getRegistrations()).map((registration: any) => new URL(registration.scope).pathname);
	if (!scopes.includes('/app') || scopes.includes('/')) return false;
	await container.register('/app/sw.js', { scope: '/' });
	return true;
}

export function createScriptLoader(doc: any, src: string, timeoutMs: number): () => Promise<boolean> {
	let state: 'idle' | 'loading' | 'loaded' = 'idle';
	let loaded: Promise<boolean> | null = null;
	return function load(): Promise<boolean> {
		if (state === 'loaded') return Promise.resolve(true);
		if (state === 'idle') {
			state = 'loading';
			loaded = new Promise<boolean>((resolve) => {
				try {
					const script = doc.createElement('script');
					script.async = true;
					script.onload = () => { state = 'loaded'; resolve(true); };
					script.onerror = () => { state = 'idle'; script.remove?.(); resolve(false); };
					script.src = src;
					doc.head.appendChild(script);
				} catch {
					state = 'idle';
					resolve(false);
				}
			});
		}
		return new Promise<boolean>((resolve) => {
			const timer = setTimeout(() => resolve(false), timeoutMs);
			loaded!.then((ok) => { clearTimeout(timer); resolve(ok); });
		});
	};
}

// --- Reading log -----------------------------------------------------------

export interface ImpressionState {
	since: Record<string, number>;
	logged: Record<string, boolean>;
}

// A card is an impression once it has stayed visible for thresholdMs without
// a gap, and only once per state (one state per list session). Returns the
// cards that qualified on this sample.
export function advanceImpressions(
	state: ImpressionState,
	visible: Array<{ id: string; position: number }>,
	nowMs: number,
	thresholdMs = 1000,
): Array<{ id: string; position: number }> {
	const present: Record<string, boolean> = {};
	const qualified: Array<{ id: string; position: number }> = [];
	for (const card of visible) {
		present[card.id] = true;
		if (state.logged[card.id]) continue;
		const since = state.since[card.id];
		if (since === undefined) {
			state.since[card.id] = nowMs;
		} else if (nowMs - since >= thresholdMs) {
			state.logged[card.id] = true;
			delete state.since[card.id];
			qualified.push(card);
		}
	}
	for (const id of Object.keys(state.since)) {
		if (!present[id]) delete state.since[id];
	}
	return qualified;
}

// At least half the card is inside the viewport; a card taller than the
// viewport counts once it fills half of the viewport.
export function isHalfVisible(top: number, bottom: number, viewportTop: number, viewportBottom: number): boolean {
	const height = bottom - top;
	const viewportHeight = viewportBottom - viewportTop;
	if (!(height > 0) || !(viewportHeight > 0)) return false;
	const overlap = Math.min(bottom, viewportBottom) - Math.max(top, viewportTop);
	return overlap >= Math.min(height, viewportHeight) / 2;
}

// The list name the reading log uses, matching the iOS app: smart views by
// their API value, feeds and folders by kind with their stream alongside.
export function readingLogView(
	view: { id: string; kind: string; streamId: string } | null | undefined,
	isSearching: boolean,
): { view: string; stream: string | null } | null {
	if (!view) return null;
	const stream = view.kind === 'feed' || view.kind === 'folder' ? view.streamId : null;
	if (isSearching) return { view: 'search', stream };
	if (view.kind === 'recommended') return { view: 'for-you', stream: null };
	if (stream !== null) return { view: view.kind, stream };
	return ['all', 'unread', 'today', 'last-7-days', 'recent', 'starred', 'saved'].includes(view.kind) ? { view: view.kind, stream: null } : null;
}

export function outboundLinkHost(href: unknown): string | null {
	if (typeof href !== 'string') return null;
	// A protocol-relative link (//example.com/x) leaves the app too.
	const link = href.trim().startsWith('//') ? 'https:' + href.trim() : href.trim();
	if (!/^https?:\/\//i.test(link)) return null;
	try {
		return new URL(link).hostname.toLowerCase() || null;
	} catch (_error) {
		return null;
	}
}

// Measures active reading time for the article the reader explicitly opened.
// The page drives it with a regular tick; time counts only while isReading,
// a stalled timer adds at most maximumStepMs, and counting stops once nothing
// has been scrolled, typed or clicked for idleLimitMs.
export function createReadingMeter(idleLimitMs = 120000, maximumStepMs = 2000) {
	let itemId: string | null = null;
	let lastTick = 0;
	let lastInteraction = 0;
	let unreportedMs = 0;
	let readMs = 0;
	let deepestScroll = 0;
	let reportedQuartile = 0;
	return {
		itemId: () => itemId,
		// Reading time counted since this article was opened.
		readSeconds: () => readMs / 1000,
		open(id: string, nowMs: number) {
			itemId = id;
			lastTick = nowMs;
			lastInteraction = nowMs;
			unreportedMs = 0;
			readMs = 0;
			deepestScroll = 0;
			reportedQuartile = 0;
		},
		close() {
			itemId = null;
			unreportedMs = 0;
		},
		interact(nowMs: number) {
			lastInteraction = nowMs;
		},
		// idleMs overrides the idle limit for this tick (a video needs a longer one).
		tick(nowMs: number, isReading: boolean, idleMs?: number) {
			const elapsed = nowMs - lastTick;
			lastTick = nowMs;
			if (itemId !== null && isReading && elapsed > 0 && nowMs - lastInteraction <= (idleMs ?? idleLimitMs)) {
				unreportedMs += Math.min(elapsed, maximumStepMs);
				readMs += Math.min(elapsed, maximumStepMs);
			}
		},
		// The depth to report when the reader reaches a new quarter of the article.
		scroll(depth: number): number | null {
			if (itemId === null || !(depth > 0)) return null;
			deepestScroll = Math.max(deepestScroll, Math.min(1, depth));
			const quartile = Math.floor(deepestScroll * 4);
			if (quartile <= reportedQuartile) return null;
			reportedQuartile = quartile;
			return deepestScroll;
		},
		// Unreported reading time, if it reaches minimumSeconds. Taking it resets it.
		take(minimumSeconds: number): { itemId: string; durationSeconds: number; scrollDepth: number | null } | null {
			const durationSeconds = Math.round(unreportedMs / 100) / 10;
			if (itemId === null || durationSeconds <= 0 || durationSeconds < minimumSeconds) return null;
			unreportedMs = 0;
			return { itemId, durationSeconds, scrollDepth: deepestScroll > 0 ? deepestScroll : null };
		},
	};
}

export function renderBrowserAppClientScript(): string {
	return `
function __name(target) { return target; }
${createLoggedOutSession.toString()}
${createSessionFromToken.toString()}
${normalizeBrowserTheme.toString()}
${applyUnauthorizedState.toString()}
${sortSubscriptionsByTitle.toString()}
${buildFeedViews.toString()}
${getLocalDayRangeBounds.toString()}
${isTimeWindowView.toString()}
${getViewDayBounds.toString()}
${buildFolderSections.toString()}
${buildFeedDaySections.toString()}
${kickerColorIndex.toString()}
${assignFolderColorIndices.toString()}
${buildFrontPagePages.toString()}
${frontPageDeck.toString()}
${isEditorialImage.toString()}
${filterItemIdsForLocalDay.toString()}
${limitInitialItemIds.toString()}
${createContentLoadPlan.toString()}
${safePreviewCodePoint.toString()}
${decodeArticlePreviewEntities.toString()}
${looksLikeHtmlPreview.toString()}
${stripArticlePreviewMarkup.toString()}
${cleanArticlePreviewText.toString()}
${createArticlePreview.toString()}
${countWordsInHtml.toString()}
${formatReadingLength.toString()}
${shouldReportWordCount.toString()}
${buildArticleListEntries.toString()}
${extractYouTubeVideoId.toString()}
${normalizeSavedFilters.toString()}
${savedLengthMinutes.toString()}
${articleLengthMinutes.toString()}
${matchesArticleTimeBox.toString()}
${formatArticleTimeBoxSummary.toString()}
${formatSavedAge.toString()}
${savedThumbnailUrl.toString()}
${savedSourceLabel.toString()}
${createYouTubeEmbedUrl.toString()}
${sanitizeArticleHtml.toString()}
${createArticleFrameDocument.toString()}
${selectArticleHeroImageUrl.toString()}
${normalizeBrowserItemId.toString()}
${formatArticleListTime.toString()}
${rootAppAddress.toString()}
${ensureRootServiceWorker.toString()}
${createScriptLoader.toString()}
${followInPageLink.toString()}
${linkedImageActsAsLink.toString()}
${advanceImpressions.toString()}
${isHalfVisible.toString()}
${readingLogView.toString()}
${outboundLinkHost.toString()}
${createReadingMeter.toString()}

window.__PIGEON_BROWSER_CLIENT__ = {
  AUTH_STORAGE_KEY: ${JSON.stringify(AUTH_STORAGE_KEY)},
  THEME_STORAGE_KEY: ${JSON.stringify(THEME_STORAGE_KEY)},
  INITIAL_ITEM_ID_LIMIT: ${INITIAL_ITEM_ID_LIMIT},
  CONTENT_CHUNK_SIZE: ${CONTENT_CHUNK_SIZE},
  PIGEON_CLIENT_ID: ${JSON.stringify(PIGEON_CLIENT_ID)},
  rootAppAddress,
  ensureRootServiceWorker,
  createScriptLoader,
  followInPageLink,
  linkedImageActsAsLink,
  createLoggedOutSession,
  createSessionFromToken,
  normalizeBrowserTheme,
  formatArticleListTime,
  applyUnauthorizedState,
  sortSubscriptionsByTitle,
  buildFeedViews,
  getLocalDayRangeBounds,
  isTimeWindowView,
  getViewDayBounds,
  buildFolderSections,
  buildFeedDaySections,
  kickerColorIndex,
  assignFolderColorIndices,
  buildFrontPagePages,
  frontPageDeck,
  isEditorialImage,
  filterItemIdsForLocalDay,
  limitInitialItemIds,
  createContentLoadPlan,
  buildArticleListEntries,
  countWordsInHtml,
  formatReadingLength,
  shouldReportWordCount,
  extractYouTubeVideoId,
  normalizeSavedFilters,
  savedLengthMinutes,
  articleLengthMinutes,
  matchesArticleTimeBox,
  formatArticleTimeBoxSummary,
  formatSavedAge,
  savedThumbnailUrl,
  savedSourceLabel,
  createYouTubeEmbedUrl,
  sanitizeArticleHtml,
  createArticleFrameDocument,
  selectArticleHeroImageUrl,
  normalizeBrowserItemId,
  advanceImpressions,
  isHalfVisible,
  readingLogView,
  outboundLinkHost,
  createReadingMeter,
};
`.trim();
}
