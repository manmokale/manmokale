-- Rooms: who can join. open: anyone; approval: people ask, and a host or
-- co-host approves them. An approved person gets a room_members row (not
-- present until they join), so approval is remembered for the room.
ALTER TABLE rooms ADD COLUMN IF NOT EXISTS access text NOT NULL DEFAULT 'open';
ALTER TABLE rooms DROP CONSTRAINT IF EXISTS rooms_access_check;
ALTER TABLE rooms ADD CONSTRAINT rooms_access_check CHECK (access IN ('open','approval'));

-- Waiting to be let in.
CREATE TABLE IF NOT EXISTS room_requests (
    room_id      uuid        NOT NULL REFERENCES rooms(id) ON DELETE CASCADE,
    user_id      uuid        NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    requested_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (room_id, user_id)
);
