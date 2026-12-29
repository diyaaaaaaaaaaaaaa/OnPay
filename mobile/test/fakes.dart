import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:offline_wallet/crypto/key_manager.dart';
import 'package:offline_wallet/db/database_helper.dart';
import 'package:offline_wallet/models/auth_session.dart';
import 'package:offline_wallet/models/transaction.dart';
import 'package:offline_wallet/models/wallet.dart';
import 'package:offline_wallet/providers/auth_provider.dart';
import 'package:offline_wallet/services/api_service.dart';
import 'package:offline_wallet/services/connectivity_service.dart';
import 'package:offline_wallet/services/sync_service.dart';

DioException httpError(int status, [String message = '']) {
  final request = RequestOptions(path: '/');
  return DioException(
    requestOptions: request,
    type: DioExceptionType.badResponse,
    response: Response<Map<String, dynamic>>(
      requestOptions: request,
      statusCode: status,
      data: {'message': message},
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

class FakeDatabase implements DatabaseHelper {
  AuthSession? session;
  Wallet? wallet;
  final transactions = <String, WalletTransaction>{};

  @override
  Future<void> initialize() async {}

  @override
  Future<AuthSession?> getSession() async => session;

  @override
  Future<void> saveSession(AuthSession value) async => session = value;

  @override
  Future<Wallet?> getWallet(String userId) async =>
      wallet?.userId == userId ? wallet : null;

  @override
  Future<void> saveWallet(Wallet value) async => wallet = value;

  @override
  Future<void> updateWalletBalances({
    required String userId,
    int? onlineBalance,
    int? offlineBalance,
    String? lastSyncedAt,
  }) async {
    wallet = wallet?.copyWith(
      onlineBalance: onlineBalance,
      offlineBalance: offlineBalance,
      lastSyncedAt: lastSyncedAt,
    );
  }

  @override
  Future<void> upsertOfflineTransaction(WalletTransaction value) async =>
      transactions[value.transactionId] = value;

  @override
  Future<List<WalletTransaction>> getTransactions() async =>
      transactions.values.toList();

  @override
  Future<List<WalletTransaction>> getPendingTransactions() async => transactions
      .values
      .where((t) => t.status == OfflineTransactionStatus.pendingSync)
      .toList();

  @override
  Future<WalletTransaction?> getTransactionById(String id) async =>
      transactions[id];

  @override
  Future<void> updateTransactionSyncResult({
    required String transactionId,
    required OfflineTransactionStatus status,
    String? rejectionReason,
  }) async {
    final existing = transactions[transactionId];
    if (existing != null) {
      transactions[transactionId] = existing.copyWith(
          status: status, rejectionReason: rejectionReason);
    }
  }

  @override
  Future<void> clearAccountData() async {
    session = null;
    wallet = null;
    transactions.clear();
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

  Future<void> _reply() async {
    final gate = hold;
    if (gate != null) {
      hold = null;
      await gate.future;
    }
    if (serverError != null) throw serverError!;
  }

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
  }) async {
    await _reply();
    return Wallet(
        userId: userId, onlineBalance: 500000, offlineBalance: 500000);
  }

  @override
  Future<List<WalletTransaction>> fetchTransactions({
    required String token,
  }) async {
    if (serverError != null) throw serverError!;
    return const [];
  }

  @override
  Future<SyncTransactionsResponse> syncTransactions({
    required String token,
    required List<WalletTransaction> transactions,
    required String userId,
  }) async {
    await _reply();
    return SyncTransactionsResponse(
      results: [
        for (final t in transactions)
          SyncResult(transactionId: t.transactionId, status: 'CONFIRMED'),
      ],
      updatedBalances:
          Wallet(userId: userId, onlineBalance: 1, offlineBalance: 1),
    );
  }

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
  @override
  Future<bool> isOnline() async => true;

  @override
  Stream<ConnectivityResult> get onConnectivityChanged => const Stream.empty();
}

List<Override> fakeOverrides(FakeDatabase db, FakeApi api) => [
      databaseHelperProvider.overrideWithValue(db),
      apiServiceProvider.overrideWithValue(api),
      keyManagerProvider.overrideWithValue(FakeKeys()),
      connectivityServiceProvider.overrideWithValue(FakeConnectivity()),
    ];
