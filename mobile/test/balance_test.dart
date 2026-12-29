import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:offline_wallet/crypto/signer.dart';
import 'package:offline_wallet/db/ledger.dart';
import 'package:offline_wallet/models/transaction.dart';
import 'package:offline_wallet/providers/auth_provider.dart';
import 'package:offline_wallet/providers/transactions_provider.dart';
import 'package:offline_wallet/providers/wallet_provider.dart';
import 'package:offline_wallet/services/payment_service.dart';
import 'package:offline_wallet/services/sync_service.dart';

import 'fakes.dart';

class FakeSigner implements Signer {
  @override
  Future<String> sign({
    required String payload,
    required String privateKey,
    required String publicKey,
  }) async =>
      'signature';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const incoming = WalletTransaction(
  transactionId: 'payment-2',
  fromUserId: 'bob-id',
  toUserId: 'alice-id',
  amount: 700,
  currency: 'INR',
  timestamp: '2026-01-01T00:00:05Z',
  fromPublicKey: 'bob-key',
  signature: 'signature',
  direction: OfflineTransactionDirection.received,
  status: OfflineTransactionStatus.pendingSync,
  createdAt: '2026-01-01T00:00:05Z',
);

void main() {
  late FakeDatabase db;
  late FakeApi api;

  setUp(() {
    db = FakeDatabase()
      ..session = alice
      ..wallet = aliceWallet;
    api = FakeApi();
  });

  /// Starting a second one with the same database is an app restart.
  Future<ProviderContainer> startApp() async {
    final container = ProviderContainer(overrides: [
      ...fakeOverrides(db, api),
      signerProvider.overrideWithValue(FakeSigner()),
    ]);
    addTearDown(container.dispose);
    await container.read(appBootstrapProvider.future);
    await container.read(walletBootstrapProvider.future);
    await container.read(transactionsBootstrapProvider.future);
    return container;
  }

  Future<WalletTransaction?> pay(ProviderContainer app, int amount) => app
      .read(paymentServiceProvider)
      .payOffline(toUserId: 'bob-id', amount: amount);

  Future<void> refresh(ProviderContainer app) =>
      app.read(syncServiceProvider).syncIfOnline();

  int spendable(ProviderContainer app) => app.read(spendableOfflineProvider);

  int online(ProviderContainer app) =>
      app.read(walletProvider).onlineBalance;

  List<WalletTransaction> history(ProviderContainer app) =>
      app.read(transactionsProvider);

  test('a refresh that cannot sync keeps pending spending subtracted',
      () async {
    final app = await startApp();
    await pay(app, 20000);
    expect(spendable(app), 480000);

    api.serverError = networkError();
    await refresh(app);

    expect(spendable(app), 480000);
    expect(history(app).single.status, OfflineTransactionStatus.pendingSync);
    expect(db.wallet!.offlineBalance, 500000, reason: 'stored as received');
  });

  test('unsynced spending survives a restart and is counted once after sync',
      () async {
    final first = await startApp();
    await pay(first, 20000);

    final restarted = await startApp();
    expect(spendable(restarted), 480000);
    expect(history(restarted), hasLength(1));

    await refresh(restarted);
    await refresh(restarted);

    expect(spendable(restarted), 480000);
    expect(api.offline, 480000);
    expect(history(restarted).single.status, OfflineTransactionStatus.confirmed);
  });

  test('tapping pay twice cannot spend more than there is', () async {
    final app = await startApp();

    final results = await Future.wait([pay(app, 300000), pay(app, 300000)]);

    expect(results.whereType<WalletTransaction>(), hasLength(1));
    expect(history(app), hasLength(1));
    expect(spendable(app), 200000);
  });

  test('incoming money is pending and not spendable until it settles',
      () async {
    final app = await startApp();
    expect(
        await app.read(paymentServiceProvider).receiveOffline(incoming), isTrue);
    expect(await app.read(paymentServiceProvider).receiveOffline(incoming),
        isFalse);

    expect(spendable(app), 500000);
    expect(online(app), 500000);
    expect(app.read(pendingIncomingProvider), 700);
    expect(await pay(app, 500001), isNull);

    await refresh(app);

    expect(online(app), 500700);
    expect(spendable(app), 500000);
    expect(app.read(pendingIncomingProvider), 0);
  });

  test('a rejected outgoing payment becomes spendable again', () async {
    final app = await startApp();
    final payment = (await pay(app, 20000))!;
    api.rejections[payment.transactionId] = 'INSUFFICIENT_FUNDS';

    await refresh(app);

    expect(spendable(app), 500000);
    final row = history(app).single;
    expect(row.status, OfflineTransactionStatus.rejected);
    expect(rejectionText(row.rejectionReason), 'Not enough offline balance');
  });

  test('a rejected incoming payment is never counted', () async {
    final app = await startApp();
    await app.read(paymentServiceProvider).receiveOffline(incoming);
    api.rejections[incoming.transactionId] = 'INVALID_SIGNATURE';

    await refresh(app);

    expect(online(app), 500000);
    expect(spendable(app), 500000);
    expect(app.read(pendingIncomingProvider), 0);
    expect(history(app).single.status, OfflineTransactionStatus.rejected);
  });

  test('server and phone copies of a payment appear once', () async {
    final app = await startApp();
    final payment = (await pay(app, 100))!;
    // The other phone synced first, and the server writes milliseconds.
    api.settle(payment);
    api.settle(incoming);

    await refresh(app);
    await refresh(app);

    expect(history(app), hasLength(2));
    final mine = history(app)
        .firstWhere((t) => t.transactionId == payment.transactionId);
    expect(mine.timestamp, payment.timestamp, reason: 'still as signed');
    expect(mine.status, OfflineTransactionStatus.confirmed);
  });

  test('a reused id with another amount is shown as a second payment', () async {
    final app = await startApp();
    await app.read(paymentServiceProvider).receiveOffline(incoming);
    api.history['other'] = WalletTransaction.fromApiMap({
      ...incoming.toJson(),
      'amount': 900,
      'direction': 'RECEIVED',
      'status': 'CONFIRMED',
    });
    api.serverError = null;

    await refresh(app);

    expect(history(app), hasLength(2));
  });

  test('converting moves money once', () async {
    final app = await startApp();

    final problem =
        await app.read(syncServiceProvider).convertToOffline(10000);

    expect(problem, isNull);
    expect(online(app), 490000);
    expect(spendable(app), 510000);
  });

  test('a lost convert reply reloads balances and does not retry', () async {
    final app = await startApp();
    api.loseConvertReply = true;

    final problem =
        await app.read(syncServiceProvider).convertToOffline(10000);

    expect(problem, contains('Check your balances'));
    expect(api.convertCalls, 1);
    expect(online(app), 490000);
    expect(spendable(app), 510000);
  });

  test('a refused convert says why and changes nothing', () async {
    final app = await startApp();

    final problem =
        await app.read(syncServiceProvider).convertToOffline(600000);

    expect(problem, 'Not enough online balance.');
    expect(online(app), 500000);
  });

  test('refreshes and converts never overlap', () async {
    final app = await startApp();
    await pay(app, 100);
    api.mostAtOnce = 0;
    final gate = api.hold = Completer<void>();

    final sync = app.read(syncServiceProvider);
    final all = [
      sync.syncIfOnline(),
      sync.syncIfOnline(),
      sync.convertToOffline(10000),
      sync.syncIfOnline(),
    ];
    await pumpEventQueue();
    gate.complete();
    await Future.wait<Object?>(all);

    expect(api.mostAtOnce, 1);
    expect(api.convertCalls, 1);
    expect(spendable(app), 509900);
  });
}
