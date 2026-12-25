-- Admins: accounts that may use the admin app (preetoo.com/admin). Set by
-- hand: UPDATE users SET is_admin = true WHERE phone = '+91...';
ALTER TABLE users ADD COLUMN IF NOT EXISTS is_admin boolean NOT NULL DEFAULT false;
CREATE INDEX IF NOT EXISTS users_created_idx ON users (created_at DESC);
CREATE INDEX IF NOT EXISTS reports_status_idx ON reports (status, created_at DESC);
