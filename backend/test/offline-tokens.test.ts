import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { startTestApp, TestApp, TestUser } from './helpers';

let app: TestApp;
before(async () => {
  app = await startTestApp();
});
after(async () => app?.close());

const mint = (user: TestUser, amount: number) =>
  app.api('POST', '/wallet/mint-offline-tokens', { token: user.token, body: { amount } });

test('bug 5: a token cannot be redeemed for more than it is worth', async () => {
  const owner = await app.register();
  const redeemer = await app.register();
  const token = (await mint(owner, 1000)).body.tokens[0];
  const redeem = (amount: number) =>
    app.api('POST', '/wallet/redeem-offline-token', { token: redeemer.token, body: { token: { ...token, amount } } });

  for (const amount of [300000, 999, 1000.5]) {
    assert.equal((await redeem(amount)).status, 400, `amount ${amount}`);
  }
  assert.deepEqual(await app.balances(redeemer), { online_balance: 500000, offline_balance: 500000 });

  const ok = await redeem(1000);
  assert.equal(ok.status, 200, JSON.stringify(ok.body));
  assert.equal(ok.body.wallet.online_balance, 501000);
  assert.deepEqual(await app.balances(owner), { online_balance: 499000, offline_balance: 500000 });
  assert.equal((await redeem(1000)).status, 400, 'second redeem');
});

test('bug 5: mint amounts must be whole positive numbers', async () => {
  const user = await app.register();
  for (const amount of [10.5, 0, -100]) {
    assert.equal((await mint(user, amount)).status, 400, `amount ${amount}`);
  }
  assert.deepEqual(await app.balances(user), { online_balance: 500000, offline_balance: 500000 });
});
