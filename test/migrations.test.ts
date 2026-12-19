import * as assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { afterEach, test } from 'node:test';
import { DatabaseSync } from 'node:sqlite';

import app from '../src/index';
import { ensureDatabaseSchema, PAYWALL_PENDING_INDEX_SQL, UNREAD_STREAM_INDEX_SQL } from '../src/migrations';
import {
	createLegacySchemaState,
	createCurrentSchemaState,
	maybeHandleSchemaAll,
	maybeHandleSchemaFirst,
	maybeHandleSchemaRun,
	type SchemaState,
} from './schema-test-helpers';

const FEED_SQL =
	"SELECT feed_key, display_name, from_email, custom_title, source_type, source_url, site_url, icon_url, last_item_at FROM feeds WHERE feed_key = ? AND is_active = 1 AND source_type <> 'saved'";

const ITEMS_SQL =
	'SELECT id, message_id, subject, html_content, text_content, original_url, from_name, from_email, received_at FROM items WHERE feed_key = ? ORDER BY received_at DESC, id DESC LIMIT ?';

const RAW_EMAIL = [
	'From: "Example Sender" <sender@example.com>',
	'To: pigeon@example.com',
	'Subject: Migration check',
	'Date: Wed, 01 Apr 2026 10:00:00 +0000',
	'Message-ID: <migration@example.com>',
	'MIME-Version: 1.0',
	'Content-Type: text/html; charset=UTF-8',
	'',
	'<html><body><a href="https://example.com/posts/migration-check">Read</a></body></html>',
].join('\r\n');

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
    </item>
  </channel>
</rss>`;

const originalFetch = globalThis.fetch;

afterEach(() => {
	globalThis.fetch = originalFetch;
});

function missingColumnError(columnName: string): Error {
	return new Error(`no such column: ${columnName}`);
}

type SeedKind = 'feed' | 'article' | 'status';
type LegacyBackfillKind = 'itemStatus' | 'feedTag';

interface SeedMetrics {
	statements: Record<SeedKind, number>;
	inserted: Record<SeedKind, number>;
	sourceRowsRead: Record<SeedKind, number>;
}

function createSeedMetrics(): SeedMetrics {
	return {
		statements: { feed: 0, article: 0, status: 0 },
		inserted: { feed: 0, article: 0, status: 0 },
		sourceRowsRead: { feed: 0, article: 0, status: 0 },
	};
}

interface LegacyBackfillMetrics {
	statements: Record<LegacyBackfillKind, number>;
	inserted: Record<LegacyBackfillKind, number>;
	sourceRowsRead: Record<LegacyBackfillKind, number>;
}

function createLegacyBackfillMetrics(): LegacyBackfillMetrics {
	return {
		statements: { itemStatus: 0, feedTag: 0 },
		inserted: { itemStatus: 0, feedTag: 0 },
		sourceRowsRead: { itemStatus: 0, feedTag: 0 },
	};
}

interface VersionReadBarrier {
	wait(): Promise<void>;
}

function createVersionReadBarrier(expectedReads: number): VersionReadBarrier {
	let readCount = 0;
	let release!: () => void;
	const released = new Promise<void>((resolve) => {
		release = resolve;
	});

	return {
		wait(): Promise<void> {
			readCount += 1;
			if (readCount >= expectedReads) {
				release();
			}
			return released;
		},
	};
}

interface SqliteD1SharedState {
	batchTail: Promise<void>;
	versionReadBarrier: VersionReadBarrier;
}

interface SqliteStatementSnapshot {
	sql: string;
	values: unknown[];
}

function seedKindForSql(sql: string): SeedKind | null {
	if (!sql.startsWith('INSERT INTO sync_changes')) {
		return null;
	}
	if (sql.includes("SELECT 'feed'")) return 'feed';
	if (sql.includes("SELECT 'article'")) return 'article';
	if (sql.includes("SELECT 'status'")) return 'status';
	return null;
}

function sourceTableForSeed(kind: SeedKind): string {
	return kind === 'feed' ? 'feeds' : kind === 'article' ? 'items' : 'item_statuses';
}

function legacyBackfillKindForSql(sql: string): LegacyBackfillKind | null {
	if (sql.startsWith('INSERT OR IGNORE INTO item_statuses') && sql.includes('CROSS JOIN items')) {
		return 'itemStatus';
	}
	if (sql.startsWith('INSERT OR IGNORE INTO feed_tags') && sql.includes('CROSS JOIN feeds')) {
		return 'feedTag';
	}
	return null;
}

function sourceTableForLegacyBackfill(kind: LegacyBackfillKind): string {
	return kind === 'itemStatus' ? 'items' : 'feeds';
}

class SqliteMigrationStatement {
	private values: unknown[] = [];

	constructor(
		private readonly database: DatabaseSync,
		private readonly sql: string,
		private readonly versionReadBarrier: VersionReadBarrier,
		private readonly executedSql: SqliteStatementSnapshot[],
	) {}

	bind(...values: unknown[]): this {
		this.values = values;
		return this;
	}

	snapshot(): SqliteStatementSnapshot {
		return { sql: this.sql, values: [...this.values] };
	}

	async first<T>(): Promise<T | null> {
		const row = (this.database.prepare(this.sql).get(...this.values) as T | undefined) ?? null;
		if (this.sql === "SELECT value FROM _meta WHERE key = 'schema_version'") {
			await this.versionReadBarrier.wait();
		}
		return row;
	}

	async all<T>(): Promise<{ results: T[] }> {
		return { results: this.database.prepare(this.sql).all(...this.values) as T[] };
	}

	async run(): Promise<{ meta: { changes: number } }> {
		this.executedSql.push(this.snapshot());
		const result = this.database.prepare(this.sql).run(...this.values);
		return { meta: { changes: Number(result.changes) } };
	}
}

class SqliteMigrationDatabase {
	readonly metrics = createSeedMetrics();
	readonly legacyBackfillMetrics = createLegacyBackfillMetrics();
	readonly executedSql: SqliteStatementSnapshot[] = [];
	readonly batches: SqliteStatementSnapshot[][] = [];

	constructor(
		private readonly database: DatabaseSync,
		private readonly shared: SqliteD1SharedState,
	) {}

	prepare(sql: string): SqliteMigrationStatement {
		return new SqliteMigrationStatement(this.database, sql, this.shared.versionReadBarrier, this.executedSql);
	}

	async batch(statements: SqliteMigrationStatement[]): Promise<Array<{ meta: { changes: number } }>> {
		const previousBatch = this.shared.batchTail;
		let release!: () => void;
		this.shared.batchTail = new Promise<void>((resolve) => {
			release = resolve;
		});
		await previousBatch;

		this.batches.push(statements.map((statement) => statement.snapshot()));
		this.database.exec('BEGIN IMMEDIATE');
		try {
			const results: Array<{ meta: { changes: number } }> = [];
			for (const statement of statements) {
				const snapshot = statement.snapshot();
				const kind = seedKindForSql(snapshot.sql);
				const legacyBackfillKind = legacyBackfillKindForSql(snapshot.sql);
				if (kind || legacyBackfillKind) {
					const currentVersion = this.database.prepare(
						"SELECT value FROM _meta WHERE key = 'schema_version'",
					).get() as { value: string } | undefined;
					const claim = String(snapshot.values[0] ?? '');
					if (currentVersion?.value === claim) {
						const sourceTable = kind
							? sourceTableForSeed(kind)
							: sourceTableForLegacyBackfill(legacyBackfillKind!);
						const sourceCount = this.database.prepare(`SELECT COUNT(*) AS count FROM ${sourceTable}`).get() as {
							count: number;
						};
						if (kind) {
							this.metrics.sourceRowsRead[kind] += Number(sourceCount.count);
						} else {
							this.legacyBackfillMetrics.sourceRowsRead[legacyBackfillKind!] += Number(sourceCount.count);
						}
					}
				}

				const result = await statement.run();
				if (kind) {
					this.metrics.statements[kind] += 1;
					this.metrics.inserted[kind] += result.meta.changes;
				}
				if (legacyBackfillKind) {
					this.legacyBackfillMetrics.statements[legacyBackfillKind] += 1;
					this.legacyBackfillMetrics.inserted[legacyBackfillKind] += result.meta.changes;
				}
				results.push(result);
			}
			this.database.exec('COMMIT');
			return results;
		} catch (error) {
			this.database.exec('ROLLBACK');
			throw error;
		} finally {
			release();
		}
	}
}

class FailingV13MigrationDatabase extends SqliteMigrationDatabase {
	async batch(statements: SqliteMigrationStatement[]): Promise<Array<{ meta: { changes: number } }>> {
		if (statements.some((statement) => statement.sql.startsWith('CREATE TABLE IF NOT EXISTS maintenance_state'))) {
			throw new Error('simulated v13 migration failure');
		}
		return super.batch(statements);
	}
}

class LegacySchemaStatement {
	readonly sql: string;
	private readonly state: SchemaState;
	private readonly mode: 'feed' | 'email' | 'scheduled';
	private boundValues: unknown[] = [];

	constructor(sql: string, state: SchemaState, mode: LegacySchemaStatement['mode']) {
		this.sql = sql;
		this.state = state;
		this.mode = mode;
	}

	bind(...values: unknown[]): this {
		this.boundValues = values;
		return this;
	}

	snapshot(): { sql: string; values: unknown[] } {
		return {
			sql: this.sql,
			values: [...this.boundValues],
		};
	}

	async first<T>(): Promise<T | null> {
		const schema = maybeHandleSchemaFirst<T>(this.sql, this.boundValues, this.state);
		if (schema.handled) {
			return schema.value;
		}

		if (this.mode === 'scheduled' && this.sql.includes('SELECT cursor_feed_key')) {
			if (
				this.state.hasMaintenanceStateTable &&
				this.state.maintenanceClaimedDay === String(this.boundValues[1] ?? '') &&
				this.state.maintenanceClaimToken === String(this.boundValues[2] ?? '')
			) {
				return { cursor_feed_key: this.state.maintenanceCursorFeedKey } as T;
			}
			return null;
		}

		if (this.mode === 'feed' && this.sql === FEED_SQL) {
			if (!this.state.feedColumns.has('site_url')) {
				throw missingColumnError('site_url');
			}

			this.state.operations.push('feed-select');
			return {
				feed_key: 'example-feed',
				display_name: 'Example Feed',
				from_email: 'feed@example.com',
				custom_title: null,
				source_url: 'https://example.com/feed.xml',
				site_url: 'https://example.com/',
				icon_url: null,
				last_item_at: '2026-03-27T12:34:56.000Z',
			} as T;
		}

		throw new Error(`Unexpected SQL in first(): ${this.sql}`);
	}

	async all<T>(): Promise<{ results: T[] }> {
		const schema = maybeHandleSchemaAll<T>(this.sql, this.state);
		if (schema.handled) {
			return { results: schema.results };
		}
		if (this.mode === 'feed' && this.sql.includes('AS content_revision')) {
			if (!this.state.hasSyncChangesTable) throw new Error('no such table: sync_changes');
			return { results: [{ id: 'item-1', content_revision: 1 }] as T[] };
		}

		if (this.mode === 'feed' && this.sql === ITEMS_SQL) {
			if (!this.state.itemColumns.has('original_url')) {
				throw missingColumnError('original_url');
			}

			this.state.operations.push('item-select');
			return {
				results: [
					{
						id: 'item-1',
						message_id: 'message-1',
						subject: 'First item',
						html_content: '<p>Hello world</p>',
						text_content: null,
						original_url: 'https://example.com/posts/first-item',
						from_name: 'Example Feed',
						from_email: 'feed@example.com',
						received_at: '2026-03-27T12:34:56.000Z',
					},
				] as T[],
			};
		}

		if (
			this.mode === 'scheduled' &&
			this.sql.includes('SELECT feed_key, source_url, site_url, etag, last_modified, fetch_interval_minutes')
		) {
			this.state.operations.push('cron-select');
			return {
				results: [
					{
						feed_key: 'example-feed',
						source_url: 'https://example.com/feed.xml',
						etag: null,
						last_modified: null,
						fetch_interval_minutes: 60,
					},
				] as T[],
			};
		}

		if (this.mode === 'scheduled' && this.sql.startsWith('SELECT feed_key FROM feeds')) {
			return { results: [{ feed_key: 'example-feed' }] as T[] };
		}

		if (this.mode === 'email' && this.sql.includes('FROM routing_rules')) {
			return { results: [] as T[] };
		}

		throw new Error(`Unexpected SQL in all(): ${this.sql}`);
	}

	async run(): Promise<void | { meta: { changes: number } }> {
		if (maybeHandleSchemaRun(this.sql, this.boundValues, this.state)) {
			return;
		}

		if (this.mode === 'scheduled' && this.sql.startsWith('UPDATE feeds SET last_fetched_at')) {
			this.state.operations.push('cron-update');
			return;
		}

		if (this.mode === 'scheduled' && this.sql.startsWith('UPDATE maintenance_state')) {
			if (this.sql.includes('SET claimed_day = ?, claim_token = ?, lease_until = ?')) {
				const [day, token, leaseUntil, jobName, expectedDay, now] = this.boundValues.map(String);
				const leaseAvailable =
					this.state.maintenanceClaimedDay === null ||
					this.state.maintenanceClaimToken === null ||
					this.state.maintenanceLeaseUntil === null ||
					this.state.maintenanceLeaseUntil <= now;
				const dayAvailable =
					this.state.maintenanceCompletedDay === null ||
					this.state.maintenanceCompletedDay < expectedDay;
				if (this.state.hasMaintenanceStateTable && jobName === 'daily_retention' && dayAvailable && leaseAvailable) {
					this.state.maintenanceClaimedDay = day;
					this.state.maintenanceClaimToken = token;
					this.state.maintenanceLeaseUntil = leaseUntil;
					this.state.operations.push('cron-retention-claim');
					return { meta: { changes: 1 } };
				}
				this.state.operations.push('cron-retention-loser');
				return { meta: { changes: 0 } };
			}

			if (this.sql.includes('SET completed_day = ?')) {
				const [day, cursorFeedKey, jobName, claimedDay, token] = this.boundValues;
				if (
					this.state.hasMaintenanceStateTable &&
					String(jobName) === 'daily_retention' &&
					this.state.maintenanceClaimedDay === String(claimedDay) &&
					this.state.maintenanceClaimToken === String(token)
				) {
					this.state.maintenanceCompletedDay = String(day);
					this.state.maintenanceCursorFeedKey = cursorFeedKey === null ? null : String(cursorFeedKey);
					this.state.maintenanceClaimedDay = null;
					this.state.maintenanceClaimToken = null;
					this.state.maintenanceLeaseUntil = null;
					this.state.operations.push('cron-retention-complete');
					return { meta: { changes: 1 } };
				}
				return { meta: { changes: 0 } };
			}

			if (this.sql.includes('SET claimed_day = NULL')) {
				const [jobName, claimedDay, token] = this.boundValues.map(String);
				if (
					this.state.hasMaintenanceStateTable &&
					jobName === 'daily_retention' &&
					this.state.maintenanceClaimedDay === claimedDay &&
					this.state.maintenanceClaimToken === token
				) {
					this.state.maintenanceClaimedDay = null;
					this.state.maintenanceClaimToken = null;
					this.state.maintenanceLeaseUntil = null;
					this.state.operations.push('cron-retention-release');
					return { meta: { changes: 1 } };
				}
				return { meta: { changes: 0 } };
			}
		}

		if (this.mode === 'scheduled' && this.sql.includes('SET refresh_lease_until = ?')) {
			this.state.operations.push('cron-lease');
			return { meta: { changes: 1 } };
		}

		if (this.mode === 'scheduled' && this.sql.startsWith('DELETE FROM refresh_activity')) {
			this.state.operations.push('cron-prune-activity');
			return;
		}

		if (this.mode === 'scheduled' && this.sql.startsWith('WITH retention_boundary AS')) {
			this.state.operations.push('cron-prune-content');
			return { meta: { changes: 0 } };
		}

		throw new Error(`Unexpected SQL in run(): ${this.sql}`);
	}
}

class LegacySchemaDb {
	readonly state: SchemaState;
	readonly batches: Array<Array<{ sql: string; values: unknown[] }>> = [];
	private readonly mode: 'feed' | 'email' | 'scheduled';

	constructor(mode: LegacySchemaDb['mode'], state: SchemaState = createLegacySchemaState()) {
		this.mode = mode;
		this.state = state;
	}

	prepare(sql: string): LegacySchemaStatement {
		return new LegacySchemaStatement(sql, this.state, this.mode);
	}

	async batch(statements: LegacySchemaStatement[]): Promise<void | Array<void | { meta: { changes: number } }>> {
		if (statements[0]?.sql === 'DROP INDEX IF EXISTS idx_items_unread_feed') {
			for (const statement of statements) {
				const snapshot = statement.snapshot();
				if (snapshot.sql.startsWith('CREATE INDEX IF NOT EXISTS idx_items_unread_feed_date')) {
					this.state.operations.push('create-unread-feed-date-index');
				} else if (snapshot.sql === "UPDATE _meta SET value = ? WHERE key = 'schema_version' AND value = ?") {
					const nextValue = String(snapshot.values[0] ?? '');
					if (nextValue === '15' && this.state.schemaVersion === String(snapshot.values[1] ?? '')) {
						this.state.schemaVersion = nextValue;
						this.state.operations.push('set-schema-version:15');
					}
				}
			}
			return;
		}

		if (statements[0]?.sql.startsWith('CREATE TABLE IF NOT EXISTS item_transcripts')) {
			for (const statement of statements) {
				const snapshot = statement.snapshot();
				if (snapshot.sql.startsWith('CREATE TABLE IF NOT EXISTS item_transcripts')) {
					this.state.operations.push('create-item_transcripts');
				} else if (snapshot.sql.startsWith('CREATE INDEX IF NOT EXISTS idx_items_')) {
					this.state.operations.push('create-v16-index');
				} else if (snapshot.sql.startsWith('CREATE TRIGGER IF NOT EXISTS trg_sync_article_update')) {
					this.state.operations.push('recreate-article-sync-trigger');
				} else if (snapshot.sql === "UPDATE _meta SET value = ? WHERE key = 'schema_version' AND value = ?") {
					const nextValue = String(snapshot.values[0] ?? '');
					if (nextValue === '16' && this.state.schemaVersion === String(snapshot.values[1] ?? '')) {
						this.state.schemaVersion = nextValue;
						this.state.operations.push('set-schema-version:16');
					}
				}
			}
			return;
		}

		if (statements[0]?.sql.startsWith('CREATE TABLE IF NOT EXISTS daily_editions')) {
			const update = statements.at(-1)?.snapshot();
			if (update?.values[0] === '20' && this.state.schemaVersion === update.values[1]) {
				this.state.schemaVersion = '20';
				this.state.operations.push('set-schema-version:20');
			}
			return;
		}

		if (statements[0]?.sql.startsWith('CREATE INDEX IF NOT EXISTS idx_items_paywall_pending')) {
			for (const statement of statements) {
				const snapshot = statement.snapshot();
				if (snapshot.sql.startsWith('CREATE INDEX IF NOT EXISTS idx_items_paywall_pending')) {
					this.state.operations.push('create-paywall-pending-index');
				} else if (snapshot.sql === "UPDATE _meta SET value = ? WHERE key = 'schema_version' AND value = ?") {
					const nextValue = String(snapshot.values[0] ?? '');
					if (nextValue === '19' && this.state.schemaVersion === String(snapshot.values[1] ?? '')) {
						this.state.schemaVersion = nextValue;
						this.state.operations.push('set-schema-version:19');
					}
				}
			}
			return;
		}

		if (statements[0]?.sql === 'DROP INDEX IF EXISTS idx_items_unread_date') {
			for (const statement of statements) {
				const snapshot = statement.snapshot();
				if (snapshot.sql === 'DROP INDEX IF EXISTS idx_items_unread_date') {
					this.state.operations.push('drop-unread-date-index');
				} else if (snapshot.sql.startsWith('CREATE INDEX IF NOT EXISTS idx_items_unread_stream')) {
					this.state.operations.push('create-unread-stream-index');
				} else if (snapshot.sql === "UPDATE _meta SET value = ? WHERE key = 'schema_version' AND value = ?") {
					const nextValue = String(snapshot.values[0] ?? '');
					if (nextValue === '18' && this.state.schemaVersion === String(snapshot.values[1] ?? '')) {
						this.state.schemaVersion = nextValue;
						this.state.operations.push('set-schema-version:18');
					}
				}
			}
			return;
		}

		if (statements[0]?.sql.startsWith('CREATE TABLE IF NOT EXISTS reading_log')) {
			for (const statement of statements) {
				const snapshot = statement.snapshot();
				if (snapshot.sql.startsWith('CREATE TABLE IF NOT EXISTS reading_log')) {
					this.state.operations.push('create-reading_log');
				} else if (snapshot.sql.startsWith('CREATE INDEX IF NOT EXISTS idx_reading_log_')) {
					this.state.operations.push('create-reading-log-index');
				} else if (snapshot.sql === "UPDATE _meta SET value = ? WHERE key = 'schema_version' AND value = ?") {
					const nextValue = String(snapshot.values[0] ?? '');
					if (nextValue === '17' && this.state.schemaVersion === String(snapshot.values[1] ?? '')) {
						this.state.schemaVersion = nextValue;
						this.state.operations.push('set-schema-version:17');
					}
				}
			}
			return;
		}

		if (statements[0]?.sql === 'DROP TRIGGER IF EXISTS trg_items_update_status') {
			for (const statement of statements) {
				const snapshot = statement.snapshot();
				if (snapshot.sql.startsWith('CREATE TRIGGER IF NOT EXISTS trg_items_update_status')) {
					this.state.operations.push('recreate-status-trigger');
				} else if (snapshot.sql === "UPDATE _meta SET value = ? WHERE key = 'schema_version' AND value = ?") {
					const nextValue = String(snapshot.values[0] ?? '');
					if (nextValue === '14' && this.state.schemaVersion === String(snapshot.values[1] ?? '')) {
						this.state.schemaVersion = nextValue;
						this.state.operations.push('set-schema-version:14');
					}
				}
			}
			return;
		}

		if (statements.some((statement) => statement.sql.startsWith('CREATE TABLE IF NOT EXISTS maintenance_state'))) {
			for (const statement of statements) {
				const snapshot = statement.snapshot();
				if (snapshot.sql.startsWith('CREATE INDEX IF NOT EXISTS idx_sync_changes_entity')) {
					this.state.operations.push('create-sync-entity-index');
				} else if (snapshot.sql.startsWith('CREATE TABLE IF NOT EXISTS maintenance_state')) {
					this.state.hasMaintenanceStateTable = true;
					this.state.operations.push('create-maintenance_state');
				} else if (snapshot.sql.startsWith('INSERT OR IGNORE INTO maintenance_state')) {
					this.state.hasMaintenanceStateTable = true;
					this.state.operations.push('seed-maintenance_state');
				} else if (snapshot.sql.startsWith('CREATE INDEX IF NOT EXISTS idx_items_retention_rank')) {
					this.state.operations.push('create-retention-index');
				} else if (snapshot.sql.startsWith('CREATE INDEX IF NOT EXISTS idx_items_starred_date')) {
					this.state.operations.push('create-starred-index');
				} else if (snapshot.sql === "UPDATE _meta SET value = ? WHERE key = 'schema_version' AND value = ?") {
					const nextValue = String(snapshot.values[0] ?? '');
					const expectedValue = String(snapshot.values[1] ?? '');
					if (nextValue === '13' && this.state.schemaVersion === expectedValue) {
						this.state.schemaVersion = nextValue;
						this.state.operations.push('set-schema-version:13');
					}
				}
			}
			return;
		}

		if (statements[0]?.sql.startsWith('CREATE INDEX IF NOT EXISTS idx_sync_changes_entity')) {
			let claimed = false;
			for (const statement of statements) {
				const snapshot = statement.snapshot();
				if (snapshot.sql.startsWith('CREATE INDEX IF NOT EXISTS idx_sync_changes_entity')) {
					this.state.operations.push('create-sync-entity-index');
					continue;
				}

				if (snapshot.sql === "UPDATE _meta SET value = ? WHERE key = 'schema_version' AND value = ?") {
					const nextValue = String(snapshot.values[0] ?? '');
					const expectedValue = String(snapshot.values[1] ?? '');
					if (nextValue.startsWith('__pigeon_schema_v') && this.state.schemaVersion === expectedValue) {
						this.state.schemaVersion = nextValue;
						claimed = true;
					}
					if (claimed && nextValue === '12' && this.state.schemaVersion === expectedValue) {
						this.state.schemaVersion = nextValue;
						this.state.operations.push('set-schema-version:12');
					}
					continue;
				}

				if (snapshot.sql.startsWith('INSERT INTO sync_changes') && claimed) {
					this.state.operations.push('seed-sync_changes');
				}
			}
			return;
		}

		if (statements.some((statement) => statement.sql.includes('SET completed_day = ?'))) {
			const results: Array<void | { meta: { changes: number } }> = [];
			for (const statement of statements) {
				results.push(await statement.run());
			}
			return results;
		}

		if (!this.state.feedColumns.has('site_url')) {
			throw missingColumnError('site_url');
		}
		if (!this.state.itemColumns.has('original_url')) {
			throw missingColumnError('original_url');
		}
		if (!this.state.hasFeedTagsTable) {
			throw new Error('no such table: feed_tags');
		}

		this.state.operations.push(this.mode === 'scheduled' ? 'rss-batch' : 'email-batch');
		this.batches.push(statements.map((statement) => statement.snapshot()));
	}
}

function createEnv(db: LegacySchemaDb) {
	return {
		API_PASSWORD: 'secret-password',
		BASE_URL: 'https://pigeon.example',
		ITEMS_PER_FEED: '25',
		DB: db,
	};
}

function operationIndex(state: SchemaState, name: string): number {
	return state.operations.indexOf(name);
}

function postMetaMigrationOperations(state: SchemaState): string[] {
	return state.operations.filter((operation) => operation !== 'create-meta' && operation !== 'seed-meta');
}

test('fetch upgrades a legacy schema before reading feed rows that require site_url and original_url', async () => {
	const db = new LegacySchemaDb('feed');

	const response = await app.fetch(
		new Request('https://pigeon.example/feed/example-feed'),
		createEnv(db) as never,
	);

	assert.equal(response.status, 200);
	assert.equal(db.state.schemaVersion, '20');
	assert.equal(db.state.hasEngagementEventsTable, true);
	assert.equal(db.state.hasFeedTagsTable, true);
	assert.equal(db.state.hasFeedUrlAliasesTable, true);
	assert.equal(db.state.hasRefreshActivityTable, true);
	assert.equal(db.state.hasMaintenanceStateTable, true);
	assert.equal(db.state.hasItemStatusesTable, true);
	assert.equal(db.state.hasSyncChangesTable, true);
	assert.equal(db.state.hasMutationReceiptsTable, true);
	assert.ok(operationIndex(db.state, 'add-site_url') !== -1);
	assert.ok(operationIndex(db.state, 'add-original_url') !== -1);
	assert.ok(operationIndex(db.state, 'create-feed_tags') !== -1);
	assert.ok(operationIndex(db.state, 'create-engagement_events') !== -1);
	assert.ok(operationIndex(db.state, 'create-sync-entity-index') !== -1);
	for (const seedIndex of db.state.operations
		.map((operation, index) => (operation === 'seed-sync_changes' ? index : -1))
		.filter((index) => index !== -1)) {
		assert.ok(operationIndex(db.state, 'create-sync-entity-index') < seedIndex);
	}
	assert.ok(operationIndex(db.state, 'add-site_url') < operationIndex(db.state, 'feed-select'));
	assert.ok(operationIndex(db.state, 'add-original_url') < operationIndex(db.state, 'item-select'));
});

test('email upgrades a legacy schema before inserting feed and item rows with site_url and original_url', async () => {
	const db = new LegacySchemaDb('email');

	await app.email(
		{
			from: 'sender@example.com',
			to: 'pigeon@example.com',
			raw: new Blob([RAW_EMAIL]).stream(),
		} as unknown as ForwardableEmailMessage,
		createEnv(db) as never,
		{} as ExecutionContext,
	);

	assert.equal(db.state.schemaVersion, '20');
	assert.equal(db.state.hasEngagementEventsTable, true);
	assert.equal(db.state.hasFeedUrlAliasesTable, true);
	assert.equal(db.state.hasRefreshActivityTable, true);
	assert.equal(db.state.hasMaintenanceStateTable, true);
	assert.equal(db.state.hasItemStatusesTable, true);
	assert.equal(db.state.hasSyncChangesTable, true);
	assert.equal(db.state.hasMutationReceiptsTable, true);
	assert.equal(db.batches.length, 1);
	assert.ok(operationIndex(db.state, 'add-site_url') !== -1);
	assert.ok(operationIndex(db.state, 'add-original_url') !== -1);
	assert.ok(operationIndex(db.state, 'create-feed_tags') !== -1);
	assert.ok(operationIndex(db.state, 'create-engagement_events') !== -1);
	assert.ok(operationIndex(db.state, 'add-site_url') < operationIndex(db.state, 'email-batch'));
	assert.ok(operationIndex(db.state, 'add-original_url') < operationIndex(db.state, 'email-batch'));
});

test('scheduled upgrades a legacy schema before RSS refresh writes site_url and original_url', async () => {
	globalThis.fetch = (async () =>
		new Response(FEED_XML, {
			status: 200,
			headers: {
				'Content-Type': 'application/rss+xml',
				ETag: '"etag-1"',
				'Last-Modified': 'Fri, 20 Mar 2026 12:00:00 GMT',
			},
		})) as typeof fetch;

	const db = new LegacySchemaDb('scheduled');

	await app.scheduled({} as ScheduledController, createEnv(db) as never);

	assert.equal(db.state.schemaVersion, '20');
	assert.equal(db.state.hasEngagementEventsTable, true);
	assert.equal(db.state.hasFeedUrlAliasesTable, true);
	assert.equal(db.state.hasRefreshActivityTable, true);
	assert.equal(db.state.hasMaintenanceStateTable, true);
	assert.equal(db.state.hasItemStatusesTable, true);
	assert.equal(db.state.hasSyncChangesTable, true);
	assert.equal(db.state.hasMutationReceiptsTable, true);
	assert.equal(db.batches.length, 1);
	assert.ok(operationIndex(db.state, 'add-site_url') !== -1);
	assert.ok(operationIndex(db.state, 'add-original_url') !== -1);
	assert.ok(operationIndex(db.state, 'create-feed_tags') !== -1);
	assert.ok(operationIndex(db.state, 'create-engagement_events') !== -1);
	assert.ok(operationIndex(db.state, 'add-site_url') < operationIndex(db.state, 'cron-select'));
	assert.ok(operationIndex(db.state, 'add-original_url') < operationIndex(db.state, 'rss-batch'));
});

test('a fresh DB wrapper skips completed migrations using the persisted schema version', async () => {
	const persistedState = createLegacySchemaState();
	const firstDb = new LegacySchemaDb('feed', persistedState);

	const firstResponse = await app.fetch(
		new Request('https://pigeon.example/feed/example-feed'),
		createEnv(firstDb) as never,
	);

	assert.equal(firstResponse.status, 200);
	assert.equal(persistedState.schemaVersion, '20');
	assert.equal(persistedState.operations.filter((operation) => operation === 'seed-sync_changes').length, 3);

	persistedState.operations.length = 0;
	const secondDb = new LegacySchemaDb('feed', persistedState);
	const secondResponse = await app.fetch(
		new Request('https://pigeon.example/feed/example-feed'),
		createEnv(secondDb) as never,
	);

	assert.equal(secondResponse.status, 200);
	assert.deepEqual(
		persistedState.operations.filter((operation) => operation === 'seed-sync_changes'),
		[],
	);
	assert.deepEqual(postMetaMigrationOperations(persistedState), ['feed-select', 'item-select']);
});

test('a future schema version fails closed before touching an incomplete schema', async () => {
	const state = createLegacySchemaState();
	state.schemaVersion = '99';
	const db = new LegacySchemaDb('feed', state);

	const response = await app.fetch(
		new Request('https://pigeon.example/feed/example-feed'),
		createEnv(db) as never,
	);

	assert.equal(response.status, 503);
	assert.equal(state.schemaVersion, '99');
	assert.equal(state.hasSyncChangesTable, false);
	assert.equal(state.feedColumns.has('site_url'), false);
	assert.deepEqual(postMetaMigrationOperations(state), []);
});

test('a malformed schema version fails safely before migration work', async () => {
	const state = createCurrentSchemaState();
	state.schemaVersion = 'not-a-version';
	const db = new LegacySchemaDb('feed', state);

	const response = await app.fetch(
		new Request('https://pigeon.example/feed/example-feed'),
		createEnv(db) as never,
	);

	assert.equal(response.status, 503);
	assert.equal(state.schemaVersion, 'not-a-version');
	assert.deepEqual(postMetaMigrationOperations(state), []);
});

function createSqliteV11Fixture(): DatabaseSync {
	const database = new DatabaseSync(':memory:');
	database.exec(readFileSync(new URL('../04-storage/SCHEMA.sql', import.meta.url), 'utf8'));
	database.exec(`
		INSERT INTO feeds (feed_key, display_name, source_type, is_active) VALUES
			('feed-a', 'Feed A', 'email', 1),
			('feed-b', 'Feed B', 'rss', 1),
			('feed-c', 'Feed C', 'email', 1);
		INSERT INTO items (id, feed_key, subject, html_content, text_content, message_id, received_at) VALUES
			('article-a', 'feed-a', 'Article A', '<p>A</p>', 'A', 'message-a', '2026-08-01T00:00:00.000Z'),
			('article-b', 'feed-a', 'Article B', '<p>B</p>', 'B', 'message-b', '2026-08-02T00:00:00.000Z'),
			('article-c', 'feed-b', 'Article C', '<p>C</p>', 'C', 'message-c', '2026-08-03T00:00:00.000Z'),
			('article-d', 'feed-c', 'Article D', '<p>D</p>', 'D', 'message-d', '2026-08-04T00:00:00.000Z');
		UPDATE feeds SET category = 'legacy-' || feed_key;
		DELETE FROM item_statuses;
		DELETE FROM feed_tags;
		DELETE FROM sync_changes;
		INSERT INTO sync_changes (entity_type, entity_id) VALUES
			('feed', 'feed-a'),
			('article', 'article-a'),
			('status', 'article-a');
		UPDATE _meta SET value = '11' WHERE key = 'schema_version';
		DROP INDEX idx_sync_changes_entity;
	`);
	return database;
}

test('SQLite v11 migration claims every source backfill once across independent wrappers', async () => {
	const database = createSqliteV11Fixture();
	const shared: SqliteD1SharedState = {
		batchTail: Promise.resolve(),
		versionReadBarrier: createVersionReadBarrier(2),
	};
	const firstDb = new SqliteMigrationDatabase(database, shared);
	const secondDb = new SqliteMigrationDatabase(database, shared);

	await Promise.all([
		ensureDatabaseSchema({ DB: firstDb } as never),
		ensureDatabaseSchema({ DB: secondDb } as never),
	]);

	const wrappers = [firstDb, secondDb];
	const winners = wrappers.filter(
		(wrapper) => Object.values(wrapper.metrics.inserted).some((count) => count > 0),
	);
	assert.equal(winners.length, 1);
	const winner = winners[0];
	assert.deepEqual(winner.metrics.inserted, { feed: 2, article: 3, status: 3 });
	assert.deepEqual(winner.metrics.sourceRowsRead, { feed: 3, article: 4, status: 4 });
	assert.deepEqual(winner.legacyBackfillMetrics.statements, { itemStatus: 1, feedTag: 1 });
	assert.deepEqual(winner.legacyBackfillMetrics.inserted, { itemStatus: 4, feedTag: 3 });
	assert.deepEqual(winner.legacyBackfillMetrics.sourceRowsRead, { itemStatus: 4, feedTag: 3 });

	const loser = wrappers.find((wrapper) => wrapper !== winner);
	assert.ok(loser);
	assert.deepEqual(loser.metrics.inserted, { feed: 0, article: 0, status: 0 });
	assert.deepEqual(loser.metrics.sourceRowsRead, { feed: 0, article: 0, status: 0 });
	assert.deepEqual(loser.legacyBackfillMetrics.statements, { itemStatus: 1, feedTag: 1 });
	assert.deepEqual(loser.legacyBackfillMetrics.inserted, { itemStatus: 0, feedTag: 0 });
	assert.deepEqual(loser.legacyBackfillMetrics.sourceRowsRead, { itemStatus: 0, feedTag: 0 });

	assert.equal(winner.batches.length, 9);
	const migrationBatch = winner.batches[0];
	assert.equal(migrationBatch[0]?.sql, 'CREATE INDEX IF NOT EXISTS idx_sync_changes_entity ON sync_changes(entity_type, entity_id)');
	const entityIndexPosition = migrationBatch.findIndex((statement) => statement.sql.startsWith('CREATE INDEX IF NOT EXISTS idx_sync_changes_entity'));
	const claimPosition = migrationBatch.findIndex((statement) =>
		statement.sql.startsWith("UPDATE _meta SET value = ? WHERE key = 'schema_version' AND value = ?"),
	);
	for (const kind of ['itemStatus', 'feedTag'] as const) {
		const backfillPosition = migrationBatch.findIndex((statement) => legacyBackfillKindForSql(statement.sql) === kind);
		assert.ok(claimPosition < backfillPosition);
	}
	const firstSyncTriggerDropPosition = migrationBatch.findIndex((statement) =>
		statement.sql.startsWith('DROP TRIGGER IF EXISTS trg_sync_'),
	);
	const firstLegacyBackfillPosition = migrationBatch.findIndex((statement) =>
		Boolean(legacyBackfillKindForSql(statement.sql)),
	);
	assert.ok(claimPosition < firstSyncTriggerDropPosition);
	assert.ok(firstSyncTriggerDropPosition < firstLegacyBackfillPosition);
	for (const kind of ['feed', 'article', 'status'] as const) {
		const seedPosition = migrationBatch.findIndex((statement) => seedKindForSql(statement.sql) === kind);
		assert.ok(entityIndexPosition < seedPosition);
	}
	const lastSeedPosition = Math.max(
		...(['feed', 'article', 'status'] as const).map((kind) =>
			migrationBatch.findIndex((statement) => seedKindForSql(statement.sql) === kind),
		),
	);
	const firstSyncTriggerPosition = migrationBatch.findIndex((statement) =>
		statement.sql.startsWith('CREATE TRIGGER IF NOT EXISTS trg_sync_'),
	);
	const finalVersionPosition = migrationBatch.findIndex((statement) => statement.values[0] === '12');
	assert.ok(lastSeedPosition < firstSyncTriggerPosition);
	assert.ok(firstSyncTriggerPosition < finalVersionPosition);

	const schemaVersion = database.prepare(
		"SELECT value FROM _meta WHERE key = 'schema_version'",
	).get() as { value: string };
	assert.equal(schemaVersion.value, '20');

	const indexMigrationBatch = winner.batches[1];
	assert.equal(
		indexMigrationBatch[0]?.sql,
		'CREATE INDEX IF NOT EXISTS idx_sync_changes_entity ON sync_changes(entity_type, entity_id)',
	);
	assert.equal(indexMigrationBatch[1]?.sql, 'DROP INDEX IF EXISTS idx_items_unread');
	assert.equal(indexMigrationBatch[2]?.sql, 'DROP INDEX IF EXISTS idx_refresh_activity_feed');
	assert.match(indexMigrationBatch[3]?.sql ?? '', /^CREATE TABLE IF NOT EXISTS maintenance_state/);
	assert.equal(
		indexMigrationBatch[4]?.sql,
		"INSERT OR IGNORE INTO maintenance_state (job_name) VALUES ('daily_retention')",
	);
	assert.equal(
		indexMigrationBatch[5]?.sql,
		'CREATE INDEX IF NOT EXISTS idx_items_retention_rank ON items(feed_key, datetime(received_at) DESC, id DESC)',
	);
	assert.equal(
		indexMigrationBatch[6]?.sql,
		'CREATE INDEX IF NOT EXISTS idx_items_retention_candidates ON items(feed_key, datetime(received_at), id) WHERE content_pruned_at IS NULL AND is_read = 1 AND is_starred = 0',
	);
	assert.equal(
		indexMigrationBatch[7]?.sql,
		'CREATE INDEX IF NOT EXISTS idx_items_starred_date ON items(received_at DESC) WHERE is_starred = 1',
	);
	// v15 replaces the per-feed unread index and v18 the unread date index, so
	// the v13 block builds neither.
	assert.equal(indexMigrationBatch[8]?.sql, 'CREATE INDEX IF NOT EXISTS idx_items_read_date ON items(received_at DESC) WHERE is_read = 1');
	assert.equal(
		indexMigrationBatch[9]?.sql,
		'CREATE INDEX IF NOT EXISTS idx_refresh_activity_feed ON refresh_activity(feed_key, attempted_at DESC, id DESC)',
	);
	assert.equal(indexMigrationBatch[10]?.sql, "UPDATE _meta SET value = ? WHERE key = 'schema_version' AND value = ?");
	assert.deepEqual(indexMigrationBatch.at(-1)?.values, ['13', '12']);
	const maintenanceRow = database.prepare(
		'SELECT job_name, completed_day, claimed_day, claim_token, lease_until, cursor_feed_key FROM maintenance_state',
	).get() as Record<string, string | null>;
	assert.deepEqual({ ...maintenanceRow }, {
		job_name: 'daily_retention',
		completed_day: null,
		claimed_day: null,
		claim_token: null,
		lease_until: null,
		cursor_feed_key: null,
	});

	const indexes = database.prepare("PRAGMA index_list('sync_changes')").all() as Array<{
		name: string;
		unique: number;
	}>;
	const entityIndex = indexes.find((index) => index.name === 'idx_sync_changes_entity');
	assert.ok(entityIndex);
	assert.equal(entityIndex.unique, 0);
	const entityIndexColumns = database.prepare(
		"PRAGMA index_info('idx_sync_changes_entity')",
	).all() as Array<{ seqno: number; name: string }>;
	assert.deepEqual(
		entityIndexColumns.map(({ seqno, name }) => ({ seqno, name })),
		[
			{ seqno: 0, name: 'entity_type' },
			{ seqno: 1, name: 'entity_id' },
		],
	);

	const counts = database.prepare(
		'SELECT entity_type, COUNT(*) AS count FROM sync_changes GROUP BY entity_type',
	).all() as Array<{ entity_type: string; count: number }>;
	assert.deepEqual(
		Object.fromEntries(counts.map(({ entity_type, count }) => [entity_type, Number(count)])),
		{ article: 4, feed: 3, status: 4 },
	);
	const orderedChanges = database.prepare(
		'SELECT entity_type, entity_id FROM sync_changes ORDER BY sequence',
	).all() as Array<{ entity_type: string; entity_id: string }>;
	assert.deepEqual(orderedChanges.map(({ entity_type, entity_id }) => ({ entity_type, entity_id })), [
		{ entity_type: 'feed', entity_id: 'feed-a' },
		{ entity_type: 'article', entity_id: 'article-a' },
		{ entity_type: 'status', entity_id: 'article-a' },
		{ entity_type: 'feed', entity_id: 'feed-b' },
		{ entity_type: 'feed', entity_id: 'feed-c' },
		{ entity_type: 'article', entity_id: 'article-b' },
		{ entity_type: 'article', entity_id: 'article-c' },
		{ entity_type: 'article', entity_id: 'article-d' },
		{ entity_type: 'status', entity_id: 'article-b' },
		{ entity_type: 'status', entity_id: 'article-c' },
		{ entity_type: 'status', entity_id: 'article-d' },
	]);
	const legacyCounts = {
		itemStatus: Number((database.prepare('SELECT COUNT(*) AS count FROM item_statuses').get() as { count: number }).count),
		feedTag: Number((database.prepare('SELECT COUNT(*) AS count FROM feed_tags').get() as { count: number }).count),
	};
	assert.deepEqual(legacyCounts, { itemStatus: 4, feedTag: 3 });

	for (const kind of ['itemStatus', 'feedTag'] as const) {
		const backfill = winner.executedSql.find((statement) => legacyBackfillKindForSql(statement.sql) === kind);
		assert.ok(backfill);
		const plan = database.prepare(`EXPLAIN QUERY PLAN ${backfill.sql}`).all(...backfill.values) as Array<{
			detail: string;
		}>;
		const claimLookupPosition = plan.findIndex(({ detail }) => detail.includes('SEARCH m'));
		const sourceScanAlias = kind === 'itemStatus' ? 'SCAN i' : 'SCAN f';
		const sourceScanPosition = plan.findIndex(({ detail }) => detail.includes(sourceScanAlias));
		assert.ok(
			claimLookupPosition >= 0 && claimLookupPosition < sourceScanPosition,
			plan.map(({ detail }) => detail).join('\n'),
		);
	}

	const feedSeed = winner.executedSql.find((statement) => seedKindForSql(statement.sql) === 'feed');
	assert.ok(feedSeed);
	const plan = database.prepare(`EXPLAIN QUERY PLAN ${feedSeed.sql}`).all(...feedSeed.values) as Array<{
		detail: string;
	}>;
	assert.ok(
		plan.some(({ detail }) => detail.includes('idx_sync_changes_entity')),
		plan.map(({ detail }) => detail).join('\n'),
	);
	database.close();
});

function createSqliteV12Fixture(): DatabaseSync {
	const database = new DatabaseSync(':memory:');
	database.exec(readFileSync(new URL('../04-storage/SCHEMA.sql', import.meta.url), 'utf8'));
	database.exec(`
		DROP INDEX idx_items_retention_rank;
		DROP INDEX idx_items_retention_candidates;
		DROP INDEX idx_items_starred_date;
		DROP INDEX idx_items_unread_feed_date;
		DROP INDEX idx_items_unread_stream;
		ALTER TABLE items DROP COLUMN content_version;
		DROP INDEX idx_items_read_date;
		DROP INDEX idx_refresh_activity_feed;
		CREATE INDEX idx_items_unread ON items(is_read, feed_key);
		CREATE INDEX idx_refresh_activity_feed ON refresh_activity(feed_key, attempted_at DESC);
		DROP INDEX idx_sync_changes_entity;
		DROP TABLE maintenance_state;
		UPDATE _meta SET value = '12' WHERE key = 'schema_version';
	`);
	return database;
}

test('SQLite v12 migration creates only v13 indexes without legacy source scans', async () => {
	const database = createSqliteV12Fixture();
	const db = new SqliteMigrationDatabase(database, {
		batchTail: Promise.resolve(),
		versionReadBarrier: createVersionReadBarrier(1),
	});

	await ensureDatabaseSchema({ DB: db } as never);

	assert.equal(
		(database.prepare("SELECT value FROM _meta WHERE key = 'schema_version'").get() as { value: string }).value,
		'20',
	);
	assert.deepEqual(db.metrics.sourceRowsRead, { feed: 0, article: 0, status: 0 });
	assert.deepEqual(db.legacyBackfillMetrics.sourceRowsRead, { itemStatus: 0, feedTag: 0 });
	assert.equal(
		db.executedSql.some((statement) =>
			Boolean(seedKindForSql(statement.sql)) || Boolean(legacyBackfillKindForSql(statement.sql)),
		),
		false,
	);
	assert.equal(db.batches.length, 8);
	assert.equal(
		db.batches[0][0]?.sql,
		'CREATE INDEX IF NOT EXISTS idx_sync_changes_entity ON sync_changes(entity_type, entity_id)',
	);
	assert.equal(db.batches[0][1]?.sql, 'DROP INDEX IF EXISTS idx_items_unread');
	assert.equal(db.batches[0][2]?.sql, 'DROP INDEX IF EXISTS idx_refresh_activity_feed');
	assert.match(db.batches[0][3]?.sql ?? '', /^CREATE TABLE IF NOT EXISTS maintenance_state/);
	assert.equal(
		db.batches[0][4]?.sql,
		"INSERT OR IGNORE INTO maintenance_state (job_name) VALUES ('daily_retention')",
	);
	assert.equal(
		db.batches[0][5]?.sql,
		'CREATE INDEX IF NOT EXISTS idx_items_retention_rank ON items(feed_key, datetime(received_at) DESC, id DESC)',
	);
	assert.equal(
		db.batches[0][6]?.sql,
		'CREATE INDEX IF NOT EXISTS idx_items_retention_candidates ON items(feed_key, datetime(received_at), id) WHERE content_pruned_at IS NULL AND is_read = 1 AND is_starred = 0',
	);
	assert.equal(
		db.batches[0][7]?.sql,
		'CREATE INDEX IF NOT EXISTS idx_items_starred_date ON items(received_at DESC) WHERE is_starred = 1',
	);
	// v15 replaces the per-feed unread index and v18 the unread date index, so
	// the v13 block builds neither.
	assert.equal(db.batches[0][8]?.sql, 'CREATE INDEX IF NOT EXISTS idx_items_read_date ON items(received_at DESC) WHERE is_read = 1');
	assert.equal(
		db.batches[0][9]?.sql,
		'CREATE INDEX IF NOT EXISTS idx_refresh_activity_feed ON refresh_activity(feed_key, attempted_at DESC, id DESC)',
	);
	assert.equal(db.batches[0][10]?.sql, "UPDATE _meta SET value = ? WHERE key = 'schema_version' AND value = ?");
	assert.deepEqual(db.batches[0].at(-1)?.values, ['13', '12']);
	assert.deepEqual(db.batches[1].map((statement) => statement.sql.split('\n', 1)[0]), [
		'DROP TRIGGER IF EXISTS trg_items_update_status',
		'CREATE TRIGGER IF NOT EXISTS trg_items_update_status',
		"UPDATE _meta SET value = ? WHERE key = 'schema_version' AND value = ?",
	]);
	assert.deepEqual(db.batches[1].at(-1)?.values, ['14', '13']);
	assert.deepEqual(db.batches[2].map((statement) => statement.sql), [
		'DROP INDEX IF EXISTS idx_items_unread_feed',
		'CREATE INDEX IF NOT EXISTS idx_items_unread_feed_date ON items(feed_key, received_at DESC) WHERE is_read = 0',
		"UPDATE _meta SET value = ? WHERE key = 'schema_version' AND value = ?",
	]);
	assert.deepEqual(db.batches[2].at(-1)?.values, ['15', '14']);
	assert.deepEqual(db.batches[3].at(-1)?.values, ['16', '15']);
	assert.deepEqual(db.batches[4].at(-1)?.values, ['17', '16']);
	assert.deepEqual(db.batches[5].map((statement) => statement.sql), [
		'DROP INDEX IF EXISTS idx_items_unread_date',
		UNREAD_STREAM_INDEX_SQL,
		"UPDATE _meta SET value = ? WHERE key = 'schema_version' AND value = ?",
	]);
	assert.deepEqual(db.batches[5].at(-1)?.values, ['18', '17']);
	assert.ok(
		db.executedSql.some((statement) => statement.sql === 'ALTER TABLE items ADD COLUMN content_version INTEGER NOT NULL DEFAULT 0'),
	);
	assert.equal(
		db.batches[0].some((statement) =>
			statement.sql.includes('INSERT INTO sync_changes') ||
			statement.sql.includes('INSERT OR IGNORE INTO item_statuses') ||
			statement.sql.includes('INSERT OR IGNORE INTO feed_tags') ||
			statement.sql.startsWith('DROP TRIGGER'),
		),
		false,
	);

	const indexes = database.prepare("PRAGMA index_list('items')").all() as Array<{ name: string }>;
	for (const indexName of [
		'idx_items_retention_rank',
		'idx_items_retention_candidates',
		'idx_items_starred_date',
		'idx_items_unread_feed_date',
		'idx_items_unread_stream',
		'idx_items_read_date',
	]) {
		assert.ok(indexes.some(({ name }) => name === indexName), indexName);
	}
	const indexSql = database.prepare(
		"SELECT name, sql FROM sqlite_master WHERE type = 'index' AND name IN (?, ?, ?) ORDER BY name",
	).all('idx_items_retention_rank', 'idx_items_retention_candidates', 'idx_items_starred_date') as Array<{
		name: string;
		sql: string;
	}>;
	assert.match(indexSql.find(({ name }) => name === 'idx_items_retention_rank')?.sql ?? '', /datetime\(received_at\) DESC, id DESC/);
	assert.match(indexSql.find(({ name }) => name === 'idx_items_retention_candidates')?.sql ?? '', /content_pruned_at IS NULL/);
	assert.match(indexSql.find(({ name }) => name === 'idx_items_starred_date')?.sql ?? '', /WHERE is_starred = 1/);
	assert.equal(indexes.some(({ name }) => name === 'idx_items_unread'), false);
	assert.equal(indexes.some(({ name }) => name === 'idx_items_unread_feed'), false);
	assert.equal(indexes.some(({ name }) => name === 'idx_items_unread_date'), false);
	const activityIndexColumns = database.prepare(
		"PRAGMA index_info('idx_refresh_activity_feed')",
	).all() as Array<{ seqno: number; name: string }>;
	assert.deepEqual(activityIndexColumns.map(({ seqno, name }) => ({ seqno, name })), [
		{ seqno: 0, name: 'feed_key' },
		{ seqno: 1, name: 'attempted_at' },
		{ seqno: 2, name: 'id' },
	]);
	const entityIndexColumns = database.prepare(
		"PRAGMA index_info('idx_sync_changes_entity')",
	).all() as Array<{ seqno: number; name: string }>;
	assert.deepEqual(entityIndexColumns.map(({ seqno, name }) => ({ seqno, name })), [
		{ seqno: 0, name: 'entity_type' },
		{ seqno: 1, name: 'entity_id' },
	]);
	const maintenanceRow = database.prepare(
		'SELECT job_name, completed_day, claimed_day, claim_token, lease_until, cursor_feed_key FROM maintenance_state',
	).get() as Record<string, string | null>;
	assert.deepEqual({ ...maintenanceRow }, {
		job_name: 'daily_retention',
		completed_day: null,
		claimed_day: null,
		claim_token: null,
		lease_until: null,
		cursor_feed_key: null,
	});
	database.close();
});

test('SQLite v12 migration serializes two cold wrappers without legacy scans', async () => {
	const database = createSqliteV12Fixture();
	const shared: SqliteD1SharedState = {
		batchTail: Promise.resolve(),
		versionReadBarrier: createVersionReadBarrier(2),
	};
	const firstDb = new SqliteMigrationDatabase(database, shared);
	const secondDb = new SqliteMigrationDatabase(database, shared);

	await Promise.all([
		ensureDatabaseSchema({ DB: firstDb } as never),
		ensureDatabaseSchema({ DB: secondDb } as never),
	]);

	for (const wrapper of [firstDb, secondDb]) {
		assert.equal(wrapper.batches.length, 8);
		assert.deepEqual(wrapper.metrics.sourceRowsRead, { feed: 0, article: 0, status: 0 });
		assert.deepEqual(wrapper.legacyBackfillMetrics.sourceRowsRead, { itemStatus: 0, feedTag: 0 });
		assert.equal(
			wrapper.executedSql.some((statement) =>
				Boolean(seedKindForSql(statement.sql)) || Boolean(legacyBackfillKindForSql(statement.sql)),
			),
			false,
		);
	}
	assert.equal(
		(database.prepare("SELECT value FROM _meta WHERE key = 'schema_version'").get() as { value: string }).value,
		'20',
	);
	assert.equal(
		database.prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'maintenance_state'").get() !== undefined,
		true,
	);
	const entityIndexColumns = database.prepare(
		"PRAGMA index_info('idx_sync_changes_entity')",
	).all() as Array<{ seqno: number; name: string }>;
	assert.deepEqual(entityIndexColumns.map(({ seqno, name }) => ({ seqno, name })), [
		{ seqno: 0, name: 'entity_type' },
		{ seqno: 1, name: 'entity_id' },
	]);
	database.close();
});

test('SQLite v13 migration failures propagate instead of silently returning', async () => {
	const database = createSqliteV12Fixture();
	const db = new FailingV13MigrationDatabase(database, {
		batchTail: Promise.resolve(),
		versionReadBarrier: createVersionReadBarrier(1),
	});

	await assert.rejects(ensureDatabaseSchema({ DB: db } as never), /simulated v13 migration failure/);
	assert.equal(
		(database.prepare("SELECT value FROM _meta WHERE key = 'schema_version'").get() as { value: string }).value,
		'12',
	);
	database.close();
});

test('SQLite v13 migration recreates the status trigger so plain writes clear mutation ids', async () => {
	const database = new DatabaseSync(':memory:');
	database.exec(readFileSync(new URL('../04-storage/SCHEMA.sql', import.meta.url), 'utf8'));
	// Reproduce a v13 database whose trigger predates mutation_id clearing.
	database.exec(`
		DROP TRIGGER trg_items_update_status;
		CREATE TRIGGER trg_items_update_status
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
		    version = item_statuses.version + 1;
		END;
		UPDATE _meta SET value = '13' WHERE key = 'schema_version';
		INSERT INTO feeds (feed_key, display_name) VALUES ('feed-a', 'Feed A');
		INSERT INTO items (id, feed_key, subject, html_content, message_id, received_at)
		VALUES ('article-a', 'feed-a', 'A', '<p>A</p>', 'message-a', '2026-08-01T00:00:00.000Z');
		UPDATE item_statuses SET mutation_id = 'stale-mutation' WHERE item_id = 'article-a';
	`);
	const db = new SqliteMigrationDatabase(database, {
		batchTail: Promise.resolve(),
		versionReadBarrier: createVersionReadBarrier(1),
	});

	await ensureDatabaseSchema({ DB: db } as never);

	assert.equal(
		(database.prepare("SELECT value FROM _meta WHERE key = 'schema_version'").get() as { value: string }).value,
		'20',
	);
	database.exec("UPDATE items SET is_read = 1 WHERE id = 'article-a'");
	assert.deepEqual(
		{ ...(database.prepare("SELECT is_read, mutation_id FROM item_statuses WHERE item_id = 'article-a'").get() as object) },
		{ is_read: 1, mutation_id: null },
	);
	database.close();
});

// Databases before v18 have the date-only unread index instead of the covering one.
const PRE_V18_UNREAD_INDEX_SQL = `
		DROP INDEX idx_items_unread_stream;
		CREATE INDEX idx_items_unread_date ON items(received_at DESC) WHERE is_read = 0;`;

function createSqliteV14Fixture(): DatabaseSync {
	const database = new DatabaseSync(':memory:');
	database.exec(readFileSync(new URL('../04-storage/SCHEMA.sql', import.meta.url), 'utf8'));
	database.exec(`
		${PRE_V18_UNREAD_INDEX_SQL}
		ALTER TABLE items DROP COLUMN content_version;
		DROP INDEX idx_items_unread_feed_date;
		CREATE INDEX idx_items_unread_feed ON items(feed_key) WHERE is_read = 0;
		UPDATE _meta SET value = '14' WHERE key = 'schema_version';
		INSERT INTO feeds (feed_key, display_name) VALUES ('feed-a', 'Feed A');
		INSERT INTO items (id, feed_key, subject, html_content, message_id, received_at)
		VALUES ('article-a', 'feed-a', 'A', '<p>A</p>', 'message-a', '2026-08-01T00:00:00.000Z');
	`);
	return database;
}

const UNREAD_COUNT_SQL = `SELECT f.rowid, i.feed_key, COUNT(*) as count, MAX(i.received_at) as newest
		 FROM items i JOIN feeds f ON i.feed_key = f.feed_key
		 WHERE f.is_active = 1 AND i.is_read = 0 GROUP BY i.feed_key`;

test('SQLite v14 migration adds content_version and a covering unread feed index', async () => {
	const database = createSqliteV14Fixture();
	const db = new SqliteMigrationDatabase(database, {
		batchTail: Promise.resolve(),
		versionReadBarrier: createVersionReadBarrier(1),
	});

	await ensureDatabaseSchema({ DB: db } as never);

	assert.equal(
		(database.prepare("SELECT value FROM _meta WHERE key = 'schema_version'").get() as { value: string }).value,
		'20',
	);
	assert.equal(db.batches.length, 8);
	assert.deepEqual(db.batches[2].at(-1)?.values, ['15', '14']);
	assert.deepEqual(db.batches[3].at(-1)?.values, ['16', '15']);
	assert.deepEqual(db.batches[4].at(-1)?.values, ['17', '16']);
	assert.deepEqual(db.batches[5].at(-1)?.values, ['18', '17']);
	assert.deepEqual(
		{ ...(database.prepare("SELECT content_version FROM items WHERE id = 'article-a'").get() as object) },
		{ content_version: 0 },
	);
	const indexes = (database.prepare("PRAGMA index_list('items')").all() as Array<{ name: string }>).map(({ name }) => name);
	assert.equal(indexes.includes('idx_items_unread_feed'), false);
	assert.equal(indexes.includes('idx_items_unread_feed_date'), true);
	const plan = database.prepare(`EXPLAIN QUERY PLAN ${UNREAD_COUNT_SQL}`).all() as Array<{ detail: string }>;
	assert.match(plan.map(({ detail }) => detail).join('\n'), /COVERING INDEX idx_items_unread_feed_date/);
	database.close();
});

const V16_ITEM_COLUMNS = [
	'word_count',
	'media_kind',
	'duration_seconds',
	'author',
	'published_at',
	'image_url',
	'site_name',
	'extraction_state',
];

function createSqliteV15Fixture(): DatabaseSync {
	const database = new DatabaseSync(':memory:');
	database.exec(readFileSync(new URL('../04-storage/SCHEMA.sql', import.meta.url), 'utf8'));
	database.exec(`
		${PRE_V18_UNREAD_INDEX_SQL}
		DROP INDEX idx_items_video_duration_pending;
		DROP TABLE item_transcripts;
		${V16_ITEM_COLUMNS.map((column) => `ALTER TABLE items DROP COLUMN ${column};`).join('\n')}
		DROP TRIGGER trg_sync_article_update;
		CREATE TRIGGER trg_sync_article_update
		AFTER UPDATE OF feed_key, subject, from_name, html_content, text_content, original_url, received_at, content_pruned_at ON items
		BEGIN
		  INSERT INTO sync_changes (entity_type, entity_id) VALUES ('article', NEW.id);
		END;
		UPDATE _meta SET value = '15' WHERE key = 'schema_version';
		INSERT INTO feeds (feed_key, display_name) VALUES ('feed-a', 'Feed A');
		INSERT INTO items (id, feed_key, subject, html_content, message_id, received_at)
		VALUES ('article-a', 'feed-a', 'A', '<p>A</p>', 'message-a', '2026-08-01T00:00:00.000Z');
	`);
	return database;
}

function articleSyncChangeCount(database: DatabaseSync, id: string): number {
	return (database
		.prepare("SELECT COUNT(*) AS count FROM sync_changes WHERE entity_type = 'article' AND entity_id = ?")
		.get(id) as { count: number }).count;
}

test('SQLite v15 migration adds reading-length metadata, transcripts, and backfill indexes', async () => {
	const database = createSqliteV15Fixture();
	const db = new SqliteMigrationDatabase(database, {
		batchTail: Promise.resolve(),
		versionReadBarrier: createVersionReadBarrier(1),
	});

	await ensureDatabaseSchema({ DB: db } as never);

	assert.equal(
		(database.prepare("SELECT value FROM _meta WHERE key = 'schema_version'").get() as { value: string }).value,
		'20',
	);
	assert.deepEqual(db.batches[3]?.at(-1)?.values, ['16', '15']);
	assert.deepEqual(db.batches[4]?.at(-1)?.values, ['17', '16']);
	assert.deepEqual(db.batches[5]?.at(-1)?.values, ['18', '17']);
	assert.deepEqual(db.batches[6]?.at(-1)?.values, ['19', '18']);
	const row = database.prepare(`SELECT ${V16_ITEM_COLUMNS.join(', ')} FROM items WHERE id = 'article-a'`).get() as Record<string, unknown>;
	for (const column of V16_ITEM_COLUMNS) assert.equal(row[column], null, column);
	const tables = (database.prepare("SELECT name FROM sqlite_master WHERE type = 'table'").all() as Array<{ name: string }>).map(({ name }) => name);
	assert.equal(tables.includes('item_transcripts'), true);
	const indexes = (database.prepare("PRAGMA index_list('items')").all() as Array<{ name: string }>).map(({ name }) => name);
	assert.equal(indexes.includes('idx_items_video_duration_pending'), true);
	database.close();
});

test('v16 tags existing YouTube feed items as video without adding sync events', async () => {
	const database = createSqliteV15Fixture();
	database.exec(`
		INSERT INTO feeds (feed_key, display_name, source_type, source_url)
		VALUES ('yt', 'Channel', 'rss', 'https://www.youtube.com/feeds/videos.xml?channel_id=UCabcdefghijklmnopqrstuv'),
		       ('links', 'Link blog', 'rss', 'https://daringfireball.net/feeds/main');
		INSERT INTO items (id, feed_key, subject, html_content, original_url, message_id, received_at)
		VALUES ('video-a', 'yt', 'V', '<p>V</p>', 'https://www.youtube.com/watch?v=dQw4w9WgXcQ', 'yt:video:dQw4w9WgXcQ', '2026-08-01T00:00:00.000Z'),
		       ('email-a', 'feed-a', 'E', '<p>E</p>', 'https://www.youtube.com/watch?v=dQw4w9WgXcQ', 'email-yt', '2026-08-01T00:00:00.000Z'),
		       ('link-a', 'links', 'L', '<p>L</p>', 'https://www.youtube.com/watch?v=dQw4w9WgXcQ', 'link-yt', '2026-08-01T00:00:00.000Z');
	`);
	const before = (database.prepare('SELECT COUNT(*) AS count FROM sync_changes').get() as { count: number }).count;
	const db = new SqliteMigrationDatabase(database, {
		batchTail: Promise.resolve(),
		versionReadBarrier: createVersionReadBarrier(1),
	});
	await ensureDatabaseSchema({ DB: db } as never);

	const kinds = Object.fromEntries((database.prepare("SELECT id, media_kind FROM items WHERE id IN ('video-a', 'email-a', 'link-a', 'article-a')").all() as Array<{ id: string; media_kind: string | null }>)
		.map(({ id, media_kind }) => [id, media_kind]));
	assert.deepEqual(kinds, { 'video-a': 'video', 'email-a': null, 'link-a': null, 'article-a': null });
	assert.equal((database.prepare('SELECT COUNT(*) AS count FROM sync_changes').get() as { count: number }).count, before);
	database.close();
});

test('v16 article sync trigger records metadata updates but not status changes', async () => {
	const database = createSqliteV15Fixture();
	const db = new SqliteMigrationDatabase(database, {
		batchTail: Promise.resolve(),
		versionReadBarrier: createVersionReadBarrier(1),
	});
	await ensureDatabaseSchema({ DB: db } as never);

	const before = articleSyncChangeCount(database, 'article-a');
	database.exec("UPDATE items SET word_count = 120 WHERE id = 'article-a'");
	assert.equal(articleSyncChangeCount(database, 'article-a'), before + 1);
	database.exec("UPDATE items SET duration_seconds = 60 WHERE id = 'article-a'");
	assert.equal(articleSyncChangeCount(database, 'article-a'), before + 2);
	database.exec("UPDATE items SET is_read = 1 WHERE id = 'article-a'");
	assert.equal(articleSyncChangeCount(database, 'article-a'), before + 2);
	database.close();
});

test('the fresh SCHEMA.sql article trigger matches the migrated v16 trigger', () => {
	const fresh = new DatabaseSync(':memory:');
	fresh.exec(readFileSync(new URL('../04-storage/SCHEMA.sql', import.meta.url), 'utf8'));
	fresh.exec(`
		INSERT INTO feeds (feed_key, display_name) VALUES ('feed-a', 'Feed A');
		INSERT INTO items (id, feed_key, subject, html_content, message_id, received_at)
		VALUES ('article-a', 'feed-a', 'A', '<p>A</p>', 'message-a', '2026-08-01T00:00:00.000Z');
	`);
	const before = articleSyncChangeCount(fresh, 'article-a');
	fresh.exec("UPDATE items SET word_count = 120, media_kind = 'text' WHERE id = 'article-a'");
	assert.equal(articleSyncChangeCount(fresh, 'article-a'), before + 1);
	fresh.close();
});

test('a fresh SCHEMA.sql database is already at the required version and runs no migration work', async () => {
	const database = new DatabaseSync(':memory:');
	database.exec(readFileSync(new URL('../04-storage/SCHEMA.sql', import.meta.url), 'utf8'));
	const db = new SqliteMigrationDatabase(database, {
		batchTail: Promise.resolve(),
		versionReadBarrier: createVersionReadBarrier(1),
	});

	await ensureDatabaseSchema({ DB: db } as never);

	assert.equal(db.batches.length, 0);
	assert.deepEqual(db.executedSql.map((statement) => statement.sql.split(' (', 1)[0]), [
		'CREATE TABLE IF NOT EXISTS _meta',
		'INSERT OR IGNORE INTO _meta',
	]);
	assert.equal(
		(database.prepare("SELECT value FROM _meta WHERE key = 'schema_version'").get() as { value: string }).value,
		'20',
	);
	database.close();
});

test('v16 databases gain the reading_log table and its indexes at v17', async () => {
	const database = new DatabaseSync(':memory:');
	database.exec(readFileSync(new URL('../04-storage/SCHEMA.sql', import.meta.url), 'utf8'));
	database.exec(`
		${PRE_V18_UNREAD_INDEX_SQL}
		DROP INDEX idx_reading_log_item;
		DROP INDEX idx_reading_log_occurred;
		DROP TABLE reading_log;
		UPDATE _meta SET value = '16' WHERE key = 'schema_version';
	`);
	const db = new SqliteMigrationDatabase(database, {
		batchTail: Promise.resolve(),
		versionReadBarrier: createVersionReadBarrier(1),
	});

	await ensureDatabaseSchema({ DB: db } as never);

	assert.equal(
		(database.prepare("SELECT value FROM _meta WHERE key = 'schema_version'").get() as { value: string }).value,
		'20',
	);
	assert.deepEqual(db.batches[4]?.at(-1)?.values, ['17', '16']);
	const columns = (database.prepare('PRAGMA table_info(reading_log)').all() as Array<{ name: string }>).map(({ name }) => name);
	assert.deepEqual(columns, [
		'id', 'event_key', 'event_type', 'item_id', 'feed_key', 'client_family', 'view', 'position',
		'value', 'session_id', 'metadata_json', 'occurred_at', 'created_at',
	]);
	const indexes = (database.prepare("SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'reading_log'").all() as Array<{ name: string }>).map(({ name }) => name);
	assert.equal(indexes.includes('idx_reading_log_item'), true);
	assert.equal(indexes.includes('idx_reading_log_occurred'), true);
	// The log must outlive its article: no foreign key, so a deleted item keeps its history.
	assert.equal((database.prepare('PRAGMA foreign_key_list(reading_log)').all() as unknown[]).length, 0);
	database.close();
});

test('the fresh SCHEMA.sql reading_log matches the migrated v17 table', async () => {
	const fresh = new DatabaseSync(':memory:');
	fresh.exec(readFileSync(new URL('../04-storage/SCHEMA.sql', import.meta.url), 'utf8'));
	const migrated = new DatabaseSync(':memory:');
	migrated.exec(readFileSync(new URL('../04-storage/SCHEMA.sql', import.meta.url), 'utf8'));
	migrated.exec(`
		DROP INDEX idx_reading_log_item;
		DROP INDEX idx_reading_log_occurred;
		DROP TABLE reading_log;
		UPDATE _meta SET value = '16' WHERE key = 'schema_version';
	`);
	await ensureDatabaseSchema({ DB: new SqliteMigrationDatabase(migrated, {
		batchTail: Promise.resolve(),
		versionReadBarrier: createVersionReadBarrier(1),
	}) } as never);
	const shape = (database: DatabaseSync) => JSON.stringify({
		columns: database.prepare('PRAGMA table_info(reading_log)').all(),
		indexes: (database.prepare("SELECT name, sql FROM sqlite_master WHERE type = 'index' AND tbl_name = 'reading_log' AND sql IS NOT NULL ORDER BY name").all() as Array<{ name: string; sql: string }>)
			.map(({ name, sql }) => ({ name, sql: sql.replace(/\s+/g, ' ').replace('IF NOT EXISTS ', '') })),
	});
	assert.equal(shape(migrated), shape(fresh));
	fresh.close();
	migrated.close();
});

function createSqliteV17Fixture(): DatabaseSync {
	const database = new DatabaseSync(':memory:');
	database.exec(readFileSync(new URL('../04-storage/SCHEMA.sql', import.meta.url), 'utf8'));
	database.exec(`
		${PRE_V18_UNREAD_INDEX_SQL}
		UPDATE _meta SET value = '17' WHERE key = 'schema_version';
		INSERT INTO feeds (feed_key, display_name) VALUES ('feed-a', 'Feed A');
		INSERT INTO items (id, feed_key, subject, html_content, message_id, received_at, is_read, is_starred)
		VALUES ('article-a', 'feed-a', 'A', '<p>A</p>', 'message-a', '2026-08-01T00:00:00.000Z', 0, 1),
		       ('article-b', 'feed-a', 'B', '<p>B</p>', 'message-b', '2026-08-02T00:00:00.000Z', 1, 0);
	`);
	return database;
}

const UNREAD_STREAM_SQL = `SELECT i.rowid, i.received_at, i.is_read, i.is_starred, i.content_version
		 FROM items i JOIN feeds f ON f.feed_key = i.feed_key
		 WHERE f.is_active = 1 AND i.is_read = 0
		 ORDER BY i.received_at DESC, i.rowid DESC LIMIT 1001`;

test('v17 databases swap the unread date index for the covering unread stream index at v18', async () => {
	const database = createSqliteV17Fixture();
	const before = database.prepare(`EXPLAIN QUERY PLAN ${UNREAD_STREAM_SQL}`).all() as Array<{ detail: string }>;
	assert.match(before.map(({ detail }) => detail).join('\n'), /SCAN i USING INDEX idx_items_unread_date\b/);
	const db = new SqliteMigrationDatabase(database, {
		batchTail: Promise.resolve(),
		versionReadBarrier: createVersionReadBarrier(1),
	});

	await ensureDatabaseSchema({ DB: db } as never);

	assert.equal(
		(database.prepare("SELECT value FROM _meta WHERE key = 'schema_version'").get() as { value: string }).value,
		'20',
	);
	assert.deepEqual(db.batches[5]?.map((statement) => statement.sql), [
		'DROP INDEX IF EXISTS idx_items_unread_date',
		UNREAD_STREAM_INDEX_SQL,
		"UPDATE _meta SET value = ? WHERE key = 'schema_version' AND value = ?",
	]);
	assert.deepEqual(db.batches[5]?.at(-1)?.values, ['18', '17']);
	const indexes = (database.prepare("PRAGMA index_list('items')").all() as Array<{ name: string }>).map(({ name }) => name);
	assert.equal(indexes.includes('idx_items_unread_date'), false);
	assert.equal(indexes.includes('idx_items_unread_stream'), true);
	const after = database.prepare(`EXPLAIN QUERY PLAN ${UNREAD_STREAM_SQL}`).all() as Array<{ detail: string }>;
	assert.match(after.map(({ detail }) => detail).join('\n'), /SCAN i USING COVERING INDEX idx_items_unread_stream\b/);
	assert.deepEqual(
		(database.prepare(UNREAD_STREAM_SQL).all() as Array<Record<string, unknown>>).map((row) => ({ ...row })),
		[{ rowid: 1, received_at: '2026-08-01T00:00:00.000Z', is_read: 0, is_starred: 1, content_version: 0 }],
	);
	// A later wrapper finds the current version and returns before any migration work.
	const later = new SqliteMigrationDatabase(database, {
		batchTail: Promise.resolve(),
		versionReadBarrier: createVersionReadBarrier(1),
	});
	await ensureDatabaseSchema({ DB: later } as never);
	assert.equal(later.batches.length, 0);
	assert.equal(
		(database.prepare("SELECT value FROM _meta WHERE key = 'schema_version'").get() as { value: string }).value,
		'20',
	);
	database.close();
});

test('the fresh SCHEMA.sql unread stream index matches the migrated v18 index', async () => {
	const fresh = new DatabaseSync(':memory:');
	fresh.exec(readFileSync(new URL('../04-storage/SCHEMA.sql', import.meta.url), 'utf8'));
	const migrated = createSqliteV17Fixture();
	await ensureDatabaseSchema({ DB: new SqliteMigrationDatabase(migrated, {
		batchTail: Promise.resolve(),
		versionReadBarrier: createVersionReadBarrier(1),
	}) } as never);
	const shape = (database: DatabaseSync) => JSON.stringify(
		(database.prepare("SELECT name, sql FROM sqlite_master WHERE type = 'index' AND tbl_name = 'items' AND sql IS NOT NULL ORDER BY name").all() as Array<{ name: string; sql: string }>)
			.map(({ name, sql }) => ({ name, sql: sql.replace(/\s+/g, ' ').replace('IF NOT EXISTS ', '') })),
	);
	assert.equal(shape(migrated), shape(fresh));
	fresh.close();
	migrated.close();
});

function createSqliteV18Fixture(): DatabaseSync {
	const database = new DatabaseSync(':memory:');
	database.exec(readFileSync(new URL('../04-storage/SCHEMA.sql', import.meta.url), 'utf8'));
	database.exec(`
		DROP INDEX idx_items_paywall_pending;
		ALTER TABLE items DROP COLUMN is_paywalled;
		UPDATE _meta SET value = '18' WHERE key = 'schema_version';
		INSERT INTO feeds (feed_key, display_name) VALUES ('feed-a', 'Feed A');
		INSERT INTO items (id, feed_key, subject, html_content, message_id, received_at)
		VALUES ('article-a', 'feed-a', 'A', '<p>A</p>', 'message-a', '2026-08-01T00:00:00.000Z'),
		       ('article-b', 'feed-a', 'B', '<div data-component-name="Paywall"></div>', 'message-b', '2026-08-02T00:00:00.000Z');
		INSERT INTO items (id, feed_key, subject, html_content, message_id, received_at, content_pruned_at)
		VALUES ('article-pruned', 'feed-a', 'Pruned', '', 'message-pruned', '2026-08-03T00:00:00.000Z', '2026-09-01T00:00:00.000Z');
	`);
	return database;
}

test('v18 databases gain the paywall flag column and its backfill index at v19 without touching rows', async () => {
	const database = createSqliteV18Fixture();
	const syncChangesBefore = (database.prepare('SELECT COUNT(*) AS count FROM sync_changes').get() as { count: number }).count;
	const db = new SqliteMigrationDatabase(database, {
		batchTail: Promise.resolve(),
		versionReadBarrier: createVersionReadBarrier(1),
	});

	await ensureDatabaseSchema({ DB: db } as never);

	assert.equal(
		(database.prepare("SELECT value FROM _meta WHERE key = 'schema_version'").get() as { value: string }).value,
		'20',
	);
	assert.deepEqual(db.batches[6]?.map((statement) => statement.sql), [
		PAYWALL_PENDING_INDEX_SQL,
		"UPDATE _meta SET value = ? WHERE key = 'schema_version' AND value = ?",
	]);
	assert.deepEqual(db.batches[6]?.at(-1)?.values, ['19', '18']);
	// Every existing row starts as "not computed"; the cron backfill fills the rest in later.
	assert.deepEqual(
		(database.prepare('SELECT id, is_paywalled, content_version FROM items ORDER BY id').all() as Array<Record<string, unknown>>).map((row) => ({ ...row })),
		[
			{ id: 'article-a', is_paywalled: null, content_version: 0 },
			{ id: 'article-b', is_paywalled: null, content_version: 0 },
			{ id: 'article-pruned', is_paywalled: null, content_version: 0 },
		],
	);
	assert.equal(
		(database.prepare('SELECT COUNT(*) AS count FROM sync_changes').get() as { count: number }).count,
		syncChangesBefore,
	);
	// The backfill's "newest uncomputed article" query reads the partial index instead of scanning items.
	const plan = database.prepare(
		`EXPLAIN QUERY PLAN SELECT id, LENGTH(html_content) AS size FROM items
		 WHERE is_paywalled IS NULL AND content_pruned_at IS NULL ORDER BY received_at DESC LIMIT 25`,
	).all() as Array<{ detail: string }>;
	assert.match(plan.map(({ detail }) => detail).join('\n'), /USING INDEX idx_items_paywall_pending\b/);
	assert.doesNotMatch(plan.map(({ detail }) => detail).join('\n'), /TEMP B-TREE/);
	// A later wrapper finds the current version and returns before any migration work.
	const later = new SqliteMigrationDatabase(database, {
		batchTail: Promise.resolve(),
		versionReadBarrier: createVersionReadBarrier(1),
	});
	await ensureDatabaseSchema({ DB: later } as never);
	assert.equal(later.batches.length, 0);
	database.close();
});

test('the fresh SCHEMA.sql items table and paywall index match a database migrated from v18', async () => {
	const fresh = new DatabaseSync(':memory:');
	fresh.exec(readFileSync(new URL('../04-storage/SCHEMA.sql', import.meta.url), 'utf8'));
	const migrated = createSqliteV18Fixture();
	await ensureDatabaseSchema({ DB: new SqliteMigrationDatabase(migrated, {
		batchTail: Promise.resolve(),
		versionReadBarrier: createVersionReadBarrier(1),
	}) } as never);
	const columns = (database: DatabaseSync) =>
		(database.prepare("PRAGMA table_info('items')").all() as Array<{ name: string; type: string; notnull: number; dflt_value: unknown }>)
			.map(({ name, type, notnull, dflt_value }) => `${name}:${type}:${notnull}:${dflt_value}`)
			.sort();
	assert.deepEqual(columns(migrated), columns(fresh));
	const index = (database: DatabaseSync) =>
		((database.prepare("SELECT sql FROM sqlite_master WHERE type = 'index' AND name = 'idx_items_paywall_pending'").get() as { sql: string }).sql)
			.replace(/\s+/g, ' ').replace('IF NOT EXISTS ', '');
	assert.equal(index(migrated), index(fresh));
	fresh.close();
	migrated.close();
});

const V20_TABLES = ['daily_editions', 'followed_stories', 'item_link_scans', 'item_links'];
const V20_INDEXES = [
	'idx_daily_editions_generated',
	'idx_followed_stories_status',
	'idx_item_link_scans_scanned',
	'idx_item_links_canonical',
	'idx_item_links_item',
	'idx_item_links_recent',
];

function assertV20Schema(database: DatabaseSync) {
	const objects = database.prepare(`
		SELECT type, name, sql FROM sqlite_master
		WHERE tbl_name IN (?, ?, ?, ?) AND sql IS NOT NULL ORDER BY name
	`).all(...V20_TABLES) as Array<{ type: string; name: string; sql: string }>;
	assert.deepEqual(objects.filter((row) => row.type === 'table').map((row) => row.name), V20_TABLES);
	assert.deepEqual(objects.filter((row) => row.type === 'index').map((row) => row.name), V20_INDEXES);
	assert.equal(database.prepare("SELECT value FROM _meta WHERE key = 'schema_version'").get()?.value, '20');
	return objects.map((row) => row.sql.replace(/\s+/g, ' '));
}

function createSqliteV19Fixture(): DatabaseSync {
	const database = new DatabaseSync(':memory:');
	database.exec(readFileSync(new URL('../04-storage/SCHEMA.sql', import.meta.url), 'utf8'));
	for (const table of V20_TABLES) database.exec(`DROP TABLE IF EXISTS ${table}`);
	database.exec(`
		UPDATE _meta SET value = '19' WHERE key = 'schema_version';
		INSERT INTO feeds (feed_key, display_name) VALUES ('feed-a', 'Feed A');
		INSERT INTO items (id, feed_key, subject, html_content, message_id, received_at)
		VALUES ('article-a', 'feed-a', 'A', '<p>A</p>', 'message-a', '2026-08-01T00:00:00.000Z');
	`);
	return database;
}

test('v19 upgrades to the fresh v20 schema in one batch without changing sync triggers or events', async () => {
	const database = createSqliteV19Fixture();
	const fresh = new DatabaseSync(':memory:');
	fresh.exec(readFileSync(new URL('../04-storage/SCHEMA.sql', import.meta.url), 'utf8'));
	const triggers = database.prepare("SELECT name, sql FROM sqlite_master WHERE type = 'trigger' ORDER BY name");
	const events = database.prepare('SELECT * FROM sync_changes ORDER BY sequence');
	const beforeTriggers = triggers.all();
	const beforeEvents = events.all();
	assert.ok(beforeTriggers.some((row) => row.name === 'trg_sync_article_update'));
	assert.ok(beforeEvents.length > 0);
	const db = new SqliteMigrationDatabase(database, {
		batchTail: Promise.resolve(),
		versionReadBarrier: createVersionReadBarrier(1),
	});

	await ensureDatabaseSchema({ DB: db } as never);

	assert.equal(db.batches.length, 1);
	assert.deepEqual(db.batches[0].at(-1)?.values, ['20', '19']);
	assert.deepEqual(assertV20Schema(database), assertV20Schema(fresh));
	assert.deepEqual(triggers.all(), beforeTriggers);
	assert.deepEqual(events.all(), beforeEvents);
	fresh.close();
	database.close();
});

test('concurrent v19 upgrades and a later v20 startup preserve stored editions', async () => {
	const database = createSqliteV19Fixture();
	const shared = { batchTail: Promise.resolve(), versionReadBarrier: createVersionReadBarrier(2) };
	const wrappers = [new SqliteMigrationDatabase(database, shared), new SqliteMigrationDatabase(database, shared)];
	await Promise.all(wrappers.map((DB) => ensureDatabaseSchema({ DB } as never)));
	const schema = assertV20Schema(database);
	database.exec(`INSERT INTO daily_editions (edition_date, budget_minutes, payload_json, generated_at)
		VALUES ('2026-12-19', 10, '{}', '2026-12-19T10:00:00.000Z')`);

	const later = new SqliteMigrationDatabase(database, shared);
	await ensureDatabaseSchema({ DB: later } as never);
	await ensureDatabaseSchema({ DB: later } as never);

	assert.equal(later.batches.length, 0);
	assert.deepEqual(assertV20Schema(database), schema);
	assert.equal(database.prepare('SELECT payload_json FROM daily_editions').get()?.payload_json, '{}');
	database.close();
});

test('a failed v20 index rolls back the entire batch and allows retry', async () => {
	const database = createSqliteV19Fixture();
	// Force the final index to fail after the other tables have been created.
	database.exec('CREATE TABLE followed_stories (id TEXT PRIMARY KEY)');
	const db = new SqliteMigrationDatabase(database, {
		batchTail: Promise.resolve(),
		versionReadBarrier: createVersionReadBarrier(1),
	});
	await assert.rejects(ensureDatabaseSchema({ DB: db } as never), /no such column: status/);
	assert.equal(database.prepare("SELECT value FROM _meta WHERE key = 'schema_version'").get()?.value, '19');
	assert.equal(database.prepare("SELECT name FROM sqlite_master WHERE name = 'daily_editions'").get(), undefined);

	database.exec('DROP TABLE followed_stories');
	await ensureDatabaseSchema({ DB: db } as never);
	assertV20Schema(database);
	database.close();
});
