-- Friends (made during a call, both must agree) and text chat between friends.
-- A pair is stored once with user_a < user_b.

CREATE TABLE IF NOT EXISTS friendships (
    user_a       uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    user_b       uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    status       text NOT NULL CHECK (status IN ('pending','accepted')),
    requested_by uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    created_at   timestamptz NOT NULL DEFAULT now(),
    accepted_at  timestamptz,
    PRIMARY KEY (user_a, user_b),
    CHECK (user_a < user_b)
);
CREATE INDEX IF NOT EXISTS friendships_b_idx ON friendships(user_b);

CREATE TABLE IF NOT EXISTS messages (
    id         bigserial PRIMARY KEY,
    user_a     uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    user_b     uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    sender     uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    body       text NOT NULL CHECK (length(body) BETWEEN 1 AND 2000),
    created_at timestamptz NOT NULL DEFAULT now(),
    read_at    timestamptz,
    CHECK (user_a < user_b)
);
CREATE INDEX IF NOT EXISTS messages_pair_idx ON messages(user_a, user_b, id DESC);
CREATE INDEX IF NOT EXISTS messages_unread_idx ON messages(user_a, user_b) WHERE read_at IS NULL;
