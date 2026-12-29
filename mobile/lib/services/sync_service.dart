import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/auth_session.dart';
import '../providers/auth_provider.dart';
import '../providers/session_guard.dart';
import '../providers/transactions_provider.dart';
import '../providers/wallet_provider.dart';
import 'connectivity_service.dart';

final connectivityServiceProvider = Provider<ConnectivityService>((ref) {
  return ConnectivityService();
});

final syncServiceProvider = Provider<SyncService>((ref) {
  return SyncService(ref);
});

/// Everything that loads or changes server balances goes through this one
/// queue, so two refreshes never overlap.
class SyncService {
  SyncService(this._ref);

  final Ref _ref;
  Future<void> _last = Future.value();
  Future<Map<String, int>?>? _queued;

  Future<T> _inTurn<T>(Future<T> Function() action) {
    final result = _last.then((_) => action());
    _last = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  /// Puts what is on the phone on screen.
  Future<void> publish(String userId) async {
    final db = _ref.read(databaseHelperProvider);
    final wallet = await db.getWallet(userId);
    final transactions = await db.getTransactions();
    _ref.read(walletProvider.notifier).state = wallet ?? emptyWallet;
    _ref.read(transactionsProvider.notifier).state = transactions;
  }

  /// Syncs pending offline payments, then loads balances and history.
  /// Returns {'synced': n, 'rejected': m} if payments were sent, otherwise null.
  Future<Map<String, int>?> syncIfOnline({bool reportErrors = false}) async {
    // A refresh that hasn't started yet covers this request too.
    final refresh = _queued ??= _inTurn(() {
      _queued = null;
      return _refresh();
    });
    try {
      return await refresh;
    } catch (_) {
      if (reportErrors) rethrow;
      // Stay silent during opportunistic sync; local state remains usable offline.
      return null;
    }
  }

  Future<Map<String, int>?> _refresh() async {
    final session = _ref.read(authSessionProvider);
    if (session == null || session.token.isEmpty) {
      return null;
    }
    final guard = _ref.read(sessionGuardProvider);
    final epoch = guard.epoch;

    if (!await _ref.read(connectivityServiceProvider).isOnline()) {
      // Only a manual sync reports this; see syncIfOnline.
      throw DioException(
        requestOptions: RequestOptions(path: '/sync'),
        type: DioExceptionType.connectionError,
      );
    }

    final db = _ref.read(databaseHelperProvider);
    final pending = await db.getPendingTransactions();
    if (epoch != guard.epoch) {
      return null;
    }

    Map<String, int>? summary;
    if (pending.isNotEmpty) {
      final response = await guard.authorized(
        session.token,
        () => _ref.read(apiServiceProvider).syncTransactions(
              token: session.token,
              transactions: pending,
              userId: session.userId,
            ),
      );
      // Outcomes and the balances that include them are saved together.
      await guard.apply(epoch, () async {
        await db.applyServerState(
          results: response.results,
          wallet: response.updatedBalances.copyWith(
            lastSyncedAt: DateTime.now().toUtc().toIso8601String(),
          ),
        );
        await publish(session.userId);
      });
      int count(String status) => response.results
          .where((r) => r.status.toUpperCase() == status)
          .length;
      summary = {
        'synced': count('CONFIRMED'),
        'rejected': count('REJECTED'),
      };
    }

    try {
      await _load(session, epoch);
    } catch (_) {
      // The payments did sync; only report a failure if nothing was done.
      if (summary == null) rethrow;
    }
    return summary;
  }

  Future<void> _load(AuthSession session, int epoch) async {
    final guard = _ref.read(sessionGuardProvider);
    final api = _ref.read(apiServiceProvider);

    // History first: any payment it shows as settled is then already counted in
    // the balances loaded after it.
    final history = await guard.authorized(
      session.token,
      () => api.fetchTransactions(token: session.token),
    );
    final wallet = await guard.authorized(
      session.token,
      () => api.fetchWallet(token: session.token, userId: session.userId),
    );
    await guard.apply(epoch, () async {
      await _ref
          .read(databaseHelperProvider)
          .applyServerState(history: history, wallet: wallet);
      await publish(session.userId);
    });
  }

  /// Moves money from online to offline. Returns null when done, otherwise what
  /// to tell the user. It is never retried: if the reply is lost the money may
  /// already have moved, so the balances are reloaded instead.
  Future<String?> convertToOffline(int amount) async {
    var replyLost = false;
    final problem = await _inTurn<String?>(() async {
      final session = _ref.read(authSessionProvider);
      if (session == null || session.token.isEmpty) {
        return 'Session expired, log in to convert.';
      }
      final guard = _ref.read(sessionGuardProvider);
      final epoch = guard.epoch;
      if (!await _ref.read(connectivityServiceProvider).isOnline()) {
        return 'Converting needs a connection to the server.';
      }

      try {
        final wallet = await guard.authorized(
          session.token,
          () => _ref.read(apiServiceProvider).convertToOffline(
                token: session.token,
                userId: session.userId,
                amount: amount,
              ),
        );
        await guard.apply(epoch, () async {
          await _ref
              .read(databaseHelperProvider)
              .applyServerState(wallet: wallet);
          await publish(session.userId);
        });
        return null;
      } on DioException catch (error) {
        if (isUnauthorized(error)) {
          return 'Session expired, log in to convert.';
        }
        final status = error.response?.statusCode;
        if (status != null && status >= 400 && status < 500) {
          final data = error.response?.data;
          return data is Map && data['message'] == 'Insufficient online balance'
              ? 'Not enough online balance.'
              : 'The server refused the conversion.';
        }
        replyLost = true;
        return 'No reply from the server. Check your balances before trying again.';
      }
    });
    if (replyLost) {
      await syncIfOnline();
    }
    return problem;
  }
}
