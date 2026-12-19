/**
 * Small, deterministic topic matching primitives used by recommendations.
 *
 * This intentionally uses token and phrase overlap instead of an embedding
 * service. It is cheap to run in a Worker and, because matches are made on
 * complete tokens, a topic such as "AI" does not match the word "paid".
 */

export const MAX_TOPIC_EXCERPT_CHARS = 2_000;
const MAX_TOPIC_FEATURES_PER_ARTICLE = 240;
const MAX_TOPIC_PROFILE_ENTRIES = 1_200;

const TOKEN_PATTERN = /[\p{L}\p{N}]+/gu;
// Start unquoted local parts at a boundary so a failed email match does not
// retry at every character of a long token without an @domain (quadratic work).
const EMAIL_TOKEN_PATTERN = /(?:"[^"\r\n]+"|(?<![\p{L}\p{N}.!#$%&'*+/=?^_`{|}~-])[\p{L}\p{N}.!#$%&'*+/=?^_`{|}~-]+)@[\p{L}\p{N}.-]+/gu;
const IRREGULAR_PLURAL_TOKENS = new Set(['alias', 'analysis', 'business', 'news', 'series', 'status']);

// These words are common in newsletter wrappers and article labels. They add
// little preference information and otherwise make unrelated stories look
// like they share a topic.
const STOP_WORDS = new Set([
	'a', 'about', 'after', 'again', 'against', 'all', 'also', 'am', 'an', 'and', 'any', 'are', 'as', 'at',
	'be', 'because', 'been', 'before', 'being', 'between', 'both', 'but', 'by', 'can', 'could', 'did', 'do',
	'does', 'doing', 'down', 'during', 'each', 'few', 'for', 'from', 'further', 'had', 'has', 'have', 'having',
	'he', 'her', 'here', 'hers', 'herself', 'him', 'himself', 'his', 'how', 'i', 'if', 'in', 'into', 'is', 'it',
	'its', 'itself', 'just', 'me', 'more', 'most', 'my', 'myself', 'no', 'nor', 'not', 'of', 'on', 'once', 'only',
	'or', 'other', 'our', 'ours', 'ourselves', 'out', 'over', 'own', 'same', 'she', 'should', 'so', 'some', 'such',
	'than', 'that', 'the', 'their', 'theirs', 'them', 'themselves', 'then', 'there', 'these', 'they', 'this',
	'those', 'through', 'to', 'too', 'under', 'until', 'up', 'very', 'was', 'we', 'were', 'what', 'when', 'where',
	'which', 'while', 'who', 'whom', 'why', 'will', 'with', 'would', 'you', 'your', 'yours', 'yourself', 'yourselves',
]);

const BOILERPLATE_WORDS = new Set([
	'advertisement', 'advertising', 'archive', 'click', 'continue', 'copyright', 'daily', 'digest', 'edition',
	'email', 'forward', 'issue', 'latest', 'link', 'newsletter', 'powered', 'read', 'reply', 'roundup', 'share',
	'sponsor', 'sponsored', 'subscribe', 'unsubscribe', 'update', 'updates', 'view', 'weekly', 'welcome',
	'article', 'body', 'content', 'detail', 'source', 'subject',
	'item', 'number', 'story', 'topic', 'saved', 'http', 'https', 'www', 'com', 'post',
	'best', 'guide', 'look', 'make', 'makes', 'need', 'new', 'now', 'people', 'today', 'time', 'use', 'used', 'using', 'way', 'ways', 'year', 'years',
]);

const SHORT_TOPIC_WORDS = new Set([
	'ai', 'ar', 'api', 'cpu', 'css', 'd1', 'gpu', 'ios', 'ipados', 'llm', 'mac', 'ml', 'rss', 'sql', 'tv', 'ui', 'ux',
	'vr', 'web', 'xcode',
]);

const ALIAS_GROUPS: readonly (readonly string[])[] = [
	['ai', 'artificial intelligence'],
	['ml', 'machine learning'],
	['llm', 'large language model'],
	['swiftui', 'swift ui'],
	['ios', 'iphone', 'ipados'],
];

// canonicalToken is pure and tokens repeat heavily across a ranking pool, so
// a bounded cache is exact. NFKC normalization made it the largest single cost
// of a For You ranking (about a fifth of the CPU for a 1,000-story pool).
const CANONICAL_TOKEN_CACHE = new Map<string, string>();
const MAX_CANONICAL_TOKEN_CACHE = 50_000;
const ALIAS_TO_CANONICAL = new Map<string, string>();
const ALIAS_TOKEN_FORMS: Array<{ tokens: string[]; canonical: string }> = [];
const QUERY_FORMS_CACHE = new Map<string, string[]>();
const MAX_QUERY_FORMS_CACHE = 64;
// Register every alias before canonicalizing any alias token: canonicalToken
// caches its answers, so a token seen before its own alias exists would keep
// the unaliased form.
for (const group of ALIAS_GROUPS) {
	for (const alias of group) ALIAS_TO_CANONICAL.set(alias, group[0]);
}
for (const group of ALIAS_GROUPS) {
	const canonical = group[0];
	for (const alias of group) {
		if (alias !== canonical) {
			ALIAS_TOKEN_FORMS.push({
				tokens: alias.match(TOKEN_PATTERN)?.map((token) => canonicalToken(token)) ?? [],
				canonical,
			});
		}
	}
}
ALIAS_TOKEN_FORMS.sort((left, right) => right.tokens.length - left.tokens.length);

export interface TopicArticleText {
	itemId?: string;
	title: string | null | undefined;
	text?: string | null;
}

export interface TopicMatch {
	key: string;
	label: string;
}

export interface TopicLearningEvent {
	itemId: string;
	eventType: string;
	readingWeight?: number;
	occurredAt: string;
	title: string | null;
	text: string | null;
}

export interface TopicProfileEntry {
	key: string;
	label: string;
	/** From deliberate signals: stars, saves, links, "more like this", "not interested". */
	weight: number;
	/** From skips, at most 0. Kept apart so scoreTopics can bound it per headline. */
	skipWeight: number;
}

export interface TopicProfile {
	entries: Map<string, TopicProfileEntry>;
	// Raw contributions are subtracted before caps, including for saturated topics.
	contributions?: Map<string, { skipOnly: boolean; features: Map<string, number> }>;
	evidenceCount: number;
}

export interface TopicScore {
	monitoredMatches: string[];
	learnedMatches: string[];
	learnedNegativeMatches: string[];
	monitoredBoost: number;
	learnedBoost: number;
	evidenceCount: number;
}

function canonicalToken(token: string): string {
	const cached = CANONICAL_TOKEN_CACHE.get(token);
	if (cached !== undefined) return cached;
	const canonical = uncachedCanonicalToken(token);
	// Evict the oldest entry (Map keeps insertion order) rather than clearing,
	// so a large ranking never loses the whole cache partway through.
	if (CANONICAL_TOKEN_CACHE.size >= MAX_CANONICAL_TOKEN_CACHE) {
		CANONICAL_TOKEN_CACHE.delete(CANONICAL_TOKEN_CACHE.keys().next().value!);
	}
	CANONICAL_TOKEN_CACHE.set(token, canonical);
	return canonical;
}

function uncachedCanonicalToken(token: string): string {
	let normalized = token.normalize('NFKC').toLowerCase();
	// Stop words like "this" and "does" must survive intact so isUsefulTopicToken can drop them.
	if (isStopOrBoilerplateWord(normalized) || IRREGULAR_PLURAL_TOKENS.has(normalized)) {
		return ALIAS_TO_CANONICAL.get(normalized) ?? normalized;
	}
	if (normalized.length >= 4 && normalized.endsWith('ies')) {
		normalized = `${normalized.slice(0, -3)}y`;
	} else if (
		normalized.length >= 4 && normalized.endsWith('s') && !normalized.endsWith('ss')
	) {
		normalized = normalized.slice(0, -1);
	}
	return ALIAS_TO_CANONICAL.get(normalized) ?? normalized;
}

function rawTokens(value: string): string[] {
	// Preserve this dotted acronym before tokenization would split it into
	// unrelated initials. Keep spaced sentence initials and hostnames separate.
	let normalized = value.normalize('NFKC').toLowerCase();
	// Both patterns need "a.i", and the email pattern is costly to run over a
	// whole excerpt, so skip them when the text cannot match.
	if (normalized.includes('a.i')) {
		if (normalized.includes('@')) {
			normalized = normalized.replace(EMAIL_TOKEN_PATTERN, (email) => email.replace(/a\.i\.?/g, 'a i'));
		}
		normalized = normalized.replace(/(?<![\p{L}\p{N}.@])a\.i\.?(?![\p{L}\p{N}@]|\.[\p{L}\p{N}@])/gu, 'ai');
	}
	return normalized.match(TOKEN_PATTERN) ?? [];
}

export function canonicalTokens(value: string): string[] {
	const raw = rawTokens(value);
	const canonical = raw.map(canonicalToken);
	const result: string[] = [];
	for (let index = 0; index < canonical.length; index += 1) {
		const alias = ALIAS_TOKEN_FORMS.find(({ tokens }) =>
			tokens.length <= canonical.length - index &&
			tokens.every((aliasToken, offset) => canonical[index + offset] === aliasToken),
		);
		if (alias) {
			result.push(alias.canonical);
			index += alias.tokens.length - 1;
			continue;
		}
		result.push(canonical[index]);
	}
	return result;
}

function topicFeaturesFromTokens(tokens: string[]): Set<string> {
	const features = new Set<string>();
	addNgramFeatures(tokens.filter(isUsefulTopicToken), features);
	return features;
}

function stripMarkup(value: string): string {
	const parts: string[] = [];
	let start = 0;
	while (start < value.length) {
		const opening = value.indexOf('<', start);
		if (opening < 0) break;
		const closing = value.indexOf('>', opening + 1);
		if (closing < 0) break;
		// Preserve the previous first-< through next-> behavior, including
		// nested opening markers, without retrying every unmatched <.
		parts.push(value.slice(start, opening), ' ');
		start = closing + 1;
	}
	parts.push(value.slice(start));
	return parts.join('')
		.replace(/&nbsp;|&#160;/gi, ' ')
		.replace(/&amp;/gi, '&')
		.replace(/&quot;|&#34;/gi, '"')
		.replace(/&#39;|&apos;/gi, "'")
		.replace(/\s+/g, ' ')
		.trim();
}

function articleText(article: TopicArticleText): string {
	const title = stripMarkup(String(article.title ?? '')).slice(0, 400);
	const text = stripMarkup(String(article.text ?? '')).slice(0, MAX_TOPIC_EXCERPT_CHARS);
	return `${title} ${text}`.trim();
}

// Keep the monitored-topic vocabulary independent of the learned filter.
function learningTokens(article: TopicArticleText): string[] {
	const text = articleText(article)
		.replace(EMAIL_TOKEN_PATTERN, ' ')
		.replace(/\b(?:https?:\/\/|www\.)\S+|(?<![\w.-])(?:[\w-]+\.)+(?:com|net|org|io|co|ai|dev|news)\b(?:[/?#]\S*)?/giu, ' ')
		.replace(/\b(?:utm_\w+|fbclid|gclid)=\S+/giu, ' ')
		.replace(/\b(?:(?:view|read) (?:this )?(?:post |email )?(?:on the web|in (?:your )?browser)|manage (?:your )?(?:email )?(?:preferences|subscription)|all rights reserved)\b/giu, ' ');
	return canonicalTokens(text);
}

export function isStopOrBoilerplateWord(token: string): boolean {
	return STOP_WORDS.has(token) || BOILERPLATE_WORDS.has(token);
}

function isUsefulTopicToken(token: string): boolean {
	return token.length >= 3 && !isStopOrBoilerplateWord(token) || SHORT_TOPIC_WORDS.has(token);
}

// Dates, time estimates and generic words often survive wrapper removal.
// Keep them inside specific phrases (e.g. 'day trading') but not on their own.
const GENERIC_TERMS = new Set(['one', 'two', 'three', 'four', 'five', 'first', 'day', 'week', 'month', 'minute',
	'hour', 'morning', 'evening', 'long', 'important', 'think', 'help', 'right', 'much', 'great', 'whether']);

function addNgramFeatures(tokens: string[], features: Set<string>): void {
	for (let index = 0; index < tokens.length; index += 1) {
		const token = tokens[index];
		if (!GENERIC_TERMS.has(token) && !/^\d+$/.test(token)) features.add(token);
		if (features.size >= MAX_TOPIC_FEATURES_PER_ARTICLE) return;
		if (index + 1 >= tokens.length) continue;
		const pair = `${token} ${tokens[index + 1]}`;
		features.add(pair);
		if (features.size >= MAX_TOPIC_FEATURES_PER_ARTICLE) return;
		if (index + 2 >= tokens.length) continue;
		features.add(`${pair} ${tokens[index + 2]}`);
		if (features.size >= MAX_TOPIC_FEATURES_PER_ARTICLE) return;
	}
}

/** Return all meaningful single-token and contiguous phrase features. */
export function extractTopicFeatures(article: TopicArticleText): Set<string> {
	return topicFeaturesFromTokens(learningTokens(article));
}

/** Return canonical tokens without stop-word filtering for user-entered matches. */
function queryTokens(topic: string): string[] {
	return canonicalTokens(topic);
}

function queryForms(topic: string): string[] {
	const cacheKey = topic.normalize('NFKC').trim().replace(/\s+/g, ' ').toLowerCase();
	const cached = QUERY_FORMS_CACHE.get(cacheKey);
	if (cached) return cached;
	const canonical = queryTokens(topic);
	if (canonical.length === 0) return [];
	const key = canonical.join(' ');
	const forms = new Set<string>([key]);
	for (const group of ALIAS_GROUPS) {
		const canonicalAlias = group[0];
		const groupKeys = new Set(group.flatMap((alias) => queryTokens(alias).join(' ')));
		if (groupKeys.has(key) || key === canonicalAlias) {
			for (const alias of group) forms.add(queryTokens(alias).join(' '));
		}
	}
	const result = [...forms].filter(Boolean);
	if (QUERY_FORMS_CACHE.size >= MAX_QUERY_FORMS_CACHE) {
		const oldest = QUERY_FORMS_CACHE.keys().next().value as string | undefined;
		if (oldest) QUERY_FORMS_CACHE.delete(oldest);
	}
	QUERY_FORMS_CACHE.set(cacheKey, result);
	return result;
}

function containsTokenSequence(tokens: string[], query: string[]): boolean {
	if (query.length === 0 || query.length > tokens.length) return false;
	for (let start = 0; start <= tokens.length - query.length; start += 1) {
		if (query.every((token, offset) => tokens[start + offset] === token)) return true;
	}
	return false;
}

function matchMonitoredTopicsFromTokens(tokens: string[], monitoredTopics: string[]): TopicMatch[] {
	const matches: TopicMatch[] = [];
	for (const topic of monitoredTopics) {
		const forms = queryForms(topic);
		if (forms.some((form) => containsTokenSequence(tokens, form.split(' ')))) {
			matches.push({ key: forms[0] ?? topic.toLowerCase(), label: topic });
		}
	}
	return matches;
}

/** Match user-entered topics against complete tokens and aliases. */
export function matchMonitoredTopics(article: TopicArticleText, monitoredTopics: string[]): TopicMatch[] {
	if (monitoredTopics.length === 0) return [];
	return matchMonitoredTopicsFromTokens(canonicalTokens(articleText(article)), monitoredTopics);
}

function topicLabel(key: string): string {
	return key
		.split(' ')
		.map((token) => token.length <= 3 ? token.toUpperCase() : token)
		.join(' ');
}

function eventWeight(eventType: string): number {
	switch (eventType) {
		case 'more_like_this': return 9;
		case 'star': return 8;
		case 'outbound_link': return 4;
		case 'save': return 8;
		case 'active_reading': return 2;
		case 'skip': return SKIP_WEIGHT;
		case 'less_like_this': return -6;
		case 'not_interested': return -10;
		case 'unstar': return -3;
		default: return 0;
	}
}

function ageDecay(occurredAt: string, now: string): number {
	const occurredMillis = Date.parse(occurredAt);
	const nowMillis = Date.parse(now);
	if (!Number.isFinite(occurredMillis) || !Number.isFinite(nowMillis)) return 0.25;
	const ageDays = Math.max(0, (nowMillis - occurredMillis) / 86_400_000);
	return Math.exp(-ageDays / 45);
}

function clamp(value: number, minimum: number, maximum: number): number {
	return Math.min(Math.max(value, minimum), maximum);
}

/** A skip is a headline seen and passed over: a mild negative. */
const SKIP_WEIGHT = -1;
/**
 * Skips are many and weak, so they are capped per topic and per headline. On
 * a headline, deliberate positive weight (stars, saves, "more like this")
 * shields it from skips in proportion: half of the penalty is gone at +1 and
 * all of it at +2, so a starred topic stays positive while a faint leftover
 * match barely changes the penalty.
 */
const MAX_SKIP_FEATURE_PENALTY = 3;
const MAX_SKIP_HEADLINE_PENALTY = 6;
const SKIP_SHIELD_WEIGHT = 2;
/** Skip-only topics get their own budget so they never evict deliberate ones. */
const MAX_SKIP_PROFILE_ENTRIES = 600;

/**
 * Build a topic profile from item-level events. Events for one item/type are
 * counted once, then the total item contribution is capped so a noisy sender
 * or repeated heartbeats cannot overwhelm the profile. An item known only from
 * skips teaches its headline alone: the body was never seen.
 */
export function buildTopicProfile(events: TopicLearningEvent[], now: string): TopicProfile {
	const byItem = new Map<string, Map<string, TopicLearningEvent>>();
	for (const event of events) {
		if (eventWeight(event.eventType) === 0 || !event.itemId) continue;
		const itemEvents = byItem.get(event.itemId) ?? new Map<string, TopicLearningEvent>();
		if (!itemEvents.has(event.eventType)) itemEvents.set(event.eventType, event);
		byItem.set(event.itemId, itemEvents);
	}

	const itemContributions: Array<{ itemId: string; features: Map<string, number>; weight: number; skipOnly: boolean }> = [];
	for (const itemEvents of byItem.values()) {
		const first = itemEvents.values().next().value as TopicLearningEvent | undefined;
		if (!first) continue;
		const skipOnly = [...itemEvents.keys()].every((eventType) => eventType === 'skip');
		const headlineFeatures = extractTopicFeatures({ title: first.title });
		const bodyFeatures = skipOnly ? new Set<string>() : extractTopicFeatures({ title: null, text: first.text });
		const features = new Map<string, number>();
		for (const feature of headlineFeatures) features.set(feature, 2.5);
		for (const feature of bodyFeatures) {
			features.set(feature, Math.max(features.get(feature) ?? 0, 0.35));
		}
		if (features.size === 0) continue;
		let itemWeight = 0;
		for (const event of itemEvents.values()) {
			const weight = event.readingWeight ?? eventWeight(event.eventType);
			itemWeight += weight * ageDecay(event.occurredAt, now);
		}
		itemWeight = clamp(itemWeight, -12, 12);
		if (itemWeight === 0) continue;
		itemContributions.push({ itemId: first.itemId, features, weight: itemWeight, skipOnly });
	}

	const deliberate = new Map<string, number>();
	const skipped = new Map<string, number>();
	const labels = new Map<string, string>();
	for (const contribution of itemContributions) {
		const featureWeightTotal = [...contribution.features.values()].reduce((total, weight) => total + weight, 0);
		const normalization = Math.sqrt(Math.max(featureWeightTotal, 1));
		const totals = contribution.skipOnly ? skipped : deliberate;
		for (const [feature, featureWeight] of contribution.features) {
			const isPhrase = feature.includes(' ');
			const perFeatureWeight = contribution.weight * featureWeight * (isPhrase ? 1.25 : 1) / normalization;
			contribution.features.set(feature, perFeatureWeight);
			totals.set(feature, (totals.get(feature) ?? 0) + perFeatureWeight);
			if (!labels.has(feature)) labels.set(feature, topicLabel(feature));
		}
	}

	const entries = new Map<string, TopicProfileEntry>();
	for (const [feature, label] of labels) {
		const weight = deliberate.get(feature) ?? 0;
		const skipWeight = skipped.get(feature) ?? 0;
		if (weight !== 0 || skipWeight !== 0) entries.set(feature, { key: feature, label, weight, skipWeight });
	}

	const strongest = (budget: number, weightOf: (entry: TopicProfileEntry) => number, keep: (entry: TopicProfileEntry) => boolean) =>
		[...entries.entries()]
			.filter(([, entry]) => keep(entry))
			.sort((left, right) => Math.abs(weightOf(right[1])) - Math.abs(weightOf(left[1])) || left[0].localeCompare(right[0]))
			.slice(0, budget);
	const boundedEntries = new Map([
		...strongest(MAX_TOPIC_PROFILE_ENTRIES, (entry) => entry.weight, (entry) => entry.weight !== 0),
		...strongest(MAX_SKIP_PROFILE_ENTRIES, (entry) => entry.skipWeight, (entry) => entry.weight === 0),
	]);
	const contributions: TopicProfile['contributions'] = new Map();
	for (const { itemId, features, skipOnly } of itemContributions) {
		for (const key of features.keys()) if (!boundedEntries.has(key)) features.delete(key);
		if (features.size) contributions.set(itemId, { features, skipOnly });
	}
	return {
		entries: boundedEntries,
		contributions,
		// Skips say what to show less of, not what the reader likes.
		evidenceCount: Math.min(itemContributions.filter((contribution) => !contribution.skipOnly).length, 24),
	};
}

function strongestLabels(matches: TopicProfileEntry[]): string[] {
	return [...new Set(matches.sort((a, b) => Math.abs(b.weight) - Math.abs(a.weight)).map(entry => entry.label))].slice(0, 4);
}

export function scoreTopics(article: TopicArticleText, monitoredTopics: string[], profile: TopicProfile): TopicScore {
	return scoreTopicPool([article], monitoredTopics, profile)[0];
}

/** Count document frequency only for features that can actually affect this ranking. */
export function scoreTopicPool(articles: TopicArticleText[], monitoredTopics: string[], profile: TopicProfile): TopicScore[] {
	const counts = new Map<string, number>();
	const matches = articles.map(article => {
		if (!profile.entries.size) return [];
		const keys = [...extractTopicFeatures(article)].filter(key => profile.entries.has(key));
		for (const key of keys) counts.set(key, (counts.get(key) ?? 0) + 1);
		return keys;
	});
	return articles.map((article, index) => {
		const monitoredMatches = matchMonitoredTopics(article, monitoredTopics);
		const own = article.itemId ? profile.contributions?.get(article.itemId) : undefined;
		const learnedMatches: TopicProfileEntry[] = [];
		const learnedNegativeMatches: TopicProfileEntry[] = [];
		let deliberateBoost = 0;
		let skipPenalty = 0;
		for (const feature of matches[index]) {
			const entry = profile.entries.get(feature);
			if (!entry) continue;
			const contribution = own?.features.get(feature) ?? 0;
			// Small pools give unreliable frequencies. Above 10% prevalence taper
			// to one tenth strength for a term shared by the entire pool.
			const discount = articles.length < 100 ? 1 : Math.min(1, articles.length / (10 * counts.get(feature)!));
			const weight = clamp(entry.weight - (own?.skipOnly ? 0 : contribution), -18, 18) * discount;
			const skipped = entry.skipWeight - (own?.skipOnly ? contribution : 0);
			// Only deliberate feedback is described back: skips were never a judgement.
			if (weight >= 0.5) {
				learnedMatches.push({ ...entry, weight });
			} else if (weight <= -0.5) {
				learnedNegativeMatches.push({ ...entry, weight });
			}
			deliberateBoost += weight;
			skipPenalty += clamp(skipped, -MAX_SKIP_FEATURE_PENALTY, 0) * discount;
		}
		const shield = clamp(deliberateBoost / SKIP_SHIELD_WEIGHT, 0, 1);
		const learnedBoost = deliberateBoost + Math.max(skipPenalty, -MAX_SKIP_HEADLINE_PENALTY) * (1 - shield);

		return {
			monitoredMatches: monitoredMatches.map((match) => match.label),
			learnedMatches: strongestLabels(learnedMatches),
			learnedNegativeMatches: strongestLabels(learnedNegativeMatches),
			monitoredBoost: monitoredMatches.length > 0 ? Math.min(45, 40 + (monitoredMatches.length - 1) * 5) : 0,
			learnedBoost: clamp(learnedBoost, -32, 40),
			evidenceCount: Math.max(0, profile.evidenceCount - (own && !own.skipOnly ? 1 : 0)),
		};
	});
}
