import { pool } from '../db/pool';
import { WalletBalances } from '../models/types';
import { AppError } from '../utils/app-error';

const mapWalletRow = (row: Record<string, unknown>): WalletBalances => ({
  userId: String(row.user_id),
  onlineBalance: Number(row.online_balance),
  offlineBalance: Number(row.offline_balance),
});

export class WalletRepository {
  async findByUserId(userId: string): Promise<WalletBalances | null> {
    const result = await pool.query(
      `
        SELECT user_id, online_balance, offline_balance
        FROM wallets
        WHERE user_id = $1
      `,
      [userId],
    );

    if (result.rowCount === 0) {
      return null;
    }

    return mapWalletRow(result.rows[0]);
  }

  /** One statement, so the check and both balance changes happen together. */
  async convertToOffline(userId: string, amount: number): Promise<WalletBalances> {
    const result = await pool.query(
      `
        UPDATE wallets
        SET online_balance = online_balance - $2,
            offline_balance = offline_balance + $2,
            updated_at = NOW()
        WHERE user_id = $1 AND online_balance >= $2
        RETURNING user_id, online_balance, offline_balance
      `,
      [userId, amount],
    );

    if (result.rowCount === 0) {
      throw new AppError(400, 'INSUFFICIENT_BALANCE', 'Insufficient online balance');
    }

    return mapWalletRow(result.rows[0]);
  }
}
