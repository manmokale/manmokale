-- Topics: what a person likes to talk about (ids from config, at most
-- topics.max), used to suggest people who share them.
ALTER TABLE users ADD COLUMN IF NOT EXISTS topics text[] NOT NULL DEFAULT '{}';
CREATE INDEX IF NOT EXISTS users_topics_idx ON users USING gin (topics);
