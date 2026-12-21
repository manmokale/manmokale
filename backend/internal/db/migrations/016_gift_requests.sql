-- A chat message can ask the friend for a gift: which gift and its price,
-- and whether it is pending, sent (the friend paid; the asker got it),
-- declined or cancelled. Paying credits the asker like any chat gift.
ALTER TABLE messages ADD COLUMN IF NOT EXISTS gift_request jsonb;

-- Pending requests per asker and chat are capped: found by this index.
CREATE INDEX IF NOT EXISTS messages_gift_requests_pending_idx
    ON messages (user_a, user_b, sender)
    WHERE gift_request->>'status' = 'pending';
