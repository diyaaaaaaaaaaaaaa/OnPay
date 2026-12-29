import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { startTestApp, TestApp, TestUser } from './helpers';

let app: TestApp;
before(async () => {
  app = await startTestApp();
});
after(async () => app?.close());

const convert = (user: TestUser, amount: unknown) =>
  app.api('POST', '/wallet/convert-to-offline', { token: user.token, body: { amount } });

test('converting moves whole paise from online to offline', async () => {
  const user = await app.register();

  const response = await convert(user, 12345);

  assert.equal(response.status, 200, JSON.stringify(response.body));
  assert.deepEqual(response.body, { online_balance: 487655, offline_balance: 512345 });
  assert.deepEqual(await app.balances(user), response.body);
});

test('converting more than the online balance changes nothing', async () => {
  const user = await app.register();

  const response = await convert(user, 500001);

  assert.equal(response.status, 400);
  assert.equal(response.body.message, 'Insufficient online balance');
  assert.deepEqual(await app.balances(user), { online_balance: 500000, offline_balance: 500000 });
});

test('invalid amounts are refused', async () => {
  const user = await app.register();
  for (const amount of [0, -100, 10.5, '100', null, undefined, 1e300]) {
    assert.equal((await convert(user, amount)).status, 400, `amount ${amount}`);
  }
  assert.deepEqual(await app.balances(user), { online_balance: 500000, offline_balance: 500000 });
});

test('parallel converts cannot take more than the online balance', async () => {
  const user = await app.register();

  const responses = await Promise.all(Array.from({ length: 10 }, () => convert(user, 200000)));

  assert.equal(responses.filter((response) => response.status === 200).length, 2);
  assert.deepEqual(await app.balances(user), { online_balance: 100000, offline_balance: 900000 });
});

test('the offline token endpoints are gone', async () => {
  const user = await app.register();
  for (const [method, route] of [
    ['POST', '/wallet/mint-offline-tokens'],
    ['GET', '/wallet/offline-tokens'],
    ['POST', '/wallet/sync-offline-token-spent'],
    ['POST', '/wallet/redeem-offline-token'],
  ]) {
    assert.equal((await app.api(method, route, { token: user.token })).status, 404, route);
  }
});
