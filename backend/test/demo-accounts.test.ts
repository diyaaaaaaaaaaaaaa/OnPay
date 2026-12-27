import assert from 'node:assert/strict';
import { randomInt } from 'node:crypto';
import { after, before, test } from 'node:test';
import { startTestApp, TestApp } from './helpers';

let app: TestApp;
before(async () => {
  app = await startTestApp();
});
after(async () => app?.close());

const phoneStartingWith9 = () => `9${String(randomInt(0, 1_000_000_000)).padStart(9, '0')}`;

test('bug 2: no token without a password, even for a registered phone starting with 9', async () => {
  const user = await app.register(phoneStartingWith9());

  const response = await app.api('POST', '/auth/demo-session', {
    body: { deviceId: `device_${user.phone.slice(1)}`, name: 'Attacker', publicKey: 'attacker-key' },
  });

  assert.equal(response.status, 404);
  assert.equal(response.body.token, undefined);
});

test('bug 2: accounts left over from demo sessions cannot be logged into', async () => {
  const { hashPassword } = require('../src/utils/password') as typeof import('../src/utils/password');
  const phone = phoneStartingWith9();
  // Demo accounts had a password derived from the device id, which the phone number reveals.
  const password = `demo_device_${phone.slice(1)}`;
  await app.pool.query(`INSERT INTO users (name, phone, password_hash) VALUES ('Wallet 0000', $1, $2)`, [
    phone,
    hashPassword(password),
  ]);

  const response = await app.api('POST', '/auth/login', { body: { phone, password } });

  assert.equal(response.status, 400);
  assert.equal(response.body.token, undefined);
});

test('bug 2: new accounts cannot take a demo-style password', async () => {
  const response = await app.api('POST', '/auth/register', {
    body: { name: 'Test', phone: phoneStartingWith9(), password: 'demo_device_123456' },
  });
  assert.equal(response.status, 400);
});
