import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { after, before, test } from 'node:test';
import { startTestApp, TestApp, TestUser } from './helpers';

let app: TestApp;
before(async () => {
  app = await startTestApp();
});
after(async () => app?.close());

const pay = (sender: TestUser, receiver: TestUser, amount: number, requestId?: string) =>
  app.api('POST', '/transactions', {
    token: sender.token,
    body: { receiverUserId: receiver.id, amount, requestId },
  });

const online = async (user: TestUser) => (await app.balances(user)).online_balance;

const history = async (user: TestUser) =>
  (await app.api('GET', '/transactions', { token: user.token })).body.transactions as unknown[];

test('the same request again returns the original payment and moves no money', async () => {
  const sender = await app.register();
  const receiver = await app.register();
  const requestId = randomUUID();

  const first = await pay(sender, receiver, 1000, requestId);
  const again = await pay(sender, receiver, 1000, requestId);
  const upperCase = await app.api('POST', '/transactions', {
    token: sender.token,
    body: { receiverUserId: receiver.id.toUpperCase(), amount: 1000, requestId: requestId.toUpperCase() },
  });

  assert.equal(first.status, 201, JSON.stringify(first.body));
  assert.deepEqual(again.body, first.body);
  assert.deepEqual(upperCase.body, first.body);
  assert.equal(await online(sender), 499000);
  assert.equal(await online(receiver), 501000);
  assert.equal((await history(sender)).length, 1);
});

test('the original is returned even after the money has run out', async () => {
  const sender = await app.register();
  const receiver = await app.register();
  const requestId = randomUUID();

  const first = await pay(sender, receiver, 500000, requestId);
  const again = await pay(sender, receiver, 500000, requestId);

  assert.equal(again.status, 201, JSON.stringify(again.body));
  assert.deepEqual(again.body, first.body);
  assert.equal(await online(receiver), 1000000);
});

test('the same ID with another receiver or amount is refused', async () => {
  const sender = await app.register();
  const receiver = await app.register();
  const other = await app.register();
  const requestId = randomUUID();
  await pay(sender, receiver, 1000, requestId);

  for (const response of [await pay(sender, receiver, 2000, requestId), await pay(sender, other, 1000, requestId)]) {
    assert.equal(response.status, 409);
    assert.equal(response.body.message, 'This request ID was already used for a different payment');
  }
  assert.equal(await online(sender), 499000);
  assert.equal(await online(other), 500000);
});

test('two identical requests at the same moment move money once', async () => {
  const sender = await app.register();
  const receiver = await app.register();
  const requestId = randomUUID();

  const [first, second] = await app.whileWalletLocked(sender.id, 2, () =>
    Promise.all([pay(sender, receiver, 1000, requestId), pay(sender, receiver, 1000, requestId)]),
  );

  assert.equal(first.status, 201, JSON.stringify(first.body));
  assert.equal(second.status, 201, JSON.stringify(second.body));
  assert.deepEqual(first.body, second.body);
  assert.equal(await online(sender), 499000);
  assert.equal(await online(receiver), 501000);
});

test('the same ID sent to two receivers at once pays only one', async () => {
  const sender = await app.register();
  const receiver = await app.register();
  const other = await app.register();
  const requestId = randomUUID();

  const responses = await app.whileWalletLocked(sender.id, 2, () =>
    Promise.all([pay(sender, receiver, 1000, requestId), pay(sender, other, 1000, requestId)]),
  );

  assert.deepEqual(responses.map((response) => response.status).sort(), [201, 409]);
  assert.equal(await online(sender), 499000);
});

test('a payment refused for low balance does not use up the ID', async () => {
  const sender = await app.register();
  const receiver = await app.register();
  const requestId = randomUUID();

  const refused = await pay(sender, receiver, 600000, requestId);
  assert.equal(refused.body.message, 'Insufficient online balance');

  await pay(await app.register(), sender, 100000);
  const accepted = await pay(sender, receiver, 600000, requestId);

  assert.equal(accepted.status, 201, JSON.stringify(accepted.body));
  assert.equal(await online(sender), 0);
  assert.equal(await online(receiver), 1100000);
});

test('each sender has their own IDs', async () => {
  const first = await app.register();
  const second = await app.register();
  const receiver = await app.register();
  const requestId = randomUUID();

  assert.equal((await pay(first, receiver, 100, requestId)).status, 201);
  assert.equal((await pay(second, receiver, 200, requestId)).status, 201);
  assert.equal(await online(receiver), 500300);
});

test('requests without an ID still work, and each one pays', async () => {
  const sender = await app.register();
  const receiver = await app.register();

  assert.equal((await pay(sender, receiver, 100)).status, 201);
  assert.equal((await pay(sender, receiver, 100)).status, 201);
  assert.equal(await online(sender), 499800);
});

test('the sender sees the request ID in the reply and in history, the receiver never does', async () => {
  const sender = await app.register();
  const receiver = await app.register();
  const requestId = randomUUID();

  const reply = await pay(sender, receiver, 100, requestId);
  const repeat = await pay(sender, receiver, 100, requestId);
  const mine = (await app.api('GET', '/transactions', { token: sender.token })).body.transactions;
  const theirs = (await app.api('GET', '/transactions', { token: receiver.token })).body.transactions;

  assert.equal(reply.body.requestId, requestId);
  assert.equal(repeat.body.requestId, requestId);
  assert.equal(mine[0].request_id, requestId);
  assert.equal(theirs.length, 1);
  assert.ok(!('request_id' in theirs[0]) && !('requestId' in theirs[0]));
  assert.ok(!JSON.stringify(theirs).includes(requestId), 'the receiver was sent the request ID');
});

test('payments without a request ID have no such field', async () => {
  const sender = await app.register();
  const receiver = await app.register();
  // As stored before request IDs existed.
  await app.pool.query(
    `INSERT INTO transactions (id, from_user_id, to_user_id, amount, type, status)
     VALUES (gen_random_uuid(), $1, $2, 50, 'ONLINE', 'CONFIRMED')`,
    [sender.id, receiver.id],
  );
  const reply = await pay(sender, receiver, 100);

  const mine = (await app.api('GET', '/transactions', { token: sender.token })).body.transactions;

  assert.equal(mine.length, 2);
  for (const row of [reply.body, ...mine]) {
    assert.ok(!('request_id' in row) && !('requestId' in row), JSON.stringify(row));
  }
});

test('a request ID that is not a UUID is refused', async () => {
  const sender = await app.register();
  const receiver = await app.register();

  assert.equal((await pay(sender, receiver, 100, 'abc')).status, 400);
  assert.equal(await online(sender), 500000);
});
