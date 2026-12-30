import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../db/ledger.dart';
import '../models/auth_session.dart';
import '../models/transaction.dart';
import '../models/wallet.dart';
import '../providers/auth_provider.dart';
import '../providers/session_guard.dart';
import '../providers/transactions_provider.dart';
import '../providers/wallet_provider.dart';
import '../utils/money.dart';
import '../utils/time.dart';
import 'connectivity_service.dart';

final connectivityServiceProvider = Provider<ConnectivityService>((ref) {
  return ConnectivityService();
});

final syncServiceProvider = Provider<SyncService>((ref) {
  return SyncService(ref);
});

const checkingMessage =
    "Checking payment. It may still go through later, so don't pay again.";

/// Refusals that mean the server did not take the money.
const _refusals = {
  'INSUFFICIENT_BALANCE',
  'RECEIVER_NOT_FOUND',
  'SELF_PAYMENT',
  'INVALID_REQUEST',
};

enum OnlineResult {
  sent,

  /// The result isn't known; the payment is saved and will be checked.
  checking,

  /// Not sent, or refused: no money moved.
  notSent,

  /// The request ID clashed, so only the history can say what happened.
  conflict,
}

class OnlineOutcome {
  const OnlineOutcome(this.result, this.message);

  final OnlineResult result;
  final String message;
}

const _checking = OnlineOutcome(OnlineResult.checking, checkingMessage);

/// Everything that loads or changes server balances goes through this one
/// queue, so two refreshes never overlap.
class SyncService {
  SyncService(this._ref);

  final Ref _ref;
  Future<void> _last = Future.value();
  Future<Map<String, int>?>? _queued;
  bool _checkWanted = false;
  bool _paying = false;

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
    final conflicts = await db.getConflicts();
    _ref.read(walletProvider.notifier).state = wallet ?? emptyWallet;
    _ref.read(transactionsProvider.notifier).state = transactions;
    _ref.read(conflictNoticesProvider.notifier).state = conflicts;
  }

  /// The user has seen the conflict notice.
  Future<void> dismissConflict(String requestId) async {
    final userId = _ref.read(authSessionProvider)?.userId ?? '';
    final epoch = _ref.read(sessionGuardProvider).epoch;
    await _ref.read(databaseHelperProvider).dismissConflict(requestId);
    await _publishIfCurrent(epoch, userId);
  }

  /// Syncs pending offline payments, then loads balances and history.
  /// Returns {'synced': n, 'rejected': m} if payments were sent, otherwise null.
  ///
  /// With [checkPayments], an online payment being checked is sent again. Ask
  /// for that when the app opens, the connection returns or the user syncs, not
  /// on a timer.
  Future<Map<String, int>?> syncIfOnline({
    bool reportErrors = false,
    bool checkPayments = false,
  }) async {
    _checkWanted = _checkWanted || checkPayments;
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
    final checkPayments = _checkWanted;
    _checkWanted = false;

    if (!await _ref.read(connectivityServiceProvider).isOnline()) {
      // Only a manual sync reports this; see syncIfOnline.
      throw DioException(
        requestOptions: RequestOptions(path: '/sync'),
        type: DioExceptionType.connectionError,
      );
    }

    final db = _ref.read(databaseHelperProvider);
    if (checkPayments) {
      final checking =
          checkingPayments(await db.getTransactions(), session.userId).toList();
      for (final payment in checking) {
        if (epoch != guard.epoch) {
          return null;
        }
        await _send(session, epoch, payment);
      }
      // A 401 just now expired the session.
      if (_ref.read(authSessionProvider)?.token != session.token) {
        return null;
      }
    }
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
    Future<List<WalletTransaction>> fetchHistory() => guard.authorized(
          session.token,
          () => api.fetchTransactions(token: session.token),
        );
    Future<Wallet> fetchWallet() => guard.authorized(
          session.token,
          () => api.fetchWallet(token: session.token, userId: session.userId),
        );
    var history = await fetchHistory();
    var wallet = await fetchWallet();

    // A payment being checked may have gone through between those two requests,
    // and would then be subtracted from the balance twice. Look once more: if it
    // is there now, load the balances again; if not, they don't include it.
    final db = _ref.read(databaseHelperProvider);
    final checking = checkingPayments(await db.getTransactions(), session.userId)
        .map((t) => t.transactionId)
        .toSet();
    bool shows(List<WalletTransaction> list) =>
        list.any((t) => checking.contains(t.requestId));
    if (checking.isNotEmpty && !shows(history)) {
      final again = await fetchHistory();
      if (shows(again)) {
        history = again;
        wallet = await fetchWallet();
      }
    }

    await guard.apply(epoch, () async {
      await db.applyServerState(history: history, wallet: wallet);
      await publish(session.userId);
    });
  }

  /// Saves an online payment, then sends it.
  Future<OnlineOutcome> payOnline({
    required String receiverUserId,
    required int amount,
  }) async {
    // A second tap while the first is still going must not pay again.
    if (_paying) {
      return const OnlineOutcome(OnlineResult.notSent, checkingMessage);
    }
    _paying = true;
    try {
      return await _inTurn(() => _payOnline(receiverUserId, amount));
    } finally {
      _paying = false;
    }
  }

  Future<OnlineOutcome> _payOnline(String receiverUserId, int amount) async {
    OnlineOutcome notSent(String message) =>
        OnlineOutcome(OnlineResult.notSent, message);

    final session = _ref.read(authSessionProvider);
    if (session == null || session.token.isEmpty) {
      return notSent('Session expired. Log in again to pay online.');
    }
    final epoch = _ref.read(sessionGuardProvider).epoch;
    if (!await _ref.read(connectivityServiceProvider).isOnline()) {
      return notSent('Online payments need a connection.');
    }

    final now = utcIsoTimestamp(DateTime.now().toUtc());
    final payment = WalletTransaction(
      transactionId: const Uuid().v4(),
      fromUserId: session.userId,
      toUserId: receiverUserId.toLowerCase(),
      amount: amount,
      currency: 'INR',
      timestamp: now,
      fromPublicKey: '',
      signature: '',
      direction: OfflineTransactionDirection.sent,
      status: OfflineTransactionStatus.checking,
      createdAt: now,
    );
    // Saved before sending, so it can't be forgotten.
    final OnlineStart start;
    try {
      start = await _ref
          .read(databaseHelperProvider)
          .addCheckingPayment(payment);
    } catch (_) {
      return notSent("The payment couldn't be saved, so it wasn't sent.");
    }
    switch (start) {
      case OnlineStart.alreadyChecking:
        return notSent(checkingMessage);
      case OnlineStart.notEnough:
        return notSent('Not enough online balance.');
      case OnlineStart.saved:
        break;
    }
    await _publishIfCurrent(epoch, session.userId);
    return _send(session, epoch, payment);
  }

  /// Sends a saved payment, for the first time or again, always with the same
  /// request ID. Anything short of a clear answer leaves it saved.
  Future<OnlineOutcome> _send(
    AuthSession session,
    int epoch,
    WalletTransaction payment,
  ) async {
    final guard = _ref.read(sessionGuardProvider);
    final api = _ref.read(apiServiceProvider);
    final db = _ref.read(databaseHelperProvider);
    final requestId = payment.transactionId;

    /// Saves a final answer, unless the account has changed meanwhile.
    Future<void> settle(Future<void> Function() write) =>
        guard.apply(epoch, () async {
          await write();
          await publish(session.userId);
        });

    final WalletTransaction sent;
    try {
      sent = await guard.authorized(
        session.token,
        () => api.createTransfer(
          token: session.token,
          receiverUserId: payment.toUserId,
          amount: payment.amount,
          requestId: requestId,
        ),
      );
    } on DioException catch (error) {
      if (isUnauthorized(error)) {
        return const OnlineOutcome(OnlineResult.checking,
            'Session expired. Your payment is saved; log in to check it.');
      }
      final data = error.response?.data;
      final code = data is Map ? data['code'] : null;
      if (_refusals.contains(code)) {
        await settle(() => db.failCheckingPayment(requestId, code as String));
        return OnlineOutcome(OnlineResult.notSent,
            'Payment failed: ${rejectionText(code as String)}.');
      }
      if (code == 'REQUEST_ID_CONFLICT') {
        await settle(() => db.flagConflict(requestId));
        try {
          await _load(session, epoch);
        } catch (_) {
          // The next refresh reloads the history.
        }
        return const OnlineOutcome(OnlineResult.conflict,
            'Check your history before paying again.');
      }
      return _checking;
    } catch (_) {
      return _checking;
    }

    // The server confirmed it. The hold is only released together with a balance
    // that includes it; if that can't be loaded, the history settles it later.
    try {
      final wallet = await guard.authorized(
        session.token,
        () => api.fetchWallet(token: session.token, userId: session.userId),
      );
      await settle(() => db.confirmCheckingPayment(requestId,
          payment: sent, wallet: wallet));
    } catch (_) {
      return _checking;
    }
    return OnlineOutcome(
        OnlineResult.sent, 'Sent ${formatPaise(payment.amount)} online.');
  }

  Future<void> _publishIfCurrent(int epoch, String userId) {
    return _ref
        .read(sessionGuardProvider)
        .apply(epoch, () => publish(userId));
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

      final db = _ref.read(databaseHelperProvider);
      final stored = await db.getWallet(session.userId);
      final transactions = await db.getTransactions();
      final inDoubt = checkingPayments(transactions, session.userId).isNotEmpty;
      if (inDoubt &&
          (stored == null ||
              amount > availableOnline(stored, transactions, session.userId))) {
        return 'Part of your online balance is held for a payment being checked.';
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
        // With a payment in doubt, load the history too, so its amount isn't
        // subtracted twice.
        if (inDoubt) {
          try {
            await _load(session, epoch);
            return null;
          } catch (_) {
            // Use the reply; at worst too little shows until the next refresh.
          }
        }
        await guard.apply(epoch, () async {
          await db.applyServerState(wallet: wallet);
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
