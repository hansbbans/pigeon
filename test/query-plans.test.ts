// Query plans for hot list queries. Production D1 has no table statistics, so
// SQLite picks between partial indexes by shape alone. Article bodies sit
// before the read, starred and date columns in each row, so a plan that walks
// the wrong index reads thousands of whole rows (cold, that is hundreds of ms).
import * as assert from 'node:assert/strict';
import type { DatabaseSync } from 'node:sqlite';
import { test } from 'node:test';

import { generateApiToken } from '../src/api-auth';
import { handleGreaderRequest } from '../src/greader';
import { createSchemaDatabase, type SqliteD1 } from './helpers/sqlite-d1';

const PASSWORD = 'query-plan-password';
const BASE_URL = 'https://pigeon.example';

function fixture() {
	const { database, db } = createSchemaDatabase();
	database.prepare(
		`INSERT INTO feeds (feed_key, display_name, source_type, source_url, is_active, category)
		 VALUES ('design-weekly', 'Design Weekly', 'rss', 'https://feeds.example.com/design.xml', 1, 'Design')`,
	).run();
	const insert = database.prepare(
		`INSERT INTO items (id, feed_key, subject, html_content, message_id, received_at, is_read, is_starred)
		 VALUES (?, 'design-weekly', ?, '<p>Body</p>', ?, ?, ?, ?)`,
	);
	for (let index = 0; index < 40; index += 1) {
		insert.run(`item-${index}`, `Title ${index}`, `message-${index}`, new Date(Date.UTC(2026, 10, 1, index)).toISOString(),
			index % 2, index % 10 === 0 ? 1 : 0);
	}
	return { database, db, env: { API_PASSWORD: PASSWORD, BASE_URL, DB: db } as never };
}

/** Runs `request` and returns the plan of every items SELECT it issued, with its binds. */
async function plansOf(database: DatabaseSync, db: SqliteD1, request: () => Promise<Response>): Promise<string[][]> {
	const statements: { sql: string; values: unknown[] }[] = [];
	const prepare = db.prepare.bind(db);
	db.prepare = (sql: string) => {
		const statement = prepare(sql);
		const record = { sql, values: [] as unknown[] };
		statements.push(record);
		const bind = statement.bind.bind(statement);
		statement.bind = (...values: unknown[]) => {
			record.values = values;
			return bind(...values);
		};
		return statement;
	};
	const response = await request();
	assert.equal(response.status, 200);
	db.prepare = prepare;
	return statements
		.filter(({ sql }) => /^\s*(SELECT|WITH)/i.test(sql) && /\bFROM items\b/.test(sql))
		.map(({ sql, values }) => (database.prepare(`EXPLAIN QUERY PLAN ${sql}`).all(...(values as never[])) as { detail: string }[])
			.map((row) => row.detail));
}

async function greaderIds(env: never, params: Record<string, string>): Promise<Response> {
	const authorization = `GoogleLogin auth=pigeon/${await generateApiToken(PASSWORD)}`;
	return handleGreaderRequest(new Request(`${BASE_URL}/reader/api/0/stream/items/ids?${new URLSearchParams(params)}`, {
		headers: { Authorization: authorization },
	}), env);
}

test('starred stream ids with xt=read walk the starred index, not every unread row', async () => {
	const { database, db, env } = fixture();
	const [plan] = await plansOf(database, db, () => greaderIds(env, {
		s: 'user/-/state/com.google/starred', xt: 'user/-/state/com.google/read', n: '50', xs: 'saved',
	}));
	assert.ok(plan.some((step) => step.includes('idx_items_starred_date')), plan.join('\n'));
	assert.ok(!plan.some((step) => step.includes('idx_items_unread_stream')), plan.join('\n'));
});

test('reading-list ids with xt=read read only the unread index, never the rows that hold bodies', async () => {
	const { database, db, env } = fixture();
	const [plan] = await plansOf(database, db, () => greaderIds(env, {
		s: 'user/-/state/com.google/reading-list', xt: 'user/-/state/com.google/read', n: '1000', xs: 'saved',
	}));
	assert.ok(plan.some((step) => /SCAN i USING COVERING INDEX idx_items_unread_stream\b/.test(step)), plan.join('\n'));
});

test('folder ids with xt=read read only the unread index too', async () => {
	const { database, db, env } = fixture();
	const [plan] = await plansOf(database, db, () => greaderIds(env, {
		s: 'user/-/label/Design', xt: 'user/-/state/com.google/read', n: '50', xs: 'saved',
	}));
	assert.ok(plan.some((step) => step.includes('COVERING INDEX idx_items_unread_stream')), plan.join('\n'));
});

test('reading-list ids with xt=read return the unread stories newest first, across pages', async () => {
	const { env } = fixture();
	const ids: string[] = [];
	let continuation = '';
	do {
		const response = await greaderIds(env, {
			s: 'user/-/state/com.google/reading-list', xt: 'user/-/state/com.google/read', n: '7', xs: 'saved',
			...(continuation ? { c: continuation } : {}),
		});
		const body = await response.json() as { itemRefs: { id: string }[]; continuation?: string };
		ids.push(...body.itemRefs.map((ref) => ref.id));
		continuation = body.continuation ?? '';
	} while (continuation);
	// Unread: the even indexes 0-38, which are rowids 1, 3, ..., 39.
	assert.deepEqual(ids, Array.from({ length: 20 }, (_, index) => String(39 - index * 2)));
});

test('starred stream ids with xt=read return exactly the unread starred stories', async () => {
	const { env } = fixture();
	const response = await greaderIds(env, {
		s: 'user/-/state/com.google/starred', xt: 'user/-/state/com.google/read', n: '50', xs: 'saved',
	});
	const body = await response.json() as { itemRefs: { id: string }[] };
	// Starred: 0, 10, 20, 30 (rowids 1, 11, 21, 31); all even indexes are unread.
	assert.deepEqual(body.itemRefs.map((ref) => ref.id), ['31', '21', '11', '1']);
});
