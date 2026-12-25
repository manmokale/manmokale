-- Deleting an account (admin app): the person's details and content are
-- erased, and the row stays as status 'deleted' so calls, gifts and money
-- records that point at it still add up.
ALTER TABLE users DROP CONSTRAINT IF EXISTS users_status_check;
ALTER TABLE users ADD CONSTRAINT users_status_check
  CHECK (status IN ('active','suspended','banned','deleted'));
ALTER TABLE users ADD COLUMN IF NOT EXISTS deleted_at timestamptz;
