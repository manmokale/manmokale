-- New accounts start with a public profile (listed under "Talk to someone",
-- callable by anyone at their rate, free by default); they can switch it off
-- to keep their profile private. Existing accounts keep their choice.
-- Only finished profiles are listed (the People queries need a display name).
ALTER TABLE users ALTER COLUMN public_profile SET DEFAULT true;
