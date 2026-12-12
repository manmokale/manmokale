-- Keep only what matching, safety and (future) money need.

CREATE TABLE users (
    id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    phone               text NOT NULL UNIQUE,             -- E.164, login identity
    display_name        text NOT NULL DEFAULT '',
    gender              text CHECK (gender IN ('male','female','other')),
    birth_year          int,
    ui_language         text NOT NULL DEFAULT 'en',
    -- coarse location (rounded), used only for distance matching
    lat                 double precision,
    lng                 double precision,
    location_updated_at timestamptz,
    status              text NOT NULL DEFAULT 'active' CHECK (status IN ('active','suspended','banned')),
    created_at          timestamptz NOT NULL DEFAULT now(),
    updated_at          timestamptz NOT NULL DEFAULT now()
);

-- Languages a user can talk in. position 0 = preferred.
CREATE TABLE user_languages (
    user_id   uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    lang_code text NOT NULL,
    position  int  NOT NULL DEFAULT 0,
    PRIMARY KEY (user_id, lang_code)
);
CREATE INDEX user_languages_lang_idx ON user_languages(lang_code);

-- One row per matched pair. Timestamps are server-side: they are the source of truth for billing.
CREATE TABLE calls (
    id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    caller_id        uuid NOT NULL REFERENCES users(id),
    callee_id        uuid NOT NULL REFERENCES users(id),
    language         text,
    status           text NOT NULL DEFAULT 'matched' CHECK (status IN ('matched','active','ended','failed')),
    matched_at       timestamptz NOT NULL DEFAULT now(),
    started_at       timestamptz,
    ended_at         timestamptz,
    duration_seconds int NOT NULL DEFAULT 0,
    end_reason       text,
    ended_by         uuid
);
CREATE INDEX calls_caller_idx ON calls(caller_id, matched_at DESC);
CREATE INDEX calls_callee_idx ON calls(callee_id, matched_at DESC);

-- Running totals, updated in the same transaction that ends a call.
CREATE TABLE user_talk_stats (
    user_id              uuid PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    total_seconds        bigint NOT NULL DEFAULT 0,
    calls_count          int    NOT NULL DEFAULT 0,
    long_calls_count     int    NOT NULL DEFAULT 0,
    longest_call_seconds int    NOT NULL DEFAULT 0,
    earner_eligible_at   timestamptz,          -- set once the earning thresholds are first crossed
    updated_at           timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE blocks (
    blocker_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    blocked_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (blocker_id, blocked_id)
);
CREATE INDEX blocks_blocked_idx ON blocks(blocked_id);

CREATE TABLE reports (
    id          bigserial PRIMARY KEY,
    reporter_id uuid NOT NULL REFERENCES users(id),
    reported_id uuid NOT NULL REFERENCES users(id),
    call_id     uuid REFERENCES calls(id),
    reason      text NOT NULL,
    details     text NOT NULL DEFAULT '',
    status      text NOT NULL DEFAULT 'open' CHECK (status IN ('open','reviewed','actioned','dismissed')),
    created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX reports_reported_idx ON reports(reported_id, created_at DESC);

-- ---------------------------------------------------------------- money (future)
-- Amounts are integer minor units (paise). The ledger is append-only; wallets.balance is a cache
-- of SUM(ledger_entries.amount) kept in step inside the same transaction.

CREATE TABLE wallets (
    user_id    uuid PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    balance    bigint NOT NULL DEFAULT 0,
    currency   text   NOT NULL DEFAULT 'INR',
    updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE ledger_entries (
    id              bigserial PRIMARY KEY,
    user_id         uuid   NOT NULL REFERENCES users(id),
    call_id         uuid   REFERENCES calls(id),
    kind            text   NOT NULL CHECK (kind IN ('topup','call_charge','call_earning','payout','refund','adjustment')),
    amount          bigint NOT NULL,             -- +credit / -debit
    balance_after   bigint NOT NULL,
    idempotency_key text   NOT NULL UNIQUE,
    metadata        jsonb  NOT NULL DEFAULT '{}',
    created_at      timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ledger_user_idx ON ledger_entries(user_id, created_at DESC);

CREATE TABLE payouts (
    id           bigserial PRIMARY KEY,
    user_id      uuid   NOT NULL REFERENCES users(id),
    amount       bigint NOT NULL CHECK (amount > 0),
    status       text   NOT NULL DEFAULT 'requested' CHECK (status IN ('requested','processing','paid','failed','cancelled')),
    method       text   NOT NULL DEFAULT 'upi',
    reference    text,
    requested_at timestamptz NOT NULL DEFAULT now(),
    processed_at timestamptz
);
CREATE INDEX payouts_user_idx ON payouts(user_id, requested_at DESC);
