import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { startTestApp, TestApp } from './helpers';

let app: TestApp;
before(async () => {
  app = await startTestApp();
});
after(async () => app?.close());

test('login with the right password returns a token that works', async () => {
  const user = await app.register();
  const login = await app.api('POST', '/auth/login', { body: { phone: user.phone, password: 'secret123' } });
  assert.equal(login.status, 200);
  assert.equal(login.body.user.id, user.id);
  const wallet = await app.api('GET', '/wallet/balance', { token: login.body.token });
  assert.deepEqual(wallet.body, { online_balance: 500000, offline_balance: 500000 });
});

test('login with a wrong password is refused', async () => {
  const user = await app.register();
  const login = await app.api('POST', '/auth/login', { body: { phone: user.phone, password: 'wrong-password' } });
  assert.equal(login.status, 400);
  assert.equal(login.body.token, undefined);
});

test('protected routes need a valid token', async () => {
  const routes: [string, string][] = [
    ['GET', '/wallet/balance'],
    ['GET', '/wallet/offline-tokens'],
    ['POST', '/wallet/mint-offline-tokens'],
    ['POST', '/wallet/sync-offline-token-spent'],
    ['POST', '/wallet/redeem-offline-token'],
    ['GET', '/transactions'],
    ['POST', '/transactions'],
    ['POST', '/sync'],
    ['POST', '/auth/register-key'],
  ];
  for (const [method, route] of routes) {
    assert.equal((await app.api(method, route)).status, 401, `${method} ${route} without a token`);
    assert.equal((await app.api(method, route, { token: 'forged' })).status, 401, `${method} ${route} forged token`);
  }
});
