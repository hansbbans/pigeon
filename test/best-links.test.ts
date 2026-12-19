import * as assert from 'node:assert/strict';
import { test } from 'node:test';

import { generateApiToken } from '../src/api-auth';
import { handleBestLinks } from '../src/best-links';
import { handleCronTrigger } from '../src/cron-handler';
import { handleIncomingEmail } from '../src/email-handler';
import { runItemLinkBackfill, storeExtractedLinksForItem, storeItemLinks, type LinkItem } from '../src/link-backfill';
import { canonicalizeOutboundUrl, extractArticleLinks } from '../src/link-extraction';
import { handleNativeApiRequest } from '../src/native-api';
import { fetchAndStoreRssFeed, RefreshQueryBudget } from '../src/rss-fetcher';
import { SAVED_FEED_KEY } from '../src/saved-items';
import type { Env } from '../src/types';
import { createSchemaDatabase, SqliteD1 } from './helpers/sqlite-d1';

const endpoint = 'https://pigeon.example/api/v1/best-links';
const post = 'https://example.org/a-study';
const anchor = (url: string, text = 'here') => `<a href="${url}">${text}</a>`;

test('canonicalization removes referral keys, sorts identity parameters and preserves the original URL', () => {
	const rawUrl = 'https://WWW.Example.ORG/a-study/?z=abc&UTM_Source=x&ref_url=x&fbclid=y&gclid=x&mc_cid=x&si=a&a=3&s=x#section';
	assert.deepEqual(canonicalizeOutboundUrl(rawUrl), { rawUrl, canonicalUrl: post + '?a=3&z=abc', domain: 'example.org' });
	for (const url of ['https://github.com/org/repo', 'http://example.com/?v=1', 'https://youtube.com/watch?v=x', 'https://product.dev/']) {
		assert.equal(canonicalizeOutboundUrl(url)?.canonicalUrl, url);
	}
});

test('rejects credentials, excessive length, redirects, newsletter actions and social sharing', () => {
	for (const path of [
		'bit.ly/x', 't.co/x', 'lnkd.in/x', 'l.facebook.com/x', 'news.google.com/x', 'click.foo.com/ad', 'links.foo.com/article',
		'email.foo.com/a', 'track.foo.com/ad', 'r.mail.foo.com/x', 'writer.substack.com/redirect/foo', 'x.mandrillapp.com/x',
		'foo.list-manage.com/a', 'email.sendgrid.net/x', 'mailchi.mp/a', 'beehiiv.com/ss/c/123', 'convertkit-mail2.com/abc',
		'x.com/intent/tweet', 'twitter.com/intent', 'facebook.com/sharer.php?u=1', 'linkedin.com/sharing/share-offsite',
		'instagram.com/', 'www.tiktok.com/', 'youtube.com/?utm_source=test', 'a.substack.com/subscribe',
		...['out','click','track','unsubscribe','preferences','manage-subscription','privacy','terms','login','signup','share'].map(p => 'a.com/' + p + '/abc'),
	]) assert.equal(canonicalizeOutboundUrl('https://' + path), null, path);
	for (const raw of ['mailto:a@b.com', 'tel:123', 'javascript:alert(1)', 'https://a:b@example.org/foo', post + 'x'.repeat(2048), '/relative']) {
		assert.equal(canonicalizeOutboundUrl(raw), null);
	}
});

test('rejects shorteners and nested account actions while keeping editorial slugs', () => {
	for (const path of [
		'tinyurl.com/test', 'ow.ly/a', 'buff.ly/b', 'rb.gy/c', 'is.gd/d', 'goo.gl/e', 'shorturl.at/f',
		'rebrand.ly/g', 'snip.ly/h', 'dlvr.it/i', 'ift.tt/j', 'trib.al/k', 'www.tinyurl.com/l',
		'a.com/account/unsubscribe?token=123', 'a.com/email/preferences', 'a.com/user/manage-subscription',
		'a.com/opt-out', 'a.com/legal/privacy-policy/', 'a.com/terms-of-service',
	]) assert.equal(canonicalizeOutboundUrl('https://' + path), null, path);
	assert.ok(canonicalizeOutboundUrl('https://nottinyurl.com/news/privacy-policy-changes'));
});

test('extracts local context, removes navigation, ignores hidden markup and deduplicates canonical links', () => {
	const links = extractArticleLinks({
		itemOriginalUrl: 'https://www.writer.org/issue?utm_medium=email', feedSiteUrl: 'https://writer.org/',
		html: `<script>${anchor(post + '/script')}</script><!-- ${anchor(post + '/comment')} -->
			${anchor('https://writer.org/issue#top', 'This issue')} ${anchor('https://writer.org/archive', 'Archives')}
			${anchor('https://writer.org/a', 'View in browser')} ${anchor('https://writer.org/b', 'Unsubscribe')}
			<li>Look at  <a href='${post}?b=2&amp;a=1'><em>Research</em> &amp; results</a> today.</li>
			<p>${anchor(post + '?a=1&b=2&utm_source=x')}</p>`,
	});
	assert.deepEqual(links, [{
		canonicalUrl: post + '?a=1&b=2', rawUrl: post + '?b=2&a=1', domain: 'example.org',
		anchorText: 'Research & results', contextSnippet: 'Look at Research & results today.', isSponsored: false,
	}]);
});

test('sponsor cues are scoped to headings, paragraphs, anchors and destinations', () => {
	const html = `<h2>Sponsored by Example</h2><p>${anchor(post + '/1')}</p>
		<p>Our editorial pick ${anchor(post + '/2')}</p><p>${anchor(post + '/3')} — use code DEAL</p>
		<p>${anchor(post + '/4', 'Paid partner')}</p><p>${anchor(post + '?ref=affiliate')}</p>`;
	assert.deepEqual(extractArticleLinks({ html }).map(l => l.isSponsored), [true, false, true, true, true]);
});

test('sponsorship attributes apply only to the tagged anchor', () => {
	const html = `<a rel="sponsored" href="${post}/1">A</a>
		<a href="${post}/2" rel='nofollow SPONSORED noopener'>B</a>
		<a data-sponsored="true" href="${post}/3">C</a>
		<a data-sponsored="false" rel="unsponsored" href="${post}/4">D</a>
		<a data-sponsored href="${post}/5">E</a>
		<a href="${post}/6" data-sponsored="1">F</a>
		<a data-sponsored=yes href="${post}/7">G</a>
		<a data-sponsored="0" href="${post}/8">H</a>
		<a title="a data-sponsored link" href="${post}/9">I</a>`;
	assert.deepEqual(extractArticleLinks({ html }).map(l => l.isSponsored), [true, true, true, false, true, true, true, false, false]);
});

test('only short sponsor labels carry over to the next block', () => {
	for (const label of [
		'Sponsored', 'Sponsored content', 'Sponsored post', 'Sponsored by', 'Sponsored by:',
		'Sponsored by Acme', 'Sponsored by Acme Inc.',
		'Sponsored by Trust & Will', 'Sponsored by Dr. Squatch',
		'Our sponsor', 'Our sponsor Acme', 'Brought to you by Acme', 'Together with Acme',
		'In partnership with Acme', 'Presented by Acme:', 'Paid partner', 'Advertisement',
		'  Sponsored   content — ', 'Paid partner Acme Ltd.', 'Our sponsor Acme Inc.:',
		'Together with 3M', 'Sponsored by Élan', 'In partnership with ' + 'A'.repeat(60) + ':',
		// An explicit introducer accepts any name, even words that could also be a clause.
		'Our sponsor will change',
	]) {
		assert.equal(extractArticleLinks({ html: `${label}<br><br>${anchor(post)}` })[0].isSponsored, true, label);
	}
	for (const text of [
		'Sponsored posts are prohibited in this newsletter.', 'Sponsored posts explained', '<h2>How sponsored posts work</h2>',
		'Sponsored content is prohibited', 'Our sponsors will change', 'Sponsored by Acme. Read on',
		'Sponsored by Acme!', 'Sponsored by Acme?', 'Sponsored by ' + 'A'.repeat(66),
		'In partnership with ' + 'A'.repeat(61),
		'Advertisement: Acme', 'Sponsored content — Acme Co.', 'Paid partner - Acme Ltd.', 'Our sponsor: Acme Inc.:',
	]) {
		assert.equal(extractArticleLinks({ html: `${text}<br><br>${anchor(post, 'Editorial')}` })[0].isSponsored, false, text);
	}
});

test('standalone sponsor labels cover one block and stop at headings and double breaks', () => {
	const html = `<p>Sponsored by</p><p>${anchor(post + '/1')}</p><p>${anchor(post + '/2')}</p>
		<h3>Together with Acme</h3><p>${anchor(post + '/3')}<br><br>${anchor(post + '/4')}</p>
		Sponsored by ${anchor(post + '/5')}<br />   <br/>${anchor(post + '/6')}
		<p>Sponsored</p><h3>Reading</h3><p>${anchor(post + '/7')}</p>`;
	assert.deepEqual(extractArticleLinks({ html }).map(l => l.isSponsored), [true, false, true, false, true, false, false]);
});

test('bounds input, canonical links, label and context even for a large digest', () => {
	const html = Array.from({ length: 45 }, (_, i) => `<p>${'a'.repeat(500)}${anchor(post + i, 'b'.repeat(200))}</p>`).join('');
	const links = extractArticleLinks({ html });
	assert.equal(links.length, 40);
	assert.equal(links[0].anchorText?.length, 160);
	assert.equal(links[0].contextSnippet?.length, 280);
	assert.match(links[0].contextSnippet!, /bbb/);
	assert.deepEqual(extractArticleLinks({ html: ' '.repeat(150_000) + anchor(post) }), []);
});

function setup() {
	const { database, db } = createSchemaDatabase();
	const now = new Date();
	const ago = (days: number) => new Date(now.getTime() - days * 86_400_000).toISOString();
	const env = { DB: db, API_PASSWORD: 'test' } as unknown as Env;
	database.exec(`INSERT INTO feeds (feed_key, display_name, source_type, is_active) VALUES
		('a', 'Alpha', 'email', 1), ('b', 'Beta', 'rss', 1), ('c', 'Gamma', 'email', 1),
		('off', 'Inactive', 'rss', 0), ('${SAVED_FEED_KEY}', 'Later', 'saved', 1)`);
	const add = (id: string, feed: string, body: string, days = 1, original: string | null = null) => {
		database.prepare(`INSERT INTO items (id, message_id, feed_key, subject, html_content, received_at, original_url)
			VALUES (?, ?, ?, ?, ?, ?, ?)`).run(id, id, feed, 'Issue ' + id, body, ago(days), original);
	};
	const get = async (query = '') => {
		const response = await handleBestLinks(new Request(endpoint + query), env, now);
		assert.equal(response.status, 200);
		return response.json() as Promise<{ generatedAt: string; windowDays: number; minSources: number; links: Array<{
			canonicalUrl: string; title: string; score: number; recommendationCount: number; firstLinkedBy: object;
			firstLinkedAt: string; lastLinkedAt: string; isSaved: boolean;
			citations: Array<{ itemId: string; itemTitle: string; anchorText: string; contextSnippet: string }>;
		}> }>;
	};
	const count = (table: string) => Number(database.prepare('SELECT COUNT(*) AS n FROM ' + table).get()!.n);
	return { database, db, env, now, ago, add, get, count };
}

test('first load ranks distinct publications, includes writer context and leaves articles and sync unchanged', async t => {
	const { database, add, get, count, ago, now } = setup();
	t.after(() => database.close());
	add('early', 'b', `<p>Beta chose ${anchor(post + '/?utm_source=b')}.</p>`, 4);
	add('second', 'a', `<p>My pick is ${anchor(post, 'A study of birds')}.</p>`, 3);
	add('late', 'c', `<p>${anchor(post + '#abstract', 'source')} for discussion.</p>`, 1);
	for (let i = 0; i < 5; i++) add('repeat' + i, 'a', anchor(post + '-again'), 0.5);
	add('sponsor', 'c', `<p>Ad: ${anchor(post + '-again')}</p>`);
	add('disabled', 'off', anchor(post + '-again'));
	add('old', 'b', anchor(post + '-again'), 16);
	add('saved', SAVED_FEED_KEY, anchor(post + '-again'), 90, 'https://www.example.org/a-study?ref=foo#x');
	const before = () => ['items', 'sync_changes'].map(table => database.prepare('SELECT * FROM ' + table).all());
	const snapshot = before();
	assert.equal(count('item_links'), 0);
	const result = await get();
	assert.equal(result.generatedAt, now.toISOString());
	assert.equal(result.windowDays, 14);
	assert.equal(result.minSources, 2);
	assert.equal(count('item_links'), 9);
	assert.equal(count('item_link_scans'), 9);
	assert.equal(result.links.length, 1);
	const first = result.links[0];
	assert.equal(first.canonicalUrl, post);
	assert.equal(first.title, 'A study of birds');
	assert.equal(first.recommendationCount, 3);
	assert.equal(first.firstLinkedAt, ago(4));
	assert.equal(first.lastLinkedAt, ago(1));
	assert.deepEqual(first.firstLinkedBy, { feedKey: 'b', source: 'Beta', itemId: 'early', itemTitle: 'Issue early' });
	assert.equal(first.isSaved, true);
	assert.deepEqual(first.citations.map(c => c.contextSnippet), ['Beta chose here.', 'My pick is A study of birds.', 'source for discussion.']);
	const { links } = await get('?minSources=1');
	assert.deepEqual(links.map(l => l.recommendationCount), [3, 1]);
	assert.equal(links[1].isSaved, false);
	assert.equal(links[1].title, 'A study again');
	assert.deepEqual(before(), snapshot);
	assert.equal((await get('?days=60')).links.length, 2);
	database.prepare('DELETE FROM items WHERE id = ?').run('saved');
	assert.equal((await get()).links[0].isSaved, false);
	database.exec("UPDATE feeds SET is_active = 0 WHERE feed_key = 'a'");
	assert.equal((await get()).links[0].recommendationCount, 2);
});

test('a popular link keeps exact votes and dates with only the first and eight latest bounded citations', async t => {
	const { database, get, ago } = setup();
	t.after(() => database.close());
	database.prepare(`WITH RECURSIVE numbers(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM numbers WHERE n < 4000)
		INSERT INTO items (id, message_id, feed_key, subject, html_content, received_at)
		SELECT printf('%04d', n), n, CASE n WHEN 1 THEN 'a' WHEN 2 THEN 'b' ELSE 'c' END,
		       ?, '', CASE WHEN n <= 2 THEN ? ELSE ? END FROM numbers`).run('s'.repeat(500), ago(5), ago(1));
	database.prepare(`INSERT INTO item_links
		(id, item_id, feed_key, canonical_url, raw_url, domain, anchor_text, context_snippet, received_at)
		SELECT id, id, feed_key, ?, ?, 'example.org', ?, ?, received_at FROM items`)
		.run(post, post, 'a'.repeat(500), 'c'.repeat(500));
	const [link] = (await get()).links;
	assert.equal(link.recommendationCount, 3);
	assert.equal(link.firstLinkedAt, ago(5));
	assert.equal(link.lastLinkedAt, ago(1));
	assert.deepEqual(link.firstLinkedBy, { feedKey: 'a', source: 'Alpha', itemId: '0001', itemTitle: 's'.repeat(200) });
	assert.deepEqual(link.citations.map(c => c.itemId), ['0001', '3993', '3994', '3995', '3996', '3997', '3998', '3999', '4000']);
	for (const citation of link.citations) {
		assert.equal(citation.itemTitle.length, 200);
		assert.equal(citation.anchorText.length, 160);
		assert.equal(citation.contextSnippet.length, 280);
	}
});

test('recent affinity changes which equally popular link wins before applying limit', async t => {
	const { database, add, get, ago } = setup();
	t.after(() => database.close());
	add('one', 'a', anchor(post) + anchor(post + '-z'));
	add('two', 'b', anchor(post));
	add('three', 'c', anchor(post + '-z'));
	assert.equal((await get('?limit=1')).links[0].canonicalUrl, post);
	for (const type of ['star', 'outbound_link', 'more_like_this', 'active_reading']) {
		database.prepare(`INSERT INTO engagement_events (id, event_key, feed_key, item_id, event_type, occurred_at)
			VALUES (?, ?, 'c', 'three', ?, ?)`).run(type, type, type, ago(2));
	}
	const { links } = await get('?limit=1');
	assert.equal(links.length, 1);
	assert.equal(links[0].canonicalUrl, post + '-z');
	assert.ok(links[0].score > 2 && links[0].score < 3);
});

test('warm-up only scans 50 articles at a time and skips previously scanned articles', async t => {
	const { database, add, get, count } = setup();
	t.after(() => database.close());
	for (let i = 0; i < 52; i++) add('id' + i, 'a', anchor(post + i));
	assert.equal((await get('?minSources=1')).links.length, 30);
	assert.equal(count('item_link_scans'), 50);
	assert.equal((await get('?minSources=1&limit=50')).links.length, 50);
	assert.equal(count('item_link_scans'), 52);
});

test('cron reserves three statements, fits the newest bodies and marks empty articles once', async t => {
	const { database, add, count, ago, env } = setup();
	t.after(() => database.close());
	add('large', 'a', anchor(post) + 'x'.repeat(250_000), 1);
	add('next', 'b', 'y'.repeat(60_000), 2);
	add('off', 'off', anchor(post));
	add('saved', SAVED_FEED_KEY, anchor(post));
	add('old', 'c', anchor(post), 31);
	add('pruned', 'c', anchor(post));
	database.prepare("UPDATE items SET content_pruned_at = ? WHERE id = 'pruned'").run(ago(1));
	const limits = { maxQueries: 3, queries: 0 };
	const db = new SqliteD1(database, limits) as unknown as D1Database;
	assert.equal(await runItemLinkBackfill(db, new RefreshQueryBudget(2)), 0);
	assert.equal(limits.queries, 0);
	const budget = new RefreshQueryBudget(3);
	assert.equal(await runItemLinkBackfill(db, budget), 1);
	assert.equal(limits.queries, 3);
	assert.equal(budget.reserve(1), false);
	assert.equal(count('item_links'), 1);
	assert.equal(count('item_link_scans'), 1);
	assert.equal(await runItemLinkBackfill(env.DB, new RefreshQueryBudget(3)), 1);
	assert.equal(count('item_link_scans'), 2);
	const empty = new RefreshQueryBudget(3);
	assert.equal(await runItemLinkBackfill(env.DB, empty), 0);
	assert.ok(empty.reserve(2));
	const item = { id: 'large', html: anchor(post), feedKey: 'a', receivedAt: ago(1) };
	assert.equal(await storeExtractedLinksForItem(env.DB, item), 0);
	assert.equal(count('item_links'), 1);
});

test('RSS replaces stale links, email ignores duplicates and both tolerate indexing failures', async t => {
	const { database, count, env, ago, get } = setup();
	t.after(() => database.close());
	const deliver = (id: string, html: string) => handleIncomingEmail({
		from: 'writer@example.com', to: 'pigeon@example.com',
		raw: new Blob([[
			'From: Writer <writer@example.com>', 'To: pigeon@example.com', 'Subject: News',
			`Message-ID: <${id}@example.com>`, 'MIME-Version: 1.0', 'Content-Type: text/html; charset=UTF-8', '', html,
		].join('\r\n')]).stream(),
	} as unknown as ForwardableEmailMessage, env);
	await deliver('first', anchor(post));
	await deliver('first', anchor(post + '/changed'));
	assert.equal(count('item_link_scans'), 1);
	assert.equal(count('item_links'), 1);
	const source = 'https://writer.example.com/feed.xml';
	database.prepare("UPDATE feeds SET source_url = ? WHERE feed_key = 'b'").run(source);
	let items = '';
	t.mock.method(globalThis, 'fetch', async () => new Response(
		`<rss version="2.0"><channel><title>Blog</title><link>https://writer.example.com/</link>${items}</channel></rss>`,
		{ headers: { 'Content-Type': 'application/rss+xml' } },
	));
	const refresh = async (guid: string, url: string, queueLinkItem?: (item: LinkItem) => void) => {
		items = `<item><guid>${guid}</guid><title>New</title><link>https://writer.example.com/${guid}</link>
			<pubDate>${new Date(ago(1)).toUTCString()}</pubDate><description><![CDATA[${anchor(url)}]]></description></item>`;
		const result = await fetchAndStoreRssFeed(env, { feed_key: 'b', source_url: source, etag: null, last_modified: null, queueLinkItem });
		assert.equal(result.outcome, 'success');
	};
	const rssLinks = async () => {
		const { links } = await get('?minSources=1');
		return links.map(l => l.canonicalUrl).filter(url => url !== post);
	};
	await refresh('one', post + '/old');
	assert.deepEqual(await rssLinks(), [post + '/old']);
	await refresh('one', post + '/new');
	assert.deepEqual(await rssLinks(), [post + '/new']);
	const linkId = () => database.prepare("SELECT id FROM item_links WHERE feed_key = 'b'").get()?.id;
	const indexed = linkId();
	await refresh('one', post + '/new');
	assert.equal(linkId(), indexed, 'an unchanged poll keeps the previous scan');
	const pending: LinkItem[] = [];
	await refresh('one', post + '/queued', item => pending.push(item));
	assert.equal(pending.length, 1);
	assert.equal(count('item_links'), 1);
	assert.equal(count('item_link_scans'), 1);
	await refresh('one', post + '/latest', () => {});
	assert.deepEqual(await storeItemLinks(env.DB, pending), { inserted: 0, scanned: 0 });
	assert.deepEqual(await rssLinks(), [post + '/latest']);
	assert.equal(count('item_links'), 2);
	assert.equal(count('item_link_scans'), 2);
	database.exec(`CREATE TRIGGER reject_marker BEFORE INSERT ON item_link_scans
		BEGIN SELECT RAISE(ABORT, 'marker write failed'); END`);
	const errors = t.mock.method(console, 'error', () => {});
	await deliver('second', anchor(post));
	await refresh('two', post);
	assert.equal(errors.mock.callCount(), 2);
	assert.equal(count('items'), 4);
	assert.equal(count('item_links'), 2, 'the link batch rolls back when the marker fails');
});

test('authentication and method checks precede forwarding, which omits credentials and preserves valid parameters', async t => {
	const { database, env, count, add } = setup();
	t.after(() => database.close());
	add('one', 'a', anchor(post));
	const headers = { authorization: 'GoogleLogin auth=pigeon/' + await generateApiToken(env.API_PASSWORD), cookie: 'token=private' };
	const request = (query = '', method = 'GET') => handleNativeApiRequest(new Request(endpoint + query, { headers, method }), env);
	assert.equal((await handleNativeApiRequest(new Request(endpoint), env)).status, 401);
	const postResponse = await request('', 'POST');
	assert.equal(postResponse.status, 405);
	assert.equal(postResponse.headers.get('allow'), 'GET');
	assert.equal((await request()).status, 503);
	const forwarded: Request[] = [];
	env.RECOMMENDATIONS = {
		getByName: () => ({ fetch: (r: Request) => {
			forwarded.push(r);
			return handleBestLinks(r, env);
		} }),
	} as unknown as Env['RECOMMENDATIONS'];
	for (const query of ['days=0', 'days=61', 'days=2.5', 'limit=0', 'limit=51', 'limit=2junk', 'minSources=11',
		'minSources=-1', 'minSources=', 'days=2&days=3']) {
		assert.equal((await request('?' + query)).status, 400, query);
	}
	assert.equal(count('item_link_scans'), 0);
	const query = '?days=60&limit=50&minSources=10';
	assert.equal((await request(query)).status, 200);
	assert.equal(forwarded.at(-1)?.url, endpoint + query);
	assert.ok(forwarded.every(r => !r.headers.has('authorization') && !r.headers.has('cookie')));
	env.RECOMMENDATIONS = { getByName: () => { throw new Error('unavailable'); } } as unknown as Env['RECOMMENDATIONS'];
	t.mock.method(console, 'error', () => {});
	assert.equal((await request()).status, 503);
});

test('cron refresh indexes new RSS articles after persistence within its statement budget', async t => {
	const { database, count, env } = setup();
	t.after(() => database.close());
	database.exec("UPDATE feeds SET source_url = 'https://writer.example.com/feed' WHERE feed_key = 'b'");
	const limits = { queries: 0, maxQueries: 50 };
	env.DB = new SqliteD1(database, limits) as unknown as D1Database;
	// Older than the 30-day backfill window, so only the fresh-insert path can index this link.
	t.mock.method(globalThis, 'fetch', async () => new Response(
		`<rss version="2.0"><channel><title>Blog</title><item><guid>older</guid><title>One</title>
			<pubDate>Mon, 01 Jan 2024 00:00:00 GMT</pubDate>
			<description><![CDATA[${anchor(post)}]]></description></item></channel></rss>`,
		{ headers: { 'Content-Type': 'application/rss+xml' } },
	));
	await handleCronTrigger(env);
	assert.equal(count('item_link_scans'), 1);
	assert.equal(count('item_links'), 1);
	assert.ok(limits.queries <= 50);
});
