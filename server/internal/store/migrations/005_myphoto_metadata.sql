-- 005_myphoto_metadata.sql: MyPhoto application-layer metadata (format, location/GPS, smart album group).
-- Strictly decoupled from MeshImage base storage tables (nodes, objects, object_locations).
ALTER TABLE media_assets ADD COLUMN IF NOT EXISTS format VARCHAR(32) NOT NULL DEFAULT '';
ALTER TABLE media_assets ADD COLUMN IF NOT EXISTS location VARCHAR(255) NOT NULL DEFAULT '';
ALTER TABLE media_assets ADD COLUMN IF NOT EXISTS latitude DOUBLE PRECISION;
ALTER TABLE media_assets ADD COLUMN IF NOT EXISTS longitude DOUBLE PRECISION;
ALTER TABLE media_assets ADD COLUMN IF NOT EXISTS album_group VARCHAR(32) NOT NULL DEFAULT 'camera';
