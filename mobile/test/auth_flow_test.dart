import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:offline_wallet/app.dart';
import 'package:offline_wallet/models/transaction.dart';
import 'package:offline_wallet/providers/auth_controller_provider.dart';
import 'package:offline_wallet/providers/auth_provider.dart';
import 'package:offline_wallet/providers/transactions_provider.dart';
import 'package:offline_wallet/providers/wallet_provider.dart';
import 'package:offline_wallet/screens/auth_screen.dart';
import 'package:offline_wallet/screens/home_screen.dart';
import 'package:offline_wallet/services/sync_service.dart';

import 'fakes.dart';

const expiredBanner = 'Session expired, log in to sync';

void main() {
  late FakeDatabase db;
  late FakeApi api;

  setUp(() {
    db = FakeDatabase();
    api = FakeApi();
  });

  void loggedInAsAlice({bool withPendingPayment = false}) {
    db.session = alice;
    db.wallet = aliceWallet;
    if (withPendingPayment) {
      db.transactions[pendingPayment.transactionId] = pendingPayment;
    }
  }

  Future<void> pumpApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: fakeOverrides(db, api),
      child: const OfflineWalletApp(),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> submitLogin(WidgetTester tester) async {
    await tester.enterText(find.widgetWithText(TextField, 'Phone'), alice.phone);
    await tester.enterText(
        find.widgetWithText(TextField, 'Password'), 'secret123');
    await tester.tap(find.widgetWithText(FilledButton, 'Login'));
    await tester.pumpAndSettle();
  }

  /// A container in the state the app is in after loading the saved session.
  Future<ProviderContainer> startContainer() async {
    final container = ProviderContainer(overrides: fakeOverrides(db, api));
    addTearDown(container.dispose);
    await container.read(appBootstrapProvider.future);
    return container;
  }

  testWidgets('no session shows the login screen', (tester) async {
    await pumpApp(tester);

    expect(find.byType(AuthScreen), findsOneWidget);
    expect(find.byType(HomeScreen), findsNothing);
    expect(db.session, isNull);
  });

  testWidgets('a successful login saves the session and shows home',
      (tester) async {
    await pumpApp(tester);
    await submitLogin(tester);

    expect(find.byType(HomeScreen), findsOneWidget);
    expect(db.session!.userId, alice.userId);
    expect(db.session!.publicKey, 'device-key');
    expect(api.registeredKeys, ['device-key']);
    expect(db.wallet!.offlineBalance, 500000);
  });

  testWidgets('failed key registration saves no session, and login can be retried',
      (tester) async {
    api.registerKeyError = networkError();
    await pumpApp(tester);
    await submitLogin(tester);

    expect(find.byType(AuthScreen), findsOneWidget);
    expect(db.session, isNull);
    expect(find.textContaining('could not be set up'), findsOneWidget);

    api.registerKeyError = null;
    await submitLogin(tester);
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(db.session, isNotNull);
  });

  testWidgets('a wrong password shows a clear message', (tester) async {
    api.loginError = httpError(400, 'Invalid phone or password');
    await pumpApp(tester);
    await submitLogin(tester);

    expect(find.text('Invalid phone or password'), findsOneWidget);
    expect(db.session, isNull);
  });

  test('registration and server errors have clear messages', () {
    expect(
      authErrorMessage(
          httpError(400, 'An account with this phone already exists')),
      'An account with this phone already exists. Log in instead.',
    );
    expect(authErrorMessage(networkError()), contains("Can't reach the server"));
    expect(
      authErrorMessage(httpError(400, 'connect ECONNREFUSED 127.0.0.1:5432')),
      isNot(contains('ECONNREFUSED')),
    );
  });

  testWidgets('a 401 keeps pending payments and the same account can log in again',
      (tester) async {
    loggedInAsAlice(withPendingPayment: true);
    api.serverError = httpError(401);
    await pumpApp(tester);

    expect(find.byType(HomeScreen), findsOneWidget);
    expect(find.text(expiredBanner), findsOneWidget);
    expect(db.session!.userId, alice.userId);
    expect(db.session!.token, isEmpty);
    expect(db.transactions.values.single.status, pendingPayment.status);
    expect(db.wallet!.offlineBalance, 500000);

    api.serverError = null;
    await tester.tap(find.widgetWithText(TextButton, 'Log in'));
    await tester.pumpAndSettle();
    expect(find.byType(LoginAgainScreen), findsOneWidget);
    await tester.enterText(
        find.widgetWithText(TextField, 'Password'), 'secret123');
    await tester.tap(find.widgetWithText(FilledButton, 'Log in'));
    await tester.pumpAndSettle();

    expect(find.byType(LoginAgainScreen), findsNothing);
    expect(find.text(expiredBanner), findsNothing);
    expect(db.session!.token, alice.token);
    expect(db.transactions.values.single.status,
        OfflineTransactionStatus.confirmed);
  });

  test('another account cannot log in over an expired session', () async {
    loggedInAsAlice(withPendingPayment: true);
    db.session = alice.copyWith(token: '');
    api.account = bob;
    final container = await startContainer();

    await container
        .read(authControllerProvider.notifier)
        .login(phone: alice.phone, password: 'secret123');

    expect(container.read(authControllerProvider).error, isA<AuthException>());
    expect(db.session!.userId, alice.userId);
    expect(db.session!.token, isEmpty);
    expect(api.registeredKeys, isEmpty);
  });

  test('network and server errors do not expire the session', () async {
    loggedInAsAlice(withPendingPayment: true);
    final container = await startContainer();

    for (final error in [networkError(), httpError(500), httpError(400)]) {
      api.serverError = error;
      await container.read(syncServiceProvider).syncIfOnline();

      expect(db.session!.token, alice.token);
      expect(container.read(authSessionProvider)!.token, alice.token);
      expect(db.transactions.values.single.status, pendingPayment.status);
    }
  });

  testWidgets('logout is refused while payments are unsynced', (tester) async {
    loggedInAsAlice(withPendingPayment: true);
    api.serverError = networkError();
    await pumpApp(tester);

    await tester.tap(find.byTooltip('Log out'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Log out'));
    await tester.pumpAndSettle();

    expect(find.byType(HomeScreen), findsOneWidget);
    expect(find.textContaining('1 payment has not synced yet'), findsOneWidget);
    expect(db.session, isNotNull);
    expect(db.transactions, isNotEmpty);
  });

  testWidgets('logout syncs pending payments first, then clears the phone',
      (tester) async {
    loggedInAsAlice(withPendingPayment: true);
    api.serverError = networkError();
    await pumpApp(tester);
    api.serverError = null;

    await tester.tap(find.byTooltip('Log out'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Log out'));
    await tester.pumpAndSettle();

    expect(find.byType(AuthScreen), findsOneWidget);
    expect(db.session, isNull);
    expect(db.wallet, isNull);
    expect(db.transactions, isEmpty);
  });

  test('a wallet reply that arrives after logout is ignored', () async {
    loggedInAsAlice();
    final container = await startContainer();
    final gate = api.hold = Completer<void>();
    // The app keeps watching this provider, as the listener does here.
    container.listen(walletBootstrapProvider, (_, __) {});
    await pumpEventQueue();

    expect(await container.read(authControllerProvider.notifier).logout(),
        isNull);
    gate.complete();
    await pumpEventQueue();

    expect(db.wallet, isNull);
    expect(container.read(walletProvider).onlineBalance, 0);
  });

  test('a sync reply for the previous user does not reach the next one',
      () async {
    loggedInAsAlice(withPendingPayment: true);
    final container = await startContainer();
    final gate = api.hold = Completer<void>();
    final staleSync = container.read(syncServiceProvider).syncIfOnline();
    await pumpEventQueue();

    // Another sync gets through, so Alice can log out and Bob can log in.
    final auth = container.read(authControllerProvider.notifier);
    expect(await auth.logout(), isNull);
    api.account = bob;
    await auth.login(phone: bob.phone, password: 'secret123');
    gate.complete();
    await staleSync;

    expect(db.session!.userId, bob.userId);
    expect(db.wallet, isNull);
    expect(db.transactions, isEmpty);
    expect(container.read(transactionsProvider), isEmpty);
  });

  test('a late 401 does not expire a newer login', () async {
    loggedInAsAlice();
    final container = await startContainer();
    final gate = api.hold = Completer<void>();
    api.serverError = httpError(401);
    final staleSync = container.read(syncServiceProvider).syncIfOnline();
    await pumpEventQueue();

    final auth = container.read(authControllerProvider.notifier);
    expect(await auth.logout(), isNull);
    api.account = bob;
    await auth.login(phone: bob.phone, password: 'secret123');
    gate.complete();
    await staleSync;

    expect(db.session!.token, bob.token);
  });
}
