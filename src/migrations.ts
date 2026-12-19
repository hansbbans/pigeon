import { errorMessage } from './shared';
import type { Env } from './types';

const REQUIRED_SCHEMA_VERSION = '20';
const REQUIRED_SCHEMA_VERSION_NUMBER = Number(REQUIRED_SCHEMA_VERSION);
const LEGACY_SYNC_SCHEMA_VERSION = 12;
const RETENTION_INDEX_SCHEMA_VERSION = 13;
const STATUS_TRIGGER_SCHEMA_VERSION = 14;
const CONTENT_VERSION_SCHEMA_VERSION = 15;
const ITEM_METADATA_SCHEMA_VERSION = 16;
const READING_LOG_SCHEMA_VERSION = 17;
const UNREAD_STREAM_SCHEMA_VERSION = 18;
const PAYWALL_FLAG_SCHEMA_VERSION = 19;

// v20: editions, links and followed stories stay outside article sync.
export const DAILY_EDITIONS_TABLE_SQL = `CREATE TABLE IF NOT EXISTS daily_editions (
		   edition_date TEXT NOT NULL,
		   budget_minutes INTEGER NOT NULL,
		   payload_json TEXT NOT NULL,
		   total_new_articles INTEGER NOT NULL DEFAULT 0,
		   total_sources INTEGER NOT NULL DEFAULT 0,
		   generated_at TEXT NOT NULL,
		   completed_at TEXT,
		   PRIMARY KEY (edition_date, budget_minutes)
		 )`;
export const DAILY_EDITIONS_GENERATED_INDEX_SQL =
	'CREATE INDEX IF NOT EXISTS idx_daily_editions_generated ON daily_editions(generated_at DESC)';

export const ITEM_LINKS_TABLE_SQL = `CREATE TABLE IF NOT EXISTS item_links (
		   id TEXT PRIMARY KEY,
		   item_id TEXT NOT NULL,
		   feed_key TEXT NOT NULL,
		   canonical_url TEXT NOT NULL,
		   raw_url TEXT NOT NULL,
		   domain TEXT NOT NULL,
		   anchor_text TEXT,
		   context_snippet TEXT,
		   is_sponsored INTEGER NOT NULL DEFAULT 0,
		   received_at TEXT NOT NULL,
		   UNIQUE(item_id, canonical_url)
		 )`;
export const ITEM_LINKS_CANONICAL_INDEX_SQL =
	'CREATE INDEX IF NOT EXISTS idx_item_links_canonical ON item_links(canonical_url, received_at DESC)';
export const ITEM_LINKS_RECENT_INDEX_SQL =
	'CREATE INDEX IF NOT EXISTS idx_item_links_recent ON item_links(received_at DESC, is_sponsored, feed_key)';
export const ITEM_LINKS_ITEM_INDEX_SQL =
	'CREATE INDEX IF NOT EXISTS idx_item_links_item ON item_links(item_id)';

export const ITEM_LINK_SCANS_TABLE_SQL = `CREATE TABLE IF NOT EXISTS item_link_scans (
		   item_id TEXT PRIMARY KEY,
		   scanned_at TEXT NOT NULL
		 )`;
export const ITEM_LINK_SCANS_SCANNED_INDEX_SQL =
	'CREATE INDEX IF NOT EXISTS idx_item_link_scans_scanned ON item_link_scans(scanned_at DESC)';

export const FOLLOWED_STORIES_TABLE_SQL = `CREATE TABLE IF NOT EXISTS followed_stories (
		   id TEXT PRIMARY KEY,
		   title TEXT NOT NULL,
		   query_terms_json TEXT NOT NULL,
		   seed_item_id TEXT,
		   cadence TEXT NOT NULL DEFAULT 'material_changes',
		   status TEXT NOT NULL DEFAULT 'active',
		   resolved_at TEXT,
		   last_viewed_at TEXT,
		   created_at TEXT NOT NULL,
		   updated_at TEXT NOT NULL
		 )`;
export const FOLLOWED_STORIES_STATUS_INDEX_SQL =
	'CREATE INDEX IF NOT EXISTS idx_followed_stories_status ON followed_stories(status, updated_at DESC)';

// v19: items.is_paywalled, set by every writer of a body, so payloads without
// a body (the library listing, For You's content=none) can still say which
// articles are paywalled. This index finds the rows stored before v19 for the
// cron backfill (src/paywall-backfill.ts) and empties as it works.
export const PAYWALL_PENDING_INDEX_SQL =
	'CREATE INDEX IF NOT EXISTS idx_items_paywall_pending ON items(received_at DESC) WHERE is_paywalled IS NULL AND content_pruned_at IS NULL';

// v18: the unread reading list reads every column it lists (date, feed, read,
// star, body version) from this index alone. Those columns sit after the body
// in each row, so with the old date-only index every listed story walked its
// body's overflow pages: about 100 ms cold for a 1,000-story page.
export const UNREAD_STREAM_INDEX_SQL =
	'CREATE INDEX IF NOT EXISTS idx_items_unread_stream ON items(received_at DESC, feed_key, is_read, is_starred, content_version) WHERE is_read = 0';

// v17: the reading log. One append-only table for what the reader was shown
// and did, kept apart from engagement_events so new kinds of event need no
// schema change: event_type is validated in src/reading-log.ts, not by a
// CHECK. No foreign keys, so the history outlives a deleted article or feed.
export const READING_LOG_TABLE_SQL = `CREATE TABLE IF NOT EXISTS reading_log (
		   id TEXT PRIMARY KEY,
		   event_key TEXT NOT NULL UNIQUE,
		   event_type TEXT NOT NULL,
		   item_id TEXT,
		   feed_key TEXT,
		   client_family TEXT NOT NULL DEFAULT 'other',
		   view TEXT,
		   position INTEGER,
		   value REAL,
		   session_id TEXT,
		   metadata_json TEXT,
		   occurred_at TEXT NOT NULL,
		   created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
		 )`;

// v16 adds the reading-length and saved-item metadata columns to the article
// trigger. Their writers are single items (a reported count, a fetched video
// duration, a saved page), so the body each event resends stays small.
const ARTICLE_UPDATE_SYNC_TRIGGER_V16 = `CREATE TRIGGER IF NOT EXISTS trg_sync_article_update
		 AFTER UPDATE OF feed_key, subject, from_name, html_content, text_content, original_url, received_at, content_pruned_at,
		   word_count, media_kind, duration_seconds, author, published_at, image_url, site_name, extraction_state ON items BEGIN
		   INSERT INTO sync_changes (entity_type, entity_id) VALUES ('article', NEW.id);
		 END`;

const FEED_MIGRATION_COLUMNS = [
	"source_type TEXT NOT NULL DEFAULT 'email'",
	'source_url TEXT',
	'fetch_interval_minutes INTEGER DEFAULT 60',
	'last_fetched_at TEXT',
	'fetch_error TEXT',
	'etag TEXT',
	'last_modified TEXT',
	'icon_url TEXT',
	'site_url TEXT',
	'canonical_url TEXT',
	'feed_format TEXT',
	'next_fetch_at TEXT',
	'last_attempt_at TEXT',
	'last_success_at TEXT',
	'consecutive_failures INTEGER NOT NULL DEFAULT 0',
	'last_http_status INTEGER',
	'retry_after_at TEXT',
	'content_hash TEXT',
	'conditional_checked_at TEXT',
	'refresh_lease_until TEXT',
	'refresh_lease_token TEXT',
	'last_refresh_outcome TEXT',
	'last_fetch_duration_ms INTEGER',
	'stale_archived INTEGER NOT NULL DEFAULT 0',
];

const ITEM_METADATA_COLUMNS_V16 = [
	'word_count INTEGER',
	'media_kind TEXT',
	'duration_seconds INTEGER',
	'author TEXT',
	'published_at TEXT',
	'image_url TEXT',
	'site_name TEXT',
	'extraction_state TEXT',
];

// A status write without a mutation id must not report the previous mutation's
// id; the mutation path sets mutation_id after updating items.
const ITEMS_UPDATE_STATUS_TRIGGER = `CREATE TRIGGER IF NOT EXISTS trg_items_update_status
			 AFTER UPDATE OF is_read, is_starred ON items
			 WHEN COALESCE(OLD.is_read, 0) <> COALESCE(NEW.is_read, 0)
			   OR COALESCE(OLD.is_starred, 0) <> COALESCE(NEW.is_starred, 0)
			 BEGIN
			   INSERT INTO item_statuses (account_id, item_id, is_read, is_starred, updated_at, version)
			   VALUES ('default', NEW.id, COALESCE(NEW.is_read, 0), COALESCE(NEW.is_starred, 0), datetime('now'), 1)
			   ON CONFLICT(account_id, item_id) DO UPDATE SET
			     is_read = excluded.is_read,
			     is_starred = excluded.is_starred,
			     updated_at = excluded.updated_at,
			     version = item_statuses.version + 1,
			     mutation_id = NULL;
			 END`;

const migrationPromises = new WeakMap<D1Database, Promise<void>>();

interface TableInfoRow {
	name: string;
}

function isDuplicateColumnError(error: unknown, columnName: string): boolean {
	const message = errorMessage(error);
	return message.includes('duplicate column name') && message.includes(columnName);
}

export async function ensureDatabaseSchema(env: Env): Promise<void> {
	const existing = migrationPromises.get(env.DB);
	if (existing) {
		return existing;
	}

	const migration = runDatabaseMigrations(env.DB).catch((error) => {
		migrationPromises.delete(env.DB);
		throw error;
	});
	migrationPromises.set(env.DB, migration);
	return migration;
}

async function runDatabaseMigrations(db: D1Database): Promise<void> {
	await db.prepare('CREATE TABLE IF NOT EXISTS _meta (key TEXT PRIMARY KEY, value TEXT)').run();
	await db.prepare("INSERT OR IGNORE INTO _meta (key, value) VALUES ('schema_version', '0')").run();

	const schemaVersionRow = await db
		.prepare("SELECT value FROM _meta WHERE key = 'schema_version'")
		.first<{ value: string | null }>();
	const persistedVersionValue = schemaVersionRow?.value;
	const persistedVersion = parsePersistedSchemaVersion(persistedVersionValue);
	if (persistedVersion > REQUIRED_SCHEMA_VERSION_NUMBER) {
		throw new Error(
			`Cannot migrate Pigeon database: unsupported newer schema version ${persistedVersionValue}; this Worker supports schema version ${REQUIRED_SCHEMA_VERSION}.`,
		);
	}
	if (persistedVersion === REQUIRED_SCHEMA_VERSION_NUMBER) {
		return;
	}

	// Earlier migrations rebuild triggers. A v19 database only needs the additive batch below.
	if (persistedVersion < PAYWALL_FLAG_SCHEMA_VERSION) {
		await migrateThroughV19(db, persistedVersion);
	}

	await db.batch([
		db.prepare(DAILY_EDITIONS_TABLE_SQL),
		db.prepare(DAILY_EDITIONS_GENERATED_INDEX_SQL),
		db.prepare(ITEM_LINKS_TABLE_SQL),
		db.prepare(ITEM_LINKS_CANONICAL_INDEX_SQL),
		db.prepare(ITEM_LINKS_RECENT_INDEX_SQL),
		db.prepare(ITEM_LINKS_ITEM_INDEX_SQL),
		db.prepare(ITEM_LINK_SCANS_TABLE_SQL),
		db.prepare(ITEM_LINK_SCANS_SCANNED_INDEX_SQL),
		db.prepare(FOLLOWED_STORIES_TABLE_SQL),
		db.prepare(FOLLOWED_STORIES_STATUS_INDEX_SQL),
		db
			.prepare("UPDATE _meta SET value = ? WHERE key = 'schema_version' AND value = ?")
			.bind(REQUIRED_SCHEMA_VERSION, String(PAYWALL_FLAG_SCHEMA_VERSION)),
	]);
}

async function migrateThroughV19(db: D1Database, persistedVersion: number): Promise<void> {
	const feedColumns = await getTableColumns(db, 'feeds');
	if (feedColumns.size === 0) {
		throw new Error(
			'Cannot migrate Pigeon database: missing feeds table. Initialize the database with 04-storage/SCHEMA.sql first.',
		);
	}

	for (const column of FEED_MIGRATION_COLUMNS) {
		await addColumnIfMissing(db, feedColumns, 'feeds', column);
	}

	await db
		.prepare(
			`CREATE INDEX IF NOT EXISTS idx_feeds_next_fetch
			  ON feeds(source_type, last_fetched_at)
			  WHERE source_type = 'rss' AND is_active = 1`,
		)
		.run();
	await db
		.prepare(
			`CREATE INDEX IF NOT EXISTS idx_feeds_refresh_due
			  ON feeds(next_fetch_at, last_attempt_at)
			  WHERE source_type = 'rss' AND is_active = 1`,
		)
		.run();
	await db
		.prepare(
			`CREATE UNIQUE INDEX IF NOT EXISTS idx_feeds_canonical_url
			  ON feeds(canonical_url)
			  WHERE canonical_url IS NOT NULL`,
		)
		.run();

	const itemColumns = await getTableColumns(db, 'items');
	if (itemColumns.size === 0) {
		throw new Error(
			'Cannot migrate Pigeon database: missing items table. Initialize the database with 04-storage/SCHEMA.sql first.',
		);
	}
	await addColumnIfMissing(db, itemColumns, 'items', 'original_url TEXT');
	await addColumnIfMissing(db, itemColumns, 'items', 'content_pruned_at TEXT');

	await db
		.prepare(
			`CREATE TABLE IF NOT EXISTS feed_url_aliases (
			  alias_url TEXT PRIMARY KEY,
			  feed_key TEXT NOT NULL,
			  canonical_url TEXT NOT NULL,
			  discovered_at TEXT NOT NULL DEFAULT (datetime('now')),
			  FOREIGN KEY (feed_key) REFERENCES feeds(feed_key) ON DELETE CASCADE
			)`,
		)
		.run();
	await db
		.prepare('CREATE INDEX IF NOT EXISTS idx_feed_url_aliases_feed ON feed_url_aliases(feed_key)')
		.run();

	await db
		.prepare(
			`CREATE TABLE IF NOT EXISTS refresh_activity (
			  id TEXT PRIMARY KEY,
			  feed_key TEXT NOT NULL,
			  attempted_at TEXT NOT NULL,
			  completed_at TEXT NOT NULL,
			  outcome TEXT NOT NULL,
			  http_status INTEGER,
			  duration_ms INTEGER NOT NULL,
			  items_added INTEGER NOT NULL DEFAULT 0,
			  response_bytes INTEGER,
			  error_code TEXT,
			  error_message TEXT,
			  retry_at TEXT,
			  FOREIGN KEY (feed_key) REFERENCES feeds(feed_key) ON DELETE CASCADE,
			  CHECK (outcome IN ('success', 'not_modified', 'unchanged', 'rate_limited', 'http_error', 'parse_error', 'network_error', 'rejected', 'lease_lost'))
			)`,
		)
		.run();
	await db
		.prepare('CREATE INDEX IF NOT EXISTS idx_refresh_activity_feed ON refresh_activity(feed_key, attempted_at DESC)')
		.run();
	await db
		.prepare('CREATE INDEX IF NOT EXISTS idx_refresh_activity_attempted ON refresh_activity(attempted_at DESC)')
		.run();

	await db
		.prepare(
			`CREATE TABLE IF NOT EXISTS item_statuses (
			  account_id TEXT NOT NULL DEFAULT 'default',
			  item_id TEXT NOT NULL,
			  is_read INTEGER NOT NULL DEFAULT 0,
			  is_starred INTEGER NOT NULL DEFAULT 0,
			  updated_at TEXT NOT NULL DEFAULT (datetime('now')),
			  version INTEGER NOT NULL DEFAULT 1,
			  mutation_id TEXT,
			  PRIMARY KEY (account_id, item_id),
			  FOREIGN KEY (item_id) REFERENCES items(id) ON DELETE CASCADE,
			  CHECK (is_read IN (0, 1)),
			  CHECK (is_starred IN (0, 1))
			)`,
		)
		.run();
	await db
		.prepare('CREATE INDEX IF NOT EXISTS idx_item_statuses_sync ON item_statuses(account_id, version, item_id)')
		.run();
	await db
		.prepare(
			`CREATE TRIGGER IF NOT EXISTS trg_items_insert_status
			 AFTER INSERT ON items
			 WHEN NEW.id IS NOT NULL
			 BEGIN
			   INSERT OR IGNORE INTO item_statuses (account_id, item_id, is_read, is_starred, updated_at)
			   VALUES ('default', NEW.id, COALESCE(NEW.is_read, 0), COALESCE(NEW.is_starred, 0), datetime('now'));
			 END`,
		)
		.run();
	await db.prepare(ITEMS_UPDATE_STATUS_TRIGGER).run();

	await db
		.prepare(
			`CREATE TABLE IF NOT EXISTS feed_tags (
			  feed_key TEXT NOT NULL,
			  label TEXT NOT NULL,
			  created_at TEXT NOT NULL DEFAULT (datetime('now')),
			  PRIMARY KEY (feed_key, label),
			  FOREIGN KEY (feed_key) REFERENCES feeds(feed_key)
			)`,
		)
		.run();
	await db.prepare('CREATE INDEX IF NOT EXISTS idx_feed_tags_label ON feed_tags(label, feed_key)').run();

	await db
		.prepare(
			`CREATE TABLE IF NOT EXISTS engagement_events (
			  id TEXT PRIMARY KEY,
			  event_key TEXT NOT NULL UNIQUE,
			  item_id TEXT,
			  feed_key TEXT,
			  event_type TEXT NOT NULL,
			  client_family TEXT NOT NULL DEFAULT 'other',
			  value REAL,
			  duration_seconds REAL,
			  scroll_depth REAL,
			  destination_host TEXT,
			  occurred_at TEXT NOT NULL,
			  created_at TEXT NOT NULL DEFAULT (datetime('now')),
			  metadata_json TEXT,
			  FOREIGN KEY (item_id) REFERENCES items(id),
			  FOREIGN KEY (feed_key) REFERENCES feeds(feed_key),
			  CHECK (event_type IN (
			    'explicit_open', 'active_reading', 'scroll_depth', 'outbound_link',
			    'star', 'unstar', 'more_like_this', 'not_interested',
			    'read', 'unread', 'bulk_mark_all_read'
			  )),
			  CHECK (client_family IN ('pigeon', 'reeder_classic', 'netnewswire', 'other')),
			  CHECK (scroll_depth IS NULL OR (scroll_depth >= 0 AND scroll_depth <= 1)),
			  CHECK (duration_seconds IS NULL OR (duration_seconds >= 0 AND duration_seconds <= 86400))
			)`,
		)
		.run();
	await addColumnIfMissing(db, undefined, 'engagement_events', 'destination_host TEXT');
	await db.prepare('CREATE INDEX IF NOT EXISTS idx_engagement_events_feed ON engagement_events(feed_key, event_type, occurred_at DESC)').run();
	await db.prepare('CREATE INDEX IF NOT EXISTS idx_engagement_events_item ON engagement_events(item_id, event_type, occurred_at DESC)').run();
	await db.prepare('CREATE INDEX IF NOT EXISTS idx_engagement_events_occurred ON engagement_events(occurred_at DESC)').run();

	// The sync log comes last: its triggers depend on the v6-v9 tables above,
	// and its one-time seed must see every existing status row.
	await db
		.prepare(
			`CREATE TABLE IF NOT EXISTS sync_changes (
			  sequence INTEGER PRIMARY KEY AUTOINCREMENT,
			  entity_type TEXT NOT NULL,
			  entity_id TEXT NOT NULL,
			  operation TEXT NOT NULL DEFAULT 'upsert',
			  changed_at TEXT NOT NULL DEFAULT (datetime('now')),
			  CHECK (entity_type IN ('feed', 'article', 'status')),
			  CHECK (operation IN ('upsert', 'delete'))
			)`,
		)
		.run();
	await db.prepare('CREATE INDEX IF NOT EXISTS idx_sync_changes_sequence ON sync_changes(sequence)').run();
	await db
		.prepare(
			`CREATE TABLE IF NOT EXISTS mutation_receipts (
			  account_id TEXT NOT NULL DEFAULT 'default',
			  mutation_id TEXT NOT NULL,
			  mutation_kind TEXT NOT NULL,
			  applied_at TEXT NOT NULL DEFAULT (datetime('now')),
			  result_json TEXT NOT NULL,
			  PRIMARY KEY (account_id, mutation_id)
			)`,
		)
		.run();
	await db
		.prepare('CREATE INDEX IF NOT EXISTS idx_mutation_receipts_applied ON mutation_receipts(account_id, applied_at DESC)')
		.run();

	if (persistedVersion < LEGACY_SYNC_SCHEMA_VERSION) {
		// D1 executes batch statements sequentially and atomically. The private
		// claim is visible only inside this transaction, so a concurrent wrapper
		// that observed the same old version cannot run any source backfill after
		// this batch commits.
		const schemaVersionClaim = `__pigeon_schema_v${LEGACY_SYNC_SCHEMA_VERSION}_claim_${crypto.randomUUID()}`;
		const syncTriggerStatements = syncTriggers();
		const migrationBatch = [
			db.prepare('CREATE INDEX IF NOT EXISTS idx_sync_changes_entity ON sync_changes(entity_type, entity_id)'),
			db
				.prepare(
					"UPDATE _meta SET value = ? WHERE key = 'schema_version' AND value = ?",
				)
				.bind(schemaVersionClaim, String(persistedVersion)),
			...syncTriggerStatements.map((trigger) =>
				db.prepare(`DROP TRIGGER IF EXISTS ${syncTriggerName(trigger)}`),
			),
			db
				.prepare(
					`INSERT OR IGNORE INTO item_statuses (account_id, item_id, is_read, is_starred, updated_at)
					 SELECT 'default', i.id, COALESCE(i.is_read, 0), COALESCE(i.is_starred, 0), COALESCE(i.created_at, datetime('now'))
					 FROM (SELECT 1 FROM _meta m
					        WHERE m.key = 'schema_version' AND m.value = ?) claim
					 CROSS JOIN items i
					 WHERE i.id IS NOT NULL`,
				)
				.bind(schemaVersionClaim),
			...(feedColumns.has('category')
				? [
						db
							.prepare(
								`INSERT OR IGNORE INTO feed_tags (feed_key, label)
								 SELECT f.feed_key, f.category
								 FROM (SELECT 1 FROM _meta m
								        WHERE m.key = 'schema_version' AND m.value = ?) claim
								 CROSS JOIN feeds f
								 WHERE f.category IS NOT NULL AND f.category <> ''`,
							)
							.bind(schemaVersionClaim),
				  ]
				: []),
			db
				.prepare(
					`INSERT INTO sync_changes (entity_type, entity_id)
					 SELECT 'feed', f.feed_key
					 FROM (SELECT 1 FROM _meta m
					        WHERE m.key = 'schema_version' AND m.value = ?) claim
					 CROSS JOIN feeds f
					 WHERE NOT EXISTS (
					   SELECT 1 FROM sync_changes c
					    WHERE c.entity_type = 'feed' AND c.entity_id = f.feed_key
					 )`,
				)
				.bind(schemaVersionClaim),
			db
				.prepare(
					`INSERT INTO sync_changes (entity_type, entity_id)
					 SELECT 'article', i.id
					 FROM (SELECT 1 FROM _meta m
					        WHERE m.key = 'schema_version' AND m.value = ?) claim
					 CROSS JOIN items i
					 WHERE i.id IS NOT NULL
					   AND NOT EXISTS (
					     SELECT 1 FROM sync_changes c
					      WHERE c.entity_type = 'article' AND c.entity_id = i.id
					   )`,
				)
				.bind(schemaVersionClaim),
			db
				.prepare(
					`INSERT INTO sync_changes (entity_type, entity_id)
					 SELECT 'status', s.item_id
					 FROM (SELECT 1 FROM _meta m
					        WHERE m.key = 'schema_version' AND m.value = ?) claim
					 CROSS JOIN item_statuses s
					 WHERE s.account_id = 'default'
					   AND NOT EXISTS (
					     SELECT 1 FROM sync_changes c
					      WHERE c.entity_type = 'status' AND c.entity_id = s.item_id
					   )`,
				)
				.bind(schemaVersionClaim),
			...syncTriggerStatements.map((trigger) => db.prepare(trigger)),
			db
				.prepare(
					"UPDATE _meta SET value = ? WHERE key = 'schema_version' AND value = ?",
				)
				.bind(String(LEGACY_SYNC_SCHEMA_VERSION), schemaVersionClaim),
		];
		await db.batch(migrationBatch);
	}

	await db.batch([
		db.prepare('CREATE INDEX IF NOT EXISTS idx_sync_changes_entity ON sync_changes(entity_type, entity_id)'),
		db.prepare('DROP INDEX IF EXISTS idx_items_unread'),
		db.prepare('DROP INDEX IF EXISTS idx_refresh_activity_feed'),
		db.prepare(
			`CREATE TABLE IF NOT EXISTS maintenance_state (
			  job_name TEXT PRIMARY KEY,
			  completed_day TEXT,
			  claimed_day TEXT,
			  claim_token TEXT,
			  lease_until TEXT,
			  cursor_feed_key TEXT
			)`,
		),
		db.prepare("INSERT OR IGNORE INTO maintenance_state (job_name) VALUES ('daily_retention')"),
		db.prepare(
			'CREATE INDEX IF NOT EXISTS idx_items_retention_rank ON items(feed_key, datetime(received_at) DESC, id DESC)',
		),
		db.prepare(
			'CREATE INDEX IF NOT EXISTS idx_items_retention_candidates ON items(feed_key, datetime(received_at), id) WHERE content_pruned_at IS NULL AND is_read = 1 AND is_starred = 0',
		),
		db.prepare('CREATE INDEX IF NOT EXISTS idx_items_starred_date ON items(received_at DESC) WHERE is_starred = 1'),
		db.prepare('CREATE INDEX IF NOT EXISTS idx_items_read_date ON items(received_at DESC) WHERE is_read = 1'),
		db.prepare(
			'CREATE INDEX IF NOT EXISTS idx_refresh_activity_feed ON refresh_activity(feed_key, attempted_at DESC, id DESC)',
		),
		db
			.prepare(
				"UPDATE _meta SET value = ? WHERE key = 'schema_version' AND value = ?",
			)
			.bind(String(RETENTION_INDEX_SCHEMA_VERSION), String(LEGACY_SYNC_SCHEMA_VERSION)),
	]);

	// v14: databases created before v14 keep the old trigger because of IF NOT EXISTS.
	await db.batch([
		db.prepare('DROP TRIGGER IF EXISTS trg_items_update_status'),
		db.prepare(ITEMS_UPDATE_STATUS_TRIGGER),
		db
			.prepare(
				"UPDATE _meta SET value = ? WHERE key = 'schema_version' AND value = ?",
			)
			.bind(String(STATUS_TRIGGER_SCHEMA_VERSION), String(RETENTION_INDEX_SCHEMA_VERSION)),
	]);

	// v15: per-item body versions for first-party clients, and a covering
	// unread index so unread-count never reads the row pages that hold bodies.
	await addColumnIfMissing(db, itemColumns, 'items', 'content_version INTEGER NOT NULL DEFAULT 0');
	await db.batch([
		db.prepare('DROP INDEX IF EXISTS idx_items_unread_feed'),
		db.prepare(
			'CREATE INDEX IF NOT EXISTS idx_items_unread_feed_date ON items(feed_key, received_at DESC) WHERE is_read = 0',
		),
		db
			.prepare(
				"UPDATE _meta SET value = ? WHERE key = 'schema_version' AND value = ?",
			)
			.bind(String(CONTENT_VERSION_SCHEMA_VERSION), String(STATUS_TRIGGER_SCHEMA_VERSION)),
	]);

	// v16: reading-length and saved-item metadata, transcripts fetched on
	// request, and a partial index for the YouTube duration backfill.
	for (const column of ITEM_METADATA_COLUMNS_V16) {
		await addColumnIfMissing(db, itemColumns, 'items', column);
	}
	await db.batch([
		db.prepare(
			`CREATE TABLE IF NOT EXISTS item_transcripts (
			   item_id TEXT PRIMARY KEY,
			   language TEXT,
			   html TEXT NOT NULL,
			   text TEXT NOT NULL,
			   content_sha256 TEXT,
			   created_at TEXT NOT NULL DEFAULT (datetime('now')),
			   FOREIGN KEY (item_id) REFERENCES items(id) ON DELETE CASCADE
			 )`,
		),
		db.prepare(
			"CREATE INDEX IF NOT EXISTS idx_items_video_duration_pending ON items(received_at DESC) WHERE media_kind = 'video' AND duration_seconds IS NULL",
		),
		// Tag existing YouTube feed items so the duration backfill finds them.
		// YouTube Atom entries are stored with canonical watch URLs. This runs
		// before the trigger gains media_kind, so it adds no sync events; a
		// database already at v16 has that trigger and must skip it.
		...(persistedVersion < ITEM_METADATA_SCHEMA_VERSION
			? [db.prepare(
				`UPDATE items SET media_kind = 'video'
				 WHERE media_kind IS NULL AND content_pruned_at IS NULL
				   AND original_url LIKE 'https://www.youtube.com/watch?v=%'
				   AND feed_key IN (
				     SELECT feed_key FROM feeds
				     WHERE source_type = 'rss' AND source_url LIKE 'https://www.youtube.com/feeds/videos.xml?%'
				   )`,
			)]
			: []),
		db.prepare('DROP TRIGGER IF EXISTS trg_sync_article_update'),
		db.prepare(ARTICLE_UPDATE_SYNC_TRIGGER_V16),
		db
			.prepare(
				"UPDATE _meta SET value = ? WHERE key = 'schema_version' AND value = ?",
			)
			.bind(String(ITEM_METADATA_SCHEMA_VERSION), String(CONTENT_VERSION_SCHEMA_VERSION)),
	]);

	await db.batch([
		db.prepare(READING_LOG_TABLE_SQL),
		db.prepare(
			'CREATE INDEX IF NOT EXISTS idx_reading_log_item ON reading_log(item_id, event_type, occurred_at DESC)',
		),
		db.prepare('CREATE INDEX IF NOT EXISTS idx_reading_log_occurred ON reading_log(occurred_at DESC)'),
		db
			.prepare(
				"UPDATE _meta SET value = ? WHERE key = 'schema_version' AND value = ?",
			)
			.bind(String(READING_LOG_SCHEMA_VERSION), String(ITEM_METADATA_SCHEMA_VERSION)),
	]);

	await db.batch([
		db.prepare('DROP INDEX IF EXISTS idx_items_unread_date'),
		db.prepare(UNREAD_STREAM_INDEX_SQL),
		db
			.prepare(
				"UPDATE _meta SET value = ? WHERE key = 'schema_version' AND value = ?",
			)
			.bind(String(UNREAD_STREAM_SCHEMA_VERSION), String(READING_LOG_SCHEMA_VERSION)),
	]);

	// The column is not in the article sync trigger, so neither this nor the
	// backfill that fills it adds sync events.
	await addColumnIfMissing(db, itemColumns, 'items', 'is_paywalled INTEGER');
	await db.batch([
		db.prepare(PAYWALL_PENDING_INDEX_SQL),
		db
			.prepare(
				"UPDATE _meta SET value = ? WHERE key = 'schema_version' AND value = ?",
			)
			.bind(String(PAYWALL_FLAG_SCHEMA_VERSION), String(UNREAD_STREAM_SCHEMA_VERSION)),
	]);
}

function parsePersistedSchemaVersion(value: unknown): number {
	if (typeof value !== 'string' || !/^(0|[1-9]\d*)$/.test(value)) {
		throw new Error(`Cannot migrate Pigeon database: malformed schema version ${String(value)}`);
	}

	const parsed = Number(value);
	if (!Number.isSafeInteger(parsed)) {
		throw new Error(`Cannot migrate Pigeon database: schema version is out of range (${value})`);
	}
	return parsed;
}

function syncTriggers(): string[] {
	return [
		`CREATE TRIGGER IF NOT EXISTS trg_sync_feed_insert AFTER INSERT ON feeds BEGIN
		   INSERT INTO sync_changes (entity_type, entity_id) VALUES ('feed', NEW.feed_key);
		 END`,
		`CREATE TRIGGER IF NOT EXISTS trg_sync_feed_update
		 AFTER UPDATE OF display_name, custom_title, source_url, site_url, icon_url, is_active ON feeds BEGIN
		   INSERT INTO sync_changes (entity_type, entity_id) VALUES ('feed', NEW.feed_key);
		 END`,
		`CREATE TRIGGER IF NOT EXISTS trg_sync_feed_delete AFTER DELETE ON feeds BEGIN
		   INSERT INTO sync_changes (entity_type, entity_id, operation) VALUES ('feed', OLD.feed_key, 'delete');
		 END`,
		`CREATE TRIGGER IF NOT EXISTS trg_sync_feed_tag_insert AFTER INSERT ON feed_tags BEGIN
		   INSERT INTO sync_changes (entity_type, entity_id) VALUES ('feed', NEW.feed_key);
		 END`,
		`CREATE TRIGGER IF NOT EXISTS trg_sync_feed_tag_delete AFTER DELETE ON feed_tags BEGIN
		   INSERT INTO sync_changes (entity_type, entity_id) VALUES ('feed', OLD.feed_key);
		 END`,
		`CREATE TRIGGER IF NOT EXISTS trg_sync_article_insert AFTER INSERT ON items BEGIN
		   INSERT INTO sync_changes (entity_type, entity_id) VALUES ('article', NEW.id);
		 END`,
		`CREATE TRIGGER IF NOT EXISTS trg_sync_article_update
		 AFTER UPDATE OF feed_key, subject, from_name, html_content, text_content, original_url, received_at, content_pruned_at ON items BEGIN
		   INSERT INTO sync_changes (entity_type, entity_id) VALUES ('article', NEW.id);
		 END`,
		`CREATE TRIGGER IF NOT EXISTS trg_sync_article_delete AFTER DELETE ON items BEGIN
		   INSERT INTO sync_changes (entity_type, entity_id, operation) VALUES ('article', OLD.id, 'delete');
		 END`,
		`CREATE TRIGGER IF NOT EXISTS trg_sync_status_insert AFTER INSERT ON item_statuses BEGIN
		   INSERT INTO sync_changes (entity_type, entity_id) VALUES ('status', NEW.item_id);
		 END`,
		`CREATE TRIGGER IF NOT EXISTS trg_sync_status_update
		 AFTER UPDATE OF is_read, is_starred, version, mutation_id ON item_statuses BEGIN
		   INSERT INTO sync_changes (entity_type, entity_id) VALUES ('status', NEW.item_id);
		 END`,
	];
}

function syncTriggerName(trigger: string): string {
	const match = /^CREATE TRIGGER IF NOT EXISTS ([a-z0-9_]+)/.exec(trigger);
	if (!match) {
		throw new Error('Cannot migrate Pigeon database: invalid sync trigger definition');
	}
	return match[1];
}

async function getTableColumns(db: D1Database, tableName: 'feeds' | 'items'): Promise<Set<string>> {
	const { results } = await db.prepare(`PRAGMA table_info(${tableName})`).all<TableInfoRow>();
	return new Set(results.map((row) => row.name));
}

async function addColumnIfMissing(
	db: D1Database,
	columns: Set<string> | undefined,
	tableName: 'feeds' | 'items' | 'engagement_events',
	columnDefinition: string,
): Promise<void> {
	const columnName = columnDefinition.split(/\s+/, 1)[0];
	if (columns?.has(columnName)) {
		return;
	}

	try {
		await db.prepare(`ALTER TABLE ${tableName} ADD COLUMN ${columnDefinition}`).run();
	} catch (error) {
		if (!isDuplicateColumnError(error, columnName)) {
			throw error;
		}
	}
	columns?.add(columnName);
}
