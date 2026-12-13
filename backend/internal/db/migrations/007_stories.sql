-- Stories: photos people post to their profile, gone after a day. Seen by
-- whoever can open the profile (anyone if it is public, friends always).

CREATE TABLE IF NOT EXISTS stories (
    id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id    uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    image_key  text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    expires_at timestamptz NOT NULL
);
CREATE INDEX IF NOT EXISTS stories_user_idx ON stories(user_id, created_at);
CREATE INDEX IF NOT EXISTS stories_expires_idx ON stories(expires_at);

-- Who saw which story: the "unseen" ring for viewers, the view count for the owner.
CREATE TABLE IF NOT EXISTS story_views (
    story_id  uuid NOT NULL REFERENCES stories(id) ON DELETE CASCADE,
    viewer_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    viewed_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (story_id, viewer_id)
);
