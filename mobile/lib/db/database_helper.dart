import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';

import '../models/auth_session.dart';
import '../models/transaction.dart';
import '../models/wallet.dart';
import '../services/api_service.dart';
import 'ledger.dart';

class DatabaseHelper {
  DatabaseHelper._();

  static final DatabaseHelper instance = DatabaseHelper._();

  Database? _database;

  Future<Database> get database async {
    if (_database != null) {
      return _database!;
    }

    final dbPath = await getDatabasesPath();
    final path = join(dbPath, 'offline_wallet.db');
    _database = await openDatabase(
      path,
      // 3 clears the data left by demo accounts. 4 identifies payments by more
      // than their id.
      version: 4,
      onCreate: (db, _) async {
        await _createSchema(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 3) {
          await db.execute('DROP TABLE IF EXISTS auth_session');
          await db.execute('DROP TABLE IF EXISTS wallet');
          await db.execute('DROP TABLE IF EXISTS wallet_cache');
          await db.execute('DROP TABLE IF EXISTS transactions');
          await db.execute('DROP TABLE IF EXISTS offline_transactions');
          await _createSchema(db);
        } else {
          await _upgradeFrom3(db);
        }
      },
    );

    return _database!;
  }

  Future<void> _createSchema(Database db) async {
    await db.execute('''
      CREATE TABLE auth_session (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        user_id TEXT NOT NULL,
        name TEXT NOT NULL,
        phone TEXT NOT NULL,
        public_key TEXT NOT NULL,
        token TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE wallet (
        user_id TEXT PRIMARY KEY,
        online_balance INTEGER NOT NULL,
        offline_balance INTEGER NOT NULL,
        last_synced_at TEXT
      )
    ''');

    await _createTransactionsTable(db);
  }

  Future<void> _createTransactionsTable(Database db) async {
    await db.execute('''
      CREATE TABLE offline_transactions (
        payment_key TEXT PRIMARY KEY,
        transaction_id TEXT NOT NULL,
        from_user_id TEXT NOT NULL,
        to_user_id TEXT NOT NULL,
        amount INTEGER NOT NULL,
        currency TEXT NOT NULL,
        timestamp TEXT NOT NULL,
        from_public_key TEXT NOT NULL,
        signature TEXT NOT NULL,
        direction TEXT NOT NULL,
        status TEXT NOT NULL,
        rejection_reason TEXT,
        created_at TEXT NOT NULL
      )
    ''');
  }

  /// Keeps the login and every payment, including unsynced ones. Saved balances
  /// were adjusted on the phone by older versions, so they are dropped and
  /// reloaded from the server.
  Future<void> _upgradeFrom3(Database db) async {
    await db.execute(
        'ALTER TABLE offline_transactions RENAME TO offline_transactions_v3');
    await _createTransactionsTable(db);
    for (final row in await db.query('offline_transactions_v3')) {
      await db.insert(
        'offline_transactions',
        WalletTransaction.fromDbMap(row).toDbMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await db.execute('DROP TABLE offline_transactions_v3');
    await db.delete('wallet');
  }

  Future<void> initialize() async {
    await database;
  }

  /// The next use opens the database again, as after an app restart.
  Future<void> close() async {
    await _database?.close();
    _database = null;
  }

  Future<void> saveSession(AuthSession session) async {
    final db = await database;
    await db.insert(
      'auth_session',
      session.toDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<AuthSession?> getSession() async {
    final db = await database;
    final rows =
        await db.query('auth_session', where: 'id = ?', whereArgs: [1]);
    if (rows.isEmpty) {
      return null;
    }
    return AuthSession.fromDbMap(rows.first);
  }

  Future<Wallet?> getWallet(String userId) async {
    return _wallet(await database, userId);
  }

  Future<List<WalletTransaction>> getTransactions() async {
    return _transactions(await database);
  }

  /// Conflicts the user hasn't dismissed yet. They are not part of the history.
  Future<List<ConflictNotice>> getConflicts() async {
    final db = await database;
    final rows = await db.query(
      'offline_transactions',
      columns: ['transaction_id', 'amount'],
      where: 'status = ?',
      whereArgs: ['CONFLICT'],
    );
    return [
      for (final row in rows)
        ConflictNotice(
          requestId: row['transaction_id'] as String,
          amount: (row['amount'] as num).toInt(),
        ),
    ];
  }

  Future<void> dismissConflict(String requestId) async {
    final db = await database;
    await db.delete(
      'offline_transactions',
      where: 'transaction_id = ? AND status = ?',
      whereArgs: [requestId, 'CONFLICT'],
    );
  }

  Future<List<WalletTransaction>> getPendingTransactions() async {
    final db = await database;
    final rows = await db.query(
      'offline_transactions',
      where: 'status = ?',
      whereArgs: ['PENDING_SYNC'],
      orderBy: 'timestamp ASC',
    );
    return rows.map(WalletTransaction.fromDbMap).toList();
  }

  /// Saves the payment only if the spendable offline balance covers it. The
  /// check and the save are one transaction, so two taps cannot both pass.
  Future<bool> addOutgoingPayment(WalletTransaction payment) async {
    final db = await database;
    return db.transaction((txn) async {
      final wallet = await _wallet(txn, payment.fromUserId);
      if (wallet == null) {
        return false;
      }
      final left = spendableOffline(
          wallet, await _transactions(txn), payment.fromUserId);
      if (payment.amount <= 0 || payment.amount > left) {
        return false;
      }
      await txn.insert('offline_transactions', payment.toDbMap());
      return true;
    });
  }

  /// Saves an online payment as being checked. It must be saved before it is
  /// sent, so that a lost reply or a killed app cannot forget it.
  Future<OnlineStart> addCheckingPayment(WalletTransaction payment) async {
    final db = await database;
    return db.transaction((txn) async {
      final start = checkOnlineStart(
        await _wallet(txn, payment.fromUserId),
        await _transactions(txn),
        payment,
      );
      if (start == OnlineStart.saved) {
        await txn.insert('offline_transactions', payment.toDbMap());
      }
      return start;
    });
  }

  /// The server has the payment: its copy replaces ours, together with the
  /// balances that include it.
  Future<void> confirmCheckingPayment(
    String requestId, {
    required WalletTransaction payment,
    required Wallet wallet,
  }) async {
    final db = await database;
    await db.transaction((txn) async {
      await _deleteChecking(txn, requestId);
      await txn.insert(
        'offline_transactions',
        payment.toDbMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await txn.insert(
        'wallet',
        wallet.toDbMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    });
  }

  /// The server refused the payment, so no money moved.
  Future<void> failCheckingPayment(String requestId, String code) async {
    final db = await database;
    await db.update(
      'offline_transactions',
      {'status': 'REJECTED', 'rejection_reason': code},
      where: 'transaction_id = ? AND status = ?',
      whereArgs: [requestId, 'CHECKING'],
    );
  }

  /// The request ID clashed: stop checking and keep a notice for the user. The
  /// history shows what really happened.
  Future<void> flagConflict(String requestId) async {
    await _flagConflict(await database, requestId);
  }

  Future<void> _flagConflict(DatabaseExecutor db, String requestId) async {
    await db.update(
      'offline_transactions',
      {'status': 'CONFLICT'},
      where: 'transaction_id = ? AND status = ?',
      whereArgs: [requestId, 'CHECKING'],
    );
  }

  Future<void> _deleteChecking(DatabaseExecutor db, String requestId) async {
    await db.delete(
      'offline_transactions',
      where: 'transaction_id = ? AND status = ?',
      whereArgs: [requestId, 'CHECKING'],
    );
  }

  /// Saves a received payment unless its id was already scanned.
  Future<bool> addIncomingPayment(WalletTransaction payment) async {
    final db = await database;
    return db.transaction((txn) async {
      final rows = await txn.query(
        'offline_transactions',
        where: 'transaction_id = ?',
        whereArgs: [payment.transactionId],
        limit: 1,
      );
      if (rows.isNotEmpty) {
        return false;
      }
      await txn.insert('offline_transactions', payment.toDbMap());
      return true;
    });
  }

  /// Saves what the server said, all at once: sync outcomes, history and
  /// balances.
  Future<void> applyServerState({
    Wallet? wallet,
    List<SyncResult> results = const [],
    List<WalletTransaction> history = const [],
  }) async {
    final db = await database;
    await db.transaction((txn) async {
      for (final result in results) {
        final status = result.status.toUpperCase();
        if (status != 'CONFIRMED' && status != 'REJECTED') {
          continue;
        }
        await txn.update(
          'offline_transactions',
          {'status': status, 'rejection_reason': result.rejectionReason},
          where: 'transaction_id = ? AND status = ?',
          whereArgs: [result.transactionId, 'PENDING_SYNC'],
        );
      }
      for (final server in history) {
        // The server has this payment, so it is no longer in doubt. Only the
        // request ID can say so.
        final requestId = server.requestId;
        if (requestId != null) {
          final held = await txn.query(
            'offline_transactions',
            where: 'transaction_id = ? AND status = ?',
            whereArgs: [requestId, 'CHECKING'],
          );
          if (held.isNotEmpty) {
            final mine = WalletTransaction.fromDbMap(held.first);
            // The same ID on a different payment is a conflict, as it is when
            // the server is asked directly.
            if (mine.amount != server.amount ||
                mine.toUserId != server.toUserId) {
              await _flagConflict(txn, requestId);
            } else {
              await _deleteChecking(txn, requestId);
            }
          }
        }
        final rows = await txn.query(
          'offline_transactions',
          where: 'payment_key = ?',
          whereArgs: [server.paymentKey],
        );
        final local =
            rows.isEmpty ? null : WalletTransaction.fromDbMap(rows.first);
        await txn.insert(
          'offline_transactions',
          mergeWithServer(local, server).toDbMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      if (wallet != null) {
        await txn.insert(
          'wallet',
          wallet.toDbMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

  Future<Wallet?> _wallet(DatabaseExecutor db, String userId) async {
    final rows =
        await db.query('wallet', where: 'user_id = ?', whereArgs: [userId]);
    return rows.isEmpty ? null : Wallet.fromDbMap(rows.first);
  }

  Future<List<WalletTransaction>> _transactions(DatabaseExecutor db) async {
    final rows = await db.query(
      'offline_transactions',
      where: 'status != ?',
      whereArgs: ['CONFLICT'],
      orderBy: 'timestamp DESC',
    );
    return rows.map(WalletTransaction.fromDbMap).toList();
  }

  /// Removes the session, wallet and history together. The signing key is in
  /// secure storage and is kept.
  Future<void> clearAccountData() async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('auth_session');
      await txn.delete('wallet');
      await txn.delete('offline_transactions');
    });
  }
}
