-- Rooms: anyone hosts a live audio room; others join to listen. The host
-- lets listeners speak. Entry is free, a one-time fee, or a per-minute fee
-- (charged as each minute starts); the host earns it minus the cut. The
-- audio itself goes through LiveKit; this is who is in which room and why.
CREATE TABLE IF NOT EXISTS rooms (
    id         uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
    host_id    uuid        NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    title      text        NOT NULL,
    fee_kind   text        NOT NULL DEFAULT 'free' CHECK (fee_kind IN ('free','once','minute')),
    fee        bigint      NOT NULL DEFAULT 0 CHECK (fee >= 0),
    status     text        NOT NULL DEFAULT 'live' CHECK (status IN ('live','ended')),
    created_at timestamptz NOT NULL DEFAULT now(),
    ended_at   timestamptz,
    CHECK ((fee_kind = 'free') = (fee = 0))
);
-- One live room per host.
CREATE UNIQUE INDEX IF NOT EXISTS rooms_one_live_per_host ON rooms (host_id) WHERE status = 'live';
CREATE INDEX IF NOT EXISTS rooms_live_idx ON rooms (created_at) WHERE status = 'live';

-- Everyone who has joined a room. present: in the room now (LiveKit says
-- so, or they asked to join moments ago and are still connecting).
CREATE TABLE IF NOT EXISTS room_members (
    room_id     uuid        NOT NULL REFERENCES rooms(id) ON DELETE CASCADE,
    user_id     uuid        NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    role        text        NOT NULL DEFAULT 'listener' CHECK (role IN ('host','speaker','listener')),
    hand_raised boolean     NOT NULL DEFAULT false,
    banned      boolean     NOT NULL DEFAULT false,
    present     boolean     NOT NULL DEFAULT true,
    joined_at   timestamptz NOT NULL DEFAULT now(),  -- last time they asked to join
    seen_at     timestamptz,                         -- last time LiveKit had them in the room
    paid_once   boolean     NOT NULL DEFAULT false,  -- a one-time fee is paid
    minutes     int         NOT NULL DEFAULT 0,      -- per-minute fee: minutes paid
    paid_until  timestamptz,                         -- per-minute fee: paid up to here
    PRIMARY KEY (room_id, user_id)
);
CREATE INDEX IF NOT EXISTS room_members_present_idx ON room_members (room_id) WHERE present;

ALTER TABLE ledger_entries DROP CONSTRAINT IF EXISTS ledger_entries_kind_check;
ALTER TABLE ledger_entries ADD CONSTRAINT ledger_entries_kind_check CHECK (kind IN
    ('topup','call_charge','call_earning','payout','payout_reversal','refund','adjustment',
     'gift_sent','gift_earning','talk_charge','talk_earning','media_purchase','media_earning',
     'story_purchase','story_earning','room_fee','room_earning'));
