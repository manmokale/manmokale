-- Paid talk: people set a per-minute rate; whoever calls them directly (from
-- their public profile or as a friend) pays it, minute by minute.

ALTER TABLE users ADD COLUMN IF NOT EXISTS rate_per_minute bigint NOT NULL DEFAULT 0 CHECK (rate_per_minute >= 0);
ALTER TABLE users ADD COLUMN IF NOT EXISTS public_profile boolean NOT NULL DEFAULT false;
ALTER TABLE users ADD COLUMN IF NOT EXISTS bio text NOT NULL DEFAULT '';
CREATE INDEX IF NOT EXISTS users_public_idx ON users(public_profile) WHERE public_profile;

-- The rate a call was made at and who pays it (NULL = free call).
ALTER TABLE calls ADD COLUMN IF NOT EXISTS rate_per_minute bigint NOT NULL DEFAULT 0;
ALTER TABLE calls ADD COLUMN IF NOT EXISTS payer_id uuid REFERENCES users(id);

ALTER TABLE ledger_entries DROP CONSTRAINT IF EXISTS ledger_entries_kind_check;
ALTER TABLE ledger_entries ADD CONSTRAINT ledger_entries_kind_check CHECK (kind IN
    ('topup','call_charge','call_earning','payout','refund','adjustment','gift_sent','gift_earning',
     'talk_charge','talk_earning'));
