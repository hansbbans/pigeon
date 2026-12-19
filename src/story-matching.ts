import { htmlToBoundedText } from './preview-text';
import { canonicalTokens, extractTopicFeatures, isStopOrBoilerplateWord, MAX_TOPIC_EXCERPT_CHARS } from './topic-matching';

const wrapper = /\b(?:unsubscribe|subscribe|newsletter|view (?:this )?in (?:your )?browser|manage preferences|sponsored by|what do you think|tell us what|forward to a friend|read more|click here|was this helpful)\b/i;
const generic = /^(?:the|and|newsletter|daily|weekly|subscribe|unsubscribe|update[s]?|digest|edition|announce[sd]?|launch(?:es|ed)?|release[sd]?|unveils?|report[sd]?|says?|news|breaking|exclusive|available|officially|plans?|coming|next|big|company|expected|could|may|might|browser|tests?|reveals?|recap|analysis|opinion|still|gets?|learn|things?|find|know|take|tells?|sues?|challenges?)$/i;

export function cleanExcerpt(raw: string): string {
	return (htmlToBoundedText(raw) ?? '').slice(0, MAX_TOPIC_EXCERPT_CHARS);
}

export function storyTokens(text: string): string[] {
	return canonicalTokens(text.replace(/['’]s\b/gi, ''));
}

// Keep display spelling. Build phrases only across adjacent words, never
// stitching together distant entities after stop-word removal.
export function extractStoryKeywords(title: string, excerpt: string): string[] {
	const scores = new Map<string, { label: string; score: number }>();
	function add(label: string, score: number) {
		if (label.length < 2 || label.length > 60) return;
		const key = storyTokens(label).join(' ');
		const previous = scores.get(key);
		if (!previous || score > previous.score) scores.set(key, { label, score });
	}
	function collect(text: string, headline: boolean) {
		const words = text.replace(/['’]s\b/gi, '').replace(/https?:\/\/\S+/gi, ' ').match(/[\p{L}\p{N}]+|[.!?,:;]/gu) ?? [];
		// A proper name can contain words the topic learner drops on their own.
		const base = headline ? 10 : 0;
		for (const match of text.matchAll(/\b[A-Z][a-z]+(?: [A-Z][a-z]+){1,2}\b/g)) {
			const name = match[0];
			if (!name.split(' ').some(word => generic.test(word)) && extractTopicFeatures({ title: name }).size) {
				add(name, base + 10);
			}
		}
		let previous = '';
		for (const word of words) {
			const named = /[A-Z].*[A-Z]|[a-z][A-Z]|\p{L}\d/u.test(word) && !isStopOrBoilerplateWord(word.toLowerCase());
			const version = previous && /^(?:\d{1,4}|[A-Z])$/.test(word);
			if (generic.test(word) || (!named && !version && !extractTopicFeatures({ title: word }).size)) {
				previous = '';
				continue;
			}
			if (previous) {
				const proper = /^[A-Z]/.test(previous) && /^[A-Z0-9]/.test(word);
				add(previous + ' ' + word, base + (proper ? 9 : 4));
			}
			if (!version) add(word, base + (named ? 7 : /^[A-Z]/.test(word) ? 5 : 1));
			previous = word;
		}
	}
	collect(title.slice(0, 400), true);
	const lead = excerpt.split(/(?<=[.!?])\s+/).filter(sentence => !wrapper.test(sentence)).slice(0, 3);
	for (const sentence of lead) collect(sentence.slice(0, 400), false);
	return [...scores.values()].sort((a, b) => b.score - a.score).slice(0, 6).map(entry => entry.label);
}

export function compileStory(keywords: string[]) {
	return [...new Set(keywords.map(term => storyTokens(term).join(' ')).filter(Boolean))];
}

// Surround canonical text with spaces for whole tokens. Keeping fields
// separate prevents a phrase spanning the headline/body boundary.
export function articleMatcher(title: string, excerpt: string) {
	const headline = ' ' + storyTokens(title).join(' ') + ' ';
	const body = ' ' + storyTokens(excerpt).join(' ') + ' ';
	return (terms: string[]) => {
		let matches = 0;
		for (const term of terms) {
			const needle = ' ' + term + ' ';
			const start = body.indexOf(needle);
			if (terms.length === 1) {
				return headline.includes(needle) || (start >= 0 && body.includes(needle, start + needle.length - 1));
			}
			if ((start >= 0 || headline.includes(needle)) && (term.includes(' ') || ++matches >= 2)) return true;
		}
		return false;
	};
}

const release = /\b(?:launches|launched|released|now available|ships|shipped|unveils|unveiled|rolls out|rolled out|general availability|officially announced|goes live)\b/i;
const perspective = /\b(?:disagrees?|critics?|argues?|opinion|analysis|counter|skeptical|however|why|debate|pushback)\b/i;
const pending = /\?$|\b(?:remains unclear|still unknown|yet to confirm|expected in|unresolved|open question)\b/i;

export function analyzeArticle(title: string, excerpt: string) {
	const sentences = excerpt.split(/(?<=[.!?])\s+/).filter(s => s && !wrapper.test(s));
	const content = [title, ...sentences];
	const questions = content.filter(s => s.length <= 280 && pending.test(s) && !wrapper.test(s));
	const evidence = content.map(text => ({
		text, words: [...extractTopicFeatures({ title: text })].filter(term => !term.includes(' ')),
	}));
	return { questions, evidence };
}

export function classifyArticle(article: ReturnType<typeof analyzeArticle>, seen: Set<string>, first: boolean) {
	let keyExcerpt: string | null = null;
	let best = -1;
	let novel = false;
	let launch = false;
	let opinion = false;
	for (const [index, { text, words }] of article.evidence.entries()) {
		const fresh = words.filter(word => !seen.has(word)).length;
		const novelty = fresh / Math.max(1, words.length);
		if (index && text.length >= 40 && text.length <= 280 && words.length && novelty > best) {
			keyExcerpt = text;
			best = novelty;
		}
		// One new label on a syndicated headline is not a substantive change.
		if (fresh >= 2 && novelty >= 0.35) novel = true;
		// Syndicated copies of an announcement should not trigger a second update.
		const isLaunch = release.test(text) && !/\?|\b(?:rumou?red|expected|could|might|not yet|will soon)\b/i.test(text);
		if (isLaunch || perspective.test(text)) {
			const key = 'claim:' + text.toLowerCase();
			if (!seen.has(key)) {
				if (isLaunch) launch = true;
				else opinion = true;
				seen.add(key);
			}
		}
	}
	for (const { words } of article.evidence) for (const word of words) seen.add(word);
	const milestoneKind = first ? 'origin' : launch ? 'release' : opinion ? 'perspective' : novel ? 'development' : 'recap';
	return { milestoneKind, keyExcerpt, isRelease: launch };
}
