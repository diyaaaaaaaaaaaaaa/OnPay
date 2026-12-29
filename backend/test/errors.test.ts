import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { after, before, mock, test } from 'node:test';
import { startTestApp, TestApp } from './helpers';

let app: TestApp;
before(async () => {
  app = await startTestApp();
});
after(async () => app?.close());

type Reply = { status: number; body: any };

const expectError = (reply: Reply, status: number, code: string, message?: string) => {
  assert.equal(reply.status, status, JSON.stringify(reply.body));
  assert.equal(reply.body.code, code);
  assert.deepEqual(Object.keys(reply.body).sort(), ['code', 'message']);
  // The app on phones matches these word for word.
  if (message) assert.equal(reply.body.message, message);
};

const randomPhone = () => `6${String(Math.floor(Math.random() * 1e9)).padStart(9, '0')}`;

test('login and registration errors', async () => {
  const user = await app.register();
  const login = (phone: string, password: string) => app.api('POST', '/auth/login', { body: { phone, password } });
  const register = (phone: string, password = 'secret123') =>
    app.api('POST', '/auth/register', { body: { name: 'T', phone, password } });

  expectError(await login(user.phone, 'wrong-password'), 400, 'INVALID_LOGIN', 'Invalid phone or password');
  expectError(await login(randomPhone(), 'secret123'), 400, 'INVALID_LOGIN', 'Invalid phone or password');
  expectError(await register(user.phone), 409, 'PHONE_TAKEN', 'An account with this phone already exists');
  expectError(await register(randomPhone(), 'demo_1234'), 400, 'INVALID_REQUEST', 'Password cannot start with "demo_"');
  expectError(await register('1'), 400, 'INVALID_REQUEST');

  const phone = randomPhone();
  const twice = await Promise.all([register(phone), register(phone)]);
  assert.deepEqual(twice.map((reply) => reply.status).sort(), [201, 409]);
  expectError(twice.find((reply) => reply.status === 409)!, 409, 'PHONE_TAKEN');
});

test('a missing or expired token is 401', async () => {
  expectError(await app.api('GET', '/wallet/balance'), 401, 'UNAUTHORIZED');
  expectError(await app.api('GET', '/wallet/balance', { token: 'expired' }), 401, 'UNAUTHORIZED');
});

test('payment errors', async () => {
  const sender = await app.register();
  const receiver = await app.register();
  const pay = (receiverUserId: string, amount: number, requestId?: string) =>
    app.api('POST', '/transactions', { token: sender.token, body: { receiverUserId, amount, requestId } });
  const requestId = randomUUID();

  expectError(await pay(receiver.id, 600000), 400, 'INSUFFICIENT_BALANCE', 'Insufficient online balance');
  expectError(await pay(randomUUID(), 100), 404, 'RECEIVER_NOT_FOUND', 'Receiver user not found');
  expectError(await pay(sender.id, 100), 400, 'SELF_PAYMENT', 'Sender and receiver cannot be the same user');
  expectError(await pay(receiver.id, -1), 400, 'INVALID_REQUEST');
  await pay(receiver.id, 100, requestId);
  expectError(await pay(receiver.id, 200, requestId), 409, 'REQUEST_ID_CONFLICT');
  expectError(
    await app.api('POST', '/wallet/convert-to-offline', { token: sender.token, body: { amount: 600000 } }),
    400,
    'INSUFFICIENT_BALANCE',
    'Insufficient online balance',
  );
});

test('bad requests do not echo what was sent', async () => {
  const log = mock.method(console, 'error', () => {});
  try {
    const broken = await app.api('POST', '/auth/login', { raw: '{"password": hunter2-secret}' });
    expectError(broken, 400, 'INVALID_REQUEST', 'The request was not valid.');
    const huge = await app.api('POST', '/auth/login', { body: { password: 'x'.repeat(200_000) } });
    expectError(huge, 413, 'INVALID_REQUEST', 'The request was not valid.');
    expectError(await app.api('GET', '/nothing-here'), 404, 'NOT_FOUND');
    assert.equal(log.mock.callCount(), 0);
  } finally {
    log.mock.restore();
  }
});

test('a database failure is logged on the server and not sent to the client', async () => {
  const sender = await app.register();
  const receiver = await app.register();
  await app.pool.query(`
    CREATE OR REPLACE FUNCTION test_break() RETURNS trigger LANGUAGE plpgsql
      AS $$ BEGIN RAISE EXCEPTION 'private database detail'; END $$;
    CREATE TRIGGER test_break BEFORE INSERT ON transactions FOR EACH ROW EXECUTE FUNCTION test_break();
    CREATE TRIGGER test_break BEFORE INSERT ON users FOR EACH ROW EXECUTE FUNCTION test_break();
  `);
  const log = mock.method(console, 'error', () => {});
  try {
    const payment = await app.api('POST', '/transactions', {
      token: sender.token,
      body: { receiverUserId: receiver.id, amount: 100 },
    });
    const registration = await app.api('POST', '/auth/register', {
      body: { name: 'T', phone: randomPhone(), password: 'hunter2-secret' },
    });

    for (const reply of [payment, registration]) {
      expectError(reply, 500, 'SERVER_ERROR', 'Something went wrong. Please try again.');
    }
    const logged = log.mock.calls.map((call) => call.arguments.join(' ')).join('\n');
    assert.match(logged, /POST \/api\/transactions/);
    assert.match(logged, /private database detail/);
    assert.ok(!logged.includes('hunter2-secret'), 'password in the log');
    assert.ok(!logged.includes(sender.token), 'token in the log');
    assert.equal((await app.balances(sender)).online_balance, 500000);
  } finally {
    log.mock.restore();
    await app.pool.query(
      'DROP TRIGGER test_break ON transactions; DROP TRIGGER test_break ON users; DROP FUNCTION test_break();',
    );
  }
});

test('tokens and database passwords are hidden in logs', () => {
  const { logError } = require('../src/utils/log-error') as typeof import('../src/utils/log-error');
  const log = mock.method(console, 'error', () => {});
  try {
    logError('test', new Error('eyJhbGci.eyJzdWIi.c2lnbmF0dXJl postgresql://onpay:pw@localhost/db'));
    const logged = String(log.mock.calls[0].arguments[0]);
    assert.ok(!logged.includes('eyJ') && !logged.includes(':pw@'), logged);
  } finally {
    log.mock.restore();
  }
});
