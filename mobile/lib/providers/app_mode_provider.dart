import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/sync_service.dart';
import 'auth_provider.dart';
import 'session_guard.dart';
import 'transactions_provider.dart';
import 'wallet_provider.dart';

enum AppMode {
  checking,
  online,
  offline,
  syncing,
}

final appModeProvider =
    StateNotifierProvider<AppModeController, AppMode>((ref) {
  return AppModeController(ref);
});

class AppModeController extends StateNotifier<AppMode> {
  AppModeController(this._ref) : super(AppMode.checking);

  final Ref _ref;

  Future<void> refreshMode() async {
    if (state != AppMode.syncing) {
      state = AppMode.checking;
    }

    final backendReachable =
        await _ref.read(apiServiceProvider).isBackendReachable();
    if (!backendReachable) {
      state = AppMode.offline;
      return;
    }

    final session = _ref.read(authSessionProvider);
    if (session == null || session.token.isEmpty) {
      state = AppMode.offline;
      return;
    }

    final guard = _ref.read(sessionGuardProvider);
    final epoch = guard.epoch;
    final api = _ref.read(apiServiceProvider);
    final db = _ref.read(databaseHelperProvider);
    try {
      final remoteWallet = await guard.authorized(
        session.token,
        () => api.fetchWallet(token: session.token, userId: session.userId),
      );
      await guard.apply(epoch, () async {
        await db.saveWallet(remoteWallet);
        _ref.read(walletProvider.notifier).state = remoteWallet;
      });

      final remoteTransactions = await guard.authorized(
        session.token,
        () => api.fetchTransactions(token: session.token),
      );
      await guard.apply(epoch, () async {
        for (final transaction in remoteTransactions) {
          await db.upsertOfflineTransaction(transaction);
        }
        _ref.read(transactionsProvider.notifier).state = remoteTransactions;
      });

      state = AppMode.online;
    } catch (_) {
      final current = _ref.read(authSessionProvider);
      state = current != null && current.token.isNotEmpty
          ? AppMode.online
          : AppMode.offline;
    }
  }

  Future<Map<String, int>?> syncNow() async {
    state = AppMode.syncing;
    try {
      final result = await _ref.read(syncServiceProvider).syncIfOnline(reportErrors: true);
      await refreshMode();
      return result;
    } catch (_) {
      await refreshMode();
      rethrow;
    }
  }

  bool get isOnline => state == AppMode.online;
  bool get isOffline => state == AppMode.offline;
}
