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

/// The server's online balance minus online payments still being checked, which
/// may or may not have gone through.
int availableOnline(
  Wallet wallet,
  Iterable<WalletTransaction> transactions,
  String userId,
) {
  final held = checkingPayments(transactions, userId)
      .fold(0, (total, t) => total + t.amount);
  final left = wallet.onlineBalance - held;
  return left < 0 ? 0 : left;
}

Iterable<WalletTransaction> checkingPayments(
  Iterable<WalletTransaction> transactions,
  String userId,
) {
  return transactions.where((t) =>
      t.status == OfflineTransactionStatus.checking && t.fromUserId == userId);
}

/// Whether a new online payment may be saved and sent.
enum OnlineStart { saved, alreadyChecking, notEnough }

/// Only one online payment is in doubt at a time, so it can't be sent twice by
/// accident.
OnlineStart checkOnlineStart(
  Wallet? wallet,
  Iterable<WalletTransaction> transactions,
  WalletTransaction payment,
) {
  final userId = payment.fromUserId;
  if (checkingPayments(transactions, userId).isNotEmpty) {
    return OnlineStart.alreadyChecking;
  }
  if (wallet == null ||
      payment.amount <= 0 ||
      payment.amount > availableOnline(wallet, transactions, userId)) {
    return OnlineStart.notEnough;
  }
  return OnlineStart.saved;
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
      'INSUFFICIENT_BALANCE' => 'Not enough online balance',
      'RECEIVER_NOT_FOUND' => 'No user has that ID',
      'SELF_PAYMENT' => "You can't pay yourself",
      'INVALID_REQUEST' => 'Payment details were not valid',
      _ => 'Refused by the server',
    };
