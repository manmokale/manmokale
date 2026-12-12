-- Wallet top-ups through a payment gateway, and paid gifts sent during calls.

ALTER TABLE ledger_entries DROP CONSTRAINT IF EXISTS ledger_entries_kind_check;
ALTER TABLE ledger_entries ADD CONSTRAINT ledger_entries_kind_check CHECK (kind IN
    ('topup','call_charge','call_earning','payout','refund','adjustment','gift_sent','gift_earning'));

-- One row per "add money" attempt. The gateway's order/payment ids are kept so
-- a webhook and the app's own confirmation can both land without double credit
-- (the ledger idempotency key is topup:<order id>).
CREATE TABLE IF NOT EXISTS payment_orders (
    id           uuid PRIMARY KEY,
    user_id      uuid   NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    amount       bigint NOT NULL CHECK (amount > 0),
    currency     text   NOT NULL,
    provider     text   NOT NULL,
    provider_ref text   NOT NULL UNIQUE,         -- gateway order id
    payment_id   text,                           -- gateway payment id once paid
    status       text   NOT NULL DEFAULT 'created' CHECK (status IN ('created','paid','failed')),
    created_at   timestamptz NOT NULL DEFAULT now(),
    paid_at      timestamptz
);
CREATE INDEX IF NOT EXISTS payment_orders_user_idx ON payment_orders(user_id, created_at DESC);

-- A gift is paid by the sender when sent (gift_sent) and credited to the
-- receiver, minus the platform cut, when the call ends (gift_earning).
CREATE TABLE IF NOT EXISTS gifts (
    id         uuid PRIMARY KEY,
    call_id    uuid   NOT NULL REFERENCES calls(id),
    from_user  uuid   NOT NULL REFERENCES users(id),
    to_user    uuid   NOT NULL REFERENCES users(id),
    gift_id    text   NOT NULL,
    emoji      text   NOT NULL,
    price      bigint NOT NULL CHECK (price > 0),
    cut_bps    int    NOT NULL,                  -- platform cut at the time it was sent
    status     text   NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','settled')),
    net        bigint,                           -- what the receiver got
    created_at timestamptz NOT NULL DEFAULT now(),
    settled_at timestamptz
);
CREATE INDEX IF NOT EXISTS gifts_pending_idx ON gifts(call_id) WHERE status = 'pending';
