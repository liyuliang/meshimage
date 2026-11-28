-- MeshImage Core Schema (Storage Plane + Application Plane)

-- 1. 云对象存储密钥凭据表（S3 / OSS Secret 加密隔离存放）
CREATE TABLE IF NOT EXISTS storage_credentials (
    id                      BIGSERIAL PRIMARY KEY,
    name                    VARCHAR(128) UNIQUE NOT NULL,
    provider                VARCHAR(32) NOT NULL,         -- 'ALIYUN_OSS' | 'AWS_S3' | 'TENCENT_COS' | 'VOLC_TOS'
    endpoint                VARCHAR(255) NOT NULL,
    region                  VARCHAR(64) NOT NULL,
    bucket                  VARCHAR(128) NOT NULL,
    access_key_id           VARCHAR(255) NOT NULL,
    secret_access_key_enc   TEXT NOT NULL,                -- AES-256-GCM 密文
    sts_role_arn            VARCHAR(255),
    key_version             INT NOT NULL DEFAULT 1,
    is_active               BOOLEAN NOT NULL DEFAULT TRUE,
    created_at              TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at              TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- 2. 存储与缓存节点表
CREATE TABLE IF NOT EXISTS nodes (
    id                  VARCHAR(64) PRIMARY KEY,
    name                VARCHAR(128) NOT NULL,
    role_mode           VARCHAR(24) NOT NULL DEFAULT 'HYBRID',     -- STORAGE_ONLY | CACHE_ONLY | HYBRID
    driver_type         VARCHAR(32) NOT NULL DEFAULT 'MESH_AGENT', -- MESH_AGENT, AWS_S3, ALIYUN_OSS
    credential_id       BIGINT REFERENCES storage_credentials(id),
    driver_config       JSONB NOT NULL DEFAULT '{}',
    region              VARCHAR(64) NOT NULL,
    zone                VARCHAR(64),
    endpoint            VARCHAR(255) NOT NULL,
    status              VARCHAR(32) NOT NULL,      -- JOINING, ACTIVE, EVALUATING, DRAINING, MIGRATING, DECOMMISSIONED, OFFLINE
    disk_type           VARCHAR(16) NOT NULL,      -- NVME, SSD, HDD, CLOUD_OBJECT
    total_bytes         BIGINT NOT NULL,
    cache_quota_bytes   BIGINT NOT NULL DEFAULT 0,
    max_usage_pct       SMALLINT,                  -- NULL 则继承全局默认 85%
    max_bw_mbps         INT NOT NULL,
    used_bytes          BIGINT NOT NULL DEFAULT 0,
    cache_used_bytes    BIGINT NOT NULL DEFAULT 0,
    free_bytes          BIGINT NOT NULL DEFAULT 0,
    current_bw_mbps     INT NOT NULL DEFAULT 0,
    io_wait_pct         FLOAT NOT NULL DEFAULT 0,
    weight_score        FLOAT NOT NULL DEFAULT 0,
    last_heartbeat      TIMESTAMPTZ,
    created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- 3. 物理对象表（内容寻址去重）
CREATE TABLE IF NOT EXISTS objects (
    hash                CHAR(64) PRIMARY KEY,      -- SHA-256
    size_bytes          BIGINT NOT NULL,
    mime_type           VARCHAR(64) NOT NULL,
    width               INT,
    height              INT,
    storage_tier        VARCHAR(32) NOT NULL DEFAULT 'STANDARD', -- HOT_SSD, STANDARD, IA, ARCHIVE, COLD_ARCHIVE, DEEP_ARCHIVE
    restore_status      VARCHAR(16) NOT NULL DEFAULT 'NONE',     -- NONE, RESTORING, RESTORED
    restore_expires     TIMESTAMPTZ,
    target_replicas     INT NOT NULL DEFAULT 2,
    ref_count           INT NOT NULL DEFAULT 1,
    last_accessed_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- 4. 图片衍生变体表（缩略图与原图关联）
CREATE TABLE IF NOT EXISTS object_variants (
    variant_hash        CHAR(64) PRIMARY KEY REFERENCES objects(hash),
    parent_hash         CHAR(64) NOT NULL REFERENCES objects(hash),
    variant_type        VARCHAR(32) NOT NULL,      -- 'thumb_sm' | 'thumb_md' | 'webp_preview'
    width               INT NOT NULL,
    height              INT NOT NULL,
    size_bytes          BIGINT NOT NULL,
    created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (parent_hash, variant_type)
);

-- 5. 对象-节点分布映射表
CREATE TABLE IF NOT EXISTS object_locations (
    object_hash         CHAR(64) REFERENCES objects(hash),
    node_id             VARCHAR(64) REFERENCES nodes(id),
    is_primary          BOOLEAN NOT NULL DEFAULT FALSE,
    state               VARCHAR(16) NOT NULL,      -- WRITING, HEALTHY, CORRUPTED, DELETING
    verified_at         TIMESTAMPTZ,
    PRIMARY KEY (object_hash, node_id)
);

-- 6. 节点下线评估与迁移任务表
CREATE TABLE IF NOT EXISTS decommission_jobs (
    id                  BIGSERIAL PRIMARY KEY,
    node_id             VARCHAR(64) REFERENCES nodes(id),
    status              VARCHAR(32) NOT NULL,      -- EVALUATING, BLOCKED, APPROVED, MIGRATING, COMPLETED, FAILED
    eval_report         JSONB NOT NULL,
    total_objects       BIGINT NOT NULL DEFAULT 0,
    migrated_objects    BIGINT NOT NULL DEFAULT 0,
    rate_limit_mbps     INT NOT NULL DEFAULT 50,
    created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    finished_at         TIMESTAMPTZ
);

-- 7. 全局系统策略配置表
CREATE TABLE IF NOT EXISTS system_configs (
    config_key          VARCHAR(128) PRIMARY KEY,
    config_value        TEXT NOT NULL,
    value_type          VARCHAR(16) NOT NULL,      -- 'int' | 'float' | 'bool' | 'string' | 'json'
    description         TEXT,
    updated_at          TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

INSERT INTO system_configs (config_key, config_value, value_type, description) VALUES
    ('node.max_disk_usage_pct', '85', 'int', '单节点硬盘最大使用率阈值(%)，超过后停止分配新写入'),
    ('node.min_free_bytes', '5368709120', 'int', '单节点最小强制预留空间(5GB)'),
    ('decommission.capacity_buffer_ratio', '1.10', 'float', '节点下线评估容量冗余缓冲系数'),
    ('decommission.default_rate_limit_mbps', '50', 'int', '节点下线数据迁移默认限速(Mbps)'),
    ('storage.chunk_threshold_bytes', '67108864', 'int', '大文件自动分块阈值(64MB)'),
    ('storage.default_replicas', '2', 'int', '默认副本数(单云OSS托管模式可设为1)')
ON CONFLICT (config_key) DO NOTHING;

-- 8. 应用层用户与群组表
CREATE TABLE IF NOT EXISTS users (
    id                  BIGSERIAL PRIMARY KEY,
    username            VARCHAR(64) UNIQUE NOT NULL,
    password_hash       VARCHAR(255) NOT NULL,
    quota_bytes         BIGINT NOT NULL DEFAULT 107374182400,
    used_bytes          BIGINT NOT NULL DEFAULT 0,
    created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS user_groups (
    id                  BIGSERIAL PRIMARY KEY,
    name                VARCHAR(128) NOT NULL,
    creator_id          BIGINT NOT NULL REFERENCES users(id),
    invite_code         VARCHAR(32) UNIQUE,
    created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS group_members (
    group_id            BIGINT NOT NULL REFERENCES user_groups(id),
    user_id             BIGINT NOT NULL REFERENCES users(id),
    role                VARCHAR(16) NOT NULL DEFAULT 'MEMBER', -- 'OWNER' | 'ADMIN' | 'MEMBER' | 'VIEWER'
    can_restore         BOOLEAN NOT NULL DEFAULT FALSE,
    joined_at           TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (group_id, user_id)
);

-- 9. 应用层媒体资产表（抽象内容类型、逻辑地址、Live Photo、截图、相似聚类）
CREATE TABLE IF NOT EXISTS media_assets (
    id                  BIGSERIAL PRIMARY KEY,
    owner_id            BIGINT NOT NULL REFERENCES users(id),
    device_id           VARCHAR(64),
    media_type          VARCHAR(24) NOT NULL,      -- 'photo' | 'live_photo' | 'animated' | 'video' | 'raw'
    asset_category      VARCHAR(24) NOT NULL DEFAULT 'camera', -- 'camera' | 'screenshot' | 'saved_image'
    mime_type           VARCHAR(64) NOT NULL,
    original_filename   VARCHAR(255) NOT NULL,
    is_animated         BOOLEAN NOT NULL DEFAULT FALSE,
    is_screenshot       BOOLEAN NOT NULL DEFAULT FALSE,
    primary_object_hash CHAR(64) NOT NULL,
    paired_video_hash   CHAR(64),
    thumb_sm_hash       CHAR(64),
    thumb_md_hash       CHAR(64),
    access_path         VARCHAR(255) NOT NULL,
    thumb_sm_path       VARCHAR(255) NOT NULL,
    thumb_md_path       VARCHAR(255) NOT NULL,
    paired_video_path   VARCHAR(255),
    width               INT,
    height              INT,
    duration_ms         INT,
    phash               BIGINT,
    exif_json           JSONB DEFAULT '{}',
    captured_at         TIMESTAMPTZ,
    uploaded_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    archive_after_at    TIMESTAMPTZ NOT NULL,
    is_deleted          BOOLEAN NOT NULL DEFAULT FALSE,
    deleted_at          TIMESTAMPTZ,
    purge_after_at      TIMESTAMPTZ
);

CREATE TABLE IF NOT EXISTS group_shared_assets (
    group_id            BIGINT NOT NULL REFERENCES user_groups(id),
    asset_id            BIGINT NOT NULL REFERENCES media_assets(id),
    shared_by           BIGINT NOT NULL REFERENCES users(id),
    shared_at           TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (group_id, asset_id)
);

-- 10. 应用层生命周期策略配置表
CREATE TABLE IF NOT EXISTS album_lifecycle_policies (
    id                  BIGSERIAL PRIMARY KEY,
    scope_type          VARCHAR(16) NOT NULL DEFAULT 'GLOBAL', -- 'GLOBAL' | 'USER' | 'GROUP'
    scope_id            BIGINT NOT NULL DEFAULT 0,
    asset_category      VARCHAR(24) NOT NULL DEFAULT 'ALL',    -- 'ALL' | 'camera' | 'screenshot' | 'saved_image'
    archive_after_days  INT NOT NULL DEFAULT 180,
    target_storage_tier VARCHAR(32) NOT NULL DEFAULT 'ARCHIVE',
    keep_thumbnails_hot BOOLEAN NOT NULL DEFAULT TRUE,
    enabled             BOOLEAN NOT NULL DEFAULT TRUE,
    updated_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (scope_type, scope_id, asset_category)
);

INSERT INTO album_lifecycle_policies (scope_type, scope_id, asset_category, archive_after_days, target_storage_tier) VALUES
    ('GLOBAL', 0, 'ALL', 180, 'ARCHIVE'),
    ('GLOBAL', 0, 'screenshot', 60, 'ARCHIVE')
ON CONFLICT (scope_type, scope_id, asset_category) DO NOTHING;
