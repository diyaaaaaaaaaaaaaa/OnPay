import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../crypto/signer.dart';
import '../models/transaction.dart';
import '../providers/auth_provider.dart';
import '../providers/session_guard.dart';
import '../utils/time.dart';
import 'sync_service.dart';

final signerProvider = Provider<Signer>((ref) => Signer());

final paymentServiceProvider = Provider<PaymentService>((ref) {
  return PaymentService(ref);
});

/// Offline payments made and received on this phone.
class PaymentService {
  PaymentService(this._ref);

  final Ref _ref;

  /// Signs and saves a payment. Returns null if there isn't enough spendable
  /// offline balance.
  Future<WalletTransaction?> payOffline({
    required String toUserId,
    required int amount,
  }) async {
    final session = _ref.read(authSessionProvider);
    if (session == null) {
      return null;
    }
    final epoch = _ref.read(sessionGuardProvider).epoch;
    final keyPair = await _ref.read(keyManagerProvider).ensureKeyPair();

    final transactionId = const Uuid().v4();
    final timestamp = utcIsoTimestamp(DateTime.now().toUtc());
    WalletTransaction payment(String signature) => WalletTransaction(
          transactionId: transactionId,
          fromUserId: session.userId,
          toUserId: toUserId,
          amount: amount,
          currency: 'INR',
          timestamp: timestamp,
          fromPublicKey: keyPair.publicKey,
          signature: signature,
          direction: OfflineTransactionDirection.sent,
          status: OfflineTransactionStatus.pendingSync,
          createdAt: timestamp,
        );

    final signed = payment(await _ref.read(signerProvider).sign(
          payload: payment('').canonicalString,
          privateKey: keyPair.privateKey,
          publicKey: keyPair.publicKey,
        ));

    // The balance check and the save are one database transaction.
    if (!await _ref.read(databaseHelperProvider).addOutgoingPayment(signed)) {
      return null;
    }
    await _publish(epoch, session.userId);
    return signed;
  }

  /// Saves a verified incoming payment as pending. Returns false if it was
  /// already scanned.
  Future<bool> receiveOffline(WalletTransaction payment) async {
    final epoch = _ref.read(sessionGuardProvider).epoch;
    if (!await _ref.read(databaseHelperProvider).addIncomingPayment(payment)) {
      return false;
    }
    await _publish(epoch, payment.toUserId);
    return true;
  }

  Future<void> _publish(int epoch, String userId) {
    return _ref.read(sessionGuardProvider).apply(
          epoch,
          () => _ref.read(syncServiceProvider).publish(userId),
        );
  }
}
