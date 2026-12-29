import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/transaction.dart';
import 'auth_provider.dart';
import 'session_guard.dart';

final transactionsProvider =
    StateProvider<List<WalletTransaction>>((ref) => const []);

final transactionsBootstrapProvider =
    FutureProvider<List<WalletTransaction>>((ref) async {
  final db = ref.read(databaseHelperProvider);
  final guard = ref.read(sessionGuardProvider);
  final epoch = guard.epoch;

  // Read inside the lock, so an older copy can't replace a newer one.
  await guard.apply(epoch, () async {
    ref.read(transactionsProvider.notifier).state = await db.getTransactions();
  });
  return ref.read(transactionsProvider);
});
