import * as assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';
import { afterEach, test } from 'node:test';

import {
	buildRssItemStatements,
	fetchAndStoreRssFeed,
} from '../src/rss-fetcher';
import { htmlToBoundedText, MAX_RSS_TEXT_CONTENT_SIZE } from '../src/preview-text';
import { subscribeToFeed } from '../src/subscribe';
import { handleGreaderRequest } from '../src/greader';
import { generateApiToken } from '../src/api-auth';
import { resolveRssItemUrl, unwrapFeedBlitzUrl, rewriteRssContentLinks } from '../src/rss-links';

const FEED_XML = `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0">
  <channel>
    <title>Example Feed</title>
    <link>https://example.com/</link>
    <item>
      <guid>item-1</guid>
      <title>First item</title>
      <link>https://example.com/posts/first-item</link>
      <description><![CDATA[<p>Hello world</p>]]></description>
      <pubDate>Fri, 20 Mar 2026 12:00:00 GMT</pubDate>
      <author>author@example.com</author>
    </item>
  </channel>
</rss>`;
const LONG_CONTENT = 'Long article body '.repeat(200);
const FEED_WITHOUT_GUID_OR_LINK_XML = `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0">
  <channel>
    <title>Fallback Identity Feed</title>
    <item>
      <title>Fallback item</title>
      <description><![CDATA[<p>${LONG_CONTENT}</p>]]></description>
      <pubDate>Fri, 20 Mar 2026 12:00:00 GMT</pubDate>
      <author>author@example.com</author>
    </item>
  </channel>
</rss>`;
const FEEDBLITZ_WRAPPED_FEED_XML = `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/">
  <channel>
    <title>Marginal REVOLUTION</title>
    <link>https://marginalrevolution.com/</link>
    <item>
      <guid isPermaLink="false">https://marginalrevolution.com/?p=93071</guid>
      <title>New Aesthetics awards</title>
      <link>https://feeds.feedblitz.com/~/957246533/0/marginalrevolution~New-Aesthetics-awards.html</link>
      <pubDate>Mon, 25 May 2026 16:40:51 GMT</pubDate>
      <content:encoded><![CDATA[
        <p>Patrick Collison <a href="https://feeds.feedblitz.com/~/t/0/0/marginalrevolution/~https://x.com/patrickc/status/2058931538029662435">tweets</a>.</p>
        <p>The post <a href="https://feeds.feedblitz.com/~/t/0/0/marginalrevolution/~https://marginalrevolution.com/marginalrevolution/2026/05/new-aesthetics-awards.html">New Aesthetics awards</a> appeared first on <a href="https://feeds.feedblitz.com/~/t/0/0/marginalrevolution/~https://marginalrevolution.com">Marginal REVOLUTION</a>.</p>
      ]]></content:encoded>
    </item>
  </channel>
</rss>`;
const RELATIVE_LINK_FEED_XML = `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0">
  <channel>
    <title>Relative Link Feed</title>
    <link>https://example.com/blog/</link>
    <item>
      <guid>relative-1</guid>
      <title>Relative item</title>
      <link>/blog/posts/relative-item</link>
      <description><![CDATA[<p><a href="/blog/about">About</a> <img src="../images/hero.jpg"></p>]]></description>
      <pubDate>Fri, 20 Mar 2026 12:00:00 GMT</pubDate>
    </item>
  </channel>
</rss>`;
const RELATIVE_MEDIA_FEED_XML = `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:media="http://search.yahoo.com/mrss/">
  <channel>
    <title>Relative Media Feed</title>
    <link>https://example.com/articles/</link>
    <item>
      <guid>media-1</guid>
      <title>Media item</title>
      <description><![CDATA[<p>Article body</p>]]></description>
      <media:content url="../images/hero.jpg" type="image/jpeg" title="Hero image" />
      <enclosure url="../audio/episode.mp3" type="audio/mpeg" />
    </item>
  </channel>
</rss>`;

const originalFetch = globalThis.fetch;

afterEach(() => {
	globalThis.fetch = originalFetch;
});

function installFeedFetch(xmlText = FEED_XML): void {
	globalThis.fetch = (async () =>
		new Response(xmlText, {
			status: 200,
			headers: {
				'Content-Type': 'application/rss+xml',
				ETag: '"etag-1"',
				'Last-Modified': 'Fri, 20 Mar 2026 12:00:00 GMT',
			},
		})) as typeof fetch;
}

class RecordingPreparedStatement {
	readonly sql: string;
	readonly values: unknown[];

	constructor(sql: string, values: unknown[]) {
		this.sql = sql;
		this.values = values;
	}
}

class RecordingDb {
	batches: RecordingPreparedStatement[][] = [];

	prepare(sql: string) {
		return {
			sql,
			values: [] as unknown[],
			bind(...values: unknown[]) {
				this.values = values;
				return this;
			},
			async all<T>() {
				if (sql === 'PRAGMA table_info(feeds)') {
					return { results: migrationFeedColumns() as T[] };
				}

				if (sql === 'PRAGMA table_info(items)') {
					return { results: migrationItemColumns() as T[] };
				}

				throw new Error(`Unexpected SQL in all(): ${sql}`);
			},
			async first<T>() {
				if (sql === "SELECT value FROM _meta WHERE key = 'schema_version'") {
					return { value: '17' } as T;
				}
				if (sql === 'SELECT value FROM _meta WHERE key = ?') {
					return null;
				}

				throw new Error(`Unexpected SQL in first(): ${sql}`);
			},
			async run() {
				if (isMigrationSql(sql) || sql.startsWith('UPDATE feeds SET last_fetched_at')) {
					return;
				}

				throw new Error(`Unexpected SQL in run(): ${sql}`);
			},
		};
	}

	async batch(statements: Array<{ sql: string; values: unknown[] }>): Promise<void> {
		this.batches.push(
			statements.map((statement) => new RecordingPreparedStatement(statement.sql, statement.values)),
		);
	}
}

function migrationFeedColumns(): Array<{ name: string }> {
	return [
		'source_type',
		'source_url',
		'fetch_interval_minutes',
		'last_fetched_at',
		'fetch_error',
		'etag',
		'last_modified',
		'icon_url',
		'site_url',
		'category',
	].map((name) => ({ name }));
}

function migrationItemColumns(): Array<{ name: string }> {
	return [{ name: 'original_url' }, { name: 'content_pruned_at' }];
}

function isMigrationSql(sql: string): boolean {
	return (
		sql.startsWith('CREATE TABLE IF NOT EXISTS _meta') ||
		sql.startsWith('INSERT OR IGNORE INTO _meta') ||
		sql.startsWith('ALTER TABLE feeds ADD COLUMN ') ||
		sql.startsWith('ALTER TABLE items ADD COLUMN ') ||
		sql.startsWith('CREATE INDEX IF NOT EXISTS idx_feeds_next_fetch') ||
		sql.startsWith('CREATE INDEX IF NOT EXISTS idx_feeds_refresh_due') ||
		sql.startsWith('CREATE UNIQUE INDEX IF NOT EXISTS idx_feeds_canonical_url') ||
		sql.startsWith('CREATE TABLE IF NOT EXISTS feed_url_aliases') ||
		sql.startsWith('CREATE INDEX IF NOT EXISTS idx_feed_url_aliases_') ||
		sql.startsWith('CREATE TABLE IF NOT EXISTS refresh_activity') ||
		sql.startsWith('CREATE INDEX IF NOT EXISTS idx_refresh_activity_') ||
		sql.startsWith('CREATE TABLE IF NOT EXISTS item_statuses') ||
		sql.startsWith('CREATE INDEX IF NOT EXISTS idx_item_statuses_') ||
		sql.startsWith('INSERT OR IGNORE INTO item_statuses') ||
		sql.startsWith('CREATE TRIGGER IF NOT EXISTS trg_items_') ||
		sql.startsWith('CREATE TABLE IF NOT EXISTS sync_changes') ||
		sql.startsWith('CREATE INDEX IF NOT EXISTS idx_sync_changes_') ||
		sql.startsWith('CREATE TABLE IF NOT EXISTS mutation_receipts') ||
		sql.startsWith('CREATE INDEX IF NOT EXISTS idx_mutation_receipts_') ||
		sql.startsWith('CREATE TRIGGER IF NOT EXISTS trg_sync_') ||
		sql.startsWith('INSERT INTO sync_changes') ||
		sql.startsWith('CREATE TABLE IF NOT EXISTS feed_tags') ||
		sql.startsWith('CREATE INDEX IF NOT EXISTS idx_feed_tags_label') ||
		sql.includes('CREATE TABLE IF NOT EXISTS engagement_events') ||
		sql.startsWith('ALTER TABLE engagement_events ADD COLUMN destination_host') ||
		sql.includes('CREATE INDEX IF NOT EXISTS idx_engagement_events_') ||
		(sql.startsWith('INSERT OR IGNORE INTO feed_tags') && sql.includes('SELECT feed_key, category')) ||
		sql.startsWith('UPDATE _meta SET value')
	);
}

class FeedStoreStatement {
	private readonly sql: string;
	private readonly store: SubscriptionStore;
	private boundValues: unknown[] = [];

	constructor(sql: string, store: SubscriptionStore) {
		this.sql = sql;
		this.store = store;
	}

	bind(...values: unknown[]): this {
		this.boundValues = values;
		return this;
	}

	async first<T>(): Promise<T | null> {
		if (this.sql === "SELECT value FROM _meta WHERE key = 'schema_version'") {
			return { value: '17' } as T;
		}
		if (this.sql === 'SELECT value FROM _meta WHERE key = ?') {
			return null;
		}

		if (this.sql.includes('SELECT rowid, feed_key, display_name FROM feeds WHERE canonical_url = ?')) {
			const [canonicalUrl, sourceUrl] = this.boundValues as string[];
			const feed =
				[...this.store.feeds.values()].find(
					(candidate) =>
						candidate.canonical_url === canonicalUrl || candidate.source_url === sourceUrl,
				);
			if (!feed) {
				return null;
			}

			return {
				rowid: feed.rowid,
				feed_key: feed.feed_key,
				display_name: feed.display_name,
			} as T;
		}

		if (this.sql.includes('SELECT rowid, feed_key, display_name, source_url, canonical_url FROM feeds WHERE feed_key = ?')) {
			return (this.store.feeds.get(this.boundValues[0] as string) ?? null) as T | null;
		}

		if (this.sql.includes('SELECT rowid FROM feeds WHERE feed_key = ?')) {
			const feed = this.store.feeds.get(this.boundValues[0] as string);
			if (!feed) {
				return null;
			}

			return { rowid: feed.rowid } as T;
		}

		if (this.sql.includes('FROM feed_url_aliases a')) {
			const feedKey = this.store.aliases.get(this.boundValues[0] as string);
			const feed = feedKey ? this.store.feeds.get(feedKey) : undefined;
			if (!feed) return null;
			return {
				rowid: feed.rowid,
				feed_key: feed.feed_key,
				display_name: feed.display_name,
			} as T;
		}

		throw new Error(`Unexpected SQL in first(): ${this.sql}`);
	}

	async all<T>(): Promise<{ results: T[] }> {
		if (this.sql === 'PRAGMA table_info(feeds)') {
			return { results: migrationFeedColumns() as T[] };
		}

		if (this.sql === 'PRAGMA table_info(items)') {
			return { results: migrationItemColumns() as T[] };
		}

		throw new Error(`Unexpected SQL in all(): ${this.sql}`);
	}

	async run(): Promise<void> {
		if (isMigrationSql(this.sql)) {
			return;
		}

		if (this.sql.startsWith('INSERT INTO feeds')) {
			const [
				feedKey,
				displayName,
				sourceUrl,
				canonicalUrl,
				feedFormat,
				siteUrl,
				category,
				iconUrl,
			] = this.boundValues;
			this.store.feeds.set(feedKey as string, {
				rowid: this.store.nextRowId++,
				feed_key: feedKey as string,
				display_name: displayName as string,
				source_url: sourceUrl as string,
				canonical_url: canonicalUrl as string,
				feed_format: feedFormat as string,
				site_url: (siteUrl as string | null) ?? null,
				category: (category as string | null) ?? null,
				icon_url: iconUrl as string,
				is_active: 1,
			});
			return;
		}

		if (this.sql.includes('SET display_name = ?, source_url = ?, canonical_url = ?')) {
			const [displayName, sourceUrl, canonicalUrl, feedFormat, siteUrl, , feedKey] = this.boundValues;
			const feed = this.store.feeds.get(feedKey as string);
			if (feed) {
				feed.display_name = displayName as string;
				feed.source_url = sourceUrl as string;
				feed.canonical_url = canonicalUrl as string;
				feed.feed_format = feedFormat as string;
				feed.site_url = (siteUrl as string | null) ?? feed.site_url;
				feed.is_active = 1;
			}
			return;
		}

		if (this.sql.startsWith('INSERT OR IGNORE INTO feed_url_aliases')) {
			const [aliasUrl, feedKey] = this.boundValues;
			if (!this.store.aliases.has(aliasUrl as string)) {
				this.store.aliases.set(aliasUrl as string, feedKey as string);
			}
			return;
		}

		if (this.sql.startsWith('INSERT OR IGNORE INTO items')) {
			return;
		}

		if (this.sql.startsWith('UPDATE feeds') && this.sql.includes('last_fetched_at')) {
			return;
		}

		throw new Error(`Unexpected SQL in run(): ${this.sql}`);
	}
}

interface StoredFeed {
	rowid: number;
	feed_key: string;
	display_name: string;
	source_url: string;
	canonical_url: string;
	feed_format: string;
	site_url: string | null;
	category: string | null;
	icon_url: string;
	is_active: number;
}

class SubscriptionStore {
	readonly feeds = new Map<string, StoredFeed>();
	readonly aliases = new Map<string, string>();
	nextRowId = 1;

	prepare(sql: string): FeedStoreStatement {
		return new FeedStoreStatement(sql, this);
	}

	async batch(statements: FeedStoreStatement[]): Promise<void> {
		for (const statement of statements) await statement.run();
	}
}

function createSubscriptionEnv(store = new SubscriptionStore()) {
	return {
		store,
		env: {
			API_PASSWORD: 'secret-password',
			BASE_URL: 'https://pigeon.example',
			ITEMS_PER_FEED: '25',
			DB: store,
		},
	};
}

test('fetchAndStoreRssFeed stores a stable non-null item id for imported RSS items', async () => {
	installFeedFetch();
	const db = new RecordingDb();
	const env = {
		DB: db,
		BASE_URL: 'https://pigeon.example',
		ITEMS_PER_FEED: '25',
		API_PASSWORD: 'secret-password',
	};
	const feed = {
		feed_key: 'example-feed',
		source_url: 'https://example.com/feed.xml',
		etag: null,
		last_modified: null,
	};

	await fetchAndStoreRssFeed(env as never, feed);
	await fetchAndStoreRssFeed(env as never, feed);

	const firstInsert = db.batches[0]?.find((statement) => statement.sql.includes('INSERT INTO items'));
	const secondInsert = db.batches[1]?.find((statement) => statement.sql.includes('INSERT INTO items'));

	assert.ok(firstInsert);
	assert.ok(secondInsert);
	assert.match(firstInsert.sql, /INSERT INTO items \(\s*id,\s*message_id,/);
	assert.match(firstInsert.sql, /ON CONFLICT\(message_id\) DO UPDATE SET/);

	const firstId = firstInsert.values[0];
	const secondId = secondInsert.values[0];

	assert.equal(typeof firstId, 'string');
	assert.match(firstId as string, /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i);
	assert.equal(firstId, secondId);
	assert.equal(firstInsert.values[7], 'Hello world');
});

test('RSS text excerpts remove non-content markup, bound resources, and preserve malformed entities', () => {
	const excerpt = htmlToBoundedText(
		'<head><style>home gyms</style></head><!-- hidden home gyms --><script>home gyms</script>' +
			'<p>Home &amp; gyms &#x1f4aa; &#x110000; &#55296; </p>' +
			'x'.repeat(MAX_RSS_TEXT_CONTENT_SIZE + 2_000),
	);
	assert.ok(excerpt);
	assert.match(excerpt, /Home & gyms/);
	assert.match(excerpt, /&#x110000;/);
	assert.match(excerpt, /&#55296;/);
	assert.doesNotMatch(excerpt, /home gyms/);
	assert.ok(excerpt.length <= MAX_RSS_TEXT_CONTENT_SIZE);
	assert.equal(htmlToBoundedText('<p>Visible</p><script>hidden home gyms'), 'Visible');
	assert.equal(htmlToBoundedText('<p>Visible</p><!-- hidden home gyms'), 'Visible');
});

test('RSS refresh bounds the combined UTF-8 bytes of the body and text excerpt', async () => {
	for (const content of ['😀'.repeat(300_000), 'a'.repeat(900_000)]) {
		installFeedFetch(FEED_XML.replace('<p>Hello world</p>', `<p>${content}</p>`));
		const db = new RecordingDb();
		const result = await fetchAndStoreRssFeed({
			DB: db, BASE_URL: 'https://pigeon.example', ITEMS_PER_FEED: '25', API_PASSWORD: 'secret-password',
		} as never, {
			feed_key: 'large-feed', source_url: 'https://example.com/feed.xml', etag: null, last_modified: null,
		});
		assert.equal(result.outcome, 'success');
		const item = db.batches[0]?.find((statement) => statement.sql.includes('INSERT INTO items'));
		assert.ok(item);
		const html = String(item.values[6]);
		const text = String(item.values[7]);
		const storedBytes = new Blob([html, text]).size;
		assert.ok(storedBytes <= 900_000, `Stored RSS content was ${storedBytes} bytes`);
		assert.ok(html.startsWith('<p>'));
		assert.match(html, /\[Content truncated\]$/);
		assert.doesNotMatch(html + text, /\uFFFD/);
	}
});

test('RSS metadata and body together remain within the complete stored row budget', async () => {
	installFeedFetch(FEED_XML
		.replace('First item', '😀'.repeat(300_000))
		.replace('author@example.com', '😀'.repeat(200_000))
		.replace('<p>Hello world</p>', `<p>${'a'.repeat(900_000)}</p>`));
	const db = new RecordingDb();
	const result = await fetchAndStoreRssFeed({
		DB: db, BASE_URL: 'https://pigeon.example', ITEMS_PER_FEED: '25', API_PASSWORD: 'secret-password',
	} as never, { feed_key: 'metadata-feed', source_url: 'https://example.com/feed.xml', etag: null, last_modified: null });
	assert.equal(result.outcome, 'success');
	const item = db.batches[0]?.find((statement) => statement.sql.includes('INSERT INTO items'));
	assert.ok(item);
	const rowBytes = new Blob(item.values.filter((value): value is string => typeof value === 'string')).size;
	assert.ok(rowBytes < 1_000_000, `Complete stored RSS row was ${rowBytes} bytes`);
	assert.equal(new Blob([String(item.values[3])]).size, 16_000);
	assert.equal(new Blob([String(item.values[4])]).size, 16_000);
	assert.doesNotMatch(String(item.values[3]) + String(item.values[4]), /\uFFFD/);
});

test('fetchAndStoreRssFeed preserves the original item URL for imported RSS items', async () => {
	installFeedFetch();
	const db = new RecordingDb();
	const env = {
		DB: db,
		BASE_URL: 'https://pigeon.example',
		ITEMS_PER_FEED: '25',
		API_PASSWORD: 'secret-password',
	};

	await fetchAndStoreRssFeed(env as never, {
		feed_key: 'example-feed',
		source_url: 'https://example.com/feed.xml',
		etag: null,
		last_modified: null,
	});

	const insert = db.batches[0]?.find((statement) => statement.sql.includes('INSERT INTO items'));
	assert.ok(insert);
	assert.match(insert.sql, /original_url/);
	assert.equal(insert.values[8], 'https://example.com/posts/first-item');
});

test('fetchAndStoreRssFeed unwraps FeedBlitz item and content links to the original destinations', async () => {
	installFeedFetch(FEEDBLITZ_WRAPPED_FEED_XML);
	const db = new RecordingDb();
	const env = {
		DB: db,
		BASE_URL: 'https://pigeon.example',
		ITEMS_PER_FEED: '25',
		API_PASSWORD: 'secret-password',
	};

	await fetchAndStoreRssFeed(env as never, {
		feed_key: 'feeds-feedblitz-com-marginalrevolution',
		source_url: 'https://feeds.feedblitz.com/marginalrevolution',
		etag: null,
		last_modified: null,
	});

	const insert = db.batches[0]?.find((statement) => statement.sql.includes('INSERT INTO items'));
	assert.ok(insert);
	assert.match(insert.sql, /excluded\.feed_key LIKE '%feedblitz%'/);
	assert.equal(
		insert.values[8],
		'https://marginalrevolution.com/?p=93071',
	);
	assert.match(insert.values[6] as string, /href="https:\/\/x\.com\/patrickc\/status\/2058931538029662435"/);
	assert.match(
		insert.values[6] as string,
		/href="https:\/\/marginalrevolution\.com\/marginalrevolution\/2026\/05\/new-aesthetics-awards\.html"/,
	);
	assert.doesNotMatch(insert.values[6] as string, /feeds\.feedblitz\.com\/~\/t/);
});

test('fetchAndStoreRssFeed resolves relative RSS item and content links against the feed site', async () => {
	installFeedFetch(RELATIVE_LINK_FEED_XML);
	const db = new RecordingDb();
	const env = {
		DB: db,
		BASE_URL: 'https://pigeon.example',
		ITEMS_PER_FEED: '25',
		API_PASSWORD: 'secret-password',
	};

	await fetchAndStoreRssFeed(env as never, {
		feed_key: 'relative-feed',
		source_url: 'https://example.com/feed.xml',
		etag: null,
		last_modified: null,
	});

	const insert = db.batches[0]?.find((statement) => statement.sql.includes('INSERT INTO items'));
	assert.ok(insert);
	assert.equal(insert.values[8], 'https://example.com/blog/posts/relative-item');
	assert.match(insert.values[6] as string, /href="https:\/\/example\.com\/blog\/about"/);
	assert.match(insert.values[6] as string, /src="https:\/\/example\.com\/blog\/images\/hero\.jpg"/);
});

test('fetchAndStoreRssFeed preserves relative media and enclosure links in article content', async () => {
	installFeedFetch(RELATIVE_MEDIA_FEED_XML);
	const db = new RecordingDb();
	const env = {
		DB: db,
		BASE_URL: 'https://pigeon.example',
		ITEMS_PER_FEED: '25',
		API_PASSWORD: 'secret-password',
	};

	await fetchAndStoreRssFeed(env as never, {
		feed_key: 'relative-media-feed',
		source_url: 'https://example.com/feed.xml',
		etag: null,
		last_modified: null,
	});

	const insert = db.batches[0]?.find((statement) => statement.sql.includes('INSERT INTO items'));
	assert.ok(insert);
	assert.match(insert.values[6] as string, /src="https:\/\/example\.com\/images\/hero\.jpg"/);
	assert.match(insert.values[6] as string, /href="https:\/\/example\.com\/audio\/episode\.mp3"/);
});

test('unwrapFeedBlitzUrl tolerates malformed numeric HTML entities', () => {
	assert.equal(
		unwrapFeedBlitzUrl('https://feeds.feedblitz.com/~/t/0/0/feed/~https://example.com/posts/&#9999999999;'),
		'https://example.com/posts/&#9999999999;',
	);
});

test('resolveRssItemUrl does not fall back to unrelated same-site links for FeedBlitz items', () => {
	const resolved = resolveRssItemUrl({
		itemGuid: 'feedblitz-item-1',
		itemLink: 'https://feeds.feedblitz.com/~/957246533/0/example~Important-article.html',
		content: `
			<p><a href="https://example.com/about">About</a></p>
			<p><a href="https://example.com/archive">Archive</a></p>
		`,
		title: 'Important article',
		feedSiteUrl: 'https://example.com/',
		feedSourceUrl: 'https://feeds.feedblitz.com/example',
	});

	assert.equal(resolved, null);
});

test('resolveRssItemUrl uses embedded FeedBlitz tracking targets when present', () => {
	const resolved = resolveRssItemUrl({
		itemGuid: 'feedblitz-item-direct',
		itemLink: 'https://feeds.feedblitz.com/~/t/0/0/example/~https://example.com/posts/embedded-target',
		content: '<p>No permalink footer.</p>',
		title: 'Embedded Target',
		feedSiteUrl: 'https://example.com/',
		feedSourceUrl: 'https://feeds.feedblitz.com/example',
	});

	assert.equal(resolved, 'https://example.com/posts/embedded-target');
});

test('resolveRssItemUrl accepts same-site title links across www and non-www hosts', () => {
	const resolved = resolveRssItemUrl({
		itemGuid: 'feedblitz-item-2',
		itemLink: 'https://feeds.feedblitz.com/~/957246533/0/example~Hello-World-Update.html',
		content: '<p><a href="https://www.example.com/posts/hello-world-update">Hello World Update</a></p>',
		title: 'Hello World Update',
		feedSiteUrl: 'https://example.com/',
		feedSourceUrl: 'https://feeds.feedblitz.com/example',
	});

	assert.equal(resolved, 'https://www.example.com/posts/hello-world-update');
});

test('resolveRssItemUrl prefers a self-referential post permalink when FeedBlitz anchor text is generic', () => {
	const resolved = resolveRssItemUrl({
		itemGuid: 'feedblitz-item-3',
		itemLink: 'https://feeds.feedblitz.com/~/957246533/0/example~Hello-World-Update.html',
		content: `
			<p>
				The post <a href="https://example.com/posts/hello-world-update">Read here</a> appeared first on
				<a href="https://example.com/">Example</a>.
			</p>
		`,
		title: 'Hello World Update',
		feedSiteUrl: 'https://example.com/',
		feedSourceUrl: 'https://feeds.feedblitz.com/example',
	});

	assert.equal(resolved, 'https://example.com/posts/hello-world-update');
});

test('fetchAndStoreRssFeed refreshes parent feed metadata after successful imports', async () => {
	installFeedFetch();
	const db = new RecordingDb();
	const env = {
		DB: db,
		BASE_URL: 'https://pigeon.example',
		ITEMS_PER_FEED: '25',
		API_PASSWORD: 'secret-password',
	};

	await fetchAndStoreRssFeed(env as never, {
		feed_key: 'example-feed',
		source_url: 'https://example.com/feed.xml',
		etag: null,
		last_modified: null,
	});

	const metadataUpdate = db.batches[0]?.find(
		(statement) =>
			statement.sql.includes('UPDATE feeds') &&
			statement.sql.includes('last_item_at') &&
			statement.sql.includes('item_count'),
	);

	assert.ok(metadataUpdate, 'expected feed metadata update for last_item_at and item_count');
	// The statement names site_url only when the fetched link differs from the stored one.
	const siteUrlAt = metadataUpdate.sql.indexOf('site_url = ?');
	assert.notEqual(siteUrlAt, -1);
	assert.equal(metadataUpdate.values[metadataUpdate.sql.slice(0, siteUrlAt).split('?').length - 1], 'https://example.com/');
});

test('RSS excerpts decode HTML entities once and preserve literal entity examples', () => {
	assert.equal(htmlToBoundedText('<p>&amp;lt;code&amp;gt; &amp;amp; &amp;#x1f4aa; &#x1f4aa; &#38;amp;</p>'), '&lt;code&gt; &amp; &#x1f4aa; 💪 &amp;');
});

test('fetchAndStoreRssFeed scopes message dedupe identity to the feed key', async () => {
	installFeedFetch();
	const db = new RecordingDb();
	const env = {
		DB: db,
		BASE_URL: 'https://pigeon.example',
		ITEMS_PER_FEED: '25',
		API_PASSWORD: 'secret-password',
	};

	await fetchAndStoreRssFeed(env as never, {
		feed_key: 'feed-one',
		source_url: 'https://example.com/feed-one.xml',
		etag: null,
		last_modified: null,
	});
	await fetchAndStoreRssFeed(env as never, {
		feed_key: 'feed-two',
		source_url: 'https://example.com/feed-two.xml',
		etag: null,
		last_modified: null,
	});

	const firstInsert = db.batches[0]?.find((statement) => statement.sql.includes('INSERT INTO items'));
	const secondInsert = db.batches[1]?.find((statement) => statement.sql.includes('INSERT INTO items'));

	assert.ok(firstInsert);
	assert.ok(secondInsert);
	assert.notEqual(firstInsert.values[1], secondInsert.values[1]);
});

test('fetchAndStoreRssFeed keeps fallback message ids compact when guid and link are missing', async () => {
	installFeedFetch(FEED_WITHOUT_GUID_OR_LINK_XML);
	const db = new RecordingDb();
	const env = {
		DB: db,
		BASE_URL: 'https://pigeon.example',
		ITEMS_PER_FEED: '25',
		API_PASSWORD: 'secret-password',
	};
	const feed = {
		feed_key: 'fallback-feed',
		source_url: 'https://example.com/fallback.xml',
		etag: null,
		last_modified: null,
	};

	await fetchAndStoreRssFeed(env as never, feed);
	await fetchAndStoreRssFeed(env as never, feed);

	const firstInsert = db.batches[0]?.find((statement) => statement.sql.includes('INSERT INTO items'));
	const secondInsert = db.batches[1]?.find((statement) => statement.sql.includes('INSERT INTO items'));

	assert.ok(firstInsert);
	assert.ok(secondInsert);

	const firstMessageId = firstInsert.values[1];
	const secondMessageId = secondInsert.values[1];

	assert.equal(typeof firstMessageId, 'string');
	assert.equal(firstMessageId, secondMessageId);
	assert.ok((firstMessageId as string).length < 100, 'expected compact fallback message id');
	assert.doesNotMatch(firstMessageId as string, /Long article body/);
});

test('subscribeToFeed distinguishes feeds that only differ by query string', async () => {
	installFeedFetch();
	const { env, store } = createSubscriptionEnv();

	const first = await subscribeToFeed(env as never, 'https://example.com/feed.xml?tag=alpha');
	const second = await subscribeToFeed(env as never, 'https://example.com/feed.xml?tag=beta');

	assert.notEqual(first.feed_key, second.feed_key);
	assert.equal(store.feeds.size, 2);
	assert.equal(store.feeds.get(first.feed_key)?.site_url, 'https://example.com/');
	assert.equal(store.feeds.get(second.feed_key)?.site_url, 'https://example.com/');
});

test('subscribeToFeed does not collide for the reproduced query-string hash collision pair', async () => {
	installFeedFetch();
	const { env, store } = createSubscriptionEnv();

	const first = await subscribeToFeed(env as never, 'https://example.com/feed.xml?tag=f3edjb34');
	const second = await subscribeToFeed(env as never, 'https://example.com/feed.xml?tag=gmocv9i5');

	assert.notEqual(first.feed_key, second.feed_key);
	assert.equal(store.feeds.size, 2);
	assert.equal(store.feeds.get(first.feed_key)?.site_url, 'https://example.com/');
	assert.equal(store.feeds.get(second.feed_key)?.site_url, 'https://example.com/');
});

test('handleGreaderRequest wires quick-add requests through to subscription creation', async () => {
	installFeedFetch();
	const { env } = createSubscriptionEnv();
	const token = await generateApiToken(env.API_PASSWORD);
	const request = new Request(
		'https://pigeon.example/reader/api/0/subscription/quickadd?quickadd=https%3A%2F%2Fexample.com%2Ffeed.xml%3Ftag%3Dalpha',
		{
			headers: {
				Authorization: `GoogleLogin auth=pigeon/${token}`,
			},
		},
	);

	const response = await handleGreaderRequest(request, env as never);
	assert.equal(response.status, 200);

	const payload = await response.json();
	assert.equal(payload.query, 'https://example.com/feed.xml?tag=alpha');
	assert.equal(payload.numResults, 1);
	assert.equal(payload.streamId, 'feed/1');
	assert.equal(payload.streamName, 'Example Feed');
	assert.equal(payload.isNew, true);

	const duplicateResponse = await handleGreaderRequest(
		new Request(request.url, { headers: request.headers }),
		env as never,
	);
	const duplicatePayload = await duplicateResponse.json();
	assert.equal(duplicatePayload.streamId, 'feed/1');
	assert.equal(duplicatePayload.isNew, false);
});


test('content link rewriting only changes real URL attributes', () => {
 const html = `<p>Example: href=&quot;/example&quot; and src=&quot;/image.png&quot;</p><a title="Example href='/literal' > text" data-href="/custom" href="/real">Link</a><img alt="src='/example.png'" data-src="/lazy.png" src=/real.png>`;
 assert.equal(rewriteRssContentLinks(html, 'https://example.com/feed.xml'), `<p>Example: href=&quot;/example&quot; and src=&quot;/image.png&quot;</p><a title="Example href='/literal' > text" data-href="/custom" href="https://example.com/real">Link</a><img alt="src='/example.png'" data-src="/lazy.png" src="https://example.com/real.png">`);
});


test('content link rewriting leaves comments and raw-text examples intact', () => {
 const examples = '<a href="/example">text</a>';
 const comment = `<!-- ${examples} -->`;
 const raw = ['script', 'style', 'textarea', 'title', 'xmp', 'iframe', 'noembed', 'noframes'].map((name) => `<${name}>${examples}</${name}>`).join('');
 assert.equal(rewriteRssContentLinks(`${comment}${raw}<a href="/real">Real</a>`, 'https://example.com/'), `${comment}${raw}<a href="https://example.com/real">Real</a>`);
 assert.equal(rewriteRssContentLinks(`<!-- unfinished ${examples}`, 'https://example.com/'), `<!-- unfinished ${examples}`);
});


test('self-closing SVG style does not suppress later real content links', () => {
 assert.equal(rewriteRssContentLinks('<svg><style/><image href="/icon.svg"/></svg><a href="/story">Story</a>', 'https://example.com/feed.xml'), '<svg><style/><image href="https://example.com/icon.svg"/></svg><a href="https://example.com/story">Story</a>');
});


test('self-closing slashes keep ordinary HTML raw-text elements open', () => {
 for (const name of ['script', 'style']) {
  const html = `<${name}/><a href="/literal">example</a></${name}><a href="/real">Real</a>`;
  assert.equal(rewriteRssContentLinks(html, 'https://example.com/'), `<${name}/><a href="/literal">example</a></${name}><a href="https://example.com/real">Real</a>`);
  for (const container of ['foreignObject', 'desc', 'title']) {
   const nested = `<svg><${container}>${html}</${container}><style/><image href="/icon.svg"/></svg>`;
   assert.equal(rewriteRssContentLinks(nested, 'https://example.com/'), `<svg><${container}><${name}/><a href="/literal">example</a></${name}><a href="https://example.com/real">Real</a></${container}><style/><image href="https://example.com/icon.svg"/></svg>`);
  }
 }
});


test('RSS URL callbacks keep entity decoding and attribute escaping intact', () => {
 assert.equal(rewriteRssContentLinks(`<p><a href='/story?a=1&amp;b=2'>Story</a><img src="/image?name=A&#38;format=svg"></p>`, 'https://example.com/feed.xml'), `<p><a href='https://example.com/story?a=1&amp;b=2'>Story</a><img src="https://example.com/image?name=A&amp;format=svg"></p>`);
});


test('MathML self-closing elements leave later links active and HTML integration text stays literal', () => {
 const base = 'https://example.com/';
 assert.equal(rewriteRssContentLinks('<math><style/><title/><mtext>Math</mtext></math><a href="/real">Real</a>', base), '<math><style/><title/><mtext>Math</mtext></math><a href="https://example.com/real">Real</a>');
 for (const container of ['mi', 'mo', 'mn', 'ms', 'mtext', 'annotation-xml encoding="text/html"', "annotation-xml encoding='application/xhtml+xml'"]) {
  const name = container.split(' ')[0];
  const source = `<math><${container}><script/><a href="/literal">Example</a></script><a href="/real">Real</a></${name}></math><a href="/outside">Outside</a>`;
  const expected = `<math><${container}><script/><a href="/literal">Example</a></script><a href="https://example.com/real">Real</a></${name}></math><a href="https://example.com/outside">Outside</a>`;
  assert.equal(rewriteRssContentLinks(source, base), expected);
 }
});


test('Math annotation MIME references decode once without changing attribute bytes', () => {
 for (const encoding of ['text/html', 'text&#47;html', 'text&#x2F;html', 't&#101;xt/html', 'text&sol;html', 'text&#47html', 'application&sol;xhtml&plus;xml', 'application&#47;xhtml&#43;xml']) {
  const source = `<math><annotation-xml encoding="${encoding}"><script/><a href="/literal">Example</a></script><a href="/real">Real</a></annotation-xml></math>`;
  const expected = `<math><annotation-xml encoding="${encoding}"><script/><a href="/literal">Example</a></script><a href="https://example.com/real">Real</a></annotation-xml></math>`;
  assert.equal(rewriteRssContentLinks(source, 'https://example.com/'), expected, encoding);
 }
});

test('Math annotation unknown and double-escaped MIME references remain foreign', () => {
 for (const encoding of ['text&amp;#47;html', 'text&amp;sol;html', 'text&SOL;html', 'text&#9999999999;html', 'text&#xD800;html']) {
  const source = `<math><annotation-xml encoding="${encoding}"><script/><a href="/literal">Example</a></script></annotation-xml></math>`;
  assert.equal(rewriteRssContentLinks(source, 'https://example.com/'), `<math><annotation-xml encoding="${encoding}"><script/><a href="https://example.com/literal">Example</a></script></annotation-xml></math>`, encoding);
 }
});

test('RSS refresh upserts bump content_version only when the stored article changes', async () => {
	const database = new DatabaseSync(':memory:');
	database.exec(readFileSync(new URL('../04-storage/SCHEMA.sql', import.meta.url), 'utf8'));
	database.exec("INSERT INTO feeds (feed_key, display_name, source_type, source_url) VALUES ('versioned', 'Versioned', 'rss', 'https://example.com/feed.xml')");
	const db = {
		prepare(sql: string) {
			const statement = database.prepare(sql);
			return { bind: (...values: never[]) => ({ run: async () => statement.run(...values) }) };
		},
	} as unknown as D1Database;
	const refresh = async (content: string) => {
		const statements = await buildRssItemStatements(
			db,
			'versioned',
			{ link: 'https://example.com/', sourceUrl: 'https://example.com/feed.xml' },
			[{ guid: 'item-1', title: 'Versioned item', link: 'https://example.com/posts/1', content, attachments: [] }],
			'2026-03-20T12:00:00.000Z',
			{ updateExisting: true },
		);
		for (const statement of statements) await statement.run();
		return (database.prepare("SELECT content_version FROM items WHERE feed_key = 'versioned'").get() as { content_version: number }).content_version;
	};

	assert.equal(await refresh('<p>First body</p>'), 0);
	assert.equal(await refresh('<p>First body</p>'), 0);
	assert.equal(await refresh('<p>Second body</p>'), 1);
	assert.equal(await refresh('<p>Second body</p>'), 1);
	database.exec("UPDATE items SET is_read = 1, is_starred = 1 WHERE feed_key = 'versioned'");
	assert.equal(await refresh('<p>Second body</p>'), 1);
	database.close();
});
