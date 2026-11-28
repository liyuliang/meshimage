-- 11. 节点邀请令牌表 & 对象调度决策明细字段
CREATE TABLE IF NOT EXISTS node_invites (
    token       VARCHAR(64) PRIMARY KEY,
    region      VARCHAR(64) NOT NULL DEFAULT '',
    zone        VARCHAR(64) NOT NULL DEFAULT '',
    role_mode   VARCHAR(24) NOT NULL DEFAULT '',
    max_uses    INT NOT NULL DEFAULT 1,
    used_count  INT NOT NULL DEFAULT 0,
    expires_at  TIMESTAMPTZ NOT NULL,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

ALTER TABLE objects
    ADD COLUMN IF NOT EXISTS placement_decisions JSONB NOT NULL DEFAULT '[]';
