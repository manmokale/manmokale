-- Video calls: people choose whether they take them and set a separate
-- per-minute rate. Calls remember whether they were video.
ALTER TABLE users ADD COLUMN IF NOT EXISTS video_calls boolean NOT NULL DEFAULT false;
ALTER TABLE users ADD COLUMN IF NOT EXISTS video_rate_per_minute bigint NOT NULL DEFAULT 0
    CHECK (video_rate_per_minute >= 0);
ALTER TABLE calls ADD COLUMN IF NOT EXISTS video boolean NOT NULL DEFAULT false;
