# MeshImage 全功能测试报告（Phase 1–4，含 `-cover` 与 `-race`）

**测试日期**：2026-11-28  
**测试命令**：`go test -v -cover -count=1 ./...` 与 `go test -race -count=1 ./...`  
**总体结果**：全部 **15 个测试包、28 个测试用例 100% PASS**，**`-race` 并发竞态检测 0 data race**（退出码 `0`）。

---

## 1. 各模块功能与测试覆盖率总表

| 测试包 | 语句覆盖率 | 测试用例 | 验证的功能点 | `-race` & 结果 |
| :--- | :--- | :--- | :--- | :--- |
| `agent` | `73.7%` | `TestRegistrar_JoinViaInviteAndSendHeartbeat`<br/>`TestScrub_DetectsSilentBitRot`<br/>`TestSimulatedNode_PutVerifyHashGetStatDeleteHealth` | 邀请链接注册与心跳；**静默坏块 SHA-256 巡检（Scrubber）**；Agent CAS 读写与篡改拒绝 | **PASS** |
| `internal/app/album` | `80.8%` | `TestAlbumService_BackupGroupShareAndRestorePermissions`<br/>`TestAlbumService_SimilarClusteringAndSafeBatchDelete`<br/>`TestAlbumService_ArchiveSweep60Vs180DaysAndUserQuota` | 用户/群组共享、`can_restore` 权限、Live Photo、截图 60 天/相机 180 天归档、用户配额拒写、pHash 相似聚类、防违约金延迟清理 | **PASS** |
| `internal/app/auth` | `84.8%` | `TestJWTManager_IssueVerifyAndMiddleware` | **HS256 JWT 签发与校验**、签名篡改拒绝、过期拒绝、HTTP `Middleware` 401/200 拦截 | **PASS** |
| `internal/control/cache` | `82.1%` | `TestLRUCache_HitPromotionAndEviction` | **本地 LRU 缓存**：容量配额限制、命中提升 MRU、超限自动淘汰最久未访问对象并清理磁盘 | **PASS** |
| `internal/control/config` | `78.8%` | `TestCryptoAndCredentialStore` | **`system_configs` 热读取/更新**；**AES-256-GCM 云存储密钥加密/解密**、错误主密钥拒绝 | **PASS** |
| `internal/control/evaluator` | `94.6%` | `TestEvaluate_CacheOnlySkipsMigration`<br/>`TestEvaluate_BlocksWhenCapacityInsufficient` | `CACHE_ONLY` 免迁出评估；容量不足阻断下线 | **PASS** |
| `internal/control/migrator` | `70.7%` | `TestEndToEnd_PutGetEvaluateMigrateAndRemove`<br/>`TestService_PutDedupAndGetObjectFailover`<br/>`TestService_ReconcileReplicasAfterCrashAndNewNode` | 3 节点迁移移除；秒传去重与 Failover；**崩溃补齐副本 + 节点恢复后自动裁剪多余副本** | **PASS** |
| `internal/control/node` | `60.5%` | `TestInviteManager_CreateConsumeAndExhaust`<br/>`TestInviteManager_ExpiredToken`<br/>`TestManager_RegisterHeartbeatStaleAndRemove`<br/>`TestNode_CanAcceptWriteThreshold` | 邀请码耗尽/过期/不存在；心跳超时离线恢复；85% 水位上限与节点级覆盖 | **PASS** |
| `internal/control/scheduler` | `83.1%` | `TestSelectTargets_RespectsMaxUsageAndCrossRegion`<br/>`TestComputeWeight_HotDiskIOWaitAndBandwidth` | 异构加权调度、跨区隔离、`PlacementDecisions`；热图优先级与 I/O Wait/带宽降权 | **PASS** |
| `internal/driver/aliyunoss` | `100.0%` | `TestDriverStub_ReturnsErrUnsupported` | 阿里云 OSS 驱动接口契约断言（待填入 OSS 账号 SDK 对接） | **PASS** |
| `internal/driver/awss3` | `100.0%` | `TestDriverStub_ReturnsErrUnsupported` | AWS S3 驱动接口契约断言 | **PASS** |
| `internal/driver/localcache` | `71.4%` | `TestDriver_PutGetStatRangeDelete`<br/>`TestDriver_EnforcesDiskQuota` | 本地 CAS 落盘、偏移量读取、超配额 `ErrQuotaExceeded` 拦截 | **PASS** |
| `internal/driver/meshagent` | `72.2%` | `TestDriver_StatGetErrorPathsAndProbeHealth` | 远程 Agent 驱动异常路径（404/500/507）与健康探测 JSON 解析 | **PASS** |
| `internal/gateway/native` | `52.3%` | `TestSimulatedUploadAndClusterLifecycle`<br/>`TestAppRoutes_HTTPIntegration` | 原生网关、节点邀请、上传去重、评估迁移、App 全套 HTTP 路由及 401/403/404/409 | **PASS** |
| `internal/gateway/s3adapter` | `79.7%` | `TestS3Adapter_PutHeadGetListAndDelete` | **北向 S3 兼容协议适配器**：`PutObject`、`HeadObject`、`GetObject`、`ListObjectsV2` (XML)、`DeleteObject` | **PASS** |

---

## 2. 本次新实现与验证的核心模块清单

1. **AES-256-GCM 凭据加密与系统配置（`internal/control/config/`）**：`storage_credentials` 密文隔离与 `system_configs` 配置管理，通过 `TestCryptoAndCredentialStore`。
2. **本地 LRU 缓存淘汰（`internal/control/cache/`）**：支持 `cache_quota_bytes` 限制、命中计数与超限淘汰，通过 `TestLRUCache_HitPromotionAndEviction`。
3. **HS256 JWT 鉴权与登录（`internal/app/auth/` + `POST /app/v1/auth/login`）**：无外部依赖标准库实现，通过 `TestJWTManager_IssueVerifyAndMiddleware`。
4. **北向 S3 协议适配（`internal/gateway/s3adapter/` + `/s3/`）**：支持标准 S3 Bucket/Key 读写与 `ListObjectsV2` XML 列举，通过 `TestS3Adapter_PutHeadGetListAndDelete`。
5. **Storage Agent 静默坏块巡检（`agent/scrubber.go`）**：磁盘文件 `SHA-256` 扫描识别静默损坏，通过 `TestScrub_DetectsSilentBitRot`。
6. **多余副本自动裁剪（`migrator.Service.ReconcileReplicas`）**：节点崩溃恢复后多余副本自动裁剪保持与 `Replicas` 一致，通过 `TestService_ReconcileReplicasAfterCrashAndNewNode`。
7. **媒体路由与直传初始化（`router.go`）**：`POST /app/v1/backup/upload-init` 与 `GET /media/v1/assets/{id}/{variant}`（含 `ARCHIVE` 状态 `409 Conflict` 提示）。

---

## 3. 2026-11-30 最终补齐与全量回归验证结果

所有 Roadmap 待补齐项已于 2026-11-30 全部实现并通过回归验证：

- **阿里云 OSS 真实连通性 & SDK 驱动（`internal/driver/aliyunoss`）**：`TestDriver_LiveOSSConnectivity` 使用 `config.yaml` 实测通过（`OSS ProbeHealth OK: latency=48ms`，上传 36 字节 `< 10MB` 测试对象并自动清理，覆盖率 `54.0%`）。
- **AWS S3 SigV4 兼容驱动（`internal/driver/awss3`）**：`TestDriver_S3CompatibleOperations` 通过（覆盖率 `72.9%`）。
- **北向 OSS 协议适配器（`internal/gateway/ossadapter`）**：`TestOSSAdapter_PutHeadGetListAndDelete` 通过（覆盖率 `79.7%`）。
- **控制面与相册 PostgreSQL 持久化（`internal/app/album`、`cmd/control-plane/main.go`）**：完成 `NewServiceWithDB(db)`、自动加载 `config.yaml` 注册 OSS 云节点、以及每小时自动归档与过期物理清理 Cron 任务；`server` 全部 **16 个测试包** 与 `go build ./...` 全部通过（退出码 `0`）。
- **多端客户端工程（`clients/web`、`clients/mobile`、`clients/desktop`）**：
  - `clients/web`：`npm test`（`node --test src/*.test.js`）2/2 通过（退出码 `0`）。
  - `clients/desktop`：`TestScanFolder_FiltersAndHashesMedia`、`TestClient_RunOnce_PushAndPull` 与 `go build ./...` 全部通过（退出码 `0`）。
  - `clients/mobile`：已完成 Flutter `flutter test`（1/1 PASS）与 Android Release APK 编译（`bin/downloads/meshimage-android.apk`，46,851,156 字节）。
