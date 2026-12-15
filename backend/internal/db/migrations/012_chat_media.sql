-- Photos, videos and voice notes in friend chats. The file is in the object
-- store; the message keeps its key and details. A media message may have no
-- text, so the body may be empty when media is set.
ALTER TABLE messages ADD COLUMN IF NOT EXISTS media jsonb;
ALTER TABLE messages DROP CONSTRAINT IF EXISTS messages_body_check;
ALTER TABLE messages ADD CONSTRAINT messages_body_check
  CHECK (length(body) <= 2000 AND (length(body) >= 1 OR media IS NOT NULL));
