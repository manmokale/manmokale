-- Paid media: chat photos, videos and voice notes with a price (in the
-- message's media). Each row is one friend having paid to open one; the
-- sender was credited the net at once.
CREATE TABLE IF NOT EXISTS media_unlocks (
    message_id bigint      NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
    user_id    uuid        NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    price      bigint      NOT NULL CHECK (price > 0),
    cut_bps    bigint      NOT NULL,
    net        bigint      NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (message_id, user_id)
);

ALTER TABLE ledger_entries DROP CONSTRAINT IF EXISTS ledger_entries_kind_check;
ALTER TABLE ledger_entries ADD CONSTRAINT ledger_entries_kind_check CHECK (kind IN
    ('topup','call_charge','call_earning','payout','refund','adjustment','gift_sent','gift_earning',
     'talk_charge','talk_earning','media_purchase','media_earning'));
