import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { newKey, signedPayment, startTestApp, TestApp } from './helpers';

let app: TestApp;
before(async () => {
  app = await startTestApp();
});
after(async () => app?.close());

const storedRows = async (transactionId: string) =>
  (await app.pool.query('SELECT status, rejection_reason FROM transactions WHERE id = $1', [transactionId])).rows;

test('bug 3a: a bad signature stores nothing and does not block the real payment', async () => {
  const sender = await app.registerWithKey();
  const receiver = await app.registerWithKey();
  const real = signedPayment(sender.key, { from_user_id: sender.id, to_user_id: receiver.id, amount: 1000 });
  const forged = signedPayment(newKey(), { ...real });

  const bad = await app.sync(sender, [{ ...forged, from_public_key: sender.key.publicKey }]);
  assert.equal(bad.results[0].rejection_reason, 'INVALID_SIGNATURE');
  const unknownKey = await app.sync(sender, [forged]);
  assert.equal(unknownKey.results[0].rejection_reason, 'KEY_MISMATCH');
  assert.deepEqual(await storedRows(real.transaction_id), []);

  const good = await app.sync(receiver, [real]);
  assert.equal(good.results[0].status, 'CONFIRMED');
});

test('bug 3b: reusing an id for another recipient cannot make the receiver see a false CONFIRMED', async () => {
  const sender = await app.registerWithKey();
  const receiver = await app.registerWithKey();
  const friend = await app.registerWithKey();
  const toReceiver = signedPayment(sender.key, { from_user_id: sender.id, to_user_id: receiver.id, amount: 500000 });
  const toFriend = signedPayment(sender.key, {
    transaction_id: toReceiver.transaction_id,
    from_user_id: sender.id,
    to_user_id: friend.id,
    amount: 500000,
  });

  assert.equal((await app.sync(sender, [toFriend])).results[0].status, 'CONFIRMED');
  const result = (await app.sync(receiver, [toReceiver])).results[0];

  // The money is gone, so the receiver must be told the truth.
  assert.equal(result.status, 'REJECTED');
  assert.equal(result.rejection_reason, 'INSUFFICIENT_FUNDS');
  assert.equal((await app.balances(receiver)).online_balance, 500000);
});

test('bug 3b: two payments sharing an id both settle when there is money for both', async () => {
  const sender = await app.registerWithKey();
  const receiver = await app.registerWithKey();
  const friend = await app.registerWithKey();
  const first = signedPayment(sender.key, { from_user_id: sender.id, to_user_id: friend.id, amount: 100 });
  const second = signedPayment(sender.key, {
    transaction_id: first.transaction_id,
    from_user_id: sender.id,
    to_user_id: receiver.id,
    amount: 200,
  });

  await app.sync(sender, [first]);
  assert.equal((await app.sync(receiver, [second])).results[0].status, 'CONFIRMED');
  assert.equal((await app.balances(receiver)).online_balance, 500200);
  assert.equal((await app.balances(sender)).offline_balance, 499700);
});

test('bug 3c: changing keys after paying does not invalidate the payment', async () => {
  const sender = await app.registerWithKey();
  const receiver = await app.registerWithKey();
  const payment = signedPayment(sender.key, { from_user_id: sender.id, to_user_id: receiver.id, amount: 1000 });

  await app.useKey(sender, newKey());

  assert.equal((await app.sync(receiver, [payment])).results[0].status, 'CONFIRMED');
});

test('bug 3c: another user\'s key is not accepted', async () => {
  const sender = await app.registerWithKey();
  const receiver = await app.registerWithKey();
  const payment = signedPayment(receiver.key, { from_user_id: sender.id, to_user_id: receiver.id, amount: 1000 });

  assert.equal((await app.sync(receiver, [payment])).results[0].rejection_reason, 'KEY_MISMATCH');
});
