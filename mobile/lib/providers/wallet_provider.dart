import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/wallet.dart';
import 'auth_provider.dart';
import 'session_guard.dart';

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

  final cachedWallet = await db.getWallet(session.userId);
  if (cachedWallet != null) {
    await guard.apply(epoch, () async {
      ref.read(walletProvider.notifier).state = cachedWallet;
    });
  }

  if (session.token.isEmpty) {
    return ref.read(walletProvider);
  }

  try {
    final remoteWallet = await guard.authorized(
      session.token,
      () => ref.read(apiServiceProvider).fetchWallet(
            token: session.token,
            userId: session.userId,
          ),
    );
    await guard.apply(epoch, () async {
      await db.saveWallet(remoteWallet);
      ref.read(walletProvider.notifier).state = remoteWallet;
    });
  } catch (_) {
    // Keep cached wallet when backend fetch fails.
  }

  return ref.read(walletProvider);
});
