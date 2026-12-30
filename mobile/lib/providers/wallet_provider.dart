import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../db/ledger.dart';
import '../models/wallet.dart';
import 'auth_provider.dart';
import 'session_guard.dart';
import 'transactions_provider.dart';

/// Shown until the first load: balances only ever come from the server or the
/// local database.
const emptyWallet = Wallet(userId: '', onlineBalance: 0, offlineBalance: 0);

final walletProvider = StateProvider<Wallet>((ref) => emptyWallet);

final walletBootstrapProvider = FutureProvider<Wallet>((ref) async {
  final db = ref.read(databaseHelperProvider);
  final session = ref.read(authSessionProvider);
  if (session == null) {
    return ref.read(walletProvider);
  }

  final guard = ref.read(sessionGuardProvider);
  final epoch = guard.epoch;

  // Read inside the lock, so an older copy can't replace a newer one.
  await guard.apply(epoch, () async {
    final cachedWallet = await db.getWallet(session.userId);
    if (cachedWallet != null) {
      ref.read(walletProvider.notifier).state = cachedWallet;
    }
  });

  return ref.read(walletProvider);
});

/// What can be paid offline right now.
final spendableOfflineProvider = Provider<int>((ref) {
  return spendableOffline(
    ref.watch(walletProvider),
    ref.watch(transactionsProvider),
    ref.watch(authSessionProvider)?.userId ?? '',
  );
});

/// The online balance that isn't held by a payment being checked.
final availableOnlineProvider = Provider<int>((ref) {
  return availableOnline(
    ref.watch(walletProvider),
    ref.watch(transactionsProvider),
    ref.watch(authSessionProvider)?.userId ?? '',
  );
});

/// Online money held by a payment being checked.
final beingCheckedProvider = Provider<int>((ref) {
  return checkingPayments(
    ref.watch(transactionsProvider),
    ref.watch(authSessionProvider)?.userId ?? '',
  ).fold(0, (total, t) => total + t.amount);
});

/// Received but not settled yet, so not spendable.
final pendingIncomingProvider = Provider<int>((ref) {
  return pendingIncoming(
    ref.watch(transactionsProvider),
    ref.watch(authSessionProvider)?.userId ?? '',
  );
});
