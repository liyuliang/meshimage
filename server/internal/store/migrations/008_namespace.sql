-- 008_namespace.sql: Per-user namespace isolation for physical objects and locations.
-- Keeps historical global rows under namespace = '' and folder = 'originals'.

ALTER TABLE objects ADD COLUMN IF NOT EXISTS namespace VARCHAR(64) NOT NULL DEFAULT '';
ALTER TABLE objects ADD COLUMN IF NOT EXISTS folder VARCHAR(16) NOT NULL DEFAULT 'originals';
ALTER TABLE object_locations ADD COLUMN IF NOT EXISTS namespace VARCHAR(64) NOT NULL DEFAULT '';
ALTER TABLE object_variants ADD COLUMN IF NOT EXISTS namespace VARCHAR(64) NOT NULL DEFAULT '';

DO $$
DECLARE
    pk_cols text;
BEGIN
    SELECT string_agg(kcu.column_name, ',' ORDER BY kcu.ordinal_position)
      INTO pk_cols
      FROM information_schema.table_constraints tc
      JOIN information_schema.key_column_usage kcu
        ON tc.constraint_name = kcu.constraint_name
       AND tc.table_schema = kcu.table_schema
       AND tc.table_name = kcu.table_name
     WHERE tc.table_schema = current_schema()
       AND tc.table_name = 'objects'
       AND tc.constraint_type = 'PRIMARY KEY';
    IF pk_cols IS DISTINCT FROM 'namespace,hash' THEN
        ALTER TABLE object_locations DROP CONSTRAINT IF EXISTS object_locations_object_hash_fkey;
        ALTER TABLE object_variants DROP CONSTRAINT IF EXISTS object_variants_variant_hash_fkey;
        ALTER TABLE object_variants DROP CONSTRAINT IF EXISTS object_variants_parent_hash_fkey;
        ALTER TABLE objects DROP CONSTRAINT IF EXISTS objects_pkey;
        ALTER TABLE objects ADD PRIMARY KEY (namespace, hash);
    END IF;
END $$;

DO $$
DECLARE
    pk_cols text;
BEGIN
    SELECT string_agg(kcu.column_name, ',' ORDER BY kcu.ordinal_position)
      INTO pk_cols
      FROM information_schema.table_constraints tc
      JOIN information_schema.key_column_usage kcu
        ON tc.constraint_name = kcu.constraint_name
       AND tc.table_schema = kcu.table_schema
       AND tc.table_name = kcu.table_name
     WHERE tc.table_schema = current_schema()
       AND tc.table_name = 'object_locations'
       AND tc.constraint_type = 'PRIMARY KEY';
    IF pk_cols IS DISTINCT FROM 'namespace,object_hash,node_id' THEN
        ALTER TABLE object_locations DROP CONSTRAINT IF EXISTS object_locations_pkey;
        ALTER TABLE object_locations ADD PRIMARY KEY (namespace, object_hash, node_id);
    END IF;
END $$;

DO $$
DECLARE
    pk_cols text;
BEGIN
    SELECT string_agg(kcu.column_name, ',' ORDER BY kcu.ordinal_position)
      INTO pk_cols
      FROM information_schema.table_constraints tc
      JOIN information_schema.key_column_usage kcu
        ON tc.constraint_name = kcu.constraint_name
       AND tc.table_schema = kcu.table_schema
       AND tc.table_name = kcu.table_name
     WHERE tc.table_schema = current_schema()
       AND tc.table_name = 'object_variants'
       AND tc.constraint_type = 'PRIMARY KEY';
    IF pk_cols IS DISTINCT FROM 'namespace,variant_hash' THEN
        ALTER TABLE object_variants DROP CONSTRAINT IF EXISTS object_variants_pkey;
        ALTER TABLE object_variants ADD PRIMARY KEY (namespace, variant_hash);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
         WHERE conname = 'object_locations_namespace_object_hash_fkey'
           AND conrelid = 'object_locations'::regclass
    ) THEN
        ALTER TABLE object_locations
            ADD CONSTRAINT object_locations_namespace_object_hash_fkey
            FOREIGN KEY (namespace, object_hash) REFERENCES objects(namespace, hash);
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
         WHERE conname = 'object_variants_namespace_variant_hash_fkey'
           AND conrelid = 'object_variants'::regclass
    ) THEN
        ALTER TABLE object_variants
            ADD CONSTRAINT object_variants_namespace_variant_hash_fkey
            FOREIGN KEY (namespace, variant_hash) REFERENCES objects(namespace, hash);
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
         WHERE conname = 'object_variants_namespace_parent_hash_fkey'
           AND conrelid = 'object_variants'::regclass
    ) THEN
        ALTER TABLE object_variants
            ADD CONSTRAINT object_variants_namespace_parent_hash_fkey
            FOREIGN KEY (namespace, parent_hash) REFERENCES objects(namespace, hash);
    END IF;
END $$;
