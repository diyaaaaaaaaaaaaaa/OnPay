import { createHash } from 'crypto';
import { PoolClient } from 'pg';
import { pool } from '../db/pool';
import { SyncResult } from '../models/types';

export type OfflineSyncTransactionInput = {
  transactionId: string;
  fromUserId: string;
  toUserId: string;
  amount: number;
  currency: string;
  timestamp: string;
  fromPublicKey: string;
  signature: string;
};

export type TransactionRecord = {
  transactionId: string;
  fromUserId: string;
  toUserId: string;
  amount: number;
  currency: string;
  timestamp: string;
  fromPublicKey: string;
  signature: string;
  direction: 'SENT' | 'RECEIVED';
  status: 'CONFIRMED' | 'REJECTED';
  rejectionReason: string | null;
  createdAt: string;
};

const canonicalString = (transaction: OfflineSyncTransactionInput) =>
  [
    transaction.transactionId,
    transaction.fromUserId,
    transaction.toUserId,
    transaction.amount.toString(),
    transaction.currency,
    transaction.timestamp,
  ].join('|');

const payloadHash = (transaction: OfflineSyncTransactionInput) =>
  createHash('sha256').update(canonicalString(transaction), 'utf8').digest('hex');

const mapTransactionRow = (row: Record<string, unknown>, currentUserId: string): TransactionRecord => ({
  transactionId: String(row.id),
  fromUserId: String(row.from_user_id),
  toUserId: String(row.to_user_id),
  amount: Number(row.amount),
  currency: String(row.currency),
  // Online transfers have no device timestamp.
  timestamp: new Date((row.device_timestamp ?? row.created_at) as Date).toISOString(),
  fromPublicKey: row.from_public_key ? String(row.from_public_key) : '',
  signature: row.signature ? String(row.signature) : '',
  direction: String(row.from_user_id) === currentUserId ? 'SENT' : 'RECEIVED',
  status: String(row.status) as 'CONFIRMED' | 'REJECTED',
  rejectionReason: row.rejection_reason ? String(row.rejection_reason) : null,
  createdAt: new Date(row.created_at as Date).toISOString(),
});

const decodeBase64Url = (value: string) => new Uint8Array(Buffer.from(value, 'base64url'));

let nobleEd25519ModulePromise: Promise<typeof import('@noble/ed25519')> | null = null;

const getEd25519Module = async () => {
  nobleEd25519ModulePromise ??= import('@noble/ed25519');
  return nobleEd25519ModulePromise;
};

const hasValidSignature = async (transaction: OfflineSyncTransactionInput) => {
  const { verifyAsync } = await getEd25519Module();
  try {
    return await verifyAsync(
      decodeBase64Url(transaction.signature),
      Buffer.from(canonicalString(transaction), 'utf8'),
      decodeBase64Url(transaction.fromPublicKey),
    );
  } catch {
    // Thrown for keys or signatures of the wrong length.
    return false;
  }
};

export class TransactionRepository {
  async findByUserId(userId: string): Promise<TransactionRecord[]> {
    const result = await pool.query(
      `
        SELECT
          id,
          from_user_id,
          to_user_id,
          amount,
          currency,
          from_public_key,
          signature,
          device_timestamp,
          status,
          rejection_reason,
          created_at
        FROM transactions
        WHERE from_user_id = $1 OR to_user_id = $1
        ORDER BY created_at DESC
      `,
      [userId],
    );

    return result.rows.map((row) => mapTransactionRow(row, userId));
  }

  async createOnlineTransfer(params: {
    senderUserId: string;
    receiverUserId: string;
    amount: number;
  }): Promise<TransactionRecord> {
    const client = await pool.connect();

    try {
      await client.query('BEGIN');
      await this.lockWallets(client, [params.senderUserId, params.receiverUserId]);

      const senderWallet = await this.getWalletForUpdate(client, params.senderUserId);
      if (!senderWallet) {
        throw new Error('Sender wallet not found');
      }
      if (senderWallet.onlineBalance < params.amount) {
        throw new Error('Insufficient online balance');
      }

      await client.query(
        `UPDATE wallets SET online_balance = online_balance - $2, updated_at = NOW() WHERE user_id = $1`,
        [params.senderUserId, params.amount],
      );
      await client.query(
        `UPDATE wallets SET online_balance = online_balance + $2, updated_at = NOW() WHERE user_id = $1`,
        [params.receiverUserId, params.amount],
      );

      const insertResult = await client.query(
        `
          INSERT INTO transactions (
            id,
            from_user_id,
            to_user_id,
            amount,
            currency,
            type,
            status
          )
          VALUES (gen_random_uuid(), $1, $2, $3, 'INR', 'ONLINE', 'CONFIRMED')
          RETURNING *
        `,
        [params.senderUserId, params.receiverUserId, params.amount],
      );

      await client.query('COMMIT');
      return mapTransactionRow(insertResult.rows[0], params.senderUserId);
    } catch (error) {
      await client.query('ROLLBACK');
      throw error;
    } finally {
      client.release();
    }
  }

  async syncOfflineTransactions(params: {
    currentUserId: string;
    transactions: OfflineSyncTransactionInput[];
  }): Promise<{ results: SyncResult[]; updatedBalances: { onlineBalance: number; offlineBalance: number } }> {
    const client = await pool.connect();

    try {
      await client.query('BEGIN');

      const results: SyncResult[] = [];
      const orderedTransactions = [...params.transactions].sort((left, right) =>
        left.timestamp.localeCompare(right.timestamp),
      );

      for (const transaction of orderedTransactions) {
        if (params.currentUserId !== transaction.fromUserId && params.currentUserId !== transaction.toUserId) {
          throw new Error('Authenticated user is not part of one or more synced transactions');
        }

        // Nothing is stored until the signature is verified against one of the sender's keys.
        const key = await client.query(`SELECT 1 FROM user_keys WHERE user_id = $1 AND public_key = $2`, [
          transaction.fromUserId,
          transaction.fromPublicKey,
        ]);
        if (key.rowCount === 0) {
          results.push({
            transactionId: transaction.transactionId,
            status: 'REJECTED',
            rejectionReason: 'KEY_MISMATCH',
          });
          continue;
        }

        if (!(await hasValidSignature(transaction))) {
          results.push({
            transactionId: transaction.transactionId,
            status: 'REJECTED',
            rejectionReason: 'INVALID_SIGNATURE',
          });
          continue;
        }

        const existing = await client.query(
          `SELECT status, rejection_reason FROM transactions WHERE id = $1 AND payload_hash = $2`,
          [transaction.transactionId, payloadHash(transaction)],
        );
        if ((existing.rowCount ?? 0) > 0) {
          results.push({
            transactionId: transaction.transactionId,
            status: String(existing.rows[0].status) as 'CONFIRMED' | 'REJECTED',
            rejectionReason: existing.rows[0].rejection_reason
              ? (String(existing.rows[0].rejection_reason) as SyncResult['rejectionReason'])
              : null,
          });
          continue;
        }

        const timestamp = new Date(transaction.timestamp);
        if (Number.isNaN(timestamp.getTime()) || Date.now() - timestamp.getTime() > 7 * 24 * 60 * 60 * 1000) {
          await this.insertOfflineTransaction(client, transaction, 'EXPIRED');
          results.push({
            transactionId: transaction.transactionId,
            status: 'REJECTED',
            rejectionReason: 'EXPIRED',
          });
          continue;
        }

        await this.lockWallets(client, [transaction.fromUserId, transaction.toUserId]);
        const senderWallet = await this.getWalletForUpdate(client, transaction.fromUserId);
        if (!senderWallet || senderWallet.offlineBalance < transaction.amount) {
          await this.insertOfflineTransaction(client, transaction, 'INSUFFICIENT_FUNDS');
          results.push({
            transactionId: transaction.transactionId,
            status: 'REJECTED',
            rejectionReason: 'INSUFFICIENT_FUNDS',
          });
          continue;
        }

        await client.query(
          `UPDATE wallets SET offline_balance = offline_balance - $2, updated_at = NOW() WHERE user_id = $1`,
          [transaction.fromUserId, transaction.amount],
        );
        await client.query(
          `UPDATE wallets SET online_balance = online_balance + $2, updated_at = NOW() WHERE user_id = $1`,
          [transaction.toUserId, transaction.amount],
        );

        await this.insertOfflineTransaction(client, transaction, null);

        results.push({
          transactionId: transaction.transactionId,
          status: 'CONFIRMED',
          rejectionReason: null,
        });
      }

      const walletResult = await client.query(
        `SELECT online_balance, offline_balance FROM wallets WHERE user_id = $1`,
        [params.currentUserId],
      );

      await client.query('COMMIT');

      return {
        results,
        updatedBalances: {
          onlineBalance: Number(walletResult.rows[0].online_balance),
          offlineBalance: Number(walletResult.rows[0].offline_balance),
        },
      };
    } catch (error) {
      await client.query('ROLLBACK');
      throw error;
    } finally {
      client.release();
    }
  }

  /** A rejection reason stores the payment as REJECTED, otherwise as CONFIRMED. */
  private async insertOfflineTransaction(
    client: PoolClient,
    transaction: OfflineSyncTransactionInput,
    rejectionReason: SyncResult['rejectionReason'],
  ) {
    await client.query(
      `
        INSERT INTO transactions (
          id,
          from_user_id,
          to_user_id,
          amount,
          currency,
          type,
          status,
          rejection_reason,
          from_public_key,
          signature,
          device_timestamp,
          payload_hash
        )
        VALUES ($1, $2, $3, $4, $5, 'OFFLINE', $6, $7, $8, $9, $10, $11)
      `,
      [
        transaction.transactionId,
        transaction.fromUserId,
        transaction.toUserId,
        transaction.amount,
        transaction.currency,
        rejectionReason ? 'REJECTED' : 'CONFIRMED',
        rejectionReason,
        transaction.fromPublicKey,
        transaction.signature,
        transaction.timestamp,
        payloadHash(transaction),
      ],
    );
  }

  private async lockWallets(client: PoolClient, userIds: string[]) {
    const uniqueOrderedUserIds = [...new Set(userIds)].sort();
    for (const userId of uniqueOrderedUserIds) {
      await client.query(
        `SELECT user_id FROM wallets WHERE user_id = $1 FOR UPDATE`,
        [userId],
      );
    }
  }

  private async getWalletForUpdate(client: PoolClient, userId: string) {
    const result = await client.query(
      `SELECT user_id, online_balance, offline_balance FROM wallets WHERE user_id = $1 FOR UPDATE`,
      [userId],
    );
    if (result.rowCount === 0) {
      return null;
    }
    return {
      userId: String(result.rows[0].user_id),
      onlineBalance: Number(result.rows[0].online_balance),
      offlineBalance: Number(result.rows[0].offline_balance),
    };
  }
}
