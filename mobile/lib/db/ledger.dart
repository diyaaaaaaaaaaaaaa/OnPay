/// The money rules, kept free of storage and UI.
///
/// The wallet table holds the server's balances exactly as received. What can be
/// spent offline is worked out from them and the payments not yet synced, so a
/// refresh or a restart cannot give back money that was already spent.
library;

import '../models/transaction.dart';
import '../models/wallet.dart';

bool _isPending(WalletTransaction t) =>
    t.status == OfflineTransactionStatus.pendingSync;

/// The server's offline balance minus my outgoing payments that haven't synced.
int spendableOffline(
  Wallet wallet,
  Iterable<WalletTransaction> transactions,
  String userId,
) {
  final held = transactions
      .where((t) => _isPending(t) && t.fromUserId == userId)
      .fold(0, (total, t) => total + t.amount);
  final left = wallet.offlineBalance - held;
  return left < 0 ? 0 : left;
}

/// Money received but not yet settled. It is never spendable.
int pendingIncoming(
  Iterable<WalletTransaction> transactions,
  String userId,
) {
  return transactions
      .where((t) => _isPending(t) && t.toUserId == userId)
      .fold(0, (total, t) => total + t.amount);
}

/// Combines the server's copy of a payment with the one on this phone. The
/// server decides the outcome; the phone keeps its own signed fields, because
/// the server writes timestamps in another format.
WalletTransaction mergeWithServer(
  WalletTransaction? local,
  WalletTransaction server,
) {
  if (local == null) {
    return server;
  }
  return local.withOutcome(server.status, server.rejectionReason);
}

String rejectionText(String? reason) => switch (reason) {
      'INSUFFICIENT_FUNDS' => 'Not enough offline balance',
      'INVALID_SIGNATURE' => 'Signature did not match',
      'KEY_MISMATCH' => "Sender's security key was not recognised",
      'EXPIRED' => 'Synced too late (over 7 days)',
      'INVALID_TRANSACTION' => 'Payment details were not valid',
      _ => 'Refused by the server',
    };
