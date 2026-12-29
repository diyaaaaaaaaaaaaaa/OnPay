import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { generateKeyPairSync, KeyObject, randomInt, randomUUID, sign } from 'node:crypto';
import { AddressInfo } from 'node:net';
import path from 'node:path';
import { config } from 'dotenv';
import { Client, Pool } from 'pg';

export const backendRoot = path.resolve(__dirname, '..');
config({ path: path.join(backendRoot, '.env') });

// Tests only ever touch "<database name>_test", never the database named in DATABASE_URL.
const testDatabaseUrl = () => {
  assert.ok(process.env.DATABASE_URL, 'DATABASE_URL is not set. Create backend/.env (see README).');
  const url = new URL(process.env.DATABASE_URL);
  const name = decodeURIComponent(url.pathname.slice(1));
  assert.ok(name, 'DATABASE_URL must include a database name');
  url.pathname = `/${encodeURIComponent(`${name}_test`)}`;
  return { url: url.toString(), name: `${name}_test` };
};

const createTestDatabase = async () => {
  const { url, name } = testDatabaseUrl();
  const adminUrl = new URL(url);
  adminUrl.pathname = '/postgres';
  const admin = new Client({ connectionString: adminUrl.toString() });
  await admin.connect();
  try {
    const found = await admin.query('SELECT 1 FROM pg_database WHERE datname = $1', [name]);
    if (found.rowCount === 0) {
      await admin.query(`CREATE DATABASE "${name.replace(/"/g, '""')}"`);
    }
  } finally {
    await admin.end();
  }
  return { url, name };
};

export const runMigrations = (databaseUrl: string) =>
  execFileSync(process.execPath, ['-r', 'ts-node/register/transpile-only', 'src/scripts/migrate.ts'], {
    cwd: backendRoot,
    env: { ...process.env, DATABASE_URL: databaseUrl },
    encoding: 'utf8',
    timeout: 60_000,
  });

export type TestUser = { id: string; phone: string; token: string };
export type TestKey = { publicKey: string; privateKey: KeyObject };
export type Payment = {
  transaction_id: string;
  from_user_id: string;
  to_user_id: string;
  amount: number;
  currency: string;
  timestamp: string;
  from_public_key: string;
  signature: string;
};

// The Dart app sends base64url with padding.
const base64Url = (value: Buffer) => value.toString('base64').replace(/\+/g, '-').replace(/\//g, '_');

export const newKey = (): TestKey => {
  const { publicKey, privateKey } = generateKeyPairSync('ed25519');
  const raw = Buffer.from(publicKey.export({ format: 'jwk' }).x as string, 'base64url');
  return { publicKey: base64Url(raw), privateKey };
};

export const signedPayment = (
  key: TestKey,
  fields: Partial<Payment> & { from_user_id: string; to_user_id: string; amount: number },
): Payment => {
  const payment = {
    transaction_id: randomUUID(),
    currency: 'INR',
    timestamp: `${new Date().toISOString().split('.')[0]}Z`,
    ...fields,
  };
  const canonical = [
    payment.transaction_id,
    payment.from_user_id,
    payment.to_user_id,
    payment.amount,
    payment.currency,
    payment.timestamp,
  ].join('|');
  return {
    ...payment,
    from_public_key: key.publicKey,
    signature: base64Url(sign(null, Buffer.from(canonical, 'utf8'), key.privateKey)),
  };
};

export const startTestApp = async () => {
  const { url, name } = await createTestDatabase();
  runMigrations(url);

  // Must be set before anything under src/ is loaded.
  process.env.DATABASE_URL = url;
  process.env.JWT_SECRET ||= 'test-secret';
  const { createApp } = require('../src/app') as typeof import('../src/app');
  const { pool } = require('../src/db/pool') as { pool: Pool };

  const current = await pool.query('SELECT current_database() AS name');
  assert.equal(current.rows[0].name, name);

  const server = createApp().listen(0, '127.0.0.1');
  await new Promise((resolve) => server.once('listening', resolve));
  const baseUrl = `http://127.0.0.1:${(server.address() as AddressInfo).port}/api`;

  const api = async (method: string, route: string, options: { token?: string; body?: unknown; raw?: string } = {}) => {
    const response = await fetch(`${baseUrl}${route}`, {
      method,
      headers: {
        'Content-Type': 'application/json',
        ...(options.token ? { Authorization: `Bearer ${options.token}` } : {}),
      },
      body: options.raw ?? (options.body === undefined ? undefined : JSON.stringify(options.body)),
      signal: AbortSignal.timeout(20_000),
    });
    const text = await response.text();
    let body: any = text;
    try {
      body = JSON.parse(text);
    } catch {
      // Express answers unknown routes with HTML.
    }
    return { status: response.status, body };
  };

  const register = async (phone = `6${String(randomInt(0, 1_000_000_000)).padStart(9, '0')}`): Promise<TestUser> => {
    const response = await api('POST', '/auth/register', {
      body: { name: 'Test User', phone, password: 'secret123' },
    });
    assert.equal(response.status, 201, JSON.stringify(response.body));
    return { id: response.body.user.id, phone, token: response.body.token };
  };

  const registerWithKey = async () => {
    const user = await register();
    const key = newKey();
    await useKey(user, key);
    return { ...user, key };
  };

  const useKey = async (user: TestUser, key: TestKey) => {
    const response = await api('POST', '/auth/register-key', {
      token: user.token,
      body: { public_key: key.publicKey },
    });
    assert.equal(response.status, 200, JSON.stringify(response.body));
  };

  const sync = async (user: TestUser, transactions: unknown[]) => {
    const response = await api('POST', '/sync', { token: user.token, body: { transactions } });
    assert.equal(response.status, 200, JSON.stringify(response.body));
    return response.body as {
      results: { transaction_id: string; status: string; rejection_reason: string | null }[];
      updated_balances: { online_balance: number; offline_balance: number };
    };
  };

  const balances = async (user: TestUser) => {
    const response = await api('GET', '/wallet/balance', { token: user.token });
    return response.body as { online_balance: number; offline_balance: number };
  };

  // Holding the sender's wallet forces the requests to overlap inside the database.
  const whileWalletLocked = async <T>(userId: string, waiters: number, start: () => Promise<T>) => {
    const blocker = await pool.connect();
    try {
      await blocker.query('BEGIN');
      await blocker.query('SELECT 1 FROM wallets WHERE user_id = $1 FOR UPDATE', [userId]);
      const running = start();
      for (let attempt = 0; ; attempt += 1) {
        const waiting = await pool.query(
          `SELECT count(*)::int AS n FROM pg_stat_activity
           WHERE datname = current_database() AND wait_event_type = 'Lock'`,
        );
        if (waiting.rows[0].n >= waiters) break;
        assert.ok(attempt < 200, 'requests never reached the wallet lock');
        await new Promise((resolve) => setTimeout(resolve, 25));
      }
      await blocker.query('COMMIT');
      return await running;
    } finally {
      blocker.release();
    }
  };

  const close = async () => {
    server.closeAllConnections();
    await new Promise((resolve) => server.close(resolve));
    await pool.end();
  };

  return { api, pool, register, registerWithKey, useKey, sync, balances, whileWalletLocked, close, databaseUrl: url };
};

export type TestApp = Awaited<ReturnType<typeof startTestApp>>;
