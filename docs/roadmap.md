# MeshImage 开发路线图与进度跟踪（`roadmap.md`）

本文档记录 **MeshImage** 的分阶段实施计划、当前已完成能力、待开发任务及验收标准。相关设计文档：[architecture.md](./architecture.md) · [app.md](./app.md) · [cost.md](./cost.md) · [structure.md](./structure.md) · [node-test-report.md](./node-test-report.md)。

---

## 1. 阶段进度总览

| 阶段 | 核心目标 | 状态 | 完成度 |
| :--- | :--- | :--- | :--- |
| **Phase 0：架构与成本设计** | 系统架构、应用端模型、多云费用测算、目录规划 | **已完成** | `100%` |
| **Phase 1：控制面、数据面与节点管理** | 节点角色、邀请接入、异构加权调度、下线评估与迁移、Agent CAS、Mock 集群与 Web 控制台 | **已完成（内存版）** | `100%` |
| **Phase 2：应用层相册业务核心** | 用户/群组共享、Live Photo/截图、秒传、pHash 相似聚类、180 天归档、防违约金删除 | **已完成（内存版）** | `90%` |
| **Phase 3：持久化与云存储驱动落地** | 数据库持久化、S3/OSS 真实 SDK、密钥加密、缩略图 LRU 缓存与直传签发 | **进行中（PG `meshimage` schema 已接入）** | `40%` |
| **Phase 4：安全、协议兼容与多端客户端** | JWT 鉴权、S3/OSS 北向协议适配、后台定时任务、Mobile/Desktop/Web 客户端 | **未开始** | `0%` |

---

## 2. 已完成里程碑（✅ Done）

### Phase 0：设计与规划
- [x] 分布式存储总体架构、异构动态权重模型、节点角色（`STORAGE_ONLY` / `CACHE_ONLY` / `HYBRID`）、下线前评估与迁移状态机（[architecture.md](./architecture.md)）。
- [x] 手机相册备份、用户群组零拷贝共享、iPhone/Live Photo/动图/截图识别、`pHash` 相似聚类、180 天转 Archive（[app.md](./app.md)）。
- [x] 阿里云 OSS / 腾讯云 COS / 火山引擎 TOS 10 年费用测算与对比（[cost.md](./cost.md)）。
- [x] 按端与模块拆分的项目目录规划（[structure.md](./structure.md)）。

### Phase 1：控制面、数据面与节点管理（`server/`）
- [x] **节点管理与邀请接入**：`internal/control/node` 实现节点注册、心跳、超时离线巡检（`MarkStaleOffline`）、`CACHE_ONLY` 免迁移摘除、邀请链接生成与次数/有效期校验（`POST /api/v1/nodes/invites` & `/join`）。
- [x] **异构加权调度**：`internal/control/scheduler` 实现「大容量多扛数据 + 85% 水位上限 + 跨地区故障域隔离」，并输出 `PlacementDecisions` 逐节点评分明细。
- [x] **下线评估、安全迁移与健康自愈**：`internal/control/evaluator` + `migrator` 实现逐对象模拟放置检查、流式迁移、原子切换；后台巡检自动标记超时节点 `OFFLINE`、缺失副本自动补齐，以及恢复后多余副本自动裁剪保持副本数一致。
- [x] **PostgreSQL `meshimage` schema 持久化**：`internal/store/pg` 自动创建 `meshimage` schema、执行迁移并持久化 `nodes`、`node_invites`、`objects` 与 `object_locations`。
- [x] **本地演练与 Web 控制台**：`mock/`（2GB / 3GB / 4GB / 5GB / 6GB 模拟节点脚本）与多页面控制台（`/` & `/objects`），全部 11 个测试包与 `-race` 竞态检测通过（详见 [node-test-report.md](./node-test-report.md)）。

### Phase 2：应用层相册核心（`internal/app/album/`）
- [x] 用户、群组、`can_restore` 权限控制、用户空间配额拒写（`ErrQuotaExceeded`）与零拷贝共享（`POST /app/v1/groups/{id}/shares`）。
- [x] 批量秒传预检（`batch-check`）、Live Photo 配对提交（`commit`）、增量同步与截图过滤（`albums/sync`）。
- [x] 基于 `pHash` + 时间窗/时长的相似照片/视频聚类（`similar-groups`）。
- [x] 180 天（截图 60 天）自动归档扫描（`RunArchiveSweep`）、归档解冻权限校验与防 60 天违约金的延迟物理销毁（`batch-delete`）。

---

## 3. 下一步开发任务清单（⏳ Next Up）

### Task 1：接入数据库持久化与凭据加密（Phase 3）
- **目标**：替换当前内存存储，实现重启不丢失状态，支持动态配置与密钥安全存储。
- **子任务**：
  - [ ] 基于 `server/internal/store/migrations/001_init.sql` 接入 PostgreSQL（及轻量 SQLite 可选后端）。
  - [ ] 实现 `internal/control/config`：`system_configs` 热读取与 `storage_credentials` 的 `AES-256-GCM` 加解密。
  - [ ] 将 `node.Manager`、`migrator.Service`、`album.Service` 切换为持久化 Repository 实现。
- **验收标准**：重启 `control-plane` 后已注册节点、对象映射、用户与相册资产完整保留；数据库测试通过。

### Task 2：实现阿里云 OSS & AWS S3 真实存储驱动（Phase 3）
- **目标**：打通云端对象存储真实读写、客户端直传与 1 分钟快速归档解冻。
- **子任务**：
  - [ ] 完善 `internal/driver/aliyunoss`（接入官方 SDK：`Put`、`Get`、`PresignPut`、`PresignGet`、`ChangeStorageClass(ARCHIVE)`、`RestoreObject`、`GetRestoreStatus`）。
  - [ ] 完善 `internal/driver/awss3`（兼容 AWS S3 / MinIO / Cloudflare R2）。
  - [ ] 在调度与迁移引擎中支持混合节点调度（本地 `MESH_AGENT` + 云端 `ALIYUN_OSS` / `AWS_S3`）。
- **验收标准**：可在本地 Mock 环境或测试 Bucket 上完成直传、转 `ARCHIVE` 归档与触发 `RestoreObject` 解冻。

### Task 3：打通相册直传、缩略图缓存路由与后台任务（Phase 3）
- **目标**：跑通手机端直传 OSS + 缩略图走 `CACHE_ONLY` 节点缓存的完整链路。
- **子任务**：
  - [ ] 实现 `POST /app/v1/backup/upload-init`（签发同地域 OSS 预签名直传 URL）。
  - [ ] 实现 `GET /media/v1/assets/{id}/{variant}`（`thumb_sm` / `thumb_md` 优先命中本地 LRU 缓存，Miss 时回源并异步回填；`original` / `motion` 返回直连签名或归档解冻状态）。
  - [ ] 实现 `internal/control/cache`（基于 `cache_quota_bytes` 的 LRU 淘汰管理）。
  - [ ] 启动后台定时任务（Cron）：定期巡检 `MarkStaleOffline`、每日 `RunArchiveSweep` 及回收站到期物理销毁。
- **验收标准**：端到端测试覆盖「申请直传 -> 提交缩略图 -> 缓存命中读取 -> 到期转归档 -> 解冻读取」。

### Task 4：安全鉴权、北向协议适配与多端客户端（Phase 4）
- **目标**：具备生产可用安全性、标准 S3/OSS SDK 兼容性与客户端同步能力。
- **子任务**：
  - [ ] 接入 JWT 登录鉴权中间件与设备绑定管理。
  - [ ] 实现 `internal/gateway/s3adapter` 与 `ossadapter`（兼容标准 S3/OSS SDK 客户端）。
  - [ ] 实现 `agent/scrubber`（定时本地静默坏块 SHA-256 校验）。
  - [ ] 启动客户端开发：`clients/web`（独立前端工程）、`clients/mobile`（相册扫描/Live Photo/上传）、`clients/desktop`。
