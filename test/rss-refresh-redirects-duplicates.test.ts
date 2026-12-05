import * as assert from 'node:assert/strict';
import { afterEach, test } from 'node:test';

import { fetchAndStoreRssFeed } from '../src/rss-fetcher';
import { createSchemaDatabase } from './helpers/sqlite-d1';

const originalFetch = globalThis.fetch;

afterEach(() => {
	globalThis.fetch = originalFetch;
});

const SOURCE = 'https://example.com/feed.xml';

function rss(items: string): string {
	return `<?xml version="1.0"?><rss version="2.0"><channel><title>Blog</title><link>https://example.com/</link>${items}</channel></rss>`;
}

function item(guid: string, title: string, body: string): string {
	return `<item><guid>${guid}</guid><title>${title}</title><link>https://example.com/${guid}</link><pubDate>Sun, 01 Nov 2026 00:00:00 GMT</pubDate><description>${body}</description></item>`;
}

function setup() {
	const state = createSchemaDatabase();
	state.database.exec(
		`INSERT INTO feeds (feed_key, display_name, source_type, source_url, canonical_url, site_url)
		 VALUES ('blog', 'Blog', 'rss', '${SOURCE}', '${SOURCE}', 'https://example.com/')`,
	);
	const env = { DB: state.db, BASE_URL: 'https://pigeon.example', ITEMS_PER_FEED: '50', API_PASSWORD: 'x' } as never;
	// The same columns the cron handler selects for a due feed.
	const feedRow = () => ({ ...(state.database.prepare(
		`SELECT feed_key, source_url, site_url, etag, last_modified, fetch_interval_minutes,
		        consecutive_failures, content_hash, conditional_checked_at
		   FROM feeds WHERE feed_key = 'blog'`,
	).get() as object) }) as never;
	const count = (sql: string) => Number((state.database.prepare(sql).get() as { n: number }).n);
	const sourceUrl = () => (state.database.prepare("SELECT source_url FROM feeds WHERE feed_key = 'blog'").get() as { source_url: string }).source_url;
	return { ...state, env, feedRow, count, sourceUrl };
}

function serve(body: () => string) {
	globalThis.fetch = (async () => new Response(body(), { status: 200, headers: { 'Content-Type': 'application/rss+xml' } })) as typeof fetch;
}

function serveWithRedirect(status: number, target: string, body: string) {
	globalThis.fetch = (async (input: string | URL) => {
		if (String(input) === SOURCE) return new Response(null, { status, headers: { Location: target } });
		return new Response(body, { status: 200, headers: { 'Content-Type': 'application/rss+xml' } });
	}) as typeof fetch;
}

test('a temporary redirect does not replace the stored source URL', async () => {
	for (const status of [302, 303, 307]) {
		const s = setup();
		serveWithRedirect(status, 'https://cdn.example.net/feed.xml?sig=expires-tomorrow', rss(item('a', 'A', 'alpha')));
		assert.equal((await fetchAndStoreRssFeed(s.env, s.feedRow())).outcome, 'success', String(status));
		assert.equal(s.count('SELECT COUNT(*) AS n FROM items'), 1, String(status));
		assert.equal(s.sourceUrl(), SOURCE, String(status));
		s.database.close();
	}
});

test('a temporary redirect target is never stored as the canonical URL or as an alias', async () => {
	const s = setup();
	s.database.exec("UPDATE feeds SET canonical_url = NULL WHERE feed_key = 'blog'");
	serveWithRedirect(302, 'https://cdn.example.net/feed.xml?sig=expires-tomorrow', rss(item('a', 'A', 'alpha')));
	assert.equal((await fetchAndStoreRssFeed(s.env, s.feedRow())).outcome, 'success');
	assert.equal((s.database.prepare("SELECT canonical_url FROM feeds WHERE feed_key = 'blog'").get() as { canonical_url: string }).canonical_url, SOURCE);
	assert.equal(s.count('SELECT COUNT(*) AS n FROM feed_url_aliases'), 0);
	s.database.close();
});

test('a permanent redirect records the old URL as an alias of the new one', async () => {
	const s = setup();
	serveWithRedirect(301, 'https://new.example.com/feed.xml', rss(item('a', 'A', 'alpha')));
	assert.equal((await fetchAndStoreRssFeed(s.env, s.feedRow())).outcome, 'success');
	assert.deepEqual(
		s.database.prepare('SELECT alias_url, canonical_url FROM feed_url_aliases').all().map((row) => ({ ...row })),
		[{ alias_url: SOURCE, canonical_url: 'https://new.example.com/feed.xml' }],
	);
	s.database.close();
});

test('a permanent redirect still moves the stored source URL', async () => {
	for (const status of [301, 308]) {
		const s = setup();
		serveWithRedirect(status, 'https://new.example.com/feed.xml', rss(item('a', 'A', 'alpha')));
		assert.equal((await fetchAndStoreRssFeed(s.env, s.feedRow())).outcome, 'success', String(status));
		assert.equal(s.sourceUrl(), 'https://new.example.com/feed.xml', String(status));
		s.database.close();
	}
});

test('duplicate guids in one document do not rewrite the article on every changed poll', async () => {
	const s = setup();
	let extra = '';
	serve(() => rss(item('dup', 'Dup', 'first copy') + item('dup', 'Dup', 'second copy') + extra));
	await fetchAndStoreRssFeed(s.env, s.feedRow());
	// Whichever copy an earlier poll stored, later polls must leave the article alone.
	extra = item('new-0', 'New 0', 'x');
	await fetchAndStoreRssFeed(s.env, s.feedRow());
	const version = () => s.count("SELECT content_version AS n FROM items WHERE subject = 'Dup'");
	const articleChanges = () => s.count("SELECT COUNT(*) AS n FROM sync_changes WHERE entity_type = 'article'");
	const versionBefore = version();
	const changesBefore = articleChanges();
	for (let poll = 1; poll <= 3; poll += 1) {
		extra += item(`new-${poll}`, `New ${poll}`, 'x');
		assert.equal((await fetchAndStoreRssFeed(s.env, s.feedRow())).outcome, 'success');
	}
	assert.equal(version() - versionBefore, 0, 'content_version of the unchanged duplicate moved');
	assert.equal(articleChanges() - changesBefore, 3, 'one article sync row per new item');
	s.database.close();
});

test('a poll that changes nothing about the feed itself writes no feed sync event', async () => {
	const s = setup();
	const feedChanges = () => s.count("SELECT COUNT(*) AS n FROM sync_changes WHERE entity_type = 'feed'");
	let items = item('a', 'A', 'alpha');
	serve(() => rss(items));
	const before = feedChanges();
	assert.equal((await fetchAndStoreRssFeed(s.env, s.feedRow())).outcome, 'success');
	items += item('b', 'B', 'beta');
	assert.equal((await fetchAndStoreRssFeed(s.env, s.feedRow())).outcome, 'success');
	assert.equal(s.count('SELECT COUNT(*) AS n FROM items'), 2);
	assert.equal(feedChanges() - before, 0, 'expected 0 feed events for 2 polls with the same site and source URL');
	s.database.close();
});

test('a poll that finds a new site link still writes one feed sync event', async () => {
	const s = setup();
	const feedChanges = () => s.count("SELECT COUNT(*) AS n FROM sync_changes WHERE entity_type = 'feed'");
	globalThis.fetch = (async () => new Response(
		rss(item('a', 'A', 'alpha')).replace('https://example.com/</link>', 'https://blog.example.com/</link>'),
		{ status: 200, headers: { 'Content-Type': 'application/rss+xml' } },
	)) as typeof fetch;
	const before = feedChanges();
	assert.equal((await fetchAndStoreRssFeed(s.env, s.feedRow())).outcome, 'success');
	assert.equal(feedChanges() - before, 1);
	assert.equal(
		(s.database.prepare("SELECT site_url FROM feeds WHERE feed_key = 'blog'").get() as { site_url: string }).site_url,
		'https://blog.example.com/',
	);
	s.database.close();
});

test('a permanent redirect writes one feed sync event for the moved source URL', async () => {
	const s = setup();
	const feedChanges = () => s.count("SELECT COUNT(*) AS n FROM sync_changes WHERE entity_type = 'feed'");
	serveWithRedirect(301, 'https://new.example.com/feed.xml', rss(item('a', 'A', 'alpha')));
	const before = feedChanges();
	assert.equal((await fetchAndStoreRssFeed(s.env, s.feedRow())).outcome, 'success');
	assert.equal(feedChanges() - before, 1);
	s.database.close();
});

// FeedBlitz appends its five latest comments and a "Related Stories" list
// (which names later posts) to every Marginal Revolution post. Each change to
// either changed the stored body, so polls rewrote the article and every client
// downloaded it again (about 11 times per post in production).
function feedBlitzItem(comments: string[], more: number, related: string[] = ['how-did-the-united-states-become-a-lawyerly-society']): string {
	const post = 'https://marginalrevolution.com/marginalrevolution/2026/12/high-skilled-immigration-and-wages.html';
	const digest = `<div style="clear:left;"><a rel="NOFOLLOW" href="${post}#comments"><h3>Comments</h3></a><ul>${comments
		.map((comment, index) => `<li><a rel="NOFOLLOW" href="${post}#comment-${index}">${comment}</a> <i>by M</i>`)
		.join('')}<li><a rel="NOFOLLOW" href="${post}#comments">Plus ${more} more...</a></li></ul></div>`
		+ `<h3 style="clear:left;padding-top:10px">Related Stories</h3><ul>${related
			.map((slug) => `<li><a rel="NOFOLLOW" href="https://marginalrevolution.com/marginalrevolution/2026/12/${slug}.html?utm_source=rss&utm_medium=rss">${slug.replaceAll('-', ' ')} &#8217;</a></li>`)
			.join('')}</ul>`;
	const body = `<p>From Adam Ozimek:</p><blockquote><p>Skilled immigrants raise wages.</p></blockquote>`
		+ `<Img align="left" border="0" height="1" width="1" alt="" style="border:0;float:left;margin:0;padding:0;width:1px!important;height:1px!important;" hspace="0" src="https://feeds.feedblitz.com/~/i/975972023/0/marginalrevolution">`
		+ `<div style="clear:both;padding-top:0.2em;"><a title="Post to X.com" href="https://feeds.feedblitz.com/_/24/975972023/marginalrevolution"><img height="20" src="https://assets.feedblitz.com/i/x.png" style="border:0;margin:0;padding:0;"></a>&#160;`
		+ `<a rel="NOFOLLOW" title="View Comments" href="${post}#comments"><img height="20" style="border:0;margin:0;padding:0;" src="https://assets.feedblitz.com/i/comments20.png"></a>&nbsp;\n${digest}&#160;</div>`;
	return `<item><guid isPermaLink="false">https://marginalrevolution.com/?p=94322</guid><title>High-skilled immigration and wages</title>`
		+ `<link>https://feeds.feedblitz.com/~/975972023/0/marginalrevolution~Highskilled-immigration-and-wages.html</link>`
		+ `<pubDate>Fri, 04 Dec 2026 16:57:24 +0000</pubDate><description><![CDATA[${body}]]></description></item>`;
}

test('a new comment in FeedBlitz\'s comment digest does not rewrite the article', async () => {
	const s = setup();
	let comments = ['In reply to Bluto. Most economists ...', 'In reply to Abby P. That is fine ...'];
	let more = 10;
	serve(() => rss(feedBlitzItem(comments, more)));
	assert.equal((await fetchAndStoreRssFeed(s.env, s.feedRow())).outcome, 'success');
	const stored = () => s.database.prepare('SELECT html_content, text_content, content_version FROM items').get() as {
		html_content: string; text_content: string; content_version: number;
	};
	const articleChanges = () => s.count("SELECT COUNT(*) AS n FROM sync_changes WHERE entity_type = 'article'");
	const first = stored();
	const changesBefore = articleChanges();
	assert.doesNotMatch(first.html_content, /<h3>Comments<\/h3>|In reply to|more\.\.\.|Related Stories|lawyerly/);
	assert.doesNotMatch(first.text_content, /Comments|In reply to/);
	assert.match(first.html_content, /Skilled immigrants raise wages\./);
	assert.match(first.html_content, /title="View Comments"/, 'the link to the comments stays');

	comments = ['In reply to TMC. 100! Lower fertility ...', ...comments];
	more = 11;
	assert.equal((await fetchAndStoreRssFeed(s.env, s.feedRow())).outcome, 'success');
	assert.equal(stored().content_version, first.content_version);
	assert.equal(stored().html_content, first.html_content);
	assert.equal(articleChanges() - changesBefore, 0);
	s.database.close();
});

test('a new post in FeedBlitz\'s Related Stories list does not rewrite the article', async () => {
	const s = setup();
	let related = ['how-did-the-united-states-become-a-lawyerly-society'];
	serve(() => rss(feedBlitzItem(['In reply to Bluto. Most economists ...'], 10, related)));
	assert.equal((await fetchAndStoreRssFeed(s.env, s.feedRow())).outcome, 'success');
	const stored = () => s.database.prepare('SELECT html_content, content_version FROM items').get() as { html_content: string; content_version: number };
	const articleChanges = () => s.count("SELECT COUNT(*) AS n FROM sync_changes WHERE entity_type = 'article'");
	const first = stored();
	const changesBefore = articleChanges();

	related = ['charter-city-for-st-nevis', ...related];
	assert.equal((await fetchAndStoreRssFeed(s.env, s.feedRow())).outcome, 'success');
	assert.equal(stored().content_version, first.content_version);
	assert.equal(stored().html_content, first.html_content);
	assert.equal(articleChanges() - changesBefore, 0);
	s.database.close();
});

test('a comment digest outside a FeedBlitz feed is left alone', async () => {
	const s = setup();
	const digest = '<div style="clear:left;"><a rel="NOFOLLOW" href="https://example.com/post#comments"><h3>Comments</h3></a><ul><li>Hi</li></ul></div>';
	serve(() => rss(`<item><guid>own</guid><title>Own</title><link>https://example.com/own</link><description><![CDATA[<p>Body</p>${digest}]]></description></item>`));
	await fetchAndStoreRssFeed(s.env, s.feedRow());
	assert.match((s.database.prepare('SELECT html_content FROM items').get() as { html_content: string }).html_content, /<h3>Comments<\/h3>/);
	s.database.close();
});
