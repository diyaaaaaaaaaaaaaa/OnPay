import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'auth_provider.dart';

bool isUnauthorized(Object error) =>
    error is DioException && error.response?.statusCode == 401;

final sessionGuardProvider = Provider<SessionGuard>((ref) => SessionGuard(ref));

/// Keeps server replies from leaking between accounts.
///
/// A request notes [epoch] before it starts and saves its reply through [apply].
/// Logout calls [end] inside [exclusive], so a reply is either saved before the
/// account's data is cleared or dropped.
class SessionGuard {
  SessionGuard(this._ref);

  final Ref _ref;
  int _epoch = 0;
  Future<void> _queue = Future.value();

  int get epoch => _epoch;

  /// Marks every request started so far as stale.
  void end() => _epoch++;

  /// Runs account data changes one at a time. Do not nest.
  Future<T> exclusive<T>(Future<T> Function() action) {
    final result = _queue.then((_) => action());
    _queue = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  /// Runs [write] unless the account changed since [epoch] was read.
  Future<void> apply(int epoch, Future<void> Function() write) {
    return exclusive(() async {
      if (epoch == _epoch) {
        await write();
      }
    });
  }

  /// Sends a request that needs [token]. A 401 expires the session; any other
  /// failure leaves it alone.
  Future<T> authorized<T>(String token, Future<T> Function() request) async {
    try {
      return await request();
    } catch (error) {
      if (isUnauthorized(error)) {
        await _expire(token);
      }
      rethrow;
    }
  }

  /// An expired session keeps the user but has an empty token.
  Future<void> _expire(String token) {
    return exclusive(() async {
      final session = _ref.read(authSessionProvider);
      // A reply to an older token must not expire a newer login.
      if (session == null || session.token != token) {
        return;
      }
      final expired = session.copyWith(token: '');
      await _ref.read(databaseHelperProvider).saveSession(expired);
      _ref.read(authSessionProvider.notifier).state = expired;
    });
  }
}
