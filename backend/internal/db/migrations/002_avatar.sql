-- Profile picture: object key in the storage bucket (NULL = none).
ALTER TABLE users ADD COLUMN IF NOT EXISTS avatar_key TEXT;
