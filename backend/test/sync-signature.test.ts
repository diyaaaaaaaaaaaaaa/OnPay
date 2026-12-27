import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { signedPayment, startTestApp, TestApp } from './helpers';

let app: TestApp;
before(async () => {
  app = await startTestApp();
});
after(async () => app?.close());

test('bug 1: a correctly signed offline payment settles', async () => {
  const sender = await app.registerWithKey();
  const receiver = await app.registerWithKey();
  const payment = signedPayment(sender.key, { from_user_id: sender.id, to_user_id: receiver.id, amount: 2500 });

  const response = await app.sync(receiver, [payment]);

  assert.deepEqual(response.results, [
    { transaction_id: payment.transaction_id, status: 'CONFIRMED', rejection_reason: null },
  ]);
  assert.deepEqual(await app.balances(sender), { online_balance: 500000, offline_balance: 497500 });
  assert.deepEqual(await app.balances(receiver), { online_balance: 502500, offline_balance: 500000 });
});

test('bug 1: wrong-length signatures are rejected as invalid, not as a server error', async () => {
  const sender = await app.registerWithKey();
  const receiver = await app.registerWithKey();
  const good = signedPayment(sender.key, { from_user_id: sender.id, to_user_id: receiver.id, amount: 100 });

  for (const signature of ['AAAA', `${good.signature.slice(0, -2)}AAAAAAAA`]) {
    const response = await app.sync(sender, [{ ...good, signature }]);
    assert.equal(response.results[0].rejection_reason, 'INVALID_SIGNATURE');
  }
});

test('bug 1: a wrong-length registered key is rejected as an invalid signature', async () => {
  const sender = await app.registerWithKey();
  const receiver = await app.registerWithKey();
  const shortKey = { ...sender.key, publicKey: 'AAAA' };
  await app.useKey(sender, shortKey);
  const payment = signedPayment(shortKey, { from_user_id: sender.id, to_user_id: receiver.id, amount: 100 });

  const response = await app.sync(sender, [payment]);

  assert.equal(response.results[0].rejection_reason, 'INVALID_SIGNATURE');
});
