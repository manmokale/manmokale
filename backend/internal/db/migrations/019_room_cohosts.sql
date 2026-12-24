-- Rooms: the host can make others co-hosts. They run the room with the host
-- (invite speakers, move or remove people), and the room stays live while
-- any host or co-host is in it. Rooms now carry video too (no schema change).
ALTER TABLE room_members DROP CONSTRAINT IF EXISTS room_members_role_check;
ALTER TABLE room_members ADD CONSTRAINT room_members_role_check
    CHECK (role IN ('host','cohost','speaker','listener'));
