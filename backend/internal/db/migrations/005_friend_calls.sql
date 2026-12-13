-- Friends can call someone directly while they have this switched on.
ALTER TABLE users ADD COLUMN IF NOT EXISTS friend_calls boolean NOT NULL DEFAULT false;
