import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:offline_wallet/app.dart';
import 'package:offline_wallet/models/auth_session.dart';
import 'package:offline_wallet/db/ledger.dart';
import 'package:offline_wallet/models/transaction.dart';
import 'package:offline_wallet/models/wallet.dart';
import 'package:offline_wallet/providers/app_mode_provider.dart';
import 'package:offline_wallet/providers/auth_controller_provider.dart';
import 'package:offline_wallet/providers/auth_provider.dart';
import 'package:offline_wallet/providers/transactions_provider.dart';
import 'package:offline_wallet/providers/wallet_provider.dart';
import 'package:offline_wallet/services/sync_service.dart';

import 'fakes.dart';

const bobId = 'bob-id';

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
    final app = ProviderContainer(overrides: fakeOverrides(db, api));
    addTearDown(app.dispose);
    await app.read(appBootstrapProvider.future);
    await app.read(walletBootstrapProvider.future);
    await app.read(transactionsBootstrapProvider.future);
    return app;
  }

  SyncService sync(ProviderContainer app) => app.read(syncServiceProvider);

  Future<OnlineOutcome> pay(ProviderContainer app, [int amount = 20000]) =>
      sync(app).payOnline(receiverUserId: bobId, amount: amount);

  /// What happens when the app opens, the connection returns or Sync is tapped.
  Future<void> check(ProviderContainer app) =>
      sync(app).syncIfOnline(checkPayments: true);

  List<WalletTransaction> history(ProviderContainer app) =>
      app.read(transactionsProvider);

  int available(ProviderContainer app) => app.read(availableOnlineProvider);

  void expectPaidOnce(ProviderContainer app) {
    expect(history(app).single.status, OfflineTransactionStatus.confirmed);
    expect(api.online, 480000);
    expect(available(app), 480000);
    expect(app.read(walletProvider).onlineBalance, 480000);
  }

  void expectChecking(ProviderContainer app, {required int left}) {
    expect(history(app).single.status, OfflineTransactionStatus.checking);
    expect(available(app), left);
  }

  test('a normal payment is confirmed at once and leaves nothing to check',
      () async {
    final app = await startApp();

    final outcome = await pay(app);

    expect(outcome.result, OnlineResult.sent);
    expect(outcome.message, 'Sent Rs. 200.00 online.');
    expectPaidOnce(app);
    await check(app);
    expect(api.sentIds, hasLength(1));
  });

  test('the payment is saved before it is sent', () async {
    final app = await startApp();
    final gate = api.hold = Completer<void>();

    final paying = pay(app);
    await pumpEventQueue();

    expectChecking(app, left: 480000);
    expect(db.rows.single.status, OfflineTransactionStatus.checking);
    gate.complete();
    await paying;
    expect(api.sentIds, hasLength(1));
    expectPaidOnce(app);
  });

  test('a payment that cannot be saved is not sent', () async {
    db = _FullDatabase()
      ..session = alice
      ..wallet = aliceWallet;
    final app = await startApp();

    final outcome = await pay(app);

    expect(outcome.result, OnlineResult.notSent);
    expect(outcome.message, contains("wasn't sent"));
    expect(api.sentIds, isEmpty);
  });

  test('killed after saving and before sending: the next start sends it',
      () async {
    await db.addCheckingPayment(const WalletTransaction(
      transactionId: 'saved-id',
      fromUserId: 'alice-id',
      toUserId: bobId,
      amount: 20000,
      currency: 'INR',
      timestamp: '2026-01-01T00:00:00Z',
      fromPublicKey: '',
      signature: '',
      direction: OfflineTransactionDirection.sent,
      status: OfflineTransactionStatus.checking,
      createdAt: '2026-01-01T00:00:00Z',
    ));
    final app = await startApp();
    expectChecking(app, left: 480000);

    await check(app);

    expect(api.sentIds, ['saved-id']);
    expectPaidOnce(app);
  });

  test('lost reply: one confirmed payment after a restart, money taken once',
      () async {
    api.loseTransferReply = true;
    final first = await startApp();

    final outcome = await pay(first);
    expect(outcome.result, OnlineResult.checking);
    expect(outcome.message, checkingMessage);
    expectChecking(first, left: 480000);

    api.loseTransferReply = false;
    final restarted = await startApp();
    expectChecking(restarted, left: 480000);
    await check(restarted);

    expectPaidOnce(restarted);
    expect(api.transfers, hasLength(1));
  });

  test('the history settles it by request ID without sending again', () async {
    api.loseTransferReply = true;
    final app = await startApp();
    await pay(app);

    // What the 30 second timer does.
    await sync(app).syncIfOnline();

    expect(api.sentIds, hasLength(1));
    expectPaidOnce(app);
  });

  test('the same amount to the same person is never matched without the ID',
      () async {
    api.transferError = networkError();
    final app = await startApp();
    await pay(app);
    api.history['older'] = WalletTransaction.fromApiMap({
      'transaction_id': 'older',
      'from_user_id': alice.userId,
      'to_user_id': bobId,
      'amount': 20000,
      'timestamp': '2026-01-01T00:00:00.000Z',
      'direction': 'SENT',
      'status': 'CONFIRMED',
      'request_id': 'another-id',
    });

    await sync(app).syncIfOnline();

    expect(history(app), hasLength(2));
    expect(db.rows.map((t) => t.status),
        contains(OfflineTransactionStatus.checking));
  });

  test('history loading during the check does not show it twice', () async {
    api.loseTransferReply = true;
    final app = await startApp();
    await pay(app);
    api.loseTransferReply = false;
    final gate = api.hold = Completer<void>();

    final both = [check(app), sync(app).syncIfOnline()];
    await pumpEventQueue();
    gate.complete();
    await Future.wait(both);

    expectPaidOnce(app);
  });

  test('a payment arriving between history and balance is subtracted once',
      () async {
    final gate = Completer<void>();
    final late = _LateArrival(gate);
    api = late;
    api.transferError = networkError();
    final app = await startApp();
    await pay(app);
    late.arrivesBeforeNextBalance = true;

    await sync(app).syncIfOnline();

    expectPaidOnce(app);
  });

  test('opening the app and tapping Sync together take the money once',
      () async {
    api.loseTransferReply = true;
    final app = await startApp();
    await pay(app);
    api.loseTransferReply = false;
    api.mostAtOnce = 0;

    await Future.wait([
      app.read(appModeProvider.notifier).refreshMode(checkPayments: true),
      app.read(appModeProvider.notifier).syncNow(),
    ]);

    expect(api.mostAtOnce, 1);
    expect(api.transfers, hasLength(1));
    expectPaidOnce(app);
  });

  test('two taps at once pay once', () async {
    final app = await startApp();

    final outcomes = await Future.wait([pay(app), pay(app)]);

    expect(outcomes.map((o) => o.result),
        unorderedEquals([OnlineResult.sent, OnlineResult.notSent]));
    expectPaidOnce(app);
  });

  test('no second payment can start while one is being checked', () async {
    api.loseTransferReply = true;
    final app = await startApp();
    await pay(app);

    final second = await pay(app);

    expect(second.result, OnlineResult.notSent);
    expect(second.message, checkingMessage);
    expect(api.sentIds, hasLength(1));
  });

  for (final refusal in {
    'INSUFFICIENT_BALANCE': 'Not enough online balance',
    'RECEIVER_NOT_FOUND': 'No user has that ID',
    'SELF_PAYMENT': "You can't pay yourself",
    'INVALID_REQUEST': 'Payment details were not valid',
  }.entries) {
    test('${refusal.key} shows failed and frees the money', () async {
      api.transferError = httpError(400, 'x', refusal.key);
      final app = await startApp();

      final outcome = await pay(app);

      expect(outcome.message, 'Payment failed: ${refusal.value}.');
      expect(history(app).single.status, OfflineTransactionStatus.rejected);
      expect(available(app), 500000);
    });
  }

  test('a request ID conflict is not shown as failed and is not resent',
      () async {
    api.transferError = httpError(409, 'x', 'REQUEST_ID_CONFLICT');
    final app = await startApp();

    final outcome = await pay(app);
    await check(app);

    expect(outcome.result, OnlineResult.conflict);
    expect(outcome.message, 'Check your history before paying again.');
    expect(history(app), isEmpty);
    expect(api.sentIds, hasLength(1));
  });

  test('server errors, unknown codes and timeouts keep it saved', () async {
    final app = await startApp();
    api.transferError = httpError(500, 'x', 'SERVER_ERROR');
    await pay(app);

    for (final error in [
      httpError(400, 'x', 'SOMETHING_NEW'),
      httpError(404, 'x'),
      networkError(),
      StateError('unreadable reply'),
    ]) {
      api.transferError = error;
      await check(app);
      expectChecking(app, left: 480000);
    }

    api.transferError = null;
    await check(app);
    expectPaidOnce(app);
    expect(api.sentIds.toSet(), hasLength(1), reason: 'always the same ID');
  });

  test('held money cannot be converted, the rest can', () async {
    api.transferError = networkError();
    final app = await startApp();
    await pay(app);

    expect(await sync(app).convertToOffline(480001), contains('held'));
    expect(api.convertCalls, 0);
    expect(await sync(app).convertToOffline(1000), isNull);
    expect(available(app), 479000);
  });

  test('an expired session keeps it saved for the same user only', () async {
    api.transferError = httpError(401);
    final app = await startApp();

    final outcome = await pay(app);

    expect(outcome.message, contains('log in'));
    expect(db.session!.token, isEmpty);
    expectChecking(app, left: 480000);
    await check(app);
    expect(api.sentIds, hasLength(1), reason: 'nothing is sent when expired');

    final auth = app.read(authControllerProvider.notifier);
    api
      ..transferError = null
      ..account = bob;
    await auth.login(phone: bob.phone, password: 'secret123');
    expect(app.read(authControllerProvider).error, isA<AuthException>());
    expect(db.session!.token, isEmpty);

    api.account = alice;
    await auth.login(phone: alice.phone, password: 'secret123');
    await check(app);

    expectPaidOnce(app);
    expect(api.sentIds.toSet(), hasLength(1));
  });

  test('logout is blocked while a payment is being checked', () async {
    api.transferError = networkError();
    final app = await startApp();
    await pay(app);
    final auth = app.read(authControllerProvider.notifier);

    final refusal = await auth.logout();

    expect(refusal, contains('still being checked'));
    expect(db.session, isA<AuthSession>());
    expectChecking(app, left: 480000);

    // Logging out tries the payment first.
    api.transferError = null;
    expect(await auth.logout(), isNull);
    expect(api.online, 480000);
    expect(db.rows, isEmpty);
  });

  testWidgets('opening the app sends a saved payment again', (tester) async {
    await db.addCheckingPayment(pendingPayment
        .withOutcome(OfflineTransactionStatus.checking, null));
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(ProviderScope(
      overrides: fakeOverrides(db, api),
      child: const OfflineWalletApp(),
    ));
    await tester.pumpAndSettle();

    expect(api.sentIds, ['payment-1']);
    expect(db.rows.single.status, OfflineTransactionStatus.confirmed);

    // The timer only reads.
    await db.addCheckingPayment(pendingPayment
        .withOutcome(OfflineTransactionStatus.checking, null));
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();
    expect(api.sentIds, hasLength(1));
  });
}

class _FullDatabase extends FakeDatabase {
  @override
  Future<OnlineStart> addCheckingPayment(WalletTransaction payment) async =>
      throw StateError('disk full');
}

/// The server processes the lost payment just after history has been read.
class _LateArrival extends FakeApi {
  _LateArrival(this.gate);

  final Completer<void> gate;
  bool arrivesBeforeNextBalance = false;

  @override
  Future<Wallet> fetchWallet({
    required String token,
    required String userId,
  }) async {
    if (arrivesBeforeNextBalance) {
      arrivesBeforeNextBalance = false;
      transferError = null;
      await createTransfer(
        token: token,
        receiverUserId: bobId,
        amount: 20000,
        requestId: sentIds.first,
      );
    }
    return super.fetchWallet(token: token, userId: userId);
  }
}
