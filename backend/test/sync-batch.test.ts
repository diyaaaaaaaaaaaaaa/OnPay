import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { after, before, test } from 'node:test';
import { signedPayment, startTestApp, TestApp } from './helpers';

let app: TestApp;
before(async () => {
  app = await startTestApp();
});
after(async () => app?.close());

test('bug 4: invalid items are rejected one by one and the good ones still settle', async () => {
  const sender = await app.registerWithKey();
  const receiver = await app.registerWithKey();
  const other = await app.registerWithKey();
  const pay = (fields: object) =>
    signedPayment(sender.key, { from_user_id: sender.id, to_user_id: receiver.id, amount: 100, ...fields });

  const good = pay({});
  const invalid = {
    'negative amount': pay({ amount: -100 }),
    'fractional amount': pay({ amount: 1.5 }),
    'bad timestamp': pay({ timestamp: 'yesterday' }),
    'self-payment': pay({ to_user_id: sender.id }),
    'self-payment in upper case': pay({ to_user_id: sender.id.toUpperCase() }),
    'unknown receiver': pay({ to_user_id: randomUUID() }),
    'not INR': pay({ currency: 'USD' }),
    'not my payment': signedPayment(other.key, { from_user_id: other.id, to_user_id: receiver.id, amount: 100 }),
  };

  const response = await app.sync(sender, [...Object.values(invalid), { nonsense: true }, null, good]);

  const byId = new Map(response.results.map((result) => [result.transaction_id, result]));
  for (const [label, item] of Object.entries(invalid)) {
    assert.equal(byId.get(item.transaction_id)?.rejection_reason, 'INVALID_TRANSACTION', label);
  }
  assert.equal(response.results.filter((result) => result.rejection_reason === 'INVALID_TRANSACTION').length, 10);
  assert.equal(byId.get(good.transaction_id)?.status, 'CONFIRMED');
  assert.equal(response.updated_balances.offline_balance, 499900);
});

test('bug 4: a database error leaves only that payment out, so the phone retries it', async () => {
  const sender = await app.registerWithKey();
  const receiver = await app.registerWithKey();
  const pay = (amount: number) =>
    signedPayment(sender.key, { from_user_id: sender.id, to_user_id: receiver.id, amount });
  const first = pay(100);
  const failing = pay(777);
  const last = pay(200);

  await app.pool.query(`
    CREATE OR REPLACE FUNCTION test_fail_insert() RETURNS trigger LANGUAGE plpgsql
      AS $$ BEGIN RAISE EXCEPTION 'simulated database failure'; END $$;
    CREATE TRIGGER test_fail BEFORE INSERT ON transactions
      FOR EACH ROW WHEN (NEW.amount = 777) EXECUTE FUNCTION test_fail_insert();
  `);
  try {
    const response = await app.sync(sender, [first, failing, last]);
    assert.deepEqual(
      response.results.map((result) => [result.transaction_id, result.status]),
      [
        [first.transaction_id, 'CONFIRMED'],
        [last.transaction_id, 'CONFIRMED'],
      ],
    );
    // The failed payment's balance changes were rolled back.
    assert.equal(response.updated_balances.offline_balance, 499700);
  } finally {
    await app.pool.query('DROP TRIGGER test_fail ON transactions; DROP FUNCTION test_fail_insert();');
  }

  assert.equal((await app.sync(sender, [failing])).results[0].status, 'CONFIRMED');
});

// Holding the sender's wallet forces both requests to overlap inside the database.
const whileWalletLocked = async <T>(userId: string, waiters: number, start: () => Promise<T>) => {
  const blocker = await app.pool.connect();
  try {
    await blocker.query('BEGIN');
    await blocker.query('SELECT 1 FROM wallets WHERE user_id = $1 FOR UPDATE', [userId]);
    const running = start();
    for (let attempt = 0; ; attempt += 1) {
      const waiting = await app.pool.query(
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

test('bug 4: both phones can sync the same payment at once', async () => {
  const sender = await app.registerWithKey();
  const receiver = await app.registerWithKey();
  const payment = signedPayment(sender.key, { from_user_id: sender.id, to_user_id: receiver.id, amount: 1000 });

  const responses = await whileWalletLocked(sender.id, 2, () =>
    Promise.all([app.sync(sender, [payment]), app.sync(receiver, [payment])]),
  );

  for (const response of responses) {
    assert.deepEqual(response.results, [
      { transaction_id: payment.transaction_id, status: 'CONFIRMED', rejection_reason: null },
    ]);
  }
  assert.equal((await app.balances(sender)).offline_balance, 499000);
  assert.equal((await app.balances(receiver)).online_balance, 501000);
});

test('parallel offline payments cannot overspend', async () => {
  const sender = await app.registerWithKey();
  const receiver = await app.registerWithKey();
  const payments = Array.from({ length: 5 }, () =>
    signedPayment(sender.key, { from_user_id: sender.id, to_user_id: receiver.id, amount: 200000 }),
  );

  const responses = await Promise.all(payments.map((payment) => app.sync(sender, [payment])));

  const statuses = responses.map((response) => response.results[0].status);
  assert.equal(statuses.filter((status) => status === 'CONFIRMED').length, 2);
  assert.equal((await app.balances(sender)).offline_balance, 100000);
  assert.equal((await app.balances(receiver)).online_balance, 900000);
});

test('parallel online transfers cannot overspend', async () => {
  const sender = await app.register();
  const receiver = await app.register();

  const responses = await Promise.all(
    Array.from({ length: 10 }, () =>
      app.api('POST', '/transactions', { token: sender.token, body: { receiverUserId: receiver.id, amount: 200000 } }),
    ),
  );

  assert.equal(responses.filter((response) => response.status === 201).length, 2);
  assert.equal((await app.balances(sender)).online_balance, 100000);
  assert.equal((await app.balances(receiver)).online_balance, 900000);
});
