-- Safe to run repeatedly: the runner re-runs every file.

-- The app's ID for an online payment, so a retry cannot pay twice. NULL for offline
-- payments, older rows and requests sent without one.
ALTER TABLE transactions ADD COLUMN IF NOT EXISTS request_id UUID;

CREATE UNIQUE INDEX IF NOT EXISTS idx_transactions_sender_request
  ON transactions(from_user_id, request_id)
  WHERE request_id IS NOT NULL;
