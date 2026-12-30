import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/transaction.dart';
import 'auth_provider.dart';
import 'session_guard.dart';

final transactionsProvider =
    StateProvider<List<WalletTransaction>>((ref) => const []);

final conflictNoticesProvider =
    StateProvider<List<ConflictNotice>>((ref) => const []);

final transactionsBootstrapProvider =
    FutureProvider<List<WalletTransaction>>((ref) async {
  final db = ref.read(databaseHelperProvider);
  final guard = ref.read(sessionGuardProvider);
  final epoch = guard.epoch;

  // Read inside the lock, so an older copy can't replace a newer one.
  await guard.apply(epoch, () async {
    ref.read(transactionsProvider.notifier).state = await db.getTransactions();
    ref.read(conflictNoticesProvider.notifier).state = await db.getConflicts();
  });
  return ref.read(transactionsProvider);
});
