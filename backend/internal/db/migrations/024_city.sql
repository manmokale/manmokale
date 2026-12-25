-- The city on a profile: a GeoNames id from the built-in places list
-- (internal/places); its state and country follow from it.
ALTER TABLE users ADD COLUMN IF NOT EXISTS city_id integer;
