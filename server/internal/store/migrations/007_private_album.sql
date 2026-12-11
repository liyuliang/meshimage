-- 007_private_album.sql: Add per-user private album PIN hash and per-asset privacy flag.

ALTER TABLE users ADD COLUMN IF NOT EXISTS private_pin_hash TEXT NOT NULL DEFAULT '';
ALTER TABLE media_assets ADD COLUMN IF NOT EXISTS is_private BOOLEAN NOT NULL DEFAULT FALSE;
