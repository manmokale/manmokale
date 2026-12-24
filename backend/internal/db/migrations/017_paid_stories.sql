-- Paid stories: a story can have a price (0 = free). Viewers see a blurred
-- preview and pay once to open it; the poster gets it minus the cut, at once.
ALTER TABLE stories ADD COLUMN IF NOT EXISTS price   bigint NOT NULL DEFAULT 0;
ALTER TABLE stories ADD COLUMN IF NOT EXISTS preview text   NOT NULL DEFAULT '';

-- One row per viewer who paid for one story (the receipt: paying twice charges once).
CREATE TABLE IF NOT EXISTS story_unlocks (
    story_id   uuid        NOT NULL REFERENCES stories(id) ON DELETE CASCADE,
    user_id    uuid        NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    price      bigint      NOT NULL CHECK (price > 0),
    cut_bps    bigint      NOT NULL,
    net        bigint      NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (story_id, user_id)
);

ALTER TABLE ledger_entries DROP CONSTRAINT IF EXISTS ledger_entries_kind_check;
ALTER TABLE ledger_entries ADD CONSTRAINT ledger_entries_kind_check CHECK (kind IN
    ('topup','call_charge','call_earning','payout','payout_reversal','refund','adjustment',
     'gift_sent','gift_earning','talk_charge','talk_earning','media_purchase','media_earning',
     'story_purchase','story_earning'));
