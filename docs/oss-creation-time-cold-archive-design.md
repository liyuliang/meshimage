# MeshImage 媒体创建时间冷归档与按用户 Namespace 隔离设计文档

> **状态**：第 5 节「按用户 Namespace 隔离」已实施（`u_<owner_id>/originals|thumbs/{sha256}` 落盘 OSS/S3，迁移 008）；冷归档策略待评审后实施  
> **目标策略**：`archive_after_days = 730`（2 年） · `archive_target_tier = COLD_ARCHIVE`（冷归档） · 按用户 `Namespace` 逻辑与物理路径隔离  
> **适用场景**：手机近 6 年存量照片/视频备份（2 年内留标准存储，2 年前转入冷归档）+ 多用户共享同一 OSS Bucket 的独立隔离  
> **关联文档**：[architecture.md](./architecture.md) · [app.md](./app.md) · [cost.md](./cost.md)

---

## 1. 背景与核心问题

用户希望将图片/视频的**实际创建时间**（`captured_at`，如 EXIF 拍摄时间 / 视频媒体创建时间）与阿里云 OSS Bucket 生命周期规则 **「最后修改时间超过 `X` 天后，自动转为冷归档（`ColdArchive`）」** 对齐：

- **痛点**：阿里云 OSS 的 `Last-Modified` 是**服务端只读时间戳**（在 `PutObject` / `CompleteMultipartUpload` / `CopyObject` 完成时由 OSS 服务端自动写入），**无法在上传时指定或篡改为几年前的 `captured_at`**。
- **直接后果**：如果仅依赖 OSS 控制台的 `Last-Modified > X 天` 规则：
  1. **历史老照片滞留标准存储**：一张 `2022-05-01` 拍摄的照片在 `2026-12-11` 上传，OSS 的 `Last-Modified` 是 `2026-12-11`，必须再等 `X` 天（如 180 天）才会转冷归档，白白多付 `X` 天标准存储费；
  2. **缩略图误伤风险**：`thumb_sm`（~25KB）和 `thumb_md`（~120KB）与原图共用前缀时，若 Bucket Lifecycle 按全桶生效，会把高频读取且 `< 64KB` 的缩略图也转为冷归档，触发 **64KB 最小计费膨胀 + 取回费 + 1~5 小时解冻不可用**。

---

## 2. 设计目标（适配近 6 年存量 & 2 年冷归档策略）

1. **按实际创建时间计算降冷时间**：所有原图/视频统一按 `captured_at + 730 天（2 年）` 判定是否应进入冷归档，不受“何时上传”影响；
2. **先存标准存储、满 2 年即转冷归档（零违约金）**：
   - 所有原图/视频上传时统一先写入 **`STANDARD`（标准存储）**（便于哈希校验与必要时的服务端兜底缩略图生成，因为标准存储无最低保存期限制，转冷归档无违约金）；
   - 上传提交（`CommitAsset`）后，若 `now - captured_at >= 730 天`（第 3~6 年的历史存量），**立即触发异步降冷任务**调用 `ChangeStorageClass(..., COLD_ARCHIVE)` 原地转为冷归档（同 Bucket 零流量费，仅极微量 API 请求费 `0.01 元/万次`）；
   - *（可选优化开关）* 若客户端已随请求上传 `thumb_sm` / `thumb_md` 无需服务端拉原图转码，也可开启 `direct_cold_archive_on_upload`，在 `PresignPut` 阶段直接以 `ColdArchive` 落盘；
3. **近 2 年媒体精确接力**：对上传时距离 `captured_at` **未满 2 年**的媒体，保留在 `STANDARD` 随时零等待原画查看，待 `captured_at + 730 天` 到期后由控制面 `RunArchiveSweep` 自动原地转入 `ColdArchive`；
4. **缩略图绝对豁免**：`thumb_sm`、`thumb_md` 永远保留在 `STANDARD`（及控制面 `LocalCache`），不参与冷归档，也不被 OSS Bucket Lifecycle 误转换；
5. **与 OSS Bucket Lifecycle 规则安全共存**：通过前缀或 Object Tagging 隔离，使 OSS 原生「最后修改时间超 `730` 天转冷归档」作为兜底规则且不冲突。

---

## 3. 总体架构与双轨协同流程

```mermaid
flowchart TD
    Start["手机上传近 6 年照片/视频<br/>携带 actual_created_at (captured_at)"] --> UploadStd["统一先写入 OSS 标准存储 (STANDARD)<br/>附带 x-oss-meta-captured-at"]
    UploadStd --> Validate{"CommitAsset 校验 captured_at<br/>(1990-01-01 ~ now+24h)"}
    Validate -->|"无效/缺失"| Fallback["回退使用上传时间 now"]
    Validate -->|"有效"| CalcAge["计算距今天数: age = now - captured_at"]
    Fallback --> CalcAge

    CalcAge -->|"age >= 730 天 (2年前存量)"| ImmCold["立即入队异步转冷:<br/>确认缩略图就绪后调用 ChangeStorageClass<br/>原地转为 ColdArchive (零流量费)"]
    CalcAge -->|"age < 730 天 (近2年新媒体)"| KeepStd["保留在 STANDARD:<br/>archive_after_at = captured_at + 730 天"]

    KeepStd --> Sweep["控制面定时巡检 RunArchiveSweep<br/>当 now >= archive_after_at"]
    Sweep --> ChangeSC["调用 StorageDriver.ChangeStorageClass<br/>原地转为 ColdArchive (零流量费)"]

    Thumb["缩略图 (thumb_sm / thumb_md)"] -->|"强制豁免"| ThumbStd["永远写入 STANDARD (thumbs/ 前缀或 tag:role=thumb)<br/>不触发降冷"]
```

---

## 4. 关键机制详细设计

### 4.1 实际创建时间（`captured_at`）的提取与合法性校验

1. **端侧优先级（Mobile / Desktop / Web）**：
   - 照片：EXIF `DateTimeOriginal` > EXIF `CreateDate` > 系统媒体库 `DATE_TAKEN` > 文件 `mtime`；
   - 视频：容器元数据 `creation_time` > 系统媒体库 `DATE_TAKEN` > 文件 `mtime`；
   - 若以上均缺失，客户端允许留空，由服务端兜底为上传时间 `now`。
2. **服务端防异常时间校验**：
   - 常见手机/相机未校时会产生 `1970-01-01`、`0000-00-00` 或未来时间（如 `2099` 年）；
   - 服务端判定有效区间为 `[1990-01-01T00:00:00Z, now + 24h]`，超出该区间则视为无效，记录告警日志并回退为 `now`（防止新拍照片因异常 EXIF 被瞬间打入冷归档并触发 180 天最低保存期锁定）。

### 4.2 上传期分流：直传签名携带 `x-oss-storage-class`

目前 [server/internal/driver/aliyunoss/driver.go](file:///D:/code/src/meshimage/server/internal/driver/aliyunoss/driver.go) 中：
- `Put(...)` 已支持通过 `meta.Tier` 设置 `oss.ObjectStorageClass(sc)`；
- `PresignPut(...)` 目前仅签名了 `Content-Type`，尚未支持指定存储类。

**改造方案**：
1. 扩展 `StorageDriver.PresignPut`（或新增 `PresignPutWithOptions`）：
   - 支持传入 `Tier`（如 `TierColdArchive` / `TierArchive` / `TierStandard`）及可选用户元信息 `x-oss-meta-captured-at`（RFC3339 格式，仅用于 OSS 控制台可观测性排查）。
   - `aliyunoss.Driver` 在 `bucket.SignURL(..., oss.HTTPPut, ttl, opts...)` 中注入 `oss.ObjectStorageClass(sc)`（及 `oss.Meta("captured-at", ...)`）。
2. 网关上传初始化接口（`/api/v1/objects/presign` 与 `/app/v1/backup/upload-init`）：
   - 请求体新增可选字段 `captured_at`（RFC3339）与 `variant`（`original` | `motion` | `thumb_sm` | `thumb_md`）；
   - 仅当 `variant` 为 `original` / `motion`（或未指定且非缩略图）**且** `now - captured_at >= X 天` 时，返回 `upload_headers` 中包含 `"x-oss-storage-class": "ColdArchive"`（按配置的目标存储类）以及 `"x-oss-meta-captured-at"`；
   - 客户端在 `PUT upload_url` 时按服务端返回的 `upload_headers` 原样附带请求头，**直传一步落盘冷归档**。
3. **网关代理上传兜底**（非直传路径 `/api/v1/objects`）：
   - 同样依据 `captured_at` 计算 `meta.Tier` 传给 `StorageDriver.Put(...)`。

### 4.3 `archive_after_at` 基准修正与定时巡检持久化

当前 [server/internal/app/album/service.go](file:///D:/code/src/meshimage/server/internal/app/album/service.go#L660-L662) 中：
- `ArchiveAfterAt` 固定为 `now.Add(time.Duration(archiveDays) * 24 * time.Hour)`（即 `uploaded_at + X`）；
- `RunArchiveSweep(now)` 仅修改内存 `a.StorageTier = "ARCHIVE"`，尚未联动 `StorageDriver.ChangeStorageClass` 与数据库更新。

**改造方案**：
1. **基准改为 `captured_at`**：
   - 当 `captured_at` 有效时：`ArchiveAfterAt = captured_at.Add(time.Duration(X) * 24 * time.Hour)`；
   - 若 `now >= ArchiveAfterAt`（老照片）：上传落盘即标记 `StorageTier = targetTier`（`COLD_ARCHIVE` 或 `ARCHIVE`）；
   - 若 `now < ArchiveAfterAt`（近期照片）：`StorageTier = "STANDARD"`，等待到期后由控制面执行降冷。
2. **补全 `RunArchiveSweep` 执行链路**：
   - 定时任务（如每日凌晨低峰期）扫描 `is_deleted = false AND storage_tier = 'STANDARD' AND archive_after_at <= now` 的原图/视频记录；
   - 通过 `StorageDriver.ChangeStorageClass(ctx, primary_object_hash, targetTier)`（如有 `paired_video_hash` 一并转换）执行 OSS 原地转换（同 Bucket 零流量费）；
   - 转换成功后事务更新 `media_assets.storage_tier` 与 `object_locations`。

### 4.4 与 OSS Bucket 原生 Lifecycle 规则「最后修改时间超过 X 天转冷归档」的协同

为避免 OSS Bucket 规则与 MeshImage 策略互相冲突或误伤缩略图，需遵守以下 **2 项隔离约定**：

1. **原图与缩略图必须隔离（前缀或 Tag 二选一）**：
   - **方案 A（推荐，路径前缀隔离）**：原图/视频写入 `originals/<hash>`，缩略图写入 `thumbs/<hash>`；OSS 控制台配置 Lifecycle 规则时，**前缀仅填写 `originals/`**，策略为「最后修改时间超过 `X` 天转为冷归档」。
   - **方案 B（Object Tagging 隔离）**：若继续沿用 `objects/<hash>` 统一前缀，则在上传时附加 Tag `role=original` / `role=thumb`，OSS Lifecycle 规则仅匹配标签 `role=original`。
2. **协同效果**：
   - 历史老照片：上传时直接带 `x-oss-storage-class: ColdArchive` 落盘，已是冷归档，OSS Lifecycle 不会重复扣费；
   - 近期新照片：控制面在 `captured_at + X 天` 时主动调用 `ChangeStorageClass` 提前转冷（此时 OSS `Last-Modified` 会刷新为转换时刻，且对象已处于冷归档）；若控制面长期未运行，OSS Lifecycle 会在 `uploaded_at + X 天` 自动兜底转冷；
   - 缩略图：因前缀/标签隔离，**永远不会被 OSS Lifecycle 转为冷归档**。

### 4.5 最低保存期与解冻体验边界（必读权衡）

| 维度 | `Archive`（归档存储） | `ColdArchive`（冷归档存储） |
| :--- | :--- | :--- |
| **存储单价** | `0.033 元/GB/月` | `0.015 元/GB/月` |
| **最低保存期** | **60 天** | **180 天** |
| **解冻等待时间** | **约 1 分钟** | **1 ~ 5 小时** |
| **适用场景** | 生活相册随时回看老原图 | 极少回看的冷备份、大容量长视频归档 |

- **回收站保护期联动**：`media_assets.purge_after_at` 必须满足 `>= last_tier_changed_at + min_hold_days`（`Archive` 60 天、`ColdArchive` 180 天），否则用户刚上传老照片就删除会触发 OSS「不足规定时长容量费」。
- **解冻状态适配**：`RequestRestore` / `GetRestoreStatus` 已支持异步解冻；若目标存储类配置为 `ColdArchive`，前端需提示「冷归档解冻预计需 1~5 小时」；若配置为 `Archive`，则提示「约 1 分钟」。

---

## 5. 按用户 `Namespace` 逻辑与物理路径隔离设计

为满足「MyPhoto 多用户共用同一 OSS Bucket 时按用户区分文件、生命周期互不牵制、控制台目录清晰可见」，同时严格遵守 [architecture.md](./architecture.md) 中 **「MeshImage 底座严禁感知用户/相册业务语义」** 的分层边界，在底座引入通用的 **`Namespace`（租户命名空间）** 抽象：

### 5.1 命名空间映射与 OSS 物理路径规则
- **上层映射（MyPhoto）**：服务端网关根据登录态 `owner_id` 生成标准命名空间 `namespace = fmt.Sprintf("u_%d", ownerID)`（不传业务用户名，避免改名引起路径变更）。
- **底层路径（MeshImage / OSS）**：
  - 原图与伴随实况视频：`{namespace}/originals/{sha256}`（例如 `u_1/originals/abcd...`）；
  - 缩略图：`{namespace}/thumbs/{sha256}`（例如 `u_1/thumbs/ef01...`）。
- **收益**：
  - 仅需 **1 个 OSS Bucket** 即可在控制台按 `u_<id>/` 清晰查看各用户文件、统计单用户真实存储用量、或按前缀一键导出/彻底注销清理；
  - 配合 OSS Bucket Lifecycle 规则：规则前缀配置为 `*/originals/` 或通过对象标签 `role=original` 过滤，**精确覆盖所有用户的原图且绝对不误伤任何用户的 `thumbs/`**。

### 5.2 去重作用域与独立生命周期
- **底座表结构演进**：`objects` 与 `object_locations` 的主键/唯一约束从全局 `(hash)` 升级为 **`(namespace, hash)`**（默认 `namespace = ""` 兼容历史全局数据）；`objects.folder` 记录 `originals` / `thumbs` 以对应物理子目录（迁移 `008_namespace.sql`）。
- **同用户内秒传去重**：`POST /app/v1/backup/batch-check` 仅检查当前用户自己 `namespace` 下是否存在该 `hash`，**不同用户不再共享同一物理对象**：
  - 消除跨用户删除/转冷归档互相牵制的问题（用户 A 转 `ColdArchive` 或删图，不影响同样上传过该图的用户 B）；
  - 消除通过 `SHA-256` 碰撞探测他人是否上传过某张图片的隐私侧信道风险。
- **群组共享依然零拷贝**：`group_shares` 共享照片时无需复制文件；网关根据 `media_assets.owner_id` 解析原主人的 `namespace`，在校验 `group_members` 权限后，直接签发原主人路径的短期只读 `Presigned Get`（或代理读取）。

### 5.3 历史全局数据平滑兼容
- 存量未带 `namespace` 的老对象保留 `namespace = ""`（全局路径 `objects/<hash>` 或 `<hash>`）；
- 读取或降冷时优先按资产所属用户的 `namespace` 定位，若未命中且 `object_locations` 记录为历史全局对象，自动回退读取旧路径，实现零停机平滑演进。

---

## 6. 预计改动范围（待确认后实施）

1. **配置层（`server/internal/control/config/`）**：新增 `lifecycle.archive_after_days`（默认 `730`）、`lifecycle.archive_target_tier`（默认 `COLD_ARCHIVE`）及可选 `lifecycle.direct_cold_on_upload`（默认 `false`，即先存 `STANDARD` 确认后再转 `COLD_ARCHIVE`）。
2. **存储驱动与底座元数据层（`server/internal/driver/`、`internal/control/`、`internal/store/migrations/`）**：
   - `objects` / `object_locations` 支持 `(namespace, hash)` 联合键与 `{namespace}/originals/{hash}`、`{namespace}/thumbs/{hash}` 路径前缀；
   - 扩展 `PresignPut` 支持 `Tier`（签名 `x-oss-storage-class`）与 `captured_at` 元信息头，兼容本地/S3 驱动。
3. **网关与相册服务（`server/internal/gateway/native/` & `server/internal/app/album/`）**：
   - 上传初始化/秒传/读取接口由 `owner_id` 自动映射 `namespace`，群组共享按原主人 `namespace` 零拷贝读取；
   - 上传初始化接口接收 `captured_at` 与 `variant`，下发 `upload_headers`；
   - `CommitAsset` 校验 `captured_at` 并以此计算 `archive_after_at`，对 `age >= 730 天` 的原图/视频入队立即转 `COLD_ARCHIVE`；
   - `RunArchiveSweep` 接入定时调度并真实调用 `StorageDriver.ChangeStorageClass` + 更新 DB。
4. **客户端（`clients/mobile/`）**：上传前上报 `captured_at`，执行 `PUT` 直传时完整透传服务端返回的 `upload_headers`。
5. **测试与文档**：补充单元测试（按用户 `Namespace` 隔离去重、群组零拷贝共享、历史 `captured_at` 先存标准后转冷归档、异常时间回退、缩略图豁免、`RunArchiveSweep` 驱动调用）并更新 `docs/changelog.md`。
