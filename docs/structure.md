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
│   │   │   ├── native/                 # 原生 REST 路由、JWT/RBAC 鉴权、双 Web UI (ui/index.html meshimage-admin & ui/myphoto.html MyPhoto)
│   │   │   ├── s3adapter/              # AWS S3 SigV4 协议适配器
│   │   │   └── ossadapter/             # 阿里云 OSS 协议适配器
│   │   │
│   │   ├── control/                    # [模块] 分布式存储核心控制面
│   │   │   ├── node/                   # 节点注册、心跳接收、角色管理(STORAGE_ONLY/CACHE_ONLY/HYBRID)
│   │   │   ├── scheduler/              # 异构动态加权调度（85% 水位熔断 + 跨地区故障域隔离）
│   │   │   ├── evaluator/              # 下线预评估引擎（容量/故障域/可达性/耗时 4 项检查）
│   │   │   ├── migrator/               # 限速迁移编排器（断点续传、Hash 校验、原子切换）
│   │   │   ├── cache/                  # ECS 本地缩略图 LRU 缓存管理
│   │   │   └── config/                 # 系统配置(system_configs)、YAML 配置加载与加密凭据(storage_credentials)管理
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
│   │       ├── migrations/             # 建表迁移脚本（001..004: nodes/objects/media_assets/configs/oidc/tier_region_storage）
│   │       └── repo/                   # 各模块数据访问实现
│   │
│   └── agent/                          # [模块] Storage Agent 专用实现（独立于控制面）
│       ├── cas/                        # 内容寻址本地分片/整图落盘 (objects/ab/cd/<sha256>)
│       ├── heartbeat/                  # 磁盘容量、I/O Wait、带宽采集与定时上报
│       ├── transfer/                   # 流式读写与节点间 P2P 限速迁移服务端
│       └── scrubber/                   # 定时本地静默坏块校验 (SHA-256 Scrubbing)
│
├── clients/                            # 【客户端】（多端按平台拆分，共享端侧核心逻辑）
│   ├── mobile/                         # 移动端相册备份 App（Flutter 暗/亮双主题 + 中英文切换 + 原生桥接）
│   │   ├── pubspec.yaml                # Flutter 工程配置（cupertino_icons / photo_manager / http / crypto / shared_preferences）
│   │   ├── lib/
│   │   │   ├── main.dart               # 应用入口、主题/语言响应式根容器与会话持久化
│   │   │   ├── theme/ios_theme.dart    # CloudShelf Design System 黑夜/白天双主题与中英双语(tr)控制
│   │   │   ├── services/               # api_client.dart / hot_update.dart / oidc_service.dart (PKCE) / media_cache.dart (磁盘图片缓存)
│   │   │   ├── widgets/                # cached_media_image.dart (缩略图与原图持久化缓存展示组件)
│   │   │   └── screens/                # server_setup / pre_login_settings / gallery / asset_viewer / groups / backup / settings / local_picker
│   │   ├── android/                    # 内置全屏 WebView OIDC、FileProvider 后台静默更新、持久化 Release 签名
│   │   ├── test/                       # Flutter 单元测试 (api_client_test.dart)
│   │   └── native-bridge/              # iOS (PhotoKitBridge.swift) / Android (MediaStoreBridge.kt) 原生相册参考实现
│   │
│   ├── desktop/                        # 桌面端双向同步客户端（Go CLI / 守护进程）
│   │   ├── cmd/meshimage-desktop/      # 桌面端单次/轮询守护入口
│   │   ├── internal/watcher/           # 本地相册文件夹增量扫描与 SHA-256 过滤
│   │   └── internal/syncer/            # 双向增量游标同步、秒传上传与状态持久化
│   │
│   └── web/                            # Web 管理后台 & 轻相册端
│       ├── index.html                  # 单页画廊、家庭群组与集群管理控制台入口
│       └── src/                        # API 客户端(api.js)、界面交互(main.js)、样式(styles.css)与单测(api.test.js)
│
├── deploy/                             # 【部署与运维】
│   ├── ecs-oss-minimal/                # 轻量控制面节点 + 云对象存储一键 Docker Compose 部署模板
│   ├── k8s/                            # Kubernetes 部署清单（Namespace/PG/meshimage-admin:8080/MyPhoto:8081/Ingress）
│   └── systemd/                        # 异构节点 Storage Agent 安装与守护进程脚本
│
├── docs/                               # 【设计文档与变更记录】
│   ├── architecture.md
│   ├── app.md
│   ├── changelog.md
│   ├── cost.md
│   ├── node-test-report.md
│   ├── phase3-4-test-report.md
│   ├── roadmap.md
│   └── structure.md
│
├── AGENTS.md                           # 项目级开发规范（每次对话自动加载，含 docs 留痕、Release 与「要 ci」规则）
├── Dockerfile                          # 控制面多阶段容器构建镜像（内置 Web UI 与默认 1GB 存储节点目录）
├── Makefile                            # 统一测试、构建与产出物打包入口（输出至 bin/）
└── .gitignore
