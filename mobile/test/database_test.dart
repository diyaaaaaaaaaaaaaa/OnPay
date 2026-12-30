// The real DatabaseHelper and its SQL, on throwaway databases.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:offline_wallet/db/database_helper.dart';
import 'package:offline_wallet/db/ledger.dart';
import 'package:offline_wallet/models/transaction.dart';
import 'package:offline_wallet/services/api_service.dart';
import 'package:path/path.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'fakes.dart';

/// The tables as versions 2 and 3 created them.
const oldSchema = [
  '''CREATE TABLE auth_session (
    id INTEGER PRIMARY KEY CHECK (id = 1), user_id TEXT NOT NULL,
    name TEXT NOT NULL, phone TEXT NOT NULL, public_key TEXT NOT NULL,
    token TEXT NOT NULL)''',
  '''CREATE TABLE wallet (
    user_id TEXT PRIMARY KEY, online_balance INTEGER NOT NULL,
    offline_balance INTEGER NOT NULL, last_synced_at TEXT)''',
  '''CREATE TABLE offline_transactions (
    transaction_id TEXT PRIMARY KEY, from_user_id TEXT NOT NULL,
    to_user_id TEXT NOT NULL, amount INTEGER NOT NULL,
    currency TEXT NOT NULL, timestamp TEXT NOT NULL,
    from_public_key TEXT NOT NULL, signature TEXT NOT NULL,
    direction TEXT NOT NULL, status TEXT NOT NULL,
    rejection_reason TEXT, created_at TEXT NOT NULL)''',
];

WalletTransaction payment(String id, int amount) => WalletTransaction(
      transactionId: id,
      fromUserId: alice.userId,
      toUserId: bob.userId,
      amount: amount,
      currency: 'INR',
      timestamp: '2026-01-01T00:00:00Z',
      fromPublicKey: 'device-key',
      signature: 'signature',
      direction: OfflineTransactionDirection.sent,
      status: OfflineTransactionStatus.pendingSync,
      createdAt: '2026-01-01T00:00:00Z',
    );

/// A version 3 row has no payment_key column.
Map<String, Object?> oldRow(WalletTransaction t) =>
    t.toDbMap()..remove('payment_key');

void main() {
  final helper = DatabaseHelper.instance;
  late Directory folder;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    folder = Directory.systemTemp.createTempSync('onpay_db_test');
    await databaseFactory.setDatabasesPath(folder.path);
  });

  tearDown(() async {
    await helper.close();
    folder.deleteSync(recursive: true);
  });

  Future<void> createOldDatabase(
    int version,
    Future<void> Function(Database db) fill,
  ) async {
    final db = await databaseFactory.openDatabase(
      join(folder.path, 'offline_wallet.db'),
      options: OpenDatabaseOptions(
        version: version,
        onCreate: (db, _) async {
          for (final statement in oldSchema) {
            await db.execute(statement);
          }
          await fill(db);
        },
      ),
    );
    await db.close();
  }

  Future<int> spendable() async => spendableOffline(
        (await helper.getWallet(alice.userId))!,
        await helper.getTransactions(),
        alice.userId,
      );

  Future<List<String>> tables() async {
    final rows = await (await helper.database).query(
      'sqlite_master',
      columns: ['name'],
      where: "type = 'table' AND name NOT LIKE 'sqlite_%'",
      orderBy: 'name',
    );
    return rows.map((row) => row['name'] as String).toList();
  }

  const currentTables = ['auth_session', 'offline_transactions', 'wallet'];

  test('a fresh install creates an empty version 4 database', () async {
    await helper.initialize();

    expect(await (await helper.database).getVersion(), 4);
    expect(await tables(), currentTables);
    expect(await helper.getSession(), isNull);
    expect(await helper.getTransactions(), isEmpty);

    await helper.saveSession(alice);
    await helper.applyServerState(wallet: aliceWallet);
    expect(await helper.addOutgoingPayment(payment('p1', 100)), isTrue);
    expect((await helper.getSession())!.userId, alice.userId);
    expect(await spendable(), 499900);
  });

  test('the version 3 upgrade keeps the login and pending payments', () async {
    final pending = payment('pending', 20000);
    final confirmed = payment('done', 300)
        .withOutcome(OfflineTransactionStatus.confirmed, null);
    await createOldDatabase(3, (db) async {
      await db.insert('auth_session', alice.toDbMap());
      await db.insert('wallet', aliceWallet.toDbMap());
      await db.insert('offline_transactions', oldRow(pending));
      await db.insert('offline_transactions', oldRow(confirmed));
    });

    await helper.initialize();

    expect(await (await helper.database).getVersion(), 4);
    expect(await tables(), currentTables);
    final session = await helper.getSession();
    expect(session!.userId, alice.userId);
    expect(session.token, alice.token);
    final kept = await helper.getPendingTransactions();
    expect(kept.single.toDbMap(), pending.toDbMap());
    expect(await helper.getTransactions(), hasLength(2));
    // Old balances are dropped on purpose and reloaded from the server.
    expect(await helper.getWallet(alice.userId), isNull);
    await helper.applyServerState(wallet: aliceWallet);
    expect(await spendable(), 480000);
  });

  for (final version in [1, 2]) {
    test('a version $version demo database is cleared', () async {
      await createOldDatabase(version, (db) async {
        await db.execute('CREATE TABLE wallet_cache (id INTEGER)');
        await db.execute('CREATE TABLE transactions (id INTEGER)');
        await db.insert('auth_session', alice.toDbMap());
        await db.insert('wallet', aliceWallet.toDbMap());
        await db.insert(
            'offline_transactions', oldRow(payment('demo', 100)));
      });

      await helper.initialize();

      expect(await (await helper.database).getVersion(), 4);
      expect(await tables(), currentTables);
      expect(await helper.getSession(), isNull);
      expect(await helper.getWallet(alice.userId), isNull);
      expect(await helper.getTransactions(), isEmpty);
      // The new layout is in place.
      expect(await helper.addIncomingPayment(payment('new', 100)), isTrue);
    });
  }

  test('two payments at once cannot overspend', () async {
    await helper.applyServerState(wallet: aliceWallet);

    final saved = await Future.wait([
      helper.addOutgoingPayment(payment('first', 300000)),
      helper.addOutgoingPayment(payment('second', 300000)),
    ]);

    expect(saved.where((ok) => ok), hasLength(1));
    expect(await helper.getTransactions(), hasLength(1));
    expect(await spendable(), 200000);
  });

  test('closing and reopening keeps the same spendable balance', () async {
    await helper.saveSession(alice);
    await helper.applyServerState(wallet: aliceWallet);
    await helper.addOutgoingPayment(payment('p1', 20000));
    final before = await spendable();

    await helper.close();
    await helper.initialize();

    expect(before, 480000);
    expect(await spendable(), before);
    expect(await helper.getPendingTransactions(), hasLength(1));
    expect((await helper.getSession())!.userId, alice.userId);
  });

  group('an online payment being checked', () {
    WalletTransaction checking(String requestId, int amount) =>
        payment(requestId, amount)
            .withOutcome(OfflineTransactionStatus.checking, null);

    Future<int> online() async => availableOnline(
          (await helper.getWallet(alice.userId))!,
          await helper.getTransactions(),
          alice.userId,
        );

    /// What the server answers with: its own id and timestamp.
    final fromServer = WalletTransaction.fromApiMap({
      'transaction_id': 'server-id',
      'from_user_id': alice.userId,
      'to_user_id': bob.userId,
      'amount': 20000,
      'timestamp': '2026-01-01T00:00:07.123Z',
      'direction': 'SENT',
      'status': 'CONFIRMED',
    });

    setUp(() => helper.applyServerState(wallet: aliceWallet));

    test('survives a restart, holds its amount and is not synced offline',
        () async {
      expect(await helper.addCheckingPayment(checking('r1', 20000)),
          OnlineStart.saved);

      await helper.close();
      await helper.initialize();

      final row = (await helper.getTransactions()).single;
      expect(row.status, OfflineTransactionStatus.checking);
      expect(row.transactionId, 'r1');
      expect(await online(), 480000);
      expect(await spendable(), 500000);
      expect(await helper.getPendingTransactions(), isEmpty);
    });

    test('stops a second one, even when tapped at the same moment', () async {
      final starts = await Future.wait([
        helper.addCheckingPayment(checking('r1', 100)),
        helper.addCheckingPayment(checking('r2', 100)),
      ]);

      expect(starts,
          unorderedEquals([OnlineStart.saved, OnlineStart.alreadyChecking]));
      expect(await helper.getTransactions(), hasLength(1));
    });

    test('is not saved without enough online balance', () async {
      expect(await helper.addCheckingPayment(checking('r1', 500001)),
          OnlineStart.notEnough);
      expect(await helper.getTransactions(), isEmpty);
    });

    for (final alreadyInHistory in [false, true]) {
      test(
          'becomes the confirmed payment once'
          '${alreadyInHistory ? ', even if history loaded it first' : ''}',
          () async {
        await helper.addCheckingPayment(checking('r1', 20000));
        if (alreadyInHistory) {
          await helper.applyServerState(history: [fromServer]);
        }

        await helper.confirmCheckingPayment('r1',
            payment: fromServer,
            wallet: aliceWallet.copyWith(onlineBalance: 480000));

        final row = (await helper.getTransactions()).single;
        expect(row.transactionId, 'server-id');
        expect(row.status, OfflineTransactionStatus.confirmed);
        expect(await online(), 480000);
      });
    }

    test('is settled by history only when the request ID matches', () async {
      await helper.addCheckingPayment(checking('r1', 20000));
      WalletTransaction history(String id, String? requestId) =>
          WalletTransaction.fromApiMap({
            'transaction_id': id,
            'from_user_id': alice.userId,
            'to_user_id': bob.userId,
            'amount': 20000,
            'timestamp': '2026-01-01T00:00:00Z',
            'direction': 'SENT',
            'status': 'CONFIRMED',
            'request_id': requestId,
          });

      // Same receiver, amount and time, but not this payment.
      await helper.applyServerState(
          history: [history('other', null), history('another', 'r2')]);
      expect(await helper.getTransactions(), hasLength(3));
      expect(await online(), 480000);

      await helper.applyServerState(history: [history('mine', 'r1')]);
      final rows = await helper.getTransactions();
      expect(rows.map((t) => t.transactionId),
          unorderedEquals(['other', 'another', 'mine']));
      expect(await online(), 500000);
    });

    test('is shown as failed when refused, and frees its amount', () async {
      await helper.addCheckingPayment(checking('r1', 20000));

      await helper.failCheckingPayment('r1', 'INSUFFICIENT_BALANCE');

      final row = (await helper.getTransactions()).single;
      expect(row.status, OfflineTransactionStatus.rejected);
      expect(rejectionText(row.rejectionReason), 'Not enough online balance');
      expect(await online(), 500000);
      expect(await helper.addCheckingPayment(checking('r2', 100)),
          OnlineStart.saved);
    });

    test('a conflict is kept as a notice until dismissed, not as history',
        () async {
      await helper.addOutgoingPayment(payment('offline', 100));
      await helper.addCheckingPayment(checking('r1', 200));

      await helper.flagConflict('r1');
      await helper.flagConflict('offline');
      await helper.close();
      await helper.initialize();

      final notice = (await helper.getConflicts()).single;
      expect(notice.requestId, 'r1');
      expect(notice.amount, 200);
      expect((await helper.getTransactions()).single.transactionId, 'offline');
      expect(await online(), 500000);

      await helper.dismissConflict('r1');
      await helper.dismissConflict('offline');
      expect(await helper.getConflicts(), isEmpty);
      expect(await helper.getTransactions(), hasLength(1));
    });

    test('history with the same ID but another amount is a conflict', () async {
      await helper.addCheckingPayment(checking('r1', 200));

      await helper.applyServerState(history: [
        WalletTransaction.fromApiMap({
          ...fromServer.toJson(),
          'direction': 'SENT',
          'status': 'CONFIRMED',
          'request_id': 'r1',
        }),
      ]);

      expect((await helper.getConflicts()).single.amount, 200);
      expect((await helper.getTransactions()).single.transactionId,
          'server-id');
    });

    test('logging out clears conflict notices', () async {
      await helper.addCheckingPayment(checking('r1', 200));
      await helper.flagConflict('r1');

      await helper.clearAccountData();

      expect(await helper.getConflicts(), isEmpty);
    });
  });

  test('server outcomes and history update a payment without copying it',
      () async {
    await helper.applyServerState(wallet: aliceWallet);
    final sent = payment('p1', 100);
    await helper.addOutgoingPayment(sent);

    await helper.applyServerState(results: const [
      SyncResult(
        transactionId: 'p1',
        status: 'REJECTED',
        rejectionReason: 'EXPIRED',
      ),
    ]);
    await helper.applyServerState(history: [
      WalletTransaction.fromApiMap({
        ...sent.toJson(),
        // The server writes milliseconds.
        'timestamp': '2026-01-01T00:00:00.000Z',
        'direction': 'SENT',
        'status': 'CONFIRMED',
      }),
    ]);

    final row = (await helper.getTransactions()).single;
    expect(row.status, OfflineTransactionStatus.confirmed);
    expect(row.rejectionReason, isNull);
    expect(row.timestamp, sent.timestamp);
  });
}
