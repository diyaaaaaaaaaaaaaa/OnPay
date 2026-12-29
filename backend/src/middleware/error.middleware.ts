import { NextFunction, Request, Response } from 'express';
import { ZodError } from 'zod';
import { AppError, ErrorCode } from '../utils/app-error';
import { logError } from '../utils/log-error';

const send = (res: Response, status: number, code: ErrorCode, message: string) =>
  res.status(status).json({ message, code });

export const notFound = (_req: Request, res: Response) => send(res, 404, 'NOT_FOUND', 'Not found');

export const handleError = (error: unknown, req: Request, res: Response, _next: NextFunction) => {
  if (error instanceof AppError) {
    return send(res, error.status, error.code, error.message);
  }
  if (error instanceof ZodError) {
    return send(res, 400, 'INVALID_REQUEST', error.message);
  }
  // Errors from reading the request body. Their messages can quote the body, so none is sent.
  const status = (error as { status?: unknown } | null)?.status;
  if (typeof status === 'number' && status >= 400 && status < 500) {
    return send(res, status, 'INVALID_REQUEST', 'The request was not valid.');
  }
  logError(`${req.method} ${req.baseUrl}${req.path}`, error);
  return send(res, 500, 'SERVER_ERROR', 'Something went wrong. Please try again.');
};
