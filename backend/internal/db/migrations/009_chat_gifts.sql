-- Gifts sent in a friend chat: not tied to a call, and credited to the
-- receiver at once. The chat keeps a message showing the gift.
ALTER TABLE gifts ALTER COLUMN call_id DROP NOT NULL;
ALTER TABLE messages ADD COLUMN IF NOT EXISTS gift jsonb;
