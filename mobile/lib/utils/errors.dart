/// Turns errors into messages for the user. Exception text is never shown.
library;

import 'dart:convert';

import 'package:dio/dio.dart';

const cantReachServer =
    "Can't reach the server. Check your connection and try again.";

const cantReachServerSync =
    "Can't reach the server. Your payments are saved and will sync later.";

/// A problem whose message is written for the user.
class UserError implements Exception {
  const UserError(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The message of a [UserError], otherwise [fallback].
String userMessage(Object error, {required String fallback}) =>
    error is UserError ? error.message : fallback;

/// Reads a scanned QR code, which may be anything at all.
Map<String, dynamic> decodeQr(String payload) {
  try {
    return jsonDecode(payload) as Map<String, dynamic>;
  } catch (_) {
    throw const UserError('This is not an OnPay QR code.');
  }
}

/// No reply at all: the server is down or there is no connection.
bool isUnreachable(Object error) =>
    error is DioException && error.response == null;

String syncErrorMessage(Object error) => isUnreachable(error)
    ? cantReachServerSync
    : "Couldn't sync just now. Your payments are saved and will sync later.";

/// Server refusals of an online payment, in the user's words.
const _paymentRefusals = {
  'Insufficient online balance': 'Not enough online balance.',
  'Receiver user not found': 'No user has that ID.',
  'Sender and receiver cannot be the same user': "You can't pay yourself.",
};

String onlinePaymentErrorMessage(Object error) {
  if (error is DioException) {
    final response = error.response;
    if (response == null) {
      // It may have reached the server before the connection dropped.
      return 'No reply from the server. Check your history before trying again.';
    }
    final data = response.data;
    final refusal =
        data is Map ? _paymentRefusals[data['message']?.toString()] : null;
    if (refusal != null) {
      return refusal;
    }
  }
  return 'The payment could not be made. Check the details and try again.';
}
