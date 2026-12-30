import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:offline_wallet/app.dart';
import 'package:offline_wallet/models/transaction.dart';

import 'fakes.dart';

const checking = WalletTransaction(
  transactionId: 'request-1',
  fromUserId: 'alice-id',
  toUserId: 'bob-id',
  amount: 20000,
  currency: 'INR',
  timestamp: '2026-01-01T00:00:00Z',
  fromPublicKey: '',
  signature: '',
  direction: OfflineTransactionDirection.sent,
  status: OfflineTransactionStatus.checking,
  createdAt: '2026-01-01T00:00:00Z',
);

void main() {
  late FakeDatabase db;
  late FakeApi api;
  late FakeConnectivity connectivity;

  setUp(() {
    db = FakeDatabase()
      ..session = alice
      ..wallet = aliceWallet;
    api = FakeApi();
    connectivity = FakeConnectivity();
  });

  /// Calling it again is an app restart with the same database.
  Future<void> startApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      key: UniqueKey(),
      overrides: fakeOverrides(db, api, connectivity),
      child: const OfflineWalletApp(),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> tapSync(WidgetTester tester) async {
    await tester.tap(find.byWidgetPredicate((w) => w is OutlinedButton));
    await tester.pumpAndSettle();
  }

  Future<void> openBalances(WidgetTester tester) async {
    await tester.tap(find.text('View balances'));
    await tester.pumpAndSettle();
  }

  testWidgets('balances show what can be spent and what is being checked',
      (tester) async {
    db.add(checking);
    api.transferError = networkError();
    await startApp(tester);
    await openBalances(tester);

    expect(find.text('\u20B9 4800.00'), findsOneWidget);
    expect(find.text('Being checked: Rs. 200.00'), findsOneWidget);
  });

  testWidgets('no "being checked" line when nothing is', (tester) async {
    await startApp(tester);
    await openBalances(tester);

    expect(find.textContaining('Being checked'), findsNothing);
  });

  testWidgets('a conflict found in the background is shown until dismissed',
      (tester) async {
    db.add(checking);
    api.transferError = httpError(409, 'x', 'REQUEST_ID_CONFLICT');
    final notice = find.textContaining('A payment of Rs. 200.00 clashed');

    await startApp(tester);
    expect(notice, findsOneWidget);
    await startApp(tester);
    expect(notice, findsOneWidget, reason: 'still there after a restart');

    await tester.tap(find.widgetWithText(TextButton, 'OK'));
    await tester.pumpAndSettle();
    expect(notice, findsNothing);
    await startApp(tester);
    expect(notice, findsNothing);
    expect(api.sentIds, hasLength(1));
  });

  final inDoubt = <String, void Function()>{
    'the server is unreachable': () => api.serverError = networkError(),
    'there is no connection': () => connectivity.online = false,
    'the server fails the payment': () =>
        api.transferError = httpError(500, 'x', 'SERVER_ERROR'),
  };
  for (final entry in inDoubt.entries) {
    testWidgets('Sync while in doubt, when ${entry.key}', (tester) async {
      db.add(checking);
      entry.value();
      await startApp(tester);

      await tapSync(tester);

      expect(find.textContaining('Still checking your payment'), findsOneWidget);
      expect(find.textContaining('Nothing to sync'), findsNothing);
    });
  }

  testWidgets('Sync that settles the payment says it was checked',
      (tester) async {
    db.add(checking);
    api.transferError = networkError();
    await startApp(tester);
    api.transferError = null;

    await tapSync(tester);

    expect(find.text('Payment checked. See your history.'), findsOneWidget);
  });
}
