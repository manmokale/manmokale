-- Gifts sent in a room remember the room, for its total and its list of
-- gifters.
ALTER TABLE gifts ADD COLUMN IF NOT EXISTS room_id uuid REFERENCES rooms(id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS gifts_room_idx ON gifts (room_id) WHERE room_id IS NOT NULL;
