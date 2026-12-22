# MeshImage 开发路线图与进度跟踪（`roadmap.md`）

本文档记录 **MeshImage** 的分阶段实施计划、当前已完成能力、待开发任务及验收标准。相关设计文档：[architecture.md](./architecture.md) · [app.md](./app.md) · [cost.md](./cost.md) · [oss-creation-time-cold-archive-design.md](./oss-creation-time-cold-archive-design.md) · [structure.md](./structure.md) · [node-test-report.md](./node-test-report.md) · [phase3-4-test-report.md](./phase3-4-test-report.md)。

---

## 1. 阶段进度总览

| 阶段 | 核心目标 | 状态 | 完成度 |
| :--- | :--- | :--- | :--- |
| **Phase 0：架构与成本设计** | 系统架构、应用端模型、多云费用测算、目录规划 | **已完成** | `100%` |
| **Phase 1：控制面、数据面与节点管理** | 节点角色、邀请接入、异构加权调度、下线评估与迁移、Agent CAS、Mock 集群与 Web 控制台 | **已完成（含 PG 持久化）** | `100%` |
| **Phase 2：应用层相册业务核心** | 用户/群组共享、Live Photo/截图、秒传、pHash 相似聚类、180 天归档、防违约金删除 | **已完成（含 PG 持久化）** | `100%` |
| **Phase 3：持久化与云存储驱动落地** | PG `meshimage` schema、AES-256-GCM 凭据加密、LRU 缓存、直传签发、真实 OSS/S3 SDK | **已完成** | `100%` |
| **Phase 4：安全、协议兼容与多端客户端** | JWT 鉴权、S3/OSS 北向适配、Scrubber 静默坏块校验、Web/Mobile/Desktop 客户端 | **已完成** | `100%` |
| **Phase 5：账号系统与 Logto OIDC 统一认证** | 接入 Logto OIDC 认证、JWKS 验签、用户自动建档与多端授权登录 | **已完成** | `100%` |
| **Phase 6：创建时间冷归档与按用户 Namespace 隔离** | 按 `captured_at` 满 730 天转 `COLD_ARCHIVE`、先标准后转冷、按 `u_<id>` 路径与去重隔离 | **部分完成（Namespace 已落盘，冷归档待实施）** | `50%` |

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

### Phase 3 & Phase 4 服务端已完成项
- [x] **系统配置与密钥加密**：`internal/control/config` 实现 `system_configs` 管理与 `storage_credentials` 的 `AES-256-GCM` 密文隔离。
- [x] **本地 LRU 缓存与媒体路由**：`internal/control/cache` 实现按 `cache_quota_bytes` 限制的 LRU 淘汰；`router.go` 接入 `POST /app/v1/backup/upload-init` 与 `GET /media/v1/assets/{id}/{variant}`（含 `ARCHIVE` 归档 `409` 解冻提示）。
- [x] **JWT 鉴权、北向 S3 适配与静默坏块巡检**：`internal/app/auth`（HS256 JWT + `POST /app/v1/auth/login`）、`internal/gateway/s3adapter`（`/s3/` 兼容读写与 `ListObjectsV2`）、`agent/scrubber.go`（本地 CAS `SHA-256` 校验），全量 **15 个测试包、28 项测试与 `-race` 全部通过**（详见 [phase3-4-test-report.md](./phase3-4-test-report.md)）。

---

## 3. 全部 Roadmap 任务落实明细（✅ 100% Done）

### Task 1：完善应用层 PostgreSQL 持久化
- [x] `internal/store/pg` 建 schema `meshimage` 并持久化 `nodes`、`node_invites`、`objects`、`object_locations`、`system_configs`、`storage_credentials`。
- [x] `album.Service`（`NewServiceWithDB`）持久化 `users`、`user_groups`、`group_members`、`media_assets`、`group_shared_assets`。

### Task 2：接入阿里云 OSS & AWS S3 真实云端 SDK
- [x] `internal/driver/aliyunoss` 接入官方 SDK（`Put`、`Get`、`Stat`、`Delete`、`PresignPut`、`PresignGet`、`ProbeHealth`、`ChangeStorageClass`、`RestoreObject`、`GetRestoreStatus`），并已通过真实 Bucket 36 字节小文件连通性实测。
- [x] `internal/driver/awss3` 实现 SigV4 S3 兼容驱动并通过完整测试。
- [x] `migrator.Service.RegisterDriver` & `control-plane` 自动加载 `config.yaml` 注册云存储节点与加密凭据。

### Task 3：定时归档调度与 OSS 北向协议扩展
- [x] 后台定时巡检 `MarkStaleOffline` + `ReconcileReplicas`（缺损自愈 & 多余副本裁剪）。
- [x] 后台定时 `RunArchiveSweep`（180 天/60 天自动转归档）与 `PurgeExpiredAssets`（回收站到期物理销毁）。
- [x] `internal/gateway/ossadapter` 挂载 `/oss/` 兼容阿里云 OSS 北向接口并通过测试。

### Task 4：多端客户端工程（`clients/`）
- [x] `clients/web`：独立 Web 前端工程（云相册、群组共享、相似清理、节点与存储监控）。
- [x] `clients/mobile`：移动端核心模块（`scanner` / `uploader`）+ iOS `PhotoKitBridge.swift` & Android `MediaStoreBridge.kt` 原生桥接，并通过 `node --test` 验证。
- [x] `clients/desktop`：桌面端增量文件夹扫描客户端，并通过 `go test` 验证。

---

## 4. Phase 5 账号系统与 Logto OIDC 统一认证（✅ 100% Done）

### Task 5：基于 Logto 的 OIDC 账号体系
- [x] **Logto 配置与服务接入**：在 `config.yaml`（`yaml.go`）与 `system_configs` 新增 `logto.endpoint`、`logto.app_id`、`logto.app_secret`、`logto.resource` 配置项，并提供 `/app/v1/auth/oidc/config` 读写接口。
- [x] **服务端 OIDC / JWKS 验签与用户映射**（`internal/app/auth/oidc.go` & `internal/app/album`）：
  - 拉取并缓存 Logto `/.well-known/openid-configuration` 与 JWKS 公钥，校验 `RS256` / `ES256` OIDC Token（通过 `TestOIDCVerifier_VerifyRS256TokenAndExchangeCode`）。
  - 在 `003_oidc_users.sql` 与 `album.User` 新增 `oidc_sub`、`email`、`avatar_url`、`role` 字段，实现 `FindOrCreateByOIDC` 首次登录自动建档（JIT Provisioning）并映射为 `owner_id`。
  - 新增 `POST /app/v1/auth/oidc/callback` 与 `GET /app/v1/auth/me` 接口。
- [x] **多端 Logto OIDC 登录接入**：
  - `clients/web` & 控制面控制台：接入 Logto OIDC Authorization Code + PKCE 登录/回调与控制台配置页。
  - `clients/mobile`（Flutter）：接入 `getOIDCConfig` 与 `loginWithOIDC`。
  - `clients/desktop`：支持 `-oidc-token` 参数自动通过 OIDC 交换会话 JWT 并绑定 `owner_id`。

---

## 5. Phase 6 双 Web 端架构、用户角色权限隔离与 5GB 配额体系（✅ 100% Done）

### Task 6：用户系统与双端分离 (`meshimage-admin` & `MyPhoto`)
- [x] **角色与配额体系**：
  - 系统初始化自动生成管理员账号（`role: "admin"`），Logto OIDC 首次登录自动创建普通用户（`role: "user"`）并默认分配 **5 GB**（`5 * 1024 * 1024 * 1024` 字节）存储配额。
  - 管理员可通过「用户管理」接口（`GET/POST /api/v1/admin/users`、`PUT /api/v1/admin/users/{id}/quota`、`PUT /api/v1/admin/users/{id}/role`、`PUT /api/v1/admin/users/{id}/tier`、`PUT /api/v1/admin/users/{id}/storage`）动态调整用户空间配额、角色、用户级别（`free`/`pro`/`vip`/`enterprise`）及指定单一外部存储（`pinned_storage_id`）。
- [x] **登录 Region 分析与存储亲和**：
  - 用户登录自动解析并记录 `last_login_ip`、`last_login_region` 与 `last_login_at`；未绑定单一外部存储时，上传优先调度至最近登录 Region。
- [x] **外部存储中转与直传双模式**：
  - 外部云存储（Aliyun OSS / AWS S3 / MinIO / R2）默认采用「服务器中转」，管理员可在 `meshimage-admin` 人工切换为「客户端直传」（`upload-init` 签发预签名 PUT URL + `commit` 登记 + 媒体访问 302 直连）。
- [x] **严格权限与数据隔离**：
  - 集群节点、多云对象存储、Logto 配置、用户管理等后台接口严格校验 `role == "admin"`，普通用户访问返回 `403 Forbidden`。
  - 相册同步、媒体预览/下载、备份提交与删除严格绑定当前登录用户 `ID` 与资产归属权，配额超限返回 `413`。
- [x] **双 Web 前端与独立端口部署**：
  - `meshimage-admin`（`:8080` / `GET /`）：管理员专属控制台（含节点、多云存储、对象、APK 下载、用户管理与 Logto 配置）；初始管理员账号与密码哈希持久化至 PostgreSQL `users` 表。
  - `MyPhoto`（`:8081` / `GET /`）：独立端口部署的普通用户专属个人云相册端，仅暴露个人相册/媒体接口（管理接口返回 404），支持 5 GB 空间进度条与照片/视频在线管理。
- [x] **CI/CD 与版本校验**：
  - 禁止本地构建 APK，统一由 GitHub Actions 自动构建并发布至 GitHub Releases；服务端 `/api/v1/app/update` 基于 GitHub Releases `.meta.json` 做 SemVer 版本号大小比较。

---

## 6. Phase 7 开箱即用默认存储、K8s 部署与移动客户端体验升级（✅ 100% Done）

### Task 7：默认 1GB 本地存储节点、Kubernetes 部署与 APK 全流程打磨
- [x] **默认内置 1GB 本地存储节点**：控制面启动时默认注册 `default-local-1gb`（`1 GB`，基于 `localcache`，目录默认 `./data/local-storage-1gb`），纳入 10s 心跳保活循环，确保未配置外部存储或节点时仍可开箱上传。
- [x] **Kubernetes 部署体系（`deploy/k8s/` & `Dockerfile`）**：提供 Namespace、ConfigMap/Secret、PostgreSQL 16 StatefulSet、双端口隔离 Service（`meshimage-admin:8080` & `myphoto:8081`）、TLS Ingress 及 `1Gi` `emptyDir` 挂载清单。
- [x] **移动端 APK 认证、更新与界面体验升级**：
  - **内置全屏 WebView Logto OIDC**：在 Android `MainActivity` 中通过内置全屏暗色 WebView 完成 Logto Authorization Code + PKCE 登录并拦截自定义 Scheme 回调（`meshimage://oidc-callback` / `ltd.kutu.meshimage://callback`），全程无需跳转外部浏览器。
  - **登录前设置、前置校验与后台静默更新**：首页右上角提供 **白天/黑夜主题切换**、**中英文切换** 与 **「设置」** 入口（独立配置服务器地址并支持登录前检查/后台下载安装 APK）；点击「登录」先在本地校验用户名/密码非空；CI 使用持久化 GitHub Secrets Keystore 签名确保无缝覆盖更新。
  - **MyPhoto 应用与 MeshImage 基座解耦及 iOS 18 / iCloud 视觉重构**：`MyPhoto` 移动客户端与 Web 端依据 [ios18-icloud-photos-design.md](./ios18-icloud-photos-design.md) 完成全面重构——「图片」支持 `年 / 月 / 日` 三档切换、2px 极窄缝无边框网格、吸顶日期、右侧时间线与顶部头像空间浮层；「相册」对齐 iOS 18 精选合集 + 实用分类 + 相似照片整理 + 共享群组；Web 端采用 iCloud 左侧固定分类栏与右侧可折叠元信息抽屉；另有专用「传输」中心支持分片/Range 断点续传。
  - **全量倒序选图、预览勾选与完整元信息解析**：修复本地选图按时间倒序、支持列表勾选或放大预览后再勾选，以及全量分页遍历与 `ACCESS_MEDIA_LOCATION`；上传前解析原图拍摄时间、宽高分辨率、GPS 地理坐标、格式与 EXIF，「图片」与「详情」严格按原图时间展示。
