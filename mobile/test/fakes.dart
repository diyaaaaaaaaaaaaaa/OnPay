import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:offline_wallet/crypto/key_manager.dart';
import 'package:offline_wallet/db/database_helper.dart';
import 'package:offline_wallet/db/ledger.dart';
import 'package:offline_wallet/models/auth_session.dart';
import 'package:offline_wallet/models/transaction.dart';
import 'package:offline_wallet/models/wallet.dart';
import 'package:offline_wallet/providers/auth_provider.dart';
import 'package:offline_wallet/services/api_service.dart';
import 'package:offline_wallet/services/connectivity_service.dart';
import 'package:offline_wallet/services/sync_service.dart';

DioException httpError(int status, [String message = '', String? code]) {
  final request = RequestOptions(path: '/');
  return DioException(
    requestOptions: request,
    type: DioExceptionType.badResponse,
    response: Response<Map<String, dynamic>>(
      requestOptions: request,
      statusCode: status,
      data: {'message': message, if (code != null) 'code': code},
    ),
  );
}

DioException networkError() => DioException(
      requestOptions: RequestOptions(path: '/'),
      type: DioExceptionType.connectionError,
    );

const alice = AuthSession(
  userId: 'alice-id',
  name: 'Alice',
  phone: '9000000001',
  publicKey: 'device-key',
  token: 'alice-token',
);

const bob = AuthSession(
  userId: 'bob-id',
  name: 'Bob',
  phone: '9000000002',
  publicKey: '',
  token: 'bob-token',
);

const aliceWallet = Wallet(
  userId: 'alice-id',
  onlineBalance: 500000,
  offlineBalance: 500000,
);

const pendingPayment = WalletTransaction(
  transactionId: 'payment-1',
  fromUserId: 'alice-id',
  toUserId: 'bob-id',
  amount: 100,
  currency: 'INR',
  timestamp: '2026-01-01T00:00:00Z',
  fromPublicKey: 'device-key',
  signature: 'signature',
  direction: OfflineTransactionDirection.sent,
  status: OfflineTransactionStatus.pendingSync,
  createdAt: '2026-01-01T00:00:00Z',
);

/// In memory, with the same money rules as the real database. Each method does
/// its work without awaiting in between, like a database transaction.
class FakeDatabase implements DatabaseHelper {
  AuthSession? session;
  Wallet? wallet;
  final _rows = <String, WalletTransaction>{};

  List<WalletTransaction> get rows => _rows.values.toList();

  void add(WalletTransaction t) => _rows[t.paymentKey] = t;

  @override
  Future<void> initialize() async {}

  @override
  Future<AuthSession?> getSession() async => session;

  @override
  Future<void> saveSession(AuthSession value) async => session = value;

  @override
  Future<Wallet?> getWallet(String userId) async =>
      wallet?.userId == userId ? wallet : null;

  final _conflicts = <String, ConflictNotice>{};

  @override
  Future<List<WalletTransaction>> getTransactions() async => rows;

  @override
  Future<List<ConflictNotice>> getConflicts() async =>
      _conflicts.values.toList();

  @override
  Future<void> dismissConflict(String requestId) async {
    _conflicts.remove(requestId);
  }

  @override
  Future<void> flagConflict(String requestId) async {
    for (final t in rows) {
      if (t.transactionId == requestId &&
          t.status == OfflineTransactionStatus.checking) {
        _conflicts[requestId] =
            ConflictNotice(requestId: requestId, amount: t.amount);
      }
    }
    _removeChecking(requestId);
  }

  @override
  Future<List<WalletTransaction>> getPendingTransactions() async => rows
      .where((t) => t.status == OfflineTransactionStatus.pendingSync)
      .toList();

  @override
  Future<bool> addOutgoingPayment(WalletTransaction payment) async {
    final current = wallet;
    if (current == null ||
        payment.amount > spendableOffline(current, rows, payment.fromUserId)) {
      return false;
    }
    add(payment);
    return true;
  }

  @override
  Future<OnlineStart> addCheckingPayment(WalletTransaction payment) async {
    final start = checkOnlineStart(wallet, rows, payment);
    if (start == OnlineStart.saved) {
      add(payment);
    }
    return start;
  }

  @override
  Future<void> confirmCheckingPayment(
    String requestId, {
    required WalletTransaction payment,
    required Wallet wallet,
  }) async {
    _removeChecking(requestId);
    add(payment);
    this.wallet = wallet;
  }

  @override
  Future<void> failCheckingPayment(String requestId, String code) async {
    for (final t in rows) {
      if (t.transactionId == requestId &&
          t.status == OfflineTransactionStatus.checking) {
        add(t.withOutcome(OfflineTransactionStatus.rejected, code));
      }
    }
  }

  void _removeChecking(String requestId) {
    _rows.removeWhere((_, t) =>
        t.transactionId == requestId &&
        t.status == OfflineTransactionStatus.checking);
  }

  @override
  Future<bool> addIncomingPayment(WalletTransaction payment) async {
    if (rows.any((t) => t.transactionId == payment.transactionId)) {
      return false;
    }
    add(payment);
    return true;
  }

  @override
  Future<void> applyServerState({
    Wallet? wallet,
    List<SyncResult> results = const [],
    List<WalletTransaction> history = const [],
  }) async {
    for (final result in results) {
      for (final t in rows) {
        if (t.transactionId == result.transactionId &&
            t.status == OfflineTransactionStatus.pendingSync) {
          add(t.withOutcome(offlineTransactionStatusFromString(result.status),
              result.rejectionReason));
        }
      }
    }
    for (final server in history) {
      final requestId = server.requestId;
      for (final mine in rows) {
        if (mine.transactionId != requestId ||
            mine.status != OfflineTransactionStatus.checking) {
          continue;
        }
        if (mine.amount != server.amount || mine.toUserId != server.toUserId) {
          await flagConflict(mine.transactionId);
        } else {
          _removeChecking(mine.transactionId);
        }
      }
      add(mergeWithServer(_rows[server.paymentKey], server));
    }
    if (wallet != null) {
      this.wallet = wallet;
    }
  }

  @override
  Future<void> clearAccountData() async {
    session = null;
    wallet = null;
    _rows.clear();
    _conflicts.clear();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeApi implements ApiService {
  /// The account that login and register answer with.
  AuthSession account = alice;
  Object? loginError;
  Object? registerKeyError;

  /// Thrown by every request that needs a token.
  Object? serverError;

  /// When set, the next wallet or sync reply waits for it.
  Completer<void>? hold;

  final registeredKeys = <String>[];

  /// The server's side of the logged-in account.
  int online = 500000;
  int offline = 500000;
  final history = <String, WalletTransaction>{};

  /// Payments to reject, by transaction id, with the reason.
  final rejections = <String, String>{};

  /// The server moves the money, but the convert reply never arrives.
  bool loseConvertReply = false;
  int convertCalls = 0;

  /// The most requests that were ever in progress together.
  int mostAtOnce = 0;
  int _active = 0;

  Future<T> _reply<T>(T Function() answer) async {
    _active += 1;
    if (_active > mostAtOnce) mostAtOnce = _active;
    try {
      final gate = hold;
      if (gate != null) {
        hold = null;
        await gate.future;
      }
      await Future<void>.delayed(Duration.zero);
      if (serverError != null) throw serverError!;
      return answer();
    } finally {
      _active -= 1;
    }
  }

  /// Settles a payment the way the server would.
  void settle(WalletTransaction payment) {
    if (history.containsKey(payment.paymentKey)) return;
    final reason = rejections[payment.transactionId];
    if (reason == null) {
      if (payment.fromUserId == account.userId) offline -= payment.amount;
      if (payment.toUserId == account.userId) online += payment.amount;
    }
    final direction = payment.fromUserId == account.userId
        ? OfflineTransactionDirection.sent
        : OfflineTransactionDirection.received;
    history[payment.paymentKey] = WalletTransaction.fromApiMap({
      ...payment.toJson(),
      // The server writes milliseconds.
      'timestamp': payment.timestampUtc.toIso8601String(),
      'direction': direction.name.toUpperCase(),
      'status': reason == null ? 'CONFIRMED' : 'REJECTED',
      'rejection_reason': reason,
      'created_at': payment.createdAt,
    });
  }

  /// Thrown by online payments before the server takes them.
  Object? transferError;

  /// The server takes online payments, but the reply never arrives.
  bool loseTransferReply = false;

  /// Every request ID sent, and what the server has taken, by request ID.
  final sentIds = <String>[];
  final transfers = <String, WalletTransaction>{};

  @override
  Future<WalletTransaction> createTransfer({
    required String token,
    required String receiverUserId,
    required int amount,
    required String requestId,
  }) =>
      _reply(() {
        sentIds.add(requestId);
        if (transferError != null) throw transferError!;
        var payment = transfers[requestId];
        if (payment == null) {
          if (amount > online) {
            throw httpError(400, 'Insufficient online balance',
                'INSUFFICIENT_BALANCE');
          }
          online -= amount;
          payment = WalletTransaction.fromApiMap({
            'transactionId': 'server-${transfers.length + 1}',
            'fromUserId': account.userId,
            'toUserId': receiverUserId,
            'amount': amount,
            'currency': 'INR',
            'timestamp': '2026-01-01T00:00:09.123Z',
            'direction': 'SENT',
            'status': 'CONFIRMED',
            'createdAt': '2026-01-01T00:00:09.123Z',
            'requestId': requestId,
          });
          transfers[requestId] = payment;
          history[payment.paymentKey] = payment;
        }
        if (loseTransferReply) {
          throw DioException(
            requestOptions: RequestOptions(path: '/'),
            type: DioExceptionType.receiveTimeout,
          );
        }
        return payment;
      });

  @override
  Future<bool> isBackendReachable() async => true;

  @override
  Future<AuthSession> login({
    required String phone,
    required String password,
  }) async {
    if (loginError != null) throw loginError!;
    return account;
  }

  @override
  Future<AuthSession> register({
    required String name,
    required String phone,
    required String password,
  }) =>
      login(phone: phone, password: password);

  @override
  Future<void> registerKey({
    required String token,
    required String publicKey,
  }) async {
    if (registerKeyError != null) throw registerKeyError!;
    registeredKeys.add(publicKey);
  }

  @override
  Future<Wallet> fetchWallet({
    required String token,
    required String userId,
  }) =>
      _reply(() => Wallet(
          userId: userId, onlineBalance: online, offlineBalance: offline));

  @override
  Future<List<WalletTransaction>> fetchTransactions({
    required String token,
  }) =>
      _reply(() => history.values.toList());

  @override
  Future<SyncTransactionsResponse> syncTransactions({
    required String token,
    required List<WalletTransaction> transactions,
    required String userId,
  }) =>
      _reply(() {
        transactions.forEach(settle);
        return SyncTransactionsResponse(
          results: [
            for (final t in transactions)
              SyncResult(
                transactionId: t.transactionId,
                status: history[t.paymentKey]!.status ==
                        OfflineTransactionStatus.confirmed
                    ? 'CONFIRMED'
                    : 'REJECTED',
                rejectionReason: history[t.paymentKey]!.rejectionReason,
              ),
          ],
          updatedBalances: Wallet(
              userId: userId, onlineBalance: online, offlineBalance: offline),
        );
      });

  @override
  Future<Wallet> convertToOffline({
    required String token,
    required String userId,
    required int amount,
  }) =>
      _reply(() {
        convertCalls += 1;
        if (amount > online) {
          throw httpError(400, 'Insufficient online balance');
        }
        online -= amount;
        offline += amount;
        if (loseConvertReply) {
          throw DioException(
            requestOptions: RequestOptions(path: '/'),
            type: DioExceptionType.receiveTimeout,
          );
        }
        return Wallet(
            userId: userId, onlineBalance: online, offlineBalance: offline);
      });

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeKeys implements KeyManager {
  @override
  Future<LocalKeyPair> ensureKeyPair() async =>
      const LocalKeyPair(publicKey: 'device-key', privateKey: 'private');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeConnectivity implements ConnectivityService {
  bool online = true;

  @override
  Future<bool> isOnline() async => online;

  @override
  Stream<ConnectivityResult> get onConnectivityChanged => const Stream.empty();
}

List<Override> fakeOverrides(
  FakeDatabase db,
  FakeApi api, [
  FakeConnectivity? connectivity,
]) =>
    [
      databaseHelperProvider.overrideWithValue(db),
      apiServiceProvider.overrideWithValue(api),
      keyManagerProvider.overrideWithValue(FakeKeys()),
      connectivityServiceProvider
          .overrideWithValue(connectivity ?? FakeConnectivity()),
    ];
