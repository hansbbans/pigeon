import { extractTopicFeatures, type TopicLearningEvent, type TopicArticleText } from './topic-matching';

export interface Discovery {
	coverage?: { id: string; source: string; url: string | null }[];
	exploring?: boolean;
	section?: string;
}

export type StoryKind = 'flash' | 'news' | 'analysis' | 'research' | 'evergreen' | 'ordinary';
export function storyKind(title: string, words: number | null): StoryKind {
	if (/\b(?:research paper|systematic review|long read|longform|meta-analysis|literature review)\b/i.test(title)) return 'research';
	if (/\b(?:analysis|explained|commentary|opinion|deep dive|what .{1,60} means|why)\b/i.test(title)) return 'analysis';
	if (/\b(?:how to|tutorial|handbook|guide to|reference manual|step.by.step)\b/i.test(title)) return 'evergreen';
	if (/\b(?:breaking|live updates?|final score|match result|scoreboard|just in|live blog)\b/i.test(title)) return 'flash';
	if (/\b(?:announces?|unveils?|launches|daily news|morning brief|news roundup|today.s headlines)\b/i.test(title)) return 'news';
	return (words ?? 0) >= 2000 ? 'analysis' : 'ordinary';
}

// The default retains the previous seven-day exponential time constant.
export const halfLifeDays: Record<StoryKind, number> = {
	flash: 0.75, news: 2.5, analysis: 14, research: 60, evergreen: 180, ordinary: 7 * Math.LN2,
};

export function digestSections(text: string): TopicArticleText[] {
	const parts = text.split(/(?:\n[ \t]*\n+|(?:^|\n)[ \t]*(?:#{1,4}|[-•*]|\d{1,2}[.)])[ \t]+)/)
		.map(part => part.trim()).filter(part => part.length > 8 && !/^(?:advertisement|sponsored|unsubscribe|view in browser|archive|edition)\b/i.test(part));
	if (parts.length < 2) return [];
	return parts.slice(0, 12).map(part => {
		const title = part.split(/\n|[.!?] /, 1)[0].slice(0, 96).trim();
		return { title, text: part.slice(title.length, title.length + 600) };
	});
}

// Sparse distributional vectors. A dimension describes a shared context, not
// a word match. Anchors give sparse libraries a starting vocabulary. Repeated
// headline neighbors in the current pool add new dimensions without sending
// newsletter text to an external model or storing a second reading history.
const concepts: Record<string, string> = {
	'semiconductors': 'semiconductor silicon chip chipset processor tsmc arm cpu gpu lithography foundry asml',
	'machine learning': 'ai llm inference transformer embedding openai anthropic gemini chatbot',
	'strength training': 'barbell hypertrophy squat deadlift benchpress powerlifting weightlifting dumbbell',
	'software development': 'programming compiler debugger swiftui xcode typescript javascript rustlang kotlin',
	'personal finance': 'investing etf index bond equity portfolio dividend retirement',
	'housing': 'housing mortgage homeowner realtor homebuyer rent landlord',
	'astronomy': 'galaxy telescope astronomy cosmology exoplanet astrophysics nebula',
	'cycling': 'bicycle cycling cyclist bike peloton',
	'football': 'nfl football quarterback touchdown linebacker',
	'basketball': 'nba basketball hoop dunk playoff',
};
type Vector = Map<string, number>;
function terms(title: string | null | undefined): string[] {
	return [...extractTopicFeatures({ title })].filter(key => !key.includes(' ')).slice(0, 12);
}

function contexts(headlines: string[][]) {
	const counts = new Map<string, number>();
	const adjacent = new Map<string, Map<string, number>>();
	for (const words of headlines) for (const word of words) {
		counts.set(word, (counts.get(word) ?? 0) + 1);
		const neighbors = adjacent.get(word) ?? new Map<string, number>();
		for (const other of words) if (word !== other) neighbors.set(other, (neighbors.get(other) ?? 0) + 1);
		adjacent.set(word, neighbors);
	}
	const vocabulary = new Map<string, Vector>();
	for (const [name, list] of Object.entries(concepts)) {
		for (const term of list.split(' ')) vocabulary.set(term, new Map([[name, 2]]));
	}
	for (const [word, neighbors] of adjacent) {
		const vector = vocabulary.get(word) ?? new Map<string, number>();
		for (const [other, count] of neighbors) {
			const frequency = counts.get(other)!;
			if (count < 2 || frequency > Math.max(6, headlines.length / 10)) continue;
			vector.set(other, count / Math.sqrt(frequency * counts.get(word)!));
		}
		if (vector.size) vocabulary.set(word, vector);
	}
	return (words: string[]) => {
		const vector: Vector = new Map();
		for (const word of words) for (const [key, weight] of vocabulary.get(word) ?? []) {
			vector.set(key, (vector.get(key) ?? 0) + weight);
		}
		const norm = Math.sqrt([...vector.values()].reduce((sum, v) => sum + v * v, 0));
		for (const [key, weight] of vector) vector.set(key, weight / norm);
		return vector;
	};
}

export function semanticInterests(articles: TopicArticleText[], history: TopicLearningEvent[], now: string) {
	const inputs = history.filter(e => e.eventType !== 'skip' && e.eventType !== 'unstar' && e.title);
	// Repeated feedback and syndicated copies are not independent evidence
	// for a word association. Tokenize a given headline only once per pool.
	const headlines = new Map([...articles, ...inputs].map(a => [a.title, [] as string[]]));
	for (const title of headlines.keys()) headlines.set(title, terms(title));
	const embed = contexts([...headlines.values()]);
	// Keep interests separate. A long trail of similar reads gets one vote
	// (the strongest neighbor), not a sum that crowds out a smaller interest.
	const interests = inputs.map(e => {
		const strength = e.eventType === 'active_reading' ? (e.readingWeight ?? 1) / 5 : e.eventType === 'outbound_link' || e.eventType === 'less_like_this' ? 0.6 : 1;
		const decay = Math.exp(-Math.max(0, Date.parse(now) - Date.parse(e.occurredAt)) / (45 * 86_400_000));
		return { id: e.itemId, negative: e.eventType === 'not_interested' || e.eventType === 'less_like_this',
			vector: embed(headlines.get(e.title)!), weight: strength * decay };
	}).filter(i => i.vector.size && i.weight >= 0.05).sort((a, b) => b.weight - a.weight).slice(0, 100);
	return (article: TopicArticleText) => {
		const vector = embed(headlines.get(article.title) ?? terms(article.title));
		let positive = 0, negative = 0, label = '';
		if (vector.size) for (const interest of interests) {
			if (interest.id === article.itemId) continue;
			let dot = 0, peak = 0, reason = '', shared = 0;
			for (const [key, weight] of vector) {
				const contribution = weight * (interest.vector.get(key) ?? 0);
				if (!contribution) continue;
				dot += contribution;
				shared++;
				if (contribution > peak) { peak = contribution; reason = key; }
			}
			if (dot < 0.55 || (shared < 2 && !Object.hasOwn(concepts, reason))) continue;
			const affinity = dot * interest.weight;
			if (interest.negative) negative = Math.max(negative, affinity);
			else if (affinity > positive) { positive = affinity; label = reason; }
		}
		return { boost: Math.round(12 * positive - 15 * negative), label };
	};
}

export function storyURL(raw: string | null): string | null {
	if (!raw || raw.length > 2048) return null;
	try {
		const url = new URL(raw);
		if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password) return null;
		url.hostname = url.hostname.replace(/^www\./, '');
		if (/^(?:news\.google\.com|t\.co|bit\.ly|l\.facebook\.com|lnkd\.in)$/.test(url.hostname)
			|| /^\/(?:redirect|out|click|track)(?:\/|$)/i.test(url.pathname)) return null;
		url.hash = '';
		for (const key of [...url.searchParams.keys()]) if (/^(utm_|fbclid$|gclid$|mc_[ce]id$)/i.test(key)) url.searchParams.delete(key);
		url.searchParams.sort();
		if (url.pathname === '/' && !url.search) return null;
		return url.host + url.pathname.replace(/\/$/, '') + url.search;
	} catch { return null; }
}

interface Pick {
	id: string; title: string; originalURL: string | null; source: string; receivedAt: string;
	score: number; explanation: string; discovery?: Discovery; isStarred: boolean;
}

export function groupCoverage<T extends Pick>(sorted: T[]): T[] {
	const leaders: T[] = [];
	const byURL = new Map<string, T>();
	const byTerm = new Map<string, number[]>();
	const tokens: Set<string>[] = [];
	const hasIdentityQuery = new Set<number>();
	for (const item of sorted) {
		const url = storyURL(item.originalURL);
		let lead = url ? byURL.get(url) : undefined;
		const words = new Set(terms(item.title));
		const overlaps = new Map<number, number>();
		if (!lead && !url?.includes('?') && words.size >= 5 && !/\b(?:roundup|digest|briefing|episode|issue)\b/i.test(item.title)) {
			for (const word of words) for (const index of byTerm.get(word) ?? []) {
				const other = leaders[index];
				if (hasIdentityQuery.has(index) || other.source === item.source || Math.abs(Date.parse(item.receivedAt) - Date.parse(other.receivedAt)) > 3 * 86_400_000) continue;
				const overlap = (overlaps.get(index) ?? 0) + 1;
				overlaps.set(index, overlap);
				if (overlap >= 5 && overlap / (words.size + tokens[index].size - overlap) >= 0.8
					&& item.title.match(/\d+/g)?.join() === other.title.match(/\d+/g)?.join()) lead = other;
			}
		}
		if (lead) {
			if (url) byURL.set(url, lead);
			const coverage = (lead.discovery ??= {}).coverage ??= [];
			if (coverage.length < 4) coverage.push({ id: item.id, source: item.source.slice(0, 120), url: url ? item.originalURL : null });
			continue;
		}
		if (url) byURL.set(url, item);
		for (const word of words) {
			if (words.size < 5) continue;
			const indexes = byTerm.get(word) ?? [];
			indexes.push(leaders.length);
			byTerm.set(word, indexes);
		}
		if (url?.includes('?')) hasIdentityQuery.add(leaders.length);
		tokens.push(words);
		leaders.push(item);
	}
	return leaders;
}

// A substantial story close to the cutoff can earn six points in a discovery
// slot. Never create a list from cold-start picks or displace a top-four pick.
export function placeDiscovery<T extends Pick>(stories: T[], eligible: Set<string>, now: string, reserve: T[] = []): T[] {
	const day = now.slice(0, 10);
	const key = (id: string) => {
		let hash = 2166136261;
		for (const char of id + day) hash = Math.imul(hash ^ char.charCodeAt(0), 16777619);
		return hash >>> 0;
	};
	const candidates = [...stories, ...reserve].filter(s => eligible.has(s.id)).sort((a, b) => key(a.id) - key(b.id));
	const used = new Set<string>();
	for (let position = 4; position + 5 <= stories.length; position += 10) {
		const pick = candidates.find(s => {
			if (used.has(s.id)) return false;
			const index = stories.indexOf(s);
			return index < 0 || (index >= position && position + 5 < stories.length);
		});
		if (!pick) break;
		used.add(pick.id);
		const from = stories.indexOf(pick);
		if (from >= 0) stories.splice(from, 1);
		else pick.score += 6;
		stories.splice(position, 0, pick);
		pick.discovery = { ...pick.discovery, exploring: true };
		pick.explanation = 'Outside your usual topics. A substantial read from your subscriptions.';
	}
	return stories;
}
