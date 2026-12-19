import { decodeHtmlTextEntities } from './preview-text';

export const MAX_LINK_HTML = 150_000;

interface OutboundUrl {
	canonicalUrl: string;
	rawUrl: string;
	domain: string;
}

export interface ExtractedLink extends OutboundUrl {
	anchorText: string | null;
	contextSnippet: string | null;
	isSponsored: boolean;
}

const tracking = new Set([
	'fbclid', 'gclid', 'mc_cid', 'mc_eid', 'ref', 'ref_src', 'ref_url', 'source', 'si', 's', 'igshid',
	'mkt_tok', 'oly_enc_id', 'oly_anon_id', 'vero_id', 'trk', 'ck_subscriber_id', 'campaign_id', 'email_id',
]);
const shortener = /(?:^|\.)(?:bit\.ly|t\.co|lnkd\.in|tinyurl\.com|ow\.ly|buff\.ly|rb\.gy|is\.gd|goo\.gl|shorturl\.at|rebrand\.ly|snip\.ly|dlvr\.it|ift\.tt|trib\.al|cutt\.ly|tiny\.cc|bitly\.com)$/;
const redirectService = /(?:^|\.)(?:l\.facebook\.com|news\.google\.com|mandrillapp\.com|list-manage\.com|sendgrid\.net|mailchi\.mp|convertkit-mail[\w-]*\.com)$/;
const redirectPath = /\/(?:redirect|out|click|track|unsubscribe|preferences|manage-subscription|opt-out|privacy(?:-policy)?|terms(?:-of-service)?|login|signup|share)(?:\/|$)/i;
const socialHome = /(?:^|\.)(?:twitter\.com|x\.com|facebook\.com|linkedin\.com|instagram\.com|tiktok\.com|youtube\.com|youtu\.be|substack\.com|beehiiv\.com|medium\.com|convertkit\.com|mailchimp\.com|threads\.net|bsky\.app)$/;

export function canonicalizeOutboundUrl(rawUrl: string): OutboundUrl | null {
	if (rawUrl.length > 2048) return null;
	let url: URL;
	try { url = new URL(rawUrl); } catch { return null; }
	if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password) return null;
	url.hostname = url.hostname.replace(/^www\./, '').replace(/\.$/, '');
	const domain = url.hostname;
	if (shortener.test(domain) || redirectService.test(domain) || /^(?:click|links|email|track|r\.mail)\./.test(domain)) return null;
	if (redirectPath.test(url.pathname)
		|| /(?:^|\.)(?:(?:twitter|x)\.com\/intent|facebook\.com\/sharer(?:\.php)?|linkedin\.com\/sharing|substack\.com\/subscribe|beehiiv\.com\/ss\/c)(?:\/|$)/i.test(domain + url.pathname)) return null;
	url.hash = '';
	for (const key of new Set(url.searchParams.keys())) {
		const name = key.toLowerCase();
		if (name.startsWith('utm_') || tracking.has(name)) url.searchParams.delete(key);
	}
	url.searchParams.sort();
	url.pathname = url.pathname.replace(/\/+$/, '') || '/';
	// A product's homepage can be an editorial recommendation in its own right.
	if (url.pathname === '/' && !url.search && socialHome.test(domain)) return null;
	return url.href.length <= 2048 ? { canonicalUrl: url.href, rawUrl, domain } : null;
}

const navigation = /\b(?:view (?:this (?:email|post) )?in (?:your )?browser|unsubscribe|manage (?:your )?(?:preferences|subscription)|read (?:this )?online|share this (?:post|article|email)|subscribe|forward to a friend|advertise with us|leave a comment|reply)\b/i;
const promotion = /\b(?:sponsored|brought to you by|in partnership with|paid partner(?:ship)?|our sponsor|(?:promo|discount|use) code|advertisement|presented by|together with|affiliate)\b|\bad:/i;

function isSponsorLabel(text: string): boolean {
	if (text.length > 80 || /\b(?:is|are|was|were|will|can|should|prohibited|banned|never|not|don['’]t)\b/i.test(text)) return false;
	// A company suffix can end a label with a period without ending a sentence.
	const label = text.replace(/ *[:–—-]$/, '').replace(/\b(inc|co|ltd)\.$/i, '$1');
	if (/[!?]|\.(?: |$)/.test(label)) return false;
	return /^(?:sponsored|advertisement|our sponsor|paid partner(?:ship)?|brought to you by|together with|in partnership with|presented by)(?:[ :–—-].*)?$/i.test(label)
		|| /^ad(?: *[:–—-].*)?$/i.test(label);
}

function hasSponsorAttribute(attributes: string): boolean {
	for (const match of attributes.matchAll(/(?:^|\s)([^\s=]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+)))?/g)) {
		const name = match[1].toLowerCase();
		const value = (match[2] ?? match[3] ?? match[4] ?? '').trim().toLowerCase();
		if (name === 'rel' && value.split(/\s+/).includes('sponsored')) return true;
		if (name === 'data-sponsored' && value !== 'false' && value !== '0') return true;
	}
	return false;
}

function clean(text: string): string {
	return decodeHtmlTextEntities(text).replace(/\s+/g, ' ').trim();
}

function host(value?: string | null): string | undefined {
	if (!value) return;
	try { return new URL(value).hostname.replace(/^www\./, ''); } catch { return; }
}

export function extractArticleLinks(input: {
	html: string; feedSiteUrl?: string | null; itemOriginalUrl?: string | null;
}): ExtractedLink[] {
	const html = input.html.slice(0, MAX_LINK_HTML)
		.replace(/<!--[\s\S]*?(?:-->|$)|<(head|script|style)\b[^<>]*>[\s\S]*?(?:<\/\1\s*>|$)/gi, ' ');
	if (!/<a\s/i.test(html)) return [];
	const self = input.itemOriginalUrl && canonicalizeOutboundUrl(input.itemOriginalUrl)?.canonicalUrl;
	const ownHosts = new Set([host(input.feedSiteUrl), host(input.itemOriginalUrl)]);
	const links = new Map<string, ExtractedLink>();
	let sponsorLabel = false;
	// Keep paragraph boundaries so a paid placement cannot taint the next editorial block.
	const blocks = html.split(/<br\b[^<>]*>\s*<br\b[^<>]*>|(?=<h[1-6]\b)|<\/?(?:p|li|div|tr|td|section|article|blockquote|hr)\b[^<>]*>|<\/h[1-6]\s*>/i);
	for (const block of blocks) {
		const text = clean(block.replace(/<br\b[^<>]*>/gi, ' ').replace(/<[^<>]*>/g, ''));
		if (!text && !/<a\s/i.test(block)) continue;
		const heading = /^<h[1-6]\b/i.test(block) || /^\s*<(?:b|strong)\b[^<>]*>[^<>]*<\/(?:b|strong)>\s*$/i.test(block);
		const sponsored = (!heading && sponsorLabel) || promotion.test(text);
		sponsorLabel = isSponsorLabel(text) && !/<a\s/i.test(block);
		// Splitting at each opener keeps a run of unclosed anchors linear.
		let cursor = 0;
		for (const part of block.split(/<a\s/i).slice(1)) {
			const match = /^([^<>]*)>([\s\S]*?)<\/a\s*>/i.exec(part);
			if (!match) continue;
			const href = /(?:^|\s)href\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/i.exec(match[1]);
			if (!href) continue;
			const raw = decodeHtmlTextEntities(href[1] ?? href[2] ?? href[3]).trim();
			const url = canonicalizeOutboundUrl(raw);
			if (!url || self === url.canonicalUrl) continue;
			const anchor = clean(match[2].replace(/<[^<>]*>/g, ''));
			if (navigation.test(anchor) || (ownHosts.has(url.domain) &&
				/^https?:\/\/[^/]+\/(?:archive|about|contact|subscribe|comments?)?$/i.test(url.canonicalUrl))) continue;
			const position = text.indexOf(anchor, cursor);
			if (position >= 0) cursor = position + anchor.length;
			const start = Math.max(0, Math.min(text.length - 280, position - 60));
			const link = {
				...url, anchorText: anchor.slice(0, 160) || null, contextSnippet: text.slice(start, start + 280).trim() || null,
				isSponsored: sponsored || hasSponsorAttribute(match[1]) || promotion.test(anchor) || promotion.test(raw.replace(/[-_+]|%20/g, ' ')),
			};
			const previous = links.get(url.canonicalUrl);
			if (!previous || (previous.isSponsored && !link.isSponsored)) links.set(url.canonicalUrl, link);
			if (links.size === 40) return [...links.values()];
		}
	}
	return [...links.values()];
}
