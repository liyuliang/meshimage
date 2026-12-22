# MeshImage 分布式存储基座与架构设计

> 相关文档：上层相册应用（**MyPhoto**）设计见 [app.md](./app.md)；阿里云 OSS 及多云费用测算见 [cost.md](./cost.md)；媒体实际创建时间冷归档与按用户 Namespace 隔离设计见 [oss-creation-time-cold-archive-design.md](./oss-creation-time-cold-archive-design.md)；项目目录结构见 [structure.md](./structure.md)；开发路线图见 [roadmap.md](./roadmap.md)。

## 0. 核心分层定位：MeshImage 基座 vs MyPhoto 上层应用（强制解耦规范）

本项目严格划分为 **底层存储基座（MeshImage）** 与 **上层相册应用（MyPhoto）** 两个独立抽象层，**禁止反向依赖与语义耦合**：

| 层级 | 定位与职责 | 核心模块与数据模型 | 严禁越界（边界约束） |
| :--- | :--- | :--- | :--- |
| **MeshImage（基座 / 底层能力）** | 通用分布式内容寻址对象存储底座：负责异构节点调度、心跳、下线评估与迁移、外置云存储驱动（OSS/S3/MinIO）、对象读写、冷热层切换与签名直传、运维控制台 `meshimage-admin`（`:8080`）。 | `server/internal/control/*`<br/>`server/internal/driver/*`<br/>`server/internal/gateway/{s3adapter,ossadapter}`<br/>`/api/v1/nodes/*`、`/api/v1/objects`、`/api/v1/external-storages/*`<br/>表：`nodes`、`objects`、`object_locations` | **严禁感知**用户相册、拍摄时间、地点、分辨率、人物、文档、卡证、自拍等任何业务元信息。 |
| **MyPhoto（上层应用）** | 构建在 MeshImage 基座之上的个人/家庭云相册应用：覆盖 **MyPhoto Web（`:8081`）** 与 **MyPhoto 移动客户端（APK）**。负责用户认证配额、群组共享、照片/视频原始元信息解析（时间、分辨率、地点、格式、EXIF）、年月日时间线（图片）与智能分类相册（相机/视频/截图/人物/地点/文档/卡证/自拍）。 | `server/internal/app/album/*`<br/>`server/internal/app/auth/*`<br/>`/app/v1/*`、`/media/v1/*`<br/>`clients/mobile/`、`ui/myphoto.html`<br/>表：`users`、`user_groups`、`media_assets` | 不直接操控物理节点磁盘或绕过网关访问底座私有表；仅通过内容哈希（`primary_object_hash`）与基座对象能力对接。 |

```mermaid
flowchart TB
    subgraph AppLayer["上层应用：MyPhoto（Web :8081 / Android & iOS APK）"]
        PhotosUI["图片（年月日时间线） & 相册（相机/视频/截图/人物/地点/文档/卡证/自拍）"]
        AppSvc["MyPhoto 业务服务（internal/app/album & /app/v1/*）<br/>原图时间 · 分辨率 · 地点 GPS · 格式 · EXIF · 配额 · 群组"]
        PhotosUI --> AppSvc
    end

    subgraph BaseLayer["底层基座：MeshImage（Storage Core / :8080 控制台）"]
        ObjGW["存储网关与适配器（/api/v1/objects · /s3 · /oss · StorageDriver）"]
        Ctrl["控制面（节点管理 · 权重调度 · 下线评估 · 迁移编排）"]
        Pool[("物理存储池（Storage Agent / 阿里云 OSS / AWS S3 / 本地节点）")]
        ObjGW <--> Ctrl
        ObjGW --> Pool
    end

    AppSvc -->|"仅通过内容 SHA-256 哈希 & 对象接口单向调用"| ObjGW
```

---

## 1. 需求与约束分析

### 1.1 功能性需求
1. **分布式图片存储**：支持图片上传、下载、去重（基于内容 Hash）、删除及元信息查询。
2. **异构节点能力感知与平衡存放**：节点硬件（磁盘容量、HDD/SSD、带宽、CPU/内存）差异大，调度需按节点**实际综合能力与当前负载**动态加权分配，避免低配节点过载或高配节点闲置。
3. **多地区（Geo-Distributed）节点管理**：节点分散在不同地域/机房/网络环境，支持地域拓扑标记（Region / Zone），实现故障域隔离与就近读写。
4. **受控的安全下线流程**：删除节点必须严格执行 **「下线前评估 → 评估通过 → 限速迁移 → 校验切换 → 确认无残留后移除」** 的闭环流程，评估不通过禁止迁移与移除。
5. **多协议与外部对象存储兼容（可扩展抽象层）**：提供北向协议适配层（兼容 S3/OSS 客户端接口）与南向存储驱动抽象层（`StorageDriver`），后续可无缝接入 AWS S3、阿里云 OSS 等作为云端存储节点或混合云灾备池。
6. **多端接入与相册备份（桌面端 / 移动端）**：提供面向移动端相册备份的增量同步、批量秒传、弱网断点续传接口，并在存储时自动生成并多存一份（或多规格）缩略图，实现原图与缩略图的冷热异构分层存放。

### 1.2 非功能性需求
- **数据可靠性**：单节点磁盘损坏或单地区断网不丢数据（通过跨故障域多副本保证）。
- **低侵入与轻量部署**：兼容低配节点（如 1C1G 小主机或边缘存储节点），Agent 资源占用低。
- **可观测性**：实时掌握各地区节点容量水位、网络延迟、迁移进度及评估阻塞原因。
- **安全性**：节点间及节点与控制面通信采用 mTLS 双向认证；客户端访问采用短期签名 URL（Presigned Token）。

---

- **受控的外部存储绑定与默认 1GB 本地存储**：
  - 控制面启动默认内置并注册一个 `1 GB` 容量的本地存储节点 `default-local-1gb`，配合 10 秒心跳保活确保单机/容器开箱即用；
  - 管理员可在 `meshimage-admin` 中为用户设定服务级别（`tier`）与指定单一外部存储（`pinned_storage_id`），绑定后该用户的写入绕过集群多副本调度，严格落盘至指定云存储。
- **双 Web 端口隔离与 K8s 部署（`deploy/k8s/`）**：
  - `:8080` 仅部署管理员控制台 `meshimage-admin`（节点、云存储、用户管理）；
  - `:8081` 独立部署普通用户相册端 `MyPhoto`（完全屏蔽管理类接口）。

## 2. 总体系统架构

系统采用 **控制面（Control Plane）与数据面（Data Plane）分离** 的中心协调 + 分布式存储架构：

```mermaid
flowchart TB
    Client["客户端 / 业务系统 / S3 & OSS SDK"] --> Gateway["API Gateway & 协议适配层<br/>(Native REST | S3 Adapter | OSS Adapter)"]

    subgraph ControlPlane["控制面 (Control Plane)"]
        API["管理与调度 API"]
        Scheduler["能力感知调度器 (Weighted Placement)"]
        EvalEngine["下线评估引擎 (Decommission Evaluator)"]
        Migrator["迁移与修复编排器 (Migration Orchestrator)"]
        MetaDB[("元数据 & 拓扑库 (PostgreSQL)")]
    end

    Gateway <-->|"鉴权 / 路由查询"| API
    API --- MetaDB
    Scheduler --- MetaDB
    EvalEngine --- MetaDB
    Migrator --- MetaDB

    subgraph DriverLayer["南向统一存储抽象层 (StorageDriver Interface)"]
        MeshDriver["MeshAgent Driver<br/>(gRPC/mTLS)"]
        S3Driver["AWS S3 Driver<br/>(S3 Compatible)"]
        OSSDriver["Aliyun OSS Driver"]
    end

    ControlPlane --> DriverLayer
    Gateway -.->|"流式读写 / 302 签名直连"| DriverLayer

    subgraph RegionA["地区 A (e.g. 华东)"]
        NodeA1["Storage Agent A1<br/>(高配: 8TB SSD, 1Gbps)"]
        NodeA2["Storage Agent A2<br/>(低配: 256GB HDD, 50Mbps)"]
    end

    subgraph RegionB["地区 B (e.g. 华南)"]
        NodeB1["Storage Agent B1<br/>(中配: 2TB SSD, 200Mbps)"]
    end

    subgraph CloudPool["云对象存储池 (可选扩展)"]
        AWSS3["AWS S3 / 兼容存储"]
        AliOSS["Aliyun OSS"]
    end

    MeshDriver <--> NodeA1
    MeshDriver <--> NodeA2
    MeshDriver <--> NodeB1
    S3Driver <--> AWSS3
    OSSDriver <--> AliOSS
    NodeA2 <-->|"点对点 / 跨驱动迁移"| NodeB1
```

### 核心组件职责
| 组件 | 职责 |
| :--- | :--- |
| **API Gateway & 协议适配层** | 对外提供统一入口，内嵌可插拔协议适配器（Native REST、S3 SigV4、OSS 签名），将不同协议请求转换为统一的内部对象操作语义；支持**网关代理转发**或 **302 重定向到就近健康节点**。 |
| **Scheduler（调度器）** | 结合节点静态能力与实时心跳指标，计算各节点权重；结合多地区故障域策略，为每次写入选择最优的主节点与副本节点列表。 |
| **Decommission Evaluator（下线评估引擎）** | 在删除节点前执行多维度预检查（容量、故障域约束、带宽耗时、在途任务），生成结构化评估报告，决定是否放行迁移。 |
| **Migration Orchestrator（迁移编排器）** | 将待下线节点上的数据分批调度至目标节点，控制并发与限速，校验目标节点 Hash 一致性后原子切换元数据。 |
| **StorageDriver 抽象层** | 屏蔽底层存储差异的统一接口层，内置 `MeshAgentDriver`（自建异构节点），并可平滑扩展 `S3Driver`、`OSSDriver` 等外部云存储驱动。 |
| **Storage Agent（存储节点代理）** | 运行在各异构节点上的单二进制服务：基于内容 Hash（CAS）本地落盘、提供流式读写与 P2P 迁移传输、定期本地静默坏块校验（Scrubbing）、上报资源与网络状态。 |

---

## 3. 异构节点能力建模与平衡存放策略

由于节点配置参差不齐，不能使用简单的随机或等权哈希，需要构建 **「能力画像 + 实时水位」双层加权调度模型**。

### 3.1 节点能力画像与动态权重计算

每个节点定期上报指标，控制面计算其**综合可写权重 $W_i$**：

1. **硬性准入门槛（熔断过滤）**：
   - 节点状态必须为 `ACTIVE`。
   - 磁盘剩余空间 $> \max(\text{最小预留空间}, \text{总容量} \times 15\%)$（保留安全水位防止磁盘写满崩溃）。
   - 最近心跳正常且错误率低于阈值。

2. **动态权重公式**：
   $$W_i = \text{Score}_{\text{cap}}(i) \times \text{Score}_{\text{io}}(i) \times \text{Score}_{\text{net}}(i) \times \text{HealthPenalty}(i)$$
   - **容量因子 $\text{Score}_{\text{cap}}$**：与**绝对剩余可用空间**及**剩余比例**正相关（核心权重，保证大容量节点承担更多存量数据，同时避免小节点过早打满）。
   - **I/O 与介质因子 $\text{Score}_{\text{io}}$**：基于磁盘类型（NVMe/SSD 权重高于 HDD）和当前磁盘 I/O 等待率动态微调。
   - **带宽因子 $\text{Score}_{\text{net}}$**：基于节点配置带宽及当前实时吞吐占用率（实时流量高时自动降权，避免热点拥塞）。
   - **健康惩罚因子 $\text{HealthPenalty}$**：若节点近期出现超时或慢请求，指数降权；恢复后平滑回升。

### 3.2 多地区（Multi-Region）副本放置策略

针对图片的读多写少特性，默认采用 **2~3 副本策略**（可在存储桶/策略级别配置）：

- **主副本（Primary）选择**：优先选择**与上传客户端同地区（或 RTT 最低）**的在线节点，按权重 $W_i$ 概率抽样（Weighted Random / Smooth Weighted Round-Robin）。
- **从副本（Replica）故障域隔离**：
  - 强约束：**同一份图片的不同副本禁止落在同一个节点**；优先分散到**不同地区（Region）**（如跨地区 2 副本，或同区 2 副本 + 异地 1 副本）。
  - 若目标地区集群节点不足，可降级为「同地区不同可用区/不同物理机」，并标记为 `degraded_redundancy` 以便后续扩容时自动补齐跨区冗余。
- **读取路由**：优先路由至客户端同地区、当前负载最低的健康副本；若超时则自动 Failover 到其他地区的副本。

---

## 4. 节点生命周期与「先评估-后迁移-再移除」机制

### 4.1 节点状态机

```mermaid
stateDiagram-v2
    [*] --> JOINING: 节点注册 & 能力探测
    JOINING --> ACTIVE: 校验通过 & 心跳正常
    ACTIVE --> OFFLINE: 心跳超时 (触发副本检查/告警)
    OFFLINE --> ACTIVE: 节点恢复上线

    ACTIVE --> EVALUATING: 发起删除节点请求
    EVALUATING --> ACTIVE: 评估不通过 (返回阻塞原因)
    EVALUATING --> DRAINING: 评估通过 (锁定写入, 仅保留读)

    DRAINING --> MIGRATING: 生成迁移批次并开始传输
    MIGRATING --> VERIFYING: 全部数据迁移完成, 校验元数据引用
    VERIFYING --> DECOMMISSIONED: 引用计数归零 (ref_count = 0)
    DECOMMISSIONED --> [*]: 安全移除节点 & 清理数据
```

### 4.2 安全删除节点完整流程

```mermaid
sequenceDiagram
    autonumber
    actor Admin as 管理员
    participant Eval as 下线评估引擎
    participant Meta as 元数据DB
    participant Mig as 迁移编排器
    participant Src as 待删节点 (Src)
    participant Dst as 目标节点 (Dst)

    Admin->>Eval: 请求删除节点 Src
    Eval->>Meta: 查询 Src 上的所有分片/图片清单 & 全网健康节点状态
    Note over Eval: 检查 1: 剩余节点可用容量是否足够?<br/>检查 2: 迁出后是否破坏跨地区故障域约束?<br/>检查 3: 是否有在途写入/修复任务?<br/>检查 4: 估算网络带宽与迁移耗时

    alt 评估不通过 (如容量不足或违反跨区副本策略)
        Eval-->>Admin: 拒绝下线 (BLOCKED) + 详细缺口报告
    else 评估通过 (PASS)
        Eval->>Meta: 将 Src 状态置为 DRAINING (停止新写入分配)
        Eval-->>Admin: 返回评估通过报告 & 迁移任务 ID

        loop 分批限速迁移 (并发 & 带宽控制)
            Mig->>Src: 指令: 推送图片对象 (或从其他健康副本拉取)
            Src->>Dst: 流式传输数据 + SHA-256 校验
            Dst-->>Mig: 落盘并校验 Hash 通过
            Mig->>Meta: 原子事务: 插入 Dst 位置 -> 删除 Src 位置
        end

        Mig->>Meta: 最终核对 Src 的关联对象数 == 0
        Mig->>Meta: 将 Src 状态置为 DECOMMISSIONED
        Admin->>Src: 正式从集群注销并下线清理
    end
```

### 4.3 评估引擎（Evaluator）的 4 项核心检查

> **节点角色与下线评估差异**：
> - **`CACHE_ONLY`（纯缓存节点）**：仅存热点缩略图与临时解冻副本，不承担持久化副本责任；下线时**无需评估与迁出**，可直接摘除（或仅触发对等缓存节点预热）。
> - **`STORAGE_ONLY` / `HYBRID`（存储或混合节点）**：仅对持久化存储区的数据执行以下 4 项严格检查与迁移，混合节点的缓存区在确认后直接清理释放。

在状态从 `ACTIVE` 转入 `DRAINING` 之前，必须全部满足以下条件（返回结构化检查项）：

| 检查维度 | 检查内容 | 不通过时的处理 |
| :--- | :--- | :--- |
| **1. 容量冗余检查** | 除待删节点外，所有 `ACTIVE` 节点的**可用安全容量总和**（扣除 15% 预留水位）是否大于待迁移数据总量 $\times 1.1$（留出缓冲）；且按地区/能力分配后单节点不会超水位。 | **BLOCKED**：提示缺少的具体容量（GB）及建议扩容的地区。 |
| **2. 故障域与副本数检查** | 待删节点上的每张图片，在排除该节点后，集群是否还能为其找到满足副本数与**跨地区约束**的新目标节点。（例如：要求 2 地区容灾，但删除后全网仅剩 1 个地区有节点）。 | **BLOCKED**：列出受影响的图片数与违反的策略（若业务允许降级，需管理员显式开启 `allow_degraded` 强制参数）。 |
| **3. 源节点与副本可达性检查** | 若待删节点本身已部分损坏或离线，检查其承载的图片是否**至少还存在 1 个健康副本**在其他在线节点上，确保数据可恢复迁移。 | **BLOCKED**：列出存在孤本风险（仅剩待删节点有数据）的对象清单，防止误删导致永久丢数据。 |
| **4. 带宽与窗口预估** | 根据待迁移字节数与源/目标节点可用带宽估算预计耗时，提示是否会长时间占用跨区带宽。 | **PASS (With Warning)**：给出预计耗时与建议限速阈值。 |

### 4.4 迁移过程中的异常兜底
- **断点续传与幂等**：迁移以单个图片对象（Object Hash）为最小粒度，记录在 `migration_tasks` 表中；任务中断重启后自动跳过已完成对象。
- **限速保护**：支持设置源节点最大出站带宽、目标节点最大入站带宽（如不超过节点带宽的 50%），防止迁移挤垮正常业务读取。
- **元数据原子切换**：采用数据库事务先确认目标节点落盘成功（且可选二次读校验），再更新 `object_locations`，确保任何时刻读取都有完整副本可用。
- **支持取消/回滚**：在 `MIGRATING` 阶段若业务突增，管理员可暂停迁移；只要节点未进入 `DECOMMISSIONED`，已迁走的数据在目标节点保留，未迁走的数据仍在源节点可读。

---

## 5. 核心数据模型设计（Metadata Schema）

```sql
-- 1. 存储与缓存节点表
CREATE TABLE nodes (
    id              VARCHAR(64) PRIMARY KEY,
    name            VARCHAR(128) NOT NULL,
    role_mode       VARCHAR(24) NOT NULL DEFAULT 'HYBRID',     -- STORAGE_ONLY | CACHE_ONLY | HYBRID (同时承担存储+缓存)
    driver_type     VARCHAR(32) NOT NULL DEFAULT 'MESH_AGENT', -- MESH_AGENT, AWS_S3, ALIYUN_OSS
    credential_id   BIGINT REFERENCES storage_credentials(id), -- 云存储凭据引用（自建节点为 NULL）
    driver_config   JSONB NOT NULL DEFAULT '{}',               -- 非敏感驱动配置(如 prefix/path_style)
    region          VARCHAR(64) NOT NULL,      -- 地区，如 cn-east, cn-south, us-west
    zone            VARCHAR(64),               -- 可用区/机房
    endpoint        VARCHAR(255) NOT NULL,     -- 节点访问地址
    status          VARCHAR(32) NOT NULL,      -- JOINING, ACTIVE, EVALUATING, DRAINING, MIGRATING, DECOMMISSIONED, OFFLINE
    -- 静态硬件能力与阈值覆盖
    disk_type       VARCHAR(16) NOT NULL,      -- NVME, SSD, HDD, CLOUD_OBJECT
    total_bytes     BIGINT NOT NULL,           -- 持久化存储容量上限（纯缓存节点为 0）
    cache_quota_bytes BIGINT NOT NULL DEFAULT 0, -- 缓存区配额上限（LRU 淘汰，纯存储节点为 0）
    max_usage_pct   SMALLINT,                  -- 单节点硬盘最大使用率阈值（NULL 则继承全局默认 85%）
    max_bw_mbps     INT NOT NULL,
    -- 动态心跳指标
    used_bytes      BIGINT NOT NULL DEFAULT 0,
    cache_used_bytes BIGINT NOT NULL DEFAULT 0,
    free_bytes      BIGINT NOT NULL DEFAULT 0,
    current_bw_mbps INT NOT NULL DEFAULT 0,
    io_wait_pct     FLOAT NOT NULL DEFAULT 0,
    weight_score    FLOAT NOT NULL DEFAULT 0,  -- 控制面计算的综合调度权重
    last_heartbeat  TIMESTAMPTZ,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- 2. 图片对象表（内容寻址去重，支持按 Namespace 隔离演进）
-- 注：按用户隔离演进方案见 oss-creation-time-cold-archive-design.md（主键演进为 (namespace, hash)）
CREATE TABLE objects (
    namespace       VARCHAR(64) NOT NULL DEFAULT '', -- 租户/用户命名空间（如 u_1001；全局兼容为 ''）
    hash            CHAR(64) NOT NULL,      -- SHA-256
    folder          VARCHAR(16) NOT NULL DEFAULT 'originals', -- originals / thumbs（对应 OSS 路径子目录）
    size_bytes      BIGINT NOT NULL,
    mime_type       VARCHAR(64) NOT NULL,
    width           INT,
    height          INT,
    storage_tier    VARCHAR(32) NOT NULL DEFAULT 'STANDARD', -- HOT_SSD, STANDARD, IA, ARCHIVE, COLD_ARCHIVE, DEEP_ARCHIVE
    restore_status  VARCHAR(16) NOT NULL DEFAULT 'NONE',     -- NONE, RESTORING, RESTORED
    restore_expires TIMESTAMPTZ,                             -- 临时解冻过期时间
    target_replicas INT NOT NULL DEFAULT 2,    -- 期望副本数
    ref_count       INT NOT NULL DEFAULT 1,    -- 业务引用计数（支持同 Namespace 内秒传去重）
    last_accessed_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (namespace, hash)
);

-- 3. 图片衍生变体表（缩略图 / 转码图与原图关联）
CREATE TABLE object_variants (
    namespace       VARCHAR(64) NOT NULL DEFAULT '',
    variant_hash    CHAR(64) NOT NULL, -- 缩略图本身也是一个内容寻址对象
    parent_hash     CHAR(64) NOT NULL, -- 所属原图 Hash
    variant_type    VARCHAR(32) NOT NULL, -- 'thumb_sm' (320w), 'thumb_md' (1080w), 'webp_preview'
    width           INT NOT NULL,
    height          INT NOT NULL,
    size_bytes      BIGINT NOT NULL,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (namespace, variant_hash),
    FOREIGN KEY (namespace, variant_hash) REFERENCES objects(namespace, hash),
    FOREIGN KEY (namespace, parent_hash) REFERENCES objects(namespace, hash),
    UNIQUE (namespace, parent_hash, variant_type)
);

-- 4. 对象-节点分布映射表（原图与缩略图统一纳管，参与下线评估与迁移）
CREATE TABLE object_locations (
    namespace       VARCHAR(64) NOT NULL DEFAULT '',
    object_hash     CHAR(64) NOT NULL,
    node_id         VARCHAR(64) REFERENCES nodes(id),
    is_primary      BOOLEAN NOT NULL DEFAULT FALSE,
    state           VARCHAR(16) NOT NULL,      -- WRITING, HEALTHY, CORRUPTED, DELETING
    verified_at     TIMESTAMPTZ,
    PRIMARY KEY (namespace, object_hash, node_id),
    FOREIGN KEY (namespace, object_hash) REFERENCES objects(namespace, hash)
);

-- 5. 节点下线评估与迁移任务表
CREATE TABLE decommission_jobs (
    id              BIGSERIAL PRIMARY KEY,
    node_id         VARCHAR(64) REFERENCES nodes(id),
    status          VARCHAR(32) NOT NULL,      -- EVALUATING, BLOCKED, APPROVED, MIGRATING, COMPLETED, FAILED
    eval_report     JSONB NOT NULL,            -- 详细评估结果（容量缺口、故障域影响、预估耗时）
    total_objects   BIGINT NOT NULL DEFAULT 0,
    migrated_objects BIGINT NOT NULL DEFAULT 0,
    rate_limit_mbps INT NOT NULL DEFAULT 50,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    finished_at     TIMESTAMPTZ
);

-- 6. 全局系统策略配置表（支持热更新）
CREATE TABLE system_configs (
    config_key      VARCHAR(128) PRIMARY KEY,
    config_value    TEXT NOT NULL,
    value_type      VARCHAR(16) NOT NULL,      -- 'int' | 'float' | 'bool' | 'string' | 'json'
    description     TEXT,
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
-- 典型默认配置项示例：
-- ('node.max_disk_usage_pct', '85', 'int', '单节点硬盘最大使用率阈值(%)，超过后停止分配新写入')
-- ('node.min_free_bytes', '5368709120', 'int', '单节点最小强制预留空间(5GB)')
-- ('decommission.capacity_buffer_ratio', '1.10', 'float', '节点下线评估容量冗余缓冲系数')
-- ('decommission.default_rate_limit_mbps', '50', 'int', '节点下线数据迁移默认限速(Mbps)')
-- ('storage.chunk_threshold_bytes', '67108864', 'int', '大文件自动分块阈值(64MB)')
-- ('storage.default_replicas', '2', 'int', '默认副本数(单云OSS托管模式可设为1)')

-- 7. 云对象存储密钥凭据表（S3 / OSS Secret 加密隔离存放）
CREATE TABLE storage_credentials (
    id                      BIGSERIAL PRIMARY KEY,
    name                    VARCHAR(128) UNIQUE NOT NULL, -- 如 'aliyun-oss-hangzhou'
    provider                VARCHAR(32) NOT NULL,         -- 'ALIYUN_OSS' | 'AWS_S3' | 'TENCENT_COS' | 'VOLC_TOS'
    endpoint                VARCHAR(255) NOT NULL,
    region                  VARCHAR(64) NOT NULL,
    bucket                  VARCHAR(128) NOT NULL,
    access_key_id           VARCHAR(255) NOT NULL,
    secret_access_key_enc   TEXT NOT NULL,                -- AES-256-GCM 密文（主密钥由环境变量/KMS注入）
    sts_role_arn            VARCHAR(255),                 -- 可选：STS 临时授权角色
    key_version             INT NOT NULL DEFAULT 1,       -- 密钥轮换版本号
    is_active               BOOLEAN NOT NULL DEFAULT TRUE,
    created_at              TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at              TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
```

---

## 6. 多协议兼容与统一存储抽象层

为满足后期接入 **AWS S3、阿里云 OSS** 等标准对象存储的需求，系统在**北向接入**与**南向存储**两个方向均设计了标准化抽象接口，实现业务协议与底层存储介质的完全解耦。

### 6.1 南向存储驱动抽象（`StorageDriver` Interface）
无论是自建的物理存储节点（Storage Agent），还是外部的 AWS S3 / 阿里云 OSS 存储桶，在控制面眼中均实现统一的 `StorageDriver` 契约：

```go
type StorageDriver interface {
    Type() string // "mesh_agent" | "aws_s3" | "aliyun_oss"
    Put(ctx context.Context, key string, r io.Reader, size int64, meta ObjectMeta) error
    Get(ctx context.Context, key string, rangeOpt *ByteRange) (io.ReadCloser, ObjectMeta, error)
    Stat(ctx context.Context, key string) (ObjectMeta, error)
    Delete(ctx context.Context, key string) error
    PresignGet(ctx context.Context, key string, ttl time.Duration) (string, error) // 支持 302 直连
    ProbeHealth(ctx context.Context) (NodeMetrics, error) // 探测可用性、延迟与容量水位

    // 生命周期与归档能力（云存储驱动原生实现，自建节点返回 ErrUnsupported 并由跨节点迁移兜底）
    ChangeStorageClass(ctx context.Context, key string, targetClass StorageTier) error
    RestoreObject(ctx context.Context, key string, days int, speed RestoreSpeed) error
    GetRestoreStatus(ctx context.Context, key string) (RestoreInfo, error)
}
```

- **混合云节点统一纳管**：可将 AWS S3 / 阿里云 OSS 的 Bucket 注册为一个特殊的逻辑节点（`driver_type = AWS_S3 / ALIYUN_OSS`），指定其所属 `region`、逻辑容量配额与带宽/成本权重。
- **平滑扩展能力**：
  - **跨云冷备/归档**：热副本存放在低延迟自建异构节点，异地灾备副本可直接写入 S3/OSS。
  - **下线迁移兜底**：当自建节点下线评估发现本地集群容量不足时，可将云存储节点作为迁移目标池接收迁出数据。
  - **双向迁移**：迁移编排器通过 `StorageDriver` 接口流式读取源端并写入目标端（支持 `MeshAgent <-> S3/OSS` 任意组合迁移）。

### 6.2 北向协议适配层（Protocol Adapter）
API Gateway 内部定义统一的规范化请求模型（`CanonicalRequest`），通过可插拔的适配器支持多协议接入：

| 适配器 | 兼容能力 | 适用场景 |
| :--- | :--- | :--- |
| **Native REST Adapter** | 原生上传、图片元数据、节点管理与下线评估 API | 管理后台及内部深度集成业务 |
| **S3 Protocol Adapter** | 兼容 AWS SigV4 签名与 `PutObject / GetObject / HeadObject / DeleteObject / ListObjectsV2` | 业务方直接使用标准 AWS S3 SDK / MinIO Client 无缝接入 |
| **OSS Protocol Adapter** | 兼容阿里云 OSS 签名头与基础对象操作及图片处理参数透传 | 现有使用阿里云 OSS SDK 的业务零改造成本迁移 |

### 6.3 底层存储格式与分块策略
1. **无业务后缀的内容寻址路径**：
   - 底层存储路径不使用原始文件名和后缀（避免重名冲突、目录热点及扩展名伪造），统一按 `SHA-256` 前缀分级存放（如 `objects/ab/cd/abcdef1234...`）。
   - 真实文件名、扩展名（`.jpg` / `.heic` / `.webp`）及 `MIME Type` 保存在元数据库中，下载或直连时通过 `Content-Type` 与 `Content-Disposition` 响应头还原。
   - **S3 / OSS 适配细节**：写入云端时采用 `{namespace}/originals/<hash>` 与 `{namespace}/thumbs/<hash>`（历史全局兼容路径为 `objects/ab/cd/<hash>`），将不同用户与原图/缩略图在前缀层面隔离，并在 `PutObject` 时显式传入 `ContentType`（详见 [oss-creation-time-cold-archive-design.md](./oss-creation-time-cold-archive-design.md)）。
2. **「传输分片，存储整图」与超大文件阈值分块**：
   - **常规图片（`< 64MB`）**：上传时客户端走分片断点续传（如 4MB/片），上传完成后在目标节点合并为**完整单对象**并校验全局 `SHA-256` 落盘。整图存放保证单次 I/O 读取低延迟，且与 S3/OSS 单对象归档（`ChangeStorageClass`）和解冻（`RestoreObject`）语义完全对齐。
   - **超大文件（`>= 64MB`，如专业无损 RAW 或长视频）**：自动切换为固定大小分块（如 16MB/块）存储，并在元数据记录分块清单，避免单文件过大影响迁移并发与内存占用。

### 6.4 自建节点与云对象存储（S3/OSS）的兼容边界
控制面所有核心机制（调度、去重、多端同步、缩略图、下线评估与迁移）均通过 `StorageDriver` 对自建节点与 S3/OSS 一视同仁，仅在以下 3 处存在底层差异并做自动适配：
1. **指标采集方式**：自建节点通过 Agent 心跳上报真实磁盘 `free_bytes` 与 `io_wait`；S3/OSS 无 Agent，由控制面定时 `ProbeHealth` 探测延迟，容量上限以管理员配置的逻辑配额（`nodes.total_bytes`）为准。
2. **跨节点迁移链路**：自建节点间支持 P2P 直接推送；涉及 S3/OSS 的跨节点/跨云迁移，由控制面或指定中继节点流式拉取源端并写入目标端（同云内部降冷则直接原地 `ChangeStorageClass`）。
3. **归档与解冻语义**：S3 Glacier / OSS Archive 原生支持异步解冻等待；自建大容量 HDD 节点始终在线可读，触发 `RestoreObject` 时直接返回就绪状态。

---

## 7. 多端接入（桌面端/移动端相册备份）与缩略图存储策略

针对**桌面端**与**移动端相册备份**的高并发预览、弱网上传、跨端同步诉求，系统在接口层与存储层进行专项设计：

### 7.1 存储时同步生成并多存缩略图（Original + Thumbnails）
如果仅靠读取时实时裁剪原图，相册瀑布流一屏加载数十张图会瞬间打满远端或低配节点的带宽与 CPU。因此采用 **「存储时多存缩略图 + 冷热异构分层」** 策略：

1. **多规格变体设计**：
   - `original`（原图）：保留完整 EXIF/原始画质（支持 JPEG/PNG/HEIC/RAW），保证绝对不丢细节。
   - `thumb_sm`（小图，如 320px 宽，WebP/AVIF，约 10~30KB）：用于移动端/桌面端相册网格列表极速首屏加载。
   - `thumb_md`（中图，如 1080px 宽，WebP/AVIF，约 80~200KB）：用于单图点击全屏预览，仅当用户明确点击「查看原图/下载原图」时才拉取 `original`。
2. **生成模式（双轨支持）**：
   - **端侧伴随上传（推荐用于移动端省服务端算力）**：App 在本地压缩好 `thumb_sm` 后随原图一并提交，服务端校验后直接落盘。
   - **服务端异步/半同步生成**：由 Gateway 或集群内高配 CPU 节点在写入后自动生成 `thumb_sm` / `thumb_md` 并写入 `object_variants`（支持配置为上传返回前生成小缩略图，保证入库即有图可用）。
3. **冷热异构分层存放（契合参差不齐节点）**：
   - **原图（大体积、低频读）** → 优先调度至**大容量 HDD 节点**或 **S3/OSS 云存储节点**，节省高配盘空间。
   - **缩略图（小体积、高频并发读）** → 优先调度至**高 IOPS SSD/NVMe 节点**及离终端用户最近的地区节点，实现相册毫秒级加载。
   - **统一生命周期**：缩略图同样作为独立内容对象记录在 `object_locations` 中，节点下线评估与迁移时自动覆盖缩略图，原图彻底删除时级联清理其变体。

### 7.2 桌面端与移动端核心接口设计

| 接口能力 | 端点示例 | 设计要点 |
| :--- | :--- | :--- |
| **批量秒传检查** | `POST /api/v1/sync/batch-check` | 移动端备份前先上报本地照片 `SHA-256` 列表，服务端返回已存在的 Hash，跳过重复上传（直接增加 `ref_count`）。 |
| **弱网断点续传** | `POST /api/v1/uploads/multipart` | 支持分片上传（Init / Part / Complete），适配移动端切网（Wi-Fi/5G）、切后台中断后从断点恢复。 |
| **伴随缩略图上传** | `POST /api/v1/objects` (Multipart) | 支持单次请求同时携带 `original` 与端侧生成的 `thumb_sm`，减少移动端弱网请求往返次数。 |
| **增量相册同步** | `GET /api/v1/sync/changes?cursor=...` | 基于单调游标（Sync Cursor）返回新增、修改、删除的图片元数据及缩略图 URL，支持桌面端与移动端多端状态一致。 |
| **按规格读取** | `GET /api/v1/objects/{hash}?variant=thumb_sm` | 支持按 `variant`（`thumb_sm` / `thumb_md` / `original`）路由到对应异构节点；若请求的变体尚未生成可自动降级或触发按需生成。 |
| **设备与配额管理** | `POST /api/v1/devices/register` | 记录 `device_id`、`platform`（`ios/android/windows/macos`）及最近同步游标，支持多端独立管理备份目录与离线清理。 |

### 7.3 标准存储 → 归档存储（Archive）迁移与解冻机制

在相册备份场景中，历史老照片的原图极少被读取，但缩略图仍会在相册列表中高频加载。系统支持将**原图从标准存储迁移至归档存储（S3 Glacier / OSS Archive）**，同时**保留缩略图在热存储（`HOT_SSD` / `STANDARD`）**，兼顾极低存储成本与流畅浏览体验：

1. **两种归档迁移路径**：
   - **同云原地降冷**：若原图已存放在 S3 / OSS 标准存储节点，调度器直接调用 `StorageDriver.ChangeStorageClass(..., ARCHIVE)` 完成原地转换，**零跨网流量费**。
   - **跨节点迁移归档**：若原图存放在自建本地节点（`MeshAgentDriver`），迁移编排器将其流式推送至目标云归档节点（`S3Driver` / `OSSDriver` 指定 `ARCHIVE` 存储类），Hash 校验落盘成功后原子切换 `object_locations` 并释放本地标准存储空间。
2. **归档迁移与解冻核心接口**：

| 接口能力 | 端点示例 | 说明 |
| :--- | :--- | :--- |
| **批量/按条件触发归档** | `POST /api/v1/lifecycle/archive` | 支持传入 `hashes` 列表，或按条件筛选（如 `older_than_days: 180`、`unaccessed_days: 90`、`only_original: true` 保留缩略图），指定目标归档节点及存储类（`ARCHIVE` / `DEEP_ARCHIVE`），返回 `job_id`。 |
| **自动生命周期策略** | `POST /api/v1/lifecycle/policies` | 配置自动化规则（例如：「原图按拍摄时间 `captured_at` 满 180 天自动转 `ARCHIVE` 或满 730 天转 `COLD_ARCHIVE`，缩略图永不归档」），由控制面定时任务异步执行。 |
| **归档任务进度查询** | `GET /api/v1/lifecycle/jobs/{job_id}` | 查看已迁移数量、失败重试列表、**已释放的标准存储容量（GB）**。 |
| **归档原图解冻（Restore）** | `POST /api/v1/objects/{hash}/restore` | 当用户点击「下载/查看已归档原图」时触发，支持指定临时保留天数（如 `days: 3`）及取回模式（`Standard` / `Expedited`）。 |
| **读取归档状态感知** | `GET /api/v1/objects/{hash}?variant=original` | 若原图处于 `ARCHIVE` 且 `restore_status != RESTORED`，返回明确提示状态（如 `409 Conflict` + `restore_required: true` + `thumb_md` 预览链接），前端可引导用户一键发起解冻并展示进度。 |

---

## 8. 关键架构决策记录 (ADR)

### ADR-001：采用元数据中心 + 内容寻址，而非纯无中心一致性哈希
- **背景**：节点配置异构、跨地区分布，且删除节点前需要精确评估与可观测迁移。
- **决策**：采用控制面集中管理元数据（`PostgreSQL`）+ 数据面内容寻址（`SHA-256`）的架构。
- **权衡**：
  - 优点：精确控制异构权重、完美支持跨地区故障域约束、下线评估能秒级算出精确待迁移列表与容量影响、天然支持相同图片秒传去重。
  - 缺点：控制面数据库成为关键路径（可通过连接池、Redis 路由缓存及主从高可用缓解；单张图片元数据仅约 200B，千万级图片元数据仅数 GB，PostgreSQL 游刃有余）。

### ADR-002：Storage Agent 使用单二进制无依赖架构（推荐 Go）
- **背景**：节点可能运行在各种参差不齐的服务器、VPS 甚至边缘设备上。
- **决策**：控制面与 Storage Agent 均采用 Go 编写，编译为静态单二进制文件，通过 gRPC/HTTP2 + mTLS 通信。
- **权衡**：部署极简（无需安装 JVM/Python 环境），内存占用低（几十 MB），并发流式传输性能优异。

### ADR-003：采用北向协议适配 + 南向 `StorageDriver` 双层抽象
- **背景**：后期需要兼容 AWS S3、阿里云 OSS 等接口，同时保留自建异构节点的精细调度能力。
- **决策**：在 Gateway 层实现可插拔协议适配器（支持 S3/OSS SDK 接入），在存储层定义统一的 `StorageDriver` 接口将 S3/OSS 抽象为逻辑存储节点。
- **权衡**：核心调度、评估与迁移引擎无需关心底层是本地磁盘还是云端 Bucket，后期接入新协议或新云厂商仅需新增一个 Driver 实现，不改动核心业务流。

---

## 9. 推荐技术栈与分阶段实施路线

- **后端语言**：Go 1.23+（控制面 + Storage Agent）
- **元数据存储**：PostgreSQL（强事务保障下线评估与位置原子切换）+ Redis（可选，热点图片路由缓存）
- **节点通信**：gRPC / HTTP2 + mTLS（内置限速器 `token bucket`）
- **管理控制台**：轻量 Web UI（展示多地区节点拓扑、实时水位/权重、下线评估报告弹窗与迁移进度条）

### 实施路线图
1. **Phase 1：基础存储与异构调度（MVP）**
   - 实现 Storage Agent（本地 CAS 读写、心跳上报）。
   - 实现 Control Plane（节点注册、动态权重计算、加权写入调度、多副本异步/半同步复制、图片上传下载网关）。
2. **Phase 2：多地区感知与健康自愈**
   - 加入 Region/Zone 拓扑感知与跨地区副本策略。
   - 实现就近读取路由与节点失联自动补齐副本（Rebalancer）。
3. **Phase 3：安全下线评估与迁移系统**
   - 实现 `Decommission Evaluator`（4 项预检查与评估报告 API）。
   - 实现 `Migration Orchestrator`（限速分批迁移、Hash 校验、原子切换、归零后安全移除）。
4. **Phase 4：生产增强**
   - 定时静默坏块扫描（Scrubbing）、图片缩略图/WebP 实时处理（按需在网关或高配节点执行）、Prometheus 监控大盘。

---

## 10. 轻量控制面节点 + 云对象存储（OSS）极简部署模式

对于无需自建多台大盘存储节点、希望以极低运维成本启动的轻量场景，可将 **1 台轻量云服务器（`CACHE_ONLY` 缓存节点）+ 阿里云 OSS（`STORAGE_ONLY` 存储节点）** 组合部署（**两者建议选在同一云厂商同一地域**，内网互通流量 **0 元**）：

```mermaid
flowchart LR
    App["手机 / 桌面端 App"] -->|"1. 秒传校验 & 申请直传签名"| ECS["轻量控制面节点 (CACHE_ONLY)<br/>控制面 + Gateway + DB + 缩略图缓存"]
    App -->|"2. 原图/视频直传 (不占控制面带宽与磁盘)"| OSS_Std["OSS 标准存储<br/>(originals/ 前缀)"]
    App -->|"3. 上传小缩略图 (~25KB/张)"| ECS
    ECS -->|"4. 同地域内网异步备份 (0 流量费)"| OSS_Thumb["OSS 标准存储<br/>(thumbs/ 前缀)"]
    OSS_Std -->|"5. 满 180 天自动/接口归档 (0 流量费)"| OSS_Arch["OSS 归档存储 Archive<br/>(0.033 元/GB/月, ~1分钟解冻)"]
    App <-->|"6. 刷相册优先读控制面本地缓存"| ECS
```

> **节点角色分配**：在该模式中，轻量云主机注册为 **`CACHE_ONLY`（纯缓存节点）**，云对象存储注册为 **`STORAGE_ONLY`（纯存储节点）**；后续若接入自有 NAS 或大盘服务器，可注册为 **`HYBRID`（存储 + 缓存双角色节点）**。

### 10.1 控制面节点磁盘配额规划（示例：小容量系统盘）
控制面节点本地磁盘仅用于运行服务、保存元数据及按 LRU 缓存热点缩略图，不长期囤积原图与视频：

| 占用项 | 建议配额策略 | 说明 |
| :--- | :--- | :--- |
| **操作系统与基础运行环境** | `~6 - 8 GB` | Linux + Go 单二进制控制面（内存 < 100MB）+ PostgreSQL/SQLite |
| **元数据库与索引** | `< 0.5 GB` | 15 万+ 张照片/视频的 Hash、相册关系与同步游标仅约 150~300 MB |
| **本地缩略图缓存池 (`LocalCache`)** | 按 `cache_quota_bytes` 限制 | 仅缓存 `thumb_sm`（~25KB/张，10 万张仅 ~2.5GB）及热点 `thumb_md` 预览图，超限自动 LRU 淘汰 |
| **临时中转与系统日志冗余** | `~5 GB` | 仅用于偶尔服务端兜底转码时的流式临时缓冲（落盘 OSS 后即删） |

### 10.2 核心省钱与体验优化机制
1. **大文件客户端直传 OSS（Presigned URL）**：
   - 手机上传原图/视频前先向控制面申请 `Presigned Put URL`，直接直传同地域 OSS，**不消耗控制面节点的公网带宽与本地磁盘空间**，上传流入 OSS 免费。
2. **端侧生成缩略图 + ECS 本地全量缓存**：
   - 手机端压缩好 `thumb_sm`（25KB）顺便传给 ECS 落盘缓存并内网异步备份一份到 OSS 标准存储。
   - 刷相册列表时直接命中 ECS 本地盘（或 CDN 回源），**不产生 OSS Get 请求费和 OSS 下行流量费**；即使日后重装 ECS，也能从 OSS `thumbs/` 前缀一键恢复全部缩略图。
3. **原图 180 天后原地转归档存储（Archive，~1 分钟快速解冻）**：
   - 刚拍的照片/视频前 180 天留在 OSS 标准存储方便随时原画回看；到期后通过生命周期接口原地转为 **OSS 归档存储（`0.033 元/GB/月`）**，零跨网流量费。
   - **为什么不用更便宜的冷归档（Cold Archive）？** 冷归档解冻需 **1 ~ 5 小时**，不符合生活照片视频「最多等 1~2 分钟」的体验要求；而 **归档存储（Archive）解冻通常只需约 1 分钟**，且最低保存期仅 60 天，兼顾低价与快速取回体验。
4. **平滑演进**：
   - 后续如果添置了家用 NAS 或大盘存储节点，只需在上面运行 `Storage Agent` 注册进同一台 ECS 的控制面，即可无缝切换为多节点异构集群，原有数据与接口无需推翻重来。
