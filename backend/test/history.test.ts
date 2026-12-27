import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { startTestApp, TestApp } from './helpers';

let app: TestApp;
before(async () => {
  app = await startTestApp();
});
after(async () => app?.close());

test('bug 7: online transfers have a timestamp', async () => {
  const sender = await app.register();
  const receiver = await app.register();

  const created = await app.api('POST', '/transactions', {
    token: sender.token,
    body: { receiverUserId: receiver.id, amount: 100 },
  });
  const listed = (await app.api('GET', '/transactions', { token: receiver.token })).body.transactions[0];

  assert.equal(created.body.timestamp, created.body.createdAt);
  assert.equal(listed.timestamp, listed.created_at);
  assert.ok(!Number.isNaN(Date.parse(listed.timestamp)));
});
