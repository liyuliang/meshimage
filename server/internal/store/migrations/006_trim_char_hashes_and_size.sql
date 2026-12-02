-- 006_trim_char_hashes_and_size.sql: Convert CHAR(64) hash columns in media_assets to VARCHAR(64)
-- so PostgreSQL does not right-pad empty hashes with 64 spaces, clean existing padded values,
-- and persist size_bytes directly on media_assets.

ALTER TABLE media_assets
    ALTER COLUMN primary_object_hash TYPE VARCHAR(64) USING BTRIM(primary_object_hash),
    ALTER COLUMN paired_video_hash TYPE VARCHAR(64) USING NULLIF(BTRIM(paired_video_hash), ''),
    ALTER COLUMN thumb_sm_hash TYPE VARCHAR(64) USING NULLIF(BTRIM(thumb_sm_hash), ''),
    ALTER COLUMN thumb_md_hash TYPE VARCHAR(64) USING NULLIF(BTRIM(thumb_md_hash), '');

ALTER TABLE media_assets
    ADD COLUMN IF NOT EXISTS size_bytes BIGINT NOT NULL DEFAULT 0;

UPDATE media_assets
SET paired_video_path = ''
WHERE (paired_video_hash IS NULL OR paired_video_hash = '')
  AND COALESCE(paired_video_path, '') <> '';

UPDATE media_assets m
SET size_bytes = o.size_bytes
FROM objects o
WHERE m.size_bytes = 0
  AND o.size_bytes > 0
  AND BTRIM(o.hash) = m.primary_object_hash;
