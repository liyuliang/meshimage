# MyPhoto 上层应用设计文档：基于 MeshImage 存储基座的智能云相册（`app.md`）

本文档定义构建在 **MeshImage 分布式存储基座**（详见 [architecture.md](./architecture.md)）之上的**上层应用 —— MyPhoto**（覆盖 MyPhoto Web `:8081`、移动客户端 APK 及桌面同步端；iOS 18 相册与 iCloud.com Photos 界面分析及交互演进规范见 [ios18-icloud-photos-design.md](./ios18-icloud-photos-design.md)；按实际创建时间冷归档与按用户 `Namespace` 隔离设计见 [oss-creation-time-cold-archive-design.md](./oss-creation-time-cold-archive-design.md)），严格遵循 **「MeshImage 是底层存储底座，MyPhoto 是上层应用，两者单向依赖、零语义耦合」** 的原则：
1. **严格分层解耦**：`MeshImage` 底座仅负责内容寻址对象（`objects`）存放、多云驱动与节点调度；`MyPhoto` 应用层全权持有**原图时间、分辨率、地点（GPS）、格式（JPEG/HEIC/MP4/MOV）、EXIF 信息、用户配额与 8 大分类相册视图**。
2. **6 个月自动归档存储（`ARCHIVE`，~1 分钟快速解冻）**（结合 `CACHE_ONLY` 缓存节点 + `STORAGE_ONLY` 阿里云 OSS 方案）；
3. **用户、用户群组与群组零拷贝共享文件**；
4. **iPhone 照片/视频（HEIC/MOV）、动图（GIF/WebP/APNG）、实况图（Live Photo）** 与多终端全量媒体元信息同步。

---

## 1. 应用层（MyPhoto）与存储基座（MeshImage）的职责边界

为了不让应用业务耦合底层存储节点或 OSS 路径，在 `MeshImage` 基座的存储层（`objects`）之上构建独立的 **MyPhoto 应用层媒体资产模型（`media_assets`）**：

```mermaid
flowchart TB
    Client["MyPhoto 客户端（APK / Web :8081 / 桌面端）<br/>图片（年月日时间线） · 相册（8大分类组）"] --> AppAPI["MyPhoto 应用网关 (/app/v1/* & /media/v1/*)"]
    AppAPI --> AppMeta[("MyPhoto 应用元数据<br/>users / groups / media_assets<br/>(时间 · 分辨率 · 地点 · 格式 · EXIF · album_group)")]
    AppAPI -->|"仅传 primary_object_hash 与抽象读写/签名请求"| StorageGW["MeshImage 存储基座 (/api/v1/objects · Migrator · StorageDriver)"]
    StorageGW --> StorageMeta[("MeshImage 底座元数据<br/>nodes / objects / object_locations")]
    StorageGW --> ECSCache["缓存节点 (CACHE_ONLY)"]
    StorageGW --> OSS["云对象存储 / 存储节点 (OSS / S3 / Storage Agent)"]
```

- **MeshImage 基座（`control/*`, `driver/*`, `objects`）**：只关心内容 `SHA-256`、字节大小、冷热层级（`STANDARD` / `ARCHIVE`）及物理节点位置，**严禁感知用户、群组、相册分类、拍摄时间或地理坐标**。
- **MyPhoto 应用（`internal/app/*`, `media_assets`, 移动端 APK）**：记录媒体在相册视角下的**原图创建时间（`captured_at`）、分辨率（`width × height`）、格式（`format` / `mime_type`）、地理坐标/地点（`latitude`/`longitude`/`location`）、EXIF 与智能相册分组（相机 / 视频 / 截图 / 人物 / 地点 / 文档 / 卡证 / 自拍）**，实现「底层仅按 Hash 存 1 份，上层支持多维度相册与时间线视图」。

---

## 2. 应用层核心元数据模型（Schema）

### 2.1 媒体资产表（抽象内容类型与访问地址）

```sql
CREATE TABLE media_assets (
    id                  BIGSERIAL PRIMARY KEY,
    owner_id            BIGINT NOT NULL REFERENCES users(id),
    device_id           VARCHAR(64),               -- 来源设备

    -- 1. 内容类型抽象（覆盖静态图/动图/Live Photo/视频/截图识别）
    media_type          VARCHAR(24) NOT NULL,      -- 'photo' | 'live_photo' | 'animated' | 'video' | 'raw'
    asset_category      VARCHAR(24) NOT NULL DEFAULT 'camera', -- 'camera'(实拍) | 'screenshot'(屏幕截图) | 'saved_image'(网图/保存图)
    mime_type           VARCHAR(64) NOT NULL,      -- 如 'image/heic', 'image/gif', 'image/webp', 'video/quicktime'
    original_filename   VARCHAR(255) NOT NULL,     -- 原始文件名，如 'IMG_1024.HEIC'
    is_animated         BOOLEAN NOT NULL DEFAULT FALSE,
    is_screenshot       BOOLEAN NOT NULL DEFAULT FALSE, -- 冗余布尔索引，便于快速过滤截图

    -- 2. 底层对象关联（解耦物理存储）
    primary_object_hash CHAR(64) NOT NULL,         -- 主图或视频的 SHA-256（关联底层 objects.hash）
    paired_video_hash   CHAR(64),                  -- 仅 Live Photo 有效：关联的 ~3s MOV 短视频 SHA-256
    thumb_sm_hash       CHAR(64),                  -- 320w 缩略图 SHA-256（WebP，常驻 ECS/OSS 标准层）
    thumb_md_hash       CHAR(64),                  -- 1080w 预览图 SHA-256（WebP/动态WebP）

    -- 3. 逻辑地址抽象（不绑定物理节点/OSS域名，由网关统一解析签发）
    access_path         VARCHAR(255) NOT NULL,     -- 例如 '/media/v1/assets/{asset_id}'
    thumb_sm_path       VARCHAR(255) NOT NULL,     -- 例如 '/media/v1/assets/{asset_id}/thumb_sm'
    thumb_md_path       VARCHAR(255) NOT NULL,     -- 例如 '/media/v1/assets/{asset_id}/thumb_md'
    paired_video_path   VARCHAR(255),              -- Live Photo 实况视频逻辑地址 '/media/v1/assets/{asset_id}/motion'

    -- 4. 媒体属性与时间基准（用于 6 个月自动归档、相似聚类与回收站清理）
    width               INT,
    height              INT,
    duration_ms         INT,                       -- 视频或动图/Live Photo 时长（毫秒）
    phash               BIGINT,                    -- 64-bit 感知哈希（基于 thumb_sm 计算，用于相似照片/视频聚类）
    exif_json           JSONB DEFAULT '{}',        -- 相机型号、GPS、Live Photo ContentIdentifier 等
    captured_at         TIMESTAMPTZ,               -- 照片/视频拍摄时间
    uploaded_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    archive_after_at    TIMESTAMPTZ NOT NULL,      -- 计划自动转归档/冷归档时间（支持 uploaded_at + 180d 或 captured_at + 730d）
    is_deleted          BOOLEAN NOT NULL DEFAULT FALSE,
    deleted_at          TIMESTAMPTZ,               -- 移入回收站时间
    purge_after_at      TIMESTAMPTZ                -- 计划物理销毁时间（对齐 Archive 60 天 / ColdArchive 180 天最低保存期）
);
```

> **关于接口返回的地址格式**：服务端在返回相册列表或详情 JSON 时，基于 `access_path` / `thumb_sm_path` 动态拼接带短期签名的完整 URL（例如 `https://api.example.com/media/v1/assets/1024/thumb_sm?token=...`），前端无需关心文件实际在 ECS 本地还是阿里云 OSS。

---

### 2.2 用户、用户群组与共享文件表

```sql
-- 用户表
CREATE TABLE users (
    id              BIGSERIAL PRIMARY KEY,
    username        VARCHAR(64) UNIQUE NOT NULL,
    password_hash   VARCHAR(255) NOT NULL,
    oidc_sub        VARCHAR(255) UNIQUE,
    email           VARCHAR(255) NOT NULL DEFAULT '',
    avatar_url      TEXT NOT NULL DEFAULT '',
    role            VARCHAR(32) NOT NULL DEFAULT 'user', -- 'admin' (系统初始化) | 'user' (Logto OIDC / 普通用户)
    tier            VARCHAR(32) NOT NULL DEFAULT 'free', -- 用户级别: 'free' | 'pro' | 'vip' | 'enterprise'
    pinned_storage_id VARCHAR(128) NOT NULL DEFAULT '',  -- 可选: 管理员指定仅存储在单一外部存储节点 ID
    last_login_ip   VARCHAR(64) NOT NULL DEFAULT '',     -- 最近登录 IP
    last_login_region VARCHAR(64) NOT NULL DEFAULT '',   -- 最近登录分析所在 Region
    last_login_at   TIMESTAMPTZ,                         -- 最近登录时间
    quota_bytes     BIGINT NOT NULL DEFAULT 5368709120,  -- 默认普通用户 5GB 逻辑配额，可由管理员在 meshimage-admin 调整
    used_bytes      BIGINT NOT NULL DEFAULT 0,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- 用户群组表（如家庭相册、旅行相册群）
CREATE TABLE user_groups (
    id              BIGSERIAL PRIMARY KEY,
    name            VARCHAR(128) NOT NULL,
    creator_id      BIGINT NOT NULL REFERENCES users(id),
    invite_code     VARCHAR(32) UNIQUE,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- 群组成员表
CREATE TABLE group_members (
    group_id        BIGINT NOT NULL REFERENCES user_groups(id),
    user_id         BIGINT NOT NULL REFERENCES users(id),
    role            VARCHAR(16) NOT NULL DEFAULT 'MEMBER', -- 'OWNER' | 'ADMIN' | 'MEMBER' | 'VIEWER'
    can_restore     BOOLEAN NOT NULL DEFAULT FALSE,        -- 是否允许触发归档原图解冻（防非授权产生取回费用）
    joined_at       TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (group_id, user_id)
);

-- 群组共享文件关联表（零拷贝共享，不复制底层文件）
CREATE TABLE group_shared_assets (
    group_id        BIGINT NOT NULL REFERENCES user_groups(id),
    asset_id        BIGINT NOT NULL REFERENCES media_assets(id),
    shared_by       BIGINT NOT NULL REFERENCES users(id),
    shared_at       TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (group_id, asset_id)
);
```

### 2.3 应用层生命周期与归档策略配置表

```sql
-- 相册归档与清理策略配置表（支持全局默认 + 用户级 + 媒体分类级覆盖）
CREATE TABLE album_lifecycle_policies (
    id                  BIGSERIAL PRIMARY KEY,
    scope_type          VARCHAR(16) NOT NULL DEFAULT 'GLOBAL', -- 'GLOBAL' | 'USER' | 'GROUP'
    scope_id            BIGINT NOT NULL DEFAULT 0,             -- GLOBAL 时为 0
    asset_category      VARCHAR(24) NOT NULL DEFAULT 'ALL',    -- 'ALL' | 'camera' | 'screenshot' | 'saved_image'
    archive_after_days  INT NOT NULL DEFAULT 180,              -- 自动转归档天数（默认 180 天 / 6 个月）
    target_storage_tier VARCHAR(32) NOT NULL DEFAULT 'ARCHIVE',-- 目标归档层（默认 OSS Archive ~1分钟解冻）
    keep_thumbnails_hot BOOLEAN NOT NULL DEFAULT TRUE,         -- 缩略图是否永不归档
    enabled             BOOLEAN NOT NULL DEFAULT TRUE,
    updated_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (scope_type, scope_id, asset_category)
);
```

---

## 3. 特殊多媒体格式兼容设计（iPhone / 动图 / Live Photo）

| 媒体类型 (`media_type`) | 典型格式 | 上传与存储策略 | 缩略图与跨端预览策略 |
| :--- | :--- | :--- | :--- |
| **iPhone 静态照片** (`photo`) | `.heic` / `.heif` / `.jpg` / `.png` | 原文件无损直传 OSS（保持原格式与 EXIF）；若手机开启全局去重则按内容 Hash 秒传。 | `thumb_sm` 与 `thumb_md` 统一转为通用 **WebP** 缓存在 ECS，确保 Android / Windows / Web 端无需解码 HEIC 即可流畅浏览。 |
| **iPhone / 通用视频** (`video`) | `.mov` (HEVC) / `.mp4` | 走 `Presigned Put URL` 客户端直传同地域 OSS，**不经过 ECS 磁盘与带宽**；大视频（`>= 64MB`）支持分片直传。 | 端侧上传时顺便提取视频第 1 秒关键帧作为 `thumb_sm`（WebP），支持相册列表页直接显示视频封面与时长角标。 |
| **动图** (`animated`) | `.gif` / Animated `.webp` / `.apng` | 识别文件头帧数（`frame_count > 1`）自动标记 `is_animated = true`，原图完整存入 OSS。 | `thumb_sm` 存首帧静态图（列表省流量）；`thumb_md` 存低体积动态 WebP，点击预览保持动态播放。 |
| **iPhone Live Photo** (`live_photo`) | 静态图（`.heic`/`.jpg`）+ 短视频（`.mov`） | 手机端通过 `PHAsset` 读取同一 `ContentIdentifier`，一次提交绑定 `primary_object_hash` + `paired_video_hash`。 | 列表展示 `thumb_sm` 静态封面并带「实况」角标；长按播放时拉取 `paired_video_path`（未归档时直接播放，已归档则触发 ~1 分钟快速解冻或先看高清预览图）。 |

### 3.1 屏幕截图（Screenshot）识别与处理策略
为避免大量截图污染生活照片时间线，系统采用 **「端侧系统 API 为主 + 服务端 EXIF 兜底」** 的双层识别机制：
1. **端侧精准识别（主力）**：
   - **iOS**：通过 `PHAsset` 读取 `asset.mediaSubtypes.contains(.photoScreenshot)`（100% 准确）。
   - **Android**：通过 `MediaStore` 检查 `RELATIVE_PATH` / `BUCKET_DISPLAY_NAME`（如 `Pictures/Screenshots`、`DCIM/Screenshots`）。
   - **桌面端**：辅助匹配系统默认截图目录及命名规则。
2. **服务端启发式兜底（针对 Web/文件选择器上传）**：
   - 检查是否缺失相机硬件 EXIF（无 `Make`、`Model`、光圈、快门等字段），并结合 `exif.Software` 标记及常见手机屏幕精确分辨率（如 `1179×2556`、`1290×2796`、`1080×2400`）辅助判定。
3. **业务价值**：
   - 相册同步/列表接口支持 `exclude_screenshots=true` 或 `asset_category=screenshot` 过滤；
   - 支持为截图配置独立的归档策略（如满 60 天即转归档，或定期提示批量清理）。

---

## 4. 自动迁移到归档 / 冷归档存储机制

### 4.1 时间基准、用户隔离与防误伤规则
- **双模式时间基准**：
  - **常规模式（~1 分钟快取）**：以 `uploaded_at + 180 天` 转为 **OSS 归档存储 `ARCHIVE`**（`0.033 元/GB/月`，最低保存期 60 天）；
  - **历史存量冷归档模式（2 年冷归档，详见 [oss-creation-time-cold-archive-design.md](./oss-creation-time-cold-archive-design.md)）**：以媒体实际创建时间 **`captured_at + 730 天（2 年）`** 为基准，先统一写入 `STANDARD` 确认入库，对拍摄时间已满 2 年的历史照片/视频立即异步原地转为 **`COLD_ARCHIVE`（`0.015 元/GB/月`，最低保存期 180 天，1~5 小时解冻）**，近 2 年媒体到期后由 `RunArchiveSweep` 自动转冷。
- **只降冷原图与视频，缩略图永不归档**：
  - 达到期限时，仅将 `primary_object_hash` 与 `paired_video_hash` 原地转为 `ARCHIVE` / `COLD_ARCHIVE`。
  - `thumb_sm` 与 `thumb_md` 依然保留在 **控制面缓存 + OSS 标准存储**（`thumbs/` 前缀隔离），保证老照片在手机相册里依然秒开浏览。
- **按用户 `Namespace` 隔离去重与共享**：采用 `u_<owner_id>` 命名空间后，秒传去重与生命周期均在单用户内独立生效（不再跨用户互相牵制）；群组共享仍基于原主人的 `namespace` 零拷贝读取。若兼容历史全局对象，则仍需等所有未删除引用均超期后再降冷。

### 4.2 自动归档与 1~2 分钟快速解冻流程
1. 控制面每日凌晨（如 `02:00`）扫描 `media_assets` 中 `archive_after_at <= NOW()` 且关联 `objects.storage_tier = 'STANDARD'` 的对象批次。
2. 校验无未过期的多用户保护期与删除标记后，批量调用 `StorageDriver.ChangeStorageClass(key, ARCHIVE)` 原地归档（OSS 同地域零流量费）。
3. 更新 `objects.storage_tier = 'ARCHIVE'`，App 端同步接口感知到状态变化，在查看原图按钮上展示「云端归档（约 1 分钟解冻）」。
4. 用户点击查看原图/实况视频时，调用 `POST /app/v1/assets/{id}/restore`，前端先展示 `thumb_md` 高清预览图并轮询 `/restore-status`，**约 1 分钟左右解冻完成**即可直接加载原画或播放实况视频。

---

## 5. 应用端核心接口列表

### 5.1 认证与用户群组接口
| 接口 | 方法与路径 | 说明 |
| :--- | :--- | :--- |
| **登录 / 刷新令牌** | `POST /app/v1/auth/login` | 返回 JWT + 设备绑定信息 |
| **创建群组** | `POST /app/v1/groups` | 创建家庭/共享相册群，生成邀请码 |
| **加入 / 管理成员** | `POST /app/v1/groups/{id}/members` | 支持设置成员角色（`ADMIN/MEMBER/VIEWER`）及是否允许解冻归档原图（`can_restore`） |
| **共享照片到群组** | `POST /app/v1/groups/{id}/shares` | 传入 `asset_ids` 列表，零拷贝关联到群相册 |
| **移除共享 / 退群** | `DELETE /app/v1/groups/{id}/shares` | 仅解除共享关联，不影响原上传者的个人相册 |

### 5.2 手机相册备份与多格式上传接口
| 接口 | 方法与路径 | 说明 |
| :--- | :--- | :--- |
| **批量秒传预检** | `POST /app/v1/backup/batch-check` | 传入本地媒体 SHA-256 列表（含 Live Photo 的主图与视频 Hash），已存在直接秒传关联 `media_assets` |
| **申请直传凭证** | `POST /app/v1/backup/upload-init` | 传入 `media_type`、`mime_type`、大小与 Hash，返回**同地域 OSS Presigned Put URL**（大原图/视频直传 OSS，不占 ECS 磁盘与带宽） |
| **提交备份资产（含缩略图）** | `POST /app/v1/backup/commit` | 直传 OSS 完成后调用：上传端侧生成的 `thumb_sm`/`thumb_md` 到 ECS，上报 `is_screenshot` / `asset_category`；若是 `live_photo` 则一并绑定 `primary_object_hash` 与 `paired_video_hash`，返回完整抽象 `media_asset` 对象 |

### 5.3 相册浏览、同步与归档解冻接口
| 接口 | 方法与路径 | 说明 |
| :--- | :--- | :--- |
| **增量相册同步** | `GET /app/v1/albums/sync?cursor=...&group_id=...&exclude_screenshots=...` | 支持个人相册与群组相册增量拉取（支持过滤/筛选屏幕截图）；返回 `media_type`、`is_screenshot`、各规格逻辑地址、`storage_tier` |
| **按逻辑地址读取** | `GET /media/v1/assets/{id}/{variant}` | `variant` 支持 `thumb_sm` / `thumb_md` / `original` / `motion`（Live Photo 视频）；缩略图直接走 ECS 缓存节点，原图未归档时 302 签名直连 OSS，已归档时返回需解冻提示 |
| **解冻归档原图/实况** | `POST /app/v1/assets/{id}/restore` | 校验用户或群组成员 `can_restore` 权限；若是 `live_photo` 则自动联动解冻主图与 `.mov` 视频，约 1 分钟完成 |
| **查询解冻进度** | `GET /app/v1/assets/{id}/restore-status` | 返回 `RESTORING` / `RESTORED` 及临时可下载过期时间 |
| **查询相似照片/视频组** | `GET /app/v1/albums/similar-groups` | 基于 `phash` + 拍摄时间/视频时长返回相似分组，标记推荐保留项（如分辨率最高/Live Photo 原版） |
| **批量删除（移入回收站）** | `POST /app/v1/assets/batch-delete` | 传入 `asset_ids` 列表，应用层秒级软删除并释放用户配额，后台按 OSS 存储层状态决定立即或延迟物理清理 |

---

## 6. 相似媒体聚类与批量删除的极简省钱方案

针对**批量清理连拍废片、跨设备相似图/相似视频、不再保留的旧媒体**，采用「**ECS 本地轻量指纹 + OSS 无违约金延迟清理**」方案，几乎不产生额外算力与云端费用：

### 6.1 零云端 AI 成本的相似照片/视频识别
- **相似照片**：在生成/接收 `thumb_sm`（320px）时，由手机端或控制面节点 CPU 顺便算出 64-bit `phash`（耗时 `< 1ms/张`，不调用 OSS 图片处理也不买 GPU）。在本地内存中按 **「拍摄时间差 `<= 10 秒` + `phash` 汉明距离 `<= 6`」** 快速聚类出连拍废片或跨端重复压缩图。
- **相似视频**：不从 OSS 拉取或解码整段视频，直接利用上传时提取的**首帧封面 `thumb_sm` 的 `phash` + 相近视频时长（`duration_ms` 相差 `<= 1 秒`）**做快速聚类，0 流量消耗。
- **安全边界**：`phash` 仅用于 App 端弹出「建议保留最高画质原版、批量删除其余相似项」的整理视图，绝不替代底层 `SHA-256` 做静默去重。

### 6.2 批量删除避坑策略（0 违约金物理销毁）
用户执行批量删除后，应用层立即标记 `is_deleted = true`（相册秒消失），后台清理 Worker 根据底层 `objects` 状态决定物理删除时机：
1. **还在标准存储（180 天内）或已转归档满 60 天（入库超 240 天）**：
   - 无最低保存期违约金！在确认底层 `ref_count == 0`（无其他用户/群组共享引用）后，**立即调用 OSS `DeleteObject` 物理删除**并清理 ECS 本地缩略图缓存，立刻停止计费。
2. **刚转归档未满 60 天（第 181 ~ 240 天）**：
   - 提前删除会被 OSS 补扣剩余天数的存储费（与放满 60 天等额）。系统自动设置 `purge_after_at` 为**归档满 60 天当天**，到期再自动物理销毁，既不多花一分冤枉钱，又顺便保留了一段误删找回窗口。
