import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../db/ledger.dart';
import '../models/auth_session.dart';
import '../services/sync_service.dart';
import '../utils/errors.dart';
import 'auth_provider.dart';
import 'session_guard.dart';
import 'transactions_provider.dart';
import 'wallet_provider.dart';

final authControllerProvider =
    StateNotifierProvider<AuthController, AsyncValue<void>>((ref) {
  return AuthController(ref);
});

/// An error whose message can be shown to the user as it is.
class AuthException implements Exception {
  const AuthException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Server messages that are written for users. Others may be internal errors.
const _userMessages = [
  'Invalid phone or password',
  'An account with this phone already exists',
  'Password cannot start with',
];

String authErrorMessage(Object error) {
  if (error is AuthException) {
    return error.message;
  }
  if (error is DioException) {
    final response = error.response;
    if (response == null) {
      return cantReachServer;
    }
    final data = response.data;
    final message = data is Map ? data['message']?.toString() ?? '' : '';
    if (message.startsWith('An account with this phone')) {
      return '$message. Log in instead.';
    }
    if (_userMessages.any(message.startsWith)) {
      return message;
    }
    return 'The server could not complete the request. Try again.';
  }
  return 'Something went wrong. Try again.';
}

class AuthController extends StateNotifier<AsyncValue<void>> {
  AuthController(this._ref) : super(const AsyncData(null));

  final Ref _ref;

  Future<void> register({
    required String name,
    required String phone,
    required String password,
  }) {
    return _signIn(
      () => _ref.read(apiServiceProvider).register(
            name: name,
            phone: phone,
            password: password,
          ),
      registered: true,
    );
  }

  Future<void> login({
    required String phone,
    required String password,
  }) {
    return _signIn(
      () => _ref.read(apiServiceProvider).login(
            phone: phone,
            password: password,
          ),
    );
  }

  /// The session is saved only after the server has this phone's public key, so
  /// a failure or a killed app leaves the user able to simply log in again.
  Future<void> _signIn(
    Future<AuthSession> Function() authenticate, {
    bool registered = false,
  }) async {
    if (state.isLoading) {
      return;
    }
    state = const AsyncLoading();
    final guard = _ref.read(sessionGuardProvider);
    final epoch = guard.epoch;
    state = await AsyncValue.guard(() async {
      final session = await authenticate();

      // While a session is on the phone, only its own account may log in.
      final current = _ref.read(authSessionProvider);
      if (current != null && current.userId != session.userId) {
        throw const AuthException(
            'This is a different account. Log out first.');
      }

      final String publicKey;
      try {
        publicKey =
            (await _ref.read(keyManagerProvider).ensureKeyPair()).publicKey;
        await _ref.read(apiServiceProvider).registerKey(
              token: session.token,
              publicKey: publicKey,
            );
      } catch (_) {
        throw AuthException(registered
            ? 'Account created, but this phone could not be set up. Log in to finish.'
            : 'This phone could not be set up. Please log in again.');
      }

      final hydratedSession = session.copyWith(publicKey: publicKey);
      await guard.apply(epoch, () async {
        await _ref.read(databaseHelperProvider).saveSession(hydratedSession);
        _ref.read(authSessionProvider.notifier).state = hydratedSession;
      });
    });
  }

  /// Returns null when logged out, or the reason logout was refused.
  Future<String?> logout() async {
    final db = _ref.read(databaseHelperProvider);
    // Null once logged out, so there is always a session here.
    final userId = _ref.read(authSessionProvider)?.userId ?? '';
    Future<bool> inDoubt() async =>
        checkingPayments(await db.getTransactions(), userId).isNotEmpty;
    if ((await db.getPendingTransactions()).isNotEmpty || await inDoubt()) {
      await _ref
          .read(syncServiceProvider)
          .syncIfOnline(checkPayments: true);
    }

    final guard = _ref.read(sessionGuardProvider);
    return guard.exclusive(() async {
      final expired = _ref.read(authSessionProvider)?.token.isEmpty ?? false;
      if (await inDoubt()) {
        final next = expired
            ? 'Log in again so it can be checked, then log out.'
            : 'Connect to the server and tap Sync, then try again.';
        return 'A payment is still being checked, so you can\'t log out yet. $next';
      }
      final pending = (await db.getPendingTransactions()).length;
      if (pending > 0) {
        final what = pending == 1 ? '1 payment has' : '$pending payments have';
        final next = expired
            ? 'Log in again to sync, then log out.'
            : 'Connect to the server and try again.';
        return '$what not synced yet, and logging out would lose '
            '${pending == 1 ? 'it' : 'them'}. $next';
      }

      guard.end();
      await db.clearAccountData();
      _ref.read(authSessionProvider.notifier).state = null;
      _ref.read(walletProvider.notifier).state = emptyWallet;
      _ref.read(transactionsProvider.notifier).state = const [];
      _ref.read(conflictNoticesProvider.notifier).state = const [];
      _ref.invalidate(walletBootstrapProvider);
      _ref.invalidate(transactionsBootstrapProvider);
      state = const AsyncData(null);
      return null;
    });
  }
}
