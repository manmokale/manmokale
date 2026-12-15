-- Terms and conditions: the version each user last accepted (0 = never).
ALTER TABLE users
  ADD COLUMN IF NOT EXISTS terms_version int NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS terms_accepted_at timestamptz;
