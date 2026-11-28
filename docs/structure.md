# MeshImage 项目文件结构设计（`structure.md`）

按 **「先分端（公共契约 / 服务端 / 节点端 / 客户端 / 部署），再分模块」** 的原则组织工程目录，对应架构设计见 [architecture.md](./architecture.md) 与 [app.md](./app.md)。

```text
meshimage/
├── api/                                # 【公共契约层】跨端统一接口定义
│   ├── openapi/                        # 北向 HTTP REST 规范（应用层、管理后台、S3/OSS 适配）
│   └── proto/                          # 控制面 <-> Storage Agent 内部 gRPC / mTLS 协议定义
│
├── server/                             # 【服务端】（Go Monorepo，编译为两个独立单二进制）
│   ├── go.mod
│   ├── cmd/
│   │   ├── control-plane/              # 入口 1：控制面 + API Gateway（可部署在轻量云主机）
│   │   └── storage-agent/              # 入口 2：异构节点代理（跑在自建 NAS / 大盘服务器）
│   │
│   ├── internal/
│   │   ├── gateway/                    # [模块] 北向接入与协议适配层
│   │   │   ├── native/                 # 原生 REST 路由、JWT 鉴权、短期签名 URL 签发
│   │   │   ├── s3adapter/              # AWS S3 SigV4 协议适配器
│   │   │   └── ossadapter/             # 阿里云 OSS 协议适配器
│   │   │
│   │   ├── control/                    # [模块] 分布式存储核心控制面
│   │   │   ├── node/                   # 节点注册、心跳接收、角色管理(STORAGE_ONLY/CACHE_ONLY/HYBRID)
│   │   │   ├── scheduler/              # 异构动态加权调度（85% 水位熔断 + 跨地区故障域隔离）
│   │   │   ├── evaluator/              # 下线预评估引擎（容量/故障域/可达性/耗时 4 项检查）
│   │   │   ├── migrator/               # 限速迁移编排器（断点续传、Hash 校验、原子切换）
│   │   │   ├── cache/                  # ECS 本地缩略图 LRU 缓存管理
│   │   │   └── config/                 # 系统配置(system_configs)与加密凭据(storage_credentials)管理
│   │   │
│   │   ├── driver/                     # [模块] 南向统一存储抽象层 (StorageDriver)
│   │   │   ├── driver.go               # 接口定义 (Put/Get/ChangeStorageClass/RestoreObject/ProbeHealth)
│   │   │   ├── meshagent/              # 自建 Storage Agent 驱动 (gRPC/mTLS)
│   │   │   ├── aliyunoss/              # 阿里云 OSS 驱动（含 Presign直传、1分钟 Archive 解冻）
│   │   │   ├── awss3/                  # AWS S3 / MinIO / R2 兼容驱动
│   │   │   └── localcache/             # 本地磁盘高速缓存驱动
│   │   │
│   │   ├── app/                        # [模块] 相册备份应用业务层
│   │   │   ├── auth/                   # 用户、设备注册与配额管理
│   │   │   ├── group/                  # 用户群组、角色权限(can_restore)与零拷贝共享
│   │   │   ├── backup/                 # 批量秒传校验、直传签发、Live Photo 配对提交、截图标记
│   │   │   ├── album/                  # 增量游标同步、逻辑地址签发、按规格读取、相似图/视频(pHash)聚类
│   │   │   ├── lifecycle/              # 6个月(180天)自动转 Archive 定时任务 + 归档解冻状态轮询
│   │   │   └── trash/                  # 软删除回收站与避开 OSS 60 天违约金的延迟物理销毁
│   │   │
│   │   └── store/                      # [模块] 元数据持久化层 (PostgreSQL / SQLite)
│   │       ├── migrations/             # 建表迁移脚本（nodes/objects/media_assets/configs/policies 等）
│   │       └── repo/                   # 各模块数据访问实现
│   │
│   └── agent/                          # [模块] Storage Agent 专用实现（独立于控制面）
│       ├── cas/                        # 内容寻址本地分片/整图落盘 (objects/ab/cd/<sha256>)
│       ├── heartbeat/                  # 磁盘容量、I/O Wait、带宽采集与定时上报
│       ├── transfer/                   # 流式读写与节点间 P2P 限速迁移服务端
│       └── scrubber/                   # 定时本地静默坏块校验 (SHA-256 Scrubbing)
│
├── clients/                            # 【客户端】（多端按平台拆分，共享端侧核心逻辑）
│   ├── mobile/                         # 移动端相册备份 App（Flutter / RN + 原生桥接）
│   │   ├── modules/
│   │   │   ├── scanner/                # 相册增量扫描（iOS PHAsset LivePhoto/截图识别、Android MediaStore）
│   │   │   ├── processor/              # 端侧缩略图压缩(WebP)、视频首帧提取、SHA-256 & pHash 计算
│   │   │   ├── uploader/               # 批量秒传预检、OSS Presigned 直传队列、弱网断点续传
│   │   │   ├── album/                  # 瀑布流浏览、Live Photo 播放、相似废片批量清理
│   │   │   └── group/                  # 家庭/群组共享相册与归档 1 分钟解冻进度交互
│   │   └── native-bridge/              # iOS (Swift) / Android (Kotlin) 原生相册能力封装
│   │
│   ├── desktop/                        # 桌面端同步客户端（Windows / macOS，如 Tauri / Electron）
│   │   ├── watcher/                    # 本地指定相册文件夹增量监控
│   │   ├── sync/                       # 双向增量游标同步与原画批量下载恢复
│   │   └── ui/                         # 桌面端相册预览与托盘任务状态
│   │
│   └── web/                            # Web 管理后台 & 轻相册端（Vue / React）
│       ├── admin/                      # 节点拓扑图、角色/85%阈值配置、下线评估报告与迁移监控
│       ├── gallery/                    # Web 端个人与群组相册浏览、归档解冻触发
│       └── settings/                   # S3/OSS 凭据管理、6个月归档策略配置
│
├── deploy/                             # 【部署与运维】
│   ├── ecs-oss-minimal/                # 轻量控制面节点 + 云对象存储一键 Docker Compose 部署模板
│   └── systemd/                        # 异构节点 Storage Agent 安装与守护进程脚本
│
├── docs/                               # 【设计文档】
│   ├── architecture.md
│   ├── app.md
│   ├── cost.md
│   ├── node-test-report.md
│   ├── roadmap.md
│   └── structure.md
│
└── .gitignore
