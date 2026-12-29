import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/transaction.dart';
import 'auth_provider.dart';
import 'session_guard.dart';

final transactionsProvider =
    StateProvider<List<WalletTransaction>>((ref) => const []);

final transactionsBootstrapProvider =
    FutureProvider<List<WalletTransaction>>((ref) async {
  final db = ref.read(databaseHelperProvider);
  final session = ref.read(authSessionProvider);
  final guard = ref.read(sessionGuardProvider);
  final epoch = guard.epoch;

  final cached = await db.getTransactions();
  await guard.apply(epoch, () async {
    ref.read(transactionsProvider.notifier).state = cached;
  });

  if (session == null || session.token.isEmpty) {
    return cached;
  }

  try {
    final remoteTransactions = await guard.authorized(
      session.token,
      () => ref.read(apiServiceProvider).fetchTransactions(
            token: session.token,
          ),
    );
    await guard.apply(epoch, () async {
      for (final transaction in remoteTransactions) {
        await db.upsertOfflineTransaction(transaction);
      }
      ref.read(transactionsProvider.notifier).state = remoteTransactions;
    });
  } catch (_) {
    // Keep cached transactions when backend fetch fails.
  }

  return ref.read(transactionsProvider);
});
