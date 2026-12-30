import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/sync_service.dart';
import 'auth_provider.dart';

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

  Future<void> refreshMode({bool checkPayments = false}) async {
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

    await _ref
        .read(syncServiceProvider)
        .syncIfOnline(checkPayments: checkPayments);

    final current = _ref.read(authSessionProvider);
    state = current != null && current.token.isNotEmpty
        ? AppMode.online
        : AppMode.offline;
  }

  Future<Map<String, int>?> syncNow() async {
    state = AppMode.syncing;
    try {
      final result = await _ref
          .read(syncServiceProvider)
          .syncIfOnline(reportErrors: true, checkPayments: true);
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
