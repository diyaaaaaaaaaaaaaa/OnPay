import { pool } from '../db/pool';
import { AppError } from '../utils/app-error';

export type CreateUserInput = {
  name: string;
  phone: string;
  passwordHash: string;
};

export type UserRow = {
  id: string;
  name: string;
  phone: string;
  passwordHash: string;
  publicKey: string | null;
};

type PublicUserRow = Omit<UserRow, 'passwordHash'>;

const mapUserRow = (row: Record<string, unknown>): UserRow => ({
  id: String(row.id),
  name: String(row.name),
  phone: String(row.phone),
  passwordHash: String(row.password_hash),
  publicKey: row.public_key ? String(row.public_key) : null,
});

const mapPublicUserRow = (row: Record<string, unknown>): PublicUserRow => ({
  id: String(row.id),
  name: String(row.name),
  phone: String(row.phone),
  publicKey: row.public_key ? String(row.public_key) : null,
});

export class UserRepository {
  async findByPhone(phone: string): Promise<UserRow | null> {
    const result = await pool.query(
      `
        SELECT id, name, phone, password_hash, public_key
        FROM users
        WHERE phone = $1
      `,
      [phone],
    );

    if (result.rowCount === 0) {
      return null;
    }

    return mapUserRow(result.rows[0]);
  }

  async findById(id: string): Promise<PublicUserRow | null> {
    const result = await pool.query(
      `
        SELECT id, name, phone, public_key
        FROM users
        WHERE id = $1
      `,
      [id],
    );

    if (result.rowCount === 0) {
      return null;
    }

    return mapPublicUserRow(result.rows[0]);
  }

  async updatePublicKey(params: { userId: string; publicKey: string }) {
    const result = await pool.query(
      `
        WITH updated AS (
          UPDATE users
          SET public_key = $2
          WHERE id = $1
          RETURNING id, name, phone, public_key
        ), kept AS (
          INSERT INTO user_keys (user_id, public_key)
          SELECT id, public_key FROM updated
          ON CONFLICT DO NOTHING
        )
        SELECT id, name, phone, public_key FROM updated
      `,
      [params.userId, params.publicKey],
    );

    if (result.rowCount === 0) {
      throw new AppError(404, 'NOT_FOUND', 'User not found');
    }

    return mapPublicUserRow(result.rows[0]);
  }

  async createWithWallet(input: CreateUserInput) {
    const client = await pool.connect();

    try {
      await client.query('BEGIN');

      const userResult = await client.query(
        `
          INSERT INTO users (name, phone, password_hash)
          VALUES ($1, $2, $3)
          RETURNING id, name, phone, public_key
        `,
        [input.name, input.phone, input.passwordHash],
      );

      const user = mapPublicUserRow(userResult.rows[0]);

      await client.query(
        `
          INSERT INTO wallets (user_id)
          VALUES ($1)
        `,
        [user.id],
      );

      await client.query('COMMIT');

      return user;
    } catch (error) {
      await client.query('ROLLBACK');
      // Two registrations at once: both passed the check, and the second one lands here.
      if ((error as { constraint?: string }).constraint === 'users_phone_key') {
        throw new AppError(409, 'PHONE_TAKEN', 'An account with this phone already exists');
      }
      throw error;
    } finally {
      client.release();
    }
  }
}
