/**
 * Codes are part of the API: clients decide what to do from them, so never rename one.
 * The app also still matches some messages word for word.
 */
export type ErrorCode =
  | 'INVALID_REQUEST'
  | 'INVALID_LOGIN'
  | 'UNAUTHORIZED'
  | 'INSUFFICIENT_BALANCE'
  | 'SELF_PAYMENT'
  | 'RECEIVER_NOT_FOUND'
  | 'REQUEST_ID_CONFLICT'
  | 'PHONE_TAKEN'
  | 'NOT_FOUND'
  | 'SERVER_ERROR';

/** An expected error. Its message is sent to the client. */
export class AppError extends Error {
  constructor(
    readonly status: number,
    readonly code: ErrorCode,
    message: string,
  ) {
    super(message);
  }
}
