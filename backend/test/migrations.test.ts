import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import path from 'node:path';
import { after, before, test } from 'node:test';
import { backendRoot, runMigrations, startTestApp, TestApp } from './helpers';

let app: TestApp;
before(async () => {
  app = await startTestApp();
});
after(async () => app?.close());

test('migration 003 upgrades an existing database and can run repeatedly', async () => {
  // Rebuild the _test database (startTestApp checked the name) as it was before 003.
  await app.pool.query('DROP SCHEMA public CASCADE; CREATE SCHEMA public;');
  for (const file of ['001_init.sql', '002_offline_tokens.sql']) {
    await app.pool.query(await readFile(path.join(backendRoot, 'src/db/migrations', file), 'utf8'));
  }
  const user = await app.pool.query(
    `INSERT INTO users (name, phone, password_hash, public_key) VALUES ('Old', '6000000000', 'x', 'old-key') RETURNING id`,
  );
  await app.pool.query(
    `INSERT INTO transactions (id, from_user_id, to_user_id, amount, type, status)
     VALUES (gen_random_uuid(), $1, $1, 1, 'ONLINE', 'CONFIRMED')`,
    [user.rows[0].id],
  );

  const output = [runMigrations(app.databaseUrl), runMigrations(app.databaseUrl)];
  for (const run of output) {
    assert.match(run, /003_payment_identity_and_user_keys\.sql/);
    assert.match(run, /Migrations completed/);
  }

  const key = await app.pool.query(
    `SELECT a.attname FROM pg_index i JOIN pg_attribute a ON a.attrelid = i.indrelid AND a.attnum = ANY(i.indkey)
     WHERE i.indrelid = 'transactions'::regclass AND i.indisprimary ORDER BY a.attname`,
  );
  assert.deepEqual(key.rows.map((row) => row.attname), ['id', 'payload_hash']);
  const keys = await app.pool.query('SELECT public_key FROM user_keys');
  assert.deepEqual(keys.rows, [{ public_key: 'old-key' }]);
  assert.equal((await app.pool.query('SELECT count(*)::int AS n FROM transactions')).rows[0].n, 1);
});

test('migration 004 keeps existing payments and can run repeatedly', async () => {
  // Rebuild the _test database as it was before 004, with payments in it.
  await app.pool.query('DROP SCHEMA public CASCADE; CREATE SCHEMA public;');
  for (const file of ['001_init.sql', '002_offline_tokens.sql', '003_payment_identity_and_user_keys.sql']) {
    await app.pool.query(await readFile(path.join(backendRoot, 'src/db/migrations', file), 'utf8'));
  }
  const users = await app.pool.query(
    `INSERT INTO users (name, phone, password_hash) VALUES ('A', '6000000001', 'x'), ('B', '6000000002', 'x') RETURNING id`,
  );
  const [from, to] = users.rows.map((row) => row.id);
  await app.pool.query(
    `INSERT INTO transactions (id, from_user_id, to_user_id, amount, type, status, payload_hash)
     VALUES (gen_random_uuid(), $1, $2, 100, 'ONLINE', 'CONFIRMED', ''),
            (gen_random_uuid(), $1, $2, 100, 'ONLINE', 'CONFIRMED', ''),
            (gen_random_uuid(), $1, $2, 200, 'OFFLINE', 'CONFIRMED', 'hash')`,
    [from, to],
  );
  const rows = async () =>
    (await app.pool.query('SELECT id, amount, type, status, payload_hash, created_at FROM transactions ORDER BY id')).rows;
  const before = await rows();

  for (const output of [runMigrations(app.databaseUrl), runMigrations(app.databaseUrl)]) {
    assert.match(output, /004_online_request_id\.sql/);
    assert.match(output, /Migrations completed/);
  }

  assert.deepEqual(await rows(), before);
  const added = await app.pool.query('SELECT count(request_id)::int AS n FROM transactions');
  assert.equal(added.rows[0].n, 0);
  await app.pool.query('UPDATE transactions SET request_id = gen_random_uuid() WHERE amount = 200');
  await assert.rejects(
    app.pool.query(
      `UPDATE transactions SET request_id = (SELECT request_id FROM transactions WHERE amount = 200)
       WHERE amount = 100`,
    ),
    /idx_transactions_sender_request/,
  );
});
