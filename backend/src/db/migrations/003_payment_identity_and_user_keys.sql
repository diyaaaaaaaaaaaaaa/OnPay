-- Safe to run repeatedly: the runner re-runs every file.

-- An offline payment is identified by its id and a SHA-256 of the signed string, so reusing
-- an id for a different payment cannot hide the real one. Online transfers have no signed
-- string and keep ''. No backfill is needed: offline sync never confirmed a signed payment
-- before this migration.
ALTER TABLE transactions ADD COLUMN IF NOT EXISTS payload_hash TEXT NOT NULL DEFAULT '';

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid = 'transactions'::regclass AND contype = 'p' AND cardinality(conkey) = 2
  ) THEN
    ALTER TABLE transactions DROP CONSTRAINT transactions_pkey;
    ALTER TABLE transactions ADD CONSTRAINT transactions_pkey PRIMARY KEY (id, payload_hash);
  END IF;
END $$;

-- Every key a user has registered, so changing keys does not invalidate earlier payments.
CREATE TABLE IF NOT EXISTS user_keys (
  user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  public_key TEXT NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  PRIMARY KEY (user_id, public_key)
);

INSERT INTO user_keys (user_id, public_key)
SELECT id, public_key FROM users WHERE public_key IS NOT NULL
ON CONFLICT DO NOTHING;
