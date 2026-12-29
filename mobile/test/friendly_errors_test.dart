import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:offline_wallet/app.dart';
import 'package:offline_wallet/utils/errors.dart';

import 'fakes.dart';

/// Words that only appear when an exception is printed as it is.
final rawError =
    RegExp('Exception|DioError|Socket|Instance of|Stack|Error:|errno');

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

  Future<void> pumpApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: fakeOverrides(db, api, connectivity),
      child: const OfflineWalletApp(),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> tapSync(WidgetTester tester) async {
    await tester.tap(find.byWidgetPredicate((w) => w is OutlinedButton));
    await tester.pumpAndSettle();
  }

  void expectNoRawError() =>
      expect(find.textContaining(rawError), findsNothing);

  testWidgets('sync with the server down says payments are saved',
      (tester) async {
    db.add(pendingPayment);
    api.serverError = networkError();
    await pumpApp(tester);

    await tapSync(tester);

    expect(find.text(cantReachServerSync), findsOneWidget);
    expectNoRawError();
    expect(db.rows.single.status, pendingPayment.status);
  });

  testWidgets('sync with no connection says the same, not "nothing to sync"',
      (tester) async {
    db.add(pendingPayment);
    connectivity.online = false;
    await pumpApp(tester);

    await tapSync(tester);

    expect(find.text(cantReachServerSync), findsOneWidget);
    expect(find.text('Nothing to sync.'), findsNothing);
  });

  testWidgets('a server failure during sync shows no raw error',
      (tester) async {
    db.add(pendingPayment);
    api.serverError = httpError(500, 'TypeError: something broke');
    await pumpApp(tester);

    await tapSync(tester);

    expect(find.textContaining('will sync later'), findsOneWidget);
    expectNoRawError();
  });

  testWidgets('a failed online payment shows no raw error', (tester) async {
    api.transferError = networkError();
    await pumpApp(tester);
    await tester.tap(find.text('Send Online'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextField, 'Receiver User ID'), 'someone');

    await tester.tap(find.text('Send Online Payment'));
    await tester.pumpAndSettle();

    expect(find.textContaining('No reply from the server'), findsOneWidget);
    expectNoRawError();
  });

  testWidgets('a startup failure shows no raw error', (tester) async {
    db = _BrokenDatabase();
    await pumpApp(tester);

    expect(find.textContaining("couldn't start"), findsOneWidget);
    expectNoRawError();
  });

  test('online payment refusals are put in plain words', () {
    expect(
      onlinePaymentErrorMessage(httpError(400, 'Receiver user not found')),
      'No user has that ID.',
    );
    for (final error in [
      httpError(400, '[{"code":"invalid_string"}]'),
      httpError(500, 'connect ECONNREFUSED 127.0.0.1:5432'),
      StateError('boom'),
    ]) {
      expect(onlinePaymentErrorMessage(error), startsWith('The payment could'));
    }
  });

  test('a bad QR code gives a plain message', () {
    for (final payload in ['not json', '[1,2]', '"text"', '']) {
      expect(
        () => decodeQr(payload),
        throwsA(isA<UserError>().having(
            (e) => e.message, 'message', 'This is not an OnPay QR code.')),
      );
    }
    expect(userMessage(TypeError(), fallback: 'Try again.'), 'Try again.');
  });
}

class _BrokenDatabase extends FakeDatabase {
  @override
  Future<void> initialize() async =>
      throw StateError('SqliteException: disk I/O error');
}
