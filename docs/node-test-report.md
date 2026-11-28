# MeshImage 节点与迁移功能测试报告（`node-test-report.md`）

**测试日期**：2026-11-27  
**测试范围**：Phase 1 控制面、数据面、节点管理、邀请接入、配额限制、异构调度、下线评估与安全迁移移除（含自动化单元测试与本地 5 节点 Mock 集群实测）。

---

## 1. 自动化测试套件结果（`go test -v -cover -count=1 ./...` & `go test -race -count=1 ./...`）

全部 **11 个测试包、22 个测试用例 100% PASS**，且 **`-race` 并发竞态检测全部通过（0 data race）**，退出码 `0`：

| 测试包 | 语句覆盖率 | 测试用例 | 验证内容 | `-race` & 结果 |
| :--- | :--- | :--- | :--- | :--- |
| `agent` | `72.2%` | `TestSimulatedNode_PutVerifyHashGetStatDeleteHealth`<br/>`TestRegistrar_JoinViaInviteAndSendHeartbeat` | Agent CAS 读写/SHA-256 篡改拒绝；邀请 URL 解析、缺失/403 拒绝、心跳成功与 404 | **PASS** |
| `internal/driver/localcache` | `71.4%` | `TestDriver_PutGetStatRangeDelete`<br/>`TestDriver_EnforcesDiskQuota` | 本地 CAS 分级落盘、偏移读取、超配额返回 `ErrQuotaExceeded` | **PASS** |
| `internal/driver/meshagent` | `72.2%` | `TestDriver_StatGetErrorPathsAndProbeHealth` | 远程 Driver `Stat` 解析、404/500/507 错误路径、`ProbeHealth` JSON 解析与异常 | **PASS** |
| `internal/driver/aliyunoss` | `100.0%` | `TestDriverStub_ReturnsErrUnsupported` | 阿里云 OSS 驱动骨架全部方法返回 `ErrUnsupported` 断言 | **PASS** |
| `internal/driver/awss3` | `100.0%` | `TestDriverStub_ReturnsErrUnsupported` | AWS S3 驱动骨架全部方法返回 `ErrUnsupported` 断言 | **PASS** |
| `internal/control/node` | `77.9%` | `TestInviteManager_CreateConsumeAndExhaust`<br/>`TestInviteManager_ExpiredToken`<br/>`TestManager_RegisterHeartbeatStaleAndRemove`<br/>`TestNode_CanAcceptWriteThreshold` | 邀请码耗尽/过期/不存在拒绝；心跳超时离线与恢复；85% 水位与节点覆盖 | **PASS** |
| `internal/control/scheduler` | `83.1%` | `TestSelectTargets_RespectsMaxUsageAndCrossRegion`<br/>`TestComputeWeight_HotDiskIOWaitAndBandwidth` | 85% 过滤、跨区隔离、`PlacementDecisions`；`PreferHotDisk` 与 `IOWait`/带宽降权 | **PASS** |
| `internal/control/evaluator` | `94.6%` | `TestEvaluate_CacheOnlySkipsMigration`<br/>`TestEvaluate_BlocksWhenCapacityInsufficient` | `CACHE_ONLY` 免迁移；容量不足阻断评估 | **PASS** |
| `internal/control/migrator` | `77.9%` | `TestEndToEnd_PutGetEvaluateMigrateAndRemove`<br/>`TestService_PutDedupAndGetObjectFailover`<br/>`TestService_ReconcileReplicasAfterCrashAndNewNode` | 3 节点端到端迁移移除；`PutObject` 秒传、`GetObject` Failover；节点崩溃自动补齐副本与恢复后多余副本裁剪 | **PASS** |
| `internal/gateway/native` | `60.6%` | `TestSimulatedUploadAndClusterLifecycle`<br/>`TestAppRoutes_HTTPIntegration` | 401/403/404/409 负面路径；节点邀请、上传去重、迁移移除；App 层全套 HTTP 路由 | **PASS** |
| `internal/app/album` | `83.6%` | `TestAlbumService_BackupGroupShareAndRestorePermissions`<br/>`TestAlbumService_SimilarClusteringAndSafeBatchDelete`<br/>`TestAlbumService_ArchiveSweep60Vs180DaysAndUserQuota` | 群组共享、`can_restore`、Live Photo、截图 60 天 / 照片 180 天归档、用户配额拒写、pHash 聚类、延迟清理 | **PASS** |

---

## 2. 本地 Mock 多节点集群实测（真实进程 + 真实大文件）

### 2.1 测试拓扑
在本地启动控制面（`:8080`）及 5 个异构 `storage-agent` 节点，均通过 `POST /api/v1/nodes/invites` 生成的邀请链接受控接入：

| 节点 ID | 端口 | 地区 | 角色 | 磁盘介质 / 配额 | 带宽 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `mock-node-2gb` | `:9091` | `cn-east` | `STORAGE_ONLY` | `HDD` / `2 GB` | `200 Mbps` |
| `mock-node-3gb` | `:9092` | `cn-south` | `STORAGE_ONLY` | `SSD` / `3 GB` | `500 Mbps` |
| `mock-node-4gb` | `:9093` | `cn-west` | `HYBRID` | `NVME` / `4 GB` | `1000 Mbps` |
| `mock-node-5gb` | `:9094` | `cn-north` | `STORAGE_ONLY` | `SSD` / `5 GB` | `800 Mbps` |
| `mock-node-6gb` | `:9095` | `ap-east` | `STORAGE_ONLY` | `NVME` / `6 GB` | `1000 Mbps` |

### 2.2 核心场景实测记录

#### 场景 A：异构加权上传与评分透明化
- 上传 5 个测试文件（含 `498 KB` PNG、`16.7 MB`、`38 MB`、`170 MB` 大文件及 27B 验证对象，合计约 `225 MB`），设置 `replicas=2`。
- 返回的 `PlacementDecisions` 精确列出了每个节点的得分、排名、入选/落选原因（如 `mock-node-4gb` 得分 `6.5996` rank 1、`mock-node-2gb` 得分 `4.4999` rank 2、`mock-node-3gb` 得分 `4.4996` rank 3 落选）。

#### 场景 B：未扩容前强行下线 `mock-node-4gb`（阻断验证）
- 前置条件：`mock-node-3gb` 处于 `DECOMMISSIONED`，全部 5 个对象存放在 `mock-node-2gb` 与 `mock-node-4gb`。
- 调用 `POST /api/v1/nodes/mock-node-4gb/decommission/evaluate`：
  - 返回 `passed: false`
  - `replica_reachability` 检查失败：`orphan objects at risk=0, unplaceable objects=5`（因为唯一在线的 `mock-node-2gb` 已持有这些对象的副本，没有符合副本隔离的新节点可迁入），**成功阻断误删**。

#### 场景 C：扩容加入 `mock-node-5gb` & `mock-node-6gb` 后迁移并移除 `mock-node-4gb`
1. 通过 `POST /api/v1/nodes/invites` 生成 `max_uses=2` 邀请链接，接入 `mock-node-5gb` 与 `mock-node-6gb`。
2. 再次调用 `decommission/evaluate`：返回 **`passed: true`**（可用安全容量 `11,639,255,592 B`，剩余活跃地区 `3` 个）。
3. 调用 `decommission/start` 执行迁移：将 5 个对象（含 `170,274,552 B` 大文件）全部迁移至 `mock-node-6gb`。
4. **目标节点磁盘物理文件 `SHA-256` 逐个校验**：
   - `059a2c8110dc...` (`498,035 B`) → `sha256_match=True`
   - `0945f0bc5253...` (`38,062,360 B`) → `sha256_match=True`
   - `14289414612a...` (`170,274,552 B`) → `sha256_match=True`
   - `98ad56bfec2e...` (`16,756,561 B`) → `sha256_match=True`
   - `e428b5f800a0...` (`27 B`) → `sha256_match=True`
5. **节点移除与停机回读校验**：
   - 调用 `DELETE /api/v1/nodes/mock-node-4gb` 返回 `204`，并彻底关停 `mock-node-4gb` 进程。
   - 通过 `GET /api/v1/objects/{hash}` 逐一下载全部 5 个对象并重算 `SHA-256`，**大小与哈希 100% 一致（`sha256_ok=True`）**，副本全部稳定分布在 `[mock-node-2gb, mock-node-6gb]`。

#### 场景 D：`DECOMMISSIONED` 节点移除后重新通过邀请链接加入
- 对已下线的 `mock-node-3gb` 执行 `DELETE /api/v1/nodes/mock-node-3gb`（`204`），重新生成 `max_uses=1` 邀请链接并重启 `mock-node-3gb`，节点状态重新恢复为 `ACTIVE`。

---

## 3. 发现与已记录的改进点
1. **已修复**：控制面默认 `MinFreeBytes` 曾硬编码为 `5 GB`，导致 2GB/3GB/4GB 小节点无法写入；已调整为默认 `64 MB`（同时保留 85% 比例水位上限）。
2. **待 Phase 3 解决**：当前元数据仍在内存中，重启控制面会丢失先前的对象映射（表现为旧会话遗留的磁盘孤儿文件），需在 Phase 3 接入 PostgreSQL/SQLite 持久化与定期孤儿文件清理（GC）。

---

## 4. 改进项

### 4.1 未覆盖的功能模块

| # | 模块 | 缺失内容 | 建议 |
| :--- | :--- | :--- | :--- |
| 1 | `aliyunoss/driver.go`、`awss3/driver.go` | 云存储驱动完全无测试文件，当前所有方法返回 `ErrUnsupported` 但无断言 | 补充 stub 测试，确认每个接口方法返回 `ErrUnsupported`，防止后续实现遗漏 |
| 2 | `meshagent/driver.go` | 远程 HTTP Agent Driver 无独立单测；网络错误、非 2xx 响应解析、`Stat` Content-Length 解析、`ProbeHealth` JSON 解码失败等未覆盖 | 使用 `httptest.Server` 模拟 Agent 端，补充正常 + 异常路径单测 |
| 3 | `agent/registrar.go` | `JoinViaInvite` / `SendHeartbeat` 无测试；无效 URL、token 缺失、控制面非 2xx、JSON 解码失败等边界未覆盖 | 补充 `registrar_test.go`，覆盖 URL 解析失败、鉴权拒绝、超时等场景 |

### 4.2 已测试模块中遗漏的边界场景

| # | 模块/函数 | 遗漏场景 | 建议 |
| :--- | :--- | :--- | :--- |
| 4 | `node/invite.go` → `Consume()` | 过期 Token（`ErrInviteExpired`）分支未测试，当前只测了次数耗尽 | 构造 `ExpiresInMinutes=-1` 的 Token 验证过期拒绝 |
| 5 | `node/manager.go` → `SetStatus()` | 无状态机校验，`ErrInvalidTransition` 已声明但未使用；报告未说明此设计取舍 | 补充说明或补测状态转换约束 |
| 6 | `scheduler` → `ComputeWeight()` | `PreferHotDisk=true` 路径未测（NVMe/SSD 对缩略图的偏好加权） | 补充 `PreferHotDisk=true` 场景，验证 NVMe 节点得分提升 |
| 7 | `scheduler` → `ComputeWeight()` | `IOWaitPct > 20` 打 0.7 折、`CurrentBWMbps` 高占用降级 netScore 未测 | 构造高 IO Wait / 高带宽占用节点，验证降级效果 |
| 8 | `migrator` → `GetObject()` | 区域偏好排序和多副本 failover 未验证（只测了"能读回"） | 补充测试：指定 `preferredRegion` 验证优先读取；模拟首节点故障验证 fallback |
| 9 | `migrator` → `PutObject()` | 内容去重（秒传）逻辑无独立 Service 层单测（仅 HTTP 网关测试提及） | 在 `service_test.go` 补充重复 hash 写入直接返回已有记录的断言 |
| 10 | `album` → `RunArchiveSweep()` | 180 天/60 天自动归档逻辑**完全未测试** | 补充单测：构造超期资产，验证 `StorageTier` 从 `STANDARD` 转为 `ARCHIVE` |
| 11 | `album` → `CommitAsset()` | 用户配额溢出未测试（`QuotaBytes` 已声明但 `UsedBytes > QuotaBytes` 未拒写） | 明确标注为"Phase 1 未实现配额拒写"或补充拒写逻辑与测试 |
| 12 | HTTP 网关 `router.go` | App 层 API 路由（`/app/v1/auth/users`、`/app/v1/groups`、`/app/v1/backup/*`、`/app/v1/albums/sync`、`/app/v1/albums/similar-groups`、`/app/v1/assets/batch-delete`、`/app/v1/assets/{id}/restore`）均无 HTTP 级集成测试 | 在 `router_test.go` 中补充 App 层路由的 `httptest` 集成用例 |

### 4.3 测试报告的结构性改进

| 缺陷 | 建议 |
| :--- | :--- |
| 没有覆盖率数据 | 补充 `go test -coverprofile` 输出，量化行/分支覆盖率 |
| 没有负面/异常路径汇总 | 列出已测试的错误码（401/403/404/409/500）和未测试的异常路径 |
| 没有并发安全性测试 | 所有 Manager/Service 都用 `sync.RWMutex`，应补充 `-race` 并发测试说明 |
| 没有性能/压力基线 | Mock 集群测了 ~225MB 数据，但未记录吞吐量、延迟 P99 等性能指标 |
| "待 Phase 3 解决"只列了 1 条 | 实际还有：云存储驱动未实现、App 层 HTTP 集成测试缺失、配额拒写未实现、`RunArchiveSweep` 定时调度未接入 |

### 4.4 改进项落实状态与后续规划

| 优先级 | 补充项 | 当前状态 |
| :--- | :--- | :--- |
| 🔴 **P0** | `RunArchiveSweep`（60 天/180 天）单测、Invite 过期 Token 测试、`GetObject` failover 测试、`PutObject` 去重单测 | **✅ 已完成并通过** |
| 🟠 **P1** | `meshagent` Driver 单测、`registrar.go` 单测、App 层 HTTP 路由集成测试、`-race` 并发竞态测试 | **✅ 已完成并通过** |
| 🟡 **P2** | `PreferHotDisk` / `IOWaitPct` / 带宽降级调度测试、云存储驱动 stub 测试、`-cover` 覆盖率统计 | **✅ 已完成并通过** |
| 🟢 **P3** | `ErrInvalidTransition` 状态机转换约束、性能基线（吞吐/P99）、Phase 3 数据库持久化与真实 OSS/S3 SDK 集成测试 | **⏳ 随 Phase 3/4 推进** |

> **说明**：用户配额拒写（`ErrQuotaExceeded`）已在本次一并实现于 `album.Service.CommitAsset` 并补充单元测试通过。
