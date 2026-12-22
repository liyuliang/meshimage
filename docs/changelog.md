# MeshImage 变更日志（`changelog.md`）

本文件用于记录项目的每次代码与架构变更，确保所有改动在 `docs/` 下可追溯。

---

## 2026-12-22（私密相册未解锁禁止操作 + 按用户 Namespace 落盘 OSS/S3 与底座对象存储）

- **改动范围**：
  - `server/internal/app/album/service.go`、`server/internal/app/album/service_test.go`
  - `server/internal/control/migrator/service.go`、`server/internal/control/migrator/service_test.go`
  - `server/internal/gateway/native/router.go`、`server/internal/gateway/native/transfers.go`、`server/internal/gateway/native/media_meta.go`、`server/internal/gateway/native/storage_namespace.go`、`server/internal/gateway/native/router_test.go`
  - `server/agent/server.go`、`server/internal/driver/localcache/driver.go`
  - `server/internal/store/migrations/008_namespace.sql`
  - `clients/mobile/lib/services/api_client.dart`、`clients/mobile/lib/services/transfer_manager.dart`
- **核心改动**：
  - **私密相册未解锁不可操作**：`POST /app/v1/assets/batch-delete` 对本人私密资产校验 `X-Private-Token`，未解锁返回 `403`；解锁后原主可正常删除（移除 `BatchDelete` 对 `IsPrivate` 的永久跳过）；移动端 `deleteAssets` 在解锁态自动附带 `X-Private-Token`；`BatchCheckForUser` 仅索引公开资产，`CommitAsset` 去重跳过私密资产，避免未解锁时通过秒传/提交探测私密记录。
  - **按用户 Namespace 落盘 OSS/S3**：`album.UserNamespace(ownerID)` 生成 `u_<owner_id>`；原图/视频/实况视频落盘 `{namespace}/originals/{sha256}`，缩略图落盘 `{namespace}/thumbs/{sha256}`；底座 `objects`/`object_locations` 主键升级为 `(namespace, hash)` / `(namespace, object_hash, node_id)`，历史全局对象保留 `namespace = ''` 并在读取时自动回退兼容。
  - **上传与读取全链路透传**：直传 `upload-init`/`chunks/init` 接收 `variant`（`thumb_sm`/`thumb_md` 走 `thumbs/`），直传预签名、代理上传、分块合并、提交注册、媒体读取与兜底缩略图生成均按资产归属用户的 namespace 读写；Storage Agent / localcache 支持带命名空间路径；移动端上传缩略图时上报 `variant`。
  - **去重与共享作用域**：`batch-check` 改为按当前用户公开资产集合判定，不再跨用户共享物理对象；群组共享仍按资产原主人 namespace 零拷贝读取。
- **验证情况**：
  - `cd server && go test ./internal/app/album/... ./internal/gateway/native/... ./internal/control/migrator/... ./agent/...` 全部通过（新增私密资产锁定删除 403/解锁删除成功、S3 预签名路径含 `u_<id>/originals/`、跨 namespace 同哈希隔离与历史全局对象回退测试）。

## 2026-12-14（全面排查并修复私密相册泄漏漏洞与移动端缓存同步问题）

- **改动范围**：
  - `server/internal/app/album/service.go`
  - `server/internal/gateway/native/footprints.go`
  - `server/internal/gateway/native/private_album.go`
  - `server/internal/gateway/native/router.go`
  - `server/internal/gateway/native/router_test.go`
  - `clients/mobile/lib/services/api_client.dart`
  - `clients/mobile/lib/screens/albums_screen.dart`
  - `clients/mobile/lib/screens/gallery_screen.dart`
- **核心改动**：
  - **服务端私密鉴权加固**：`GET /app/v1/assets/{id}`、`GET /media/v1/assets/{id}/{variant}`、`POST /app/v1/assets/{id}/restore`、`PATCH/PUT /app/v1/assets/{id}` 对 `is_private = true` 的资产强制校验 `owner_id` 与有效 `X-Private-Token`，未解锁返回 `403`；
  - **群组与足迹隔离**：`CanAccessAsset` 禁止群组成员访问私密资产，`ShareAssetsToGroup` 拒绝分享私密资产，`SetAssetsPrivate(..., true)` 自动清理 `groupShares`，`buildFootprintsResponse` 增加 `a.IsPrivate` 防御过滤；
  - **移动端缓存与 Tab 同步**：`MediaAsset` 解析 `is_private` 并在 `getCachedAlbums`/`syncAlbums` 防御性过滤；`setAssetsPrivate` 立即清理 `_albumsMemCache` 与 `SharedPreferences` 缓存并触发 `albumsChangeRevision`，使 `AlbumsScreen` 与 `GalleryScreen` 实时同步移除私密照片；`authHeaders()` 在解锁态自动附带 `X-Private-Token`。
- **验证情况**：
  - `go test ./internal/app/album/... ./internal/gateway/native/...` 全部通过（含新增 `TestRouterPrivateAlbumFlow` 越权访问与群组隔离断言）。

## 2026-12-14（全量对齐 `docs/*`：媒体创建时间 2 年冷归档与按用户 `Namespace` 逻辑隔离设计）

- **改动范围**：
  - `docs/oss-creation-time-cold-archive-design.md`
  - `docs/architecture.md`
  - `docs/app.md`
  - `docs/cost.md`
  - `docs/structure.md`
  - `docs/roadmap.md`
- **核心改动**：
  - 在 `docs/oss-creation-time-cold-archive-design.md` 新增第 5 节「按用户 `Namespace` 逻辑与物理路径隔离设计」，明确 `u_<owner_id>` 命名空间、`{namespace}/originals/{sha256}` 与 `{namespace}/thumbs/{sha256}` 路径隔离、`(namespace, hash)` 联合键与同用户内秒传去重、群组零拷贝共享及历史全局对象回退兼容；
  - 对齐 `docs/architecture.md`、`docs/app.md`、`docs/cost.md`、`docs/structure.md` 与 `docs/roadmap.md`，补充 `captured_at + 730 天` 转 `COLD_ARCHIVE`（先标准后转冷、缩略图永不降冷、对齐 180 天最低保存期）与 `Namespace` 演进规划，并新增 Phase 6 路线图条目。
- **验证情况**：
  - 已核对 `docs/` 全部 14 份文档，术语、路径规范、存储期约束与互相引用均已对齐（待设计评审确认后进入代码实施）。

## 2026-12-11（补充阿里云 OSS 同地域 ECS 内网访问场景与无 ECS 部署选型说明）

- **改动范围**：
  - `docs/cost.md`
- **核心改动**：
  - 在 `docs/cost.md` 新增 `4.1 哪些功能需要同地域 ECS 走内网读 OSS？（vs APK 直连 OSS）` 小节，明确区分 APK `Presigned Put/Get` 直连 OSS 与需要同地域 ECS 内网读取 OSS 的 3 类场景（固定带宽代理下载、缩略图缓存未命中/重装恢复/兜底转码、跨节点迁移与校验），并补充无同地域 ECS（跨云或本地 NAS 部署）时的存储选型与流量计费建议。
- **验证情况**：
  - 文档变更，已核对与 `docs/architecture.md` 第 10 节表述一致。

## 2026-12-11（新增私密相册功能：用户自定义密码、服务端隔离与端侧解锁管理）

- **改动范围**：
  - `server/internal/store/migrations/007_private_album.sql`
  - `server/internal/app/album/model.go`
  - `server/internal/app/album/service.go`
  - `server/internal/gateway/native/private_album.go`
  - `server/internal/gateway/native/router.go`
  - `server/internal/gateway/native/router_test.go`
  - `clients/mobile/lib/services/api_client.dart`
  - `clients/mobile/lib/screens/private_album_screen.dart`
  - `clients/mobile/lib/screens/albums_screen.dart`
  - `clients/mobile/lib/screens/gallery_screen.dart`
- **核心改动**：
  - **数据库与服务端隔离**：新增 `users.private_pin_hash`（bcrypt 哈希）与 `media_assets.is_private`，`SyncChanges`、智能相册统计、相似图与城市足迹自动排除私密照片；
  - **私密相册鉴权接口**：新增 `/app/v1/albums/private/status`、`pin`、`unlock`（签发 15 分钟有效期 HMAC `X-Private-Token`）、`assets`（查询与移入/移出）；
  - **移动端交互**：在相册页新增「私密相册」入口（首次设置自定义密码，后续需输入密码解锁），支持修改密码、随时锁定、图库与相册多选「私密」移入及私密相册内「移出私密 / 下载 / 删除」。
- **验证情况**：
  - 服务端 `make test-server` 全部通过（含新增 `TestRouterPrivateAlbumFlow`，`TestDriver_LiveOSSConnectivity` 因无 `config.yaml` 跳过）；
  - 已推送至 `main` 触发 CI 执行全量测试与多端构建发布。

## 2026-12-11（扩充海外旅行城市库修复原始坐标分组、全部照片列表支持右侧直接拖动快速滚动）

- **改动范围**：
  - `clients/mobile/lib/services/media_metadata.dart`
  - `clients/mobile/lib/services/api_client.dart`
  - `clients/mobile/lib/widgets/fast_draggable_scrollbar.dart`
  - `clients/mobile/lib/screens/albums_screen.dart`
  - `clients/mobile/lib/screens/local_picker_screen.dart`
- **核心改动**：
  - **地点原始坐标修复**：`_offlineCities` 补充东南亚/日韩/欧美常见旅行城市（含泰国普吉岛、曼谷、清迈等），`MediaAsset.displayLocation` 与 `AlbumsScreen._cityGroupName` 对仅有原始坐标的已上传记录在展示与分组时自动重解析城市名，兜底统一归为「其他地点」而非截取经度字符串；
  - **全照片列表右侧拖动滚动**：新增通用组件 `FastDraggableScrollbar`，接入相册详情列表（`_AlbumCategoryDetailScreen`）与本地上传选图列表（`LocalPickerScreen`），配合图库首页原有时间轴，实现全部照片列表均可直接拖动右侧滚动条快速移动并显示当前年月浮窗。
- **验证情况**：
  - 已推送至 `main` 触发 CI 执行 Flutter 测试与 APK 构建发布。

## 2026-12-10（离线城市定位库扩容、全量备份断点续传、选图年份快跳、人物防建筑误判、边缘手势退出确认与列表缓存）

- **改动范围**：
  - `clients/mobile/lib/services/media_metadata.dart`
  - `clients/mobile/android/app/src/main/kotlin/com/example/meshimage_mobile/MainActivity.kt`
  - `clients/mobile/lib/services/backup_sync_service.dart`
  - `clients/mobile/lib/screens/backup_screen.dart`
  - `clients/mobile/lib/screens/local_picker_screen.dart`
  - `clients/mobile/lib/main.dart`
  - `clients/mobile/lib/services/api_client.dart`
  - `clients/mobile/lib/screens/gallery_screen.dart`
  - `clients/mobile/lib/screens/albums_screen.dart`
- **核心改动**：
  - **离线城市库扩容**：`_offlineCities` 扩充国内主要地级市（含廊坊、保定、唐山、石家庄、佛山、惠州等）并将匹配半径放宽至 `1.25°`，减少偏离主城中心时回退为 `116.6453°E` 原始经纬度；
  - **全量备份断点续传**：`BackupSyncService` 持久化扫描进度断点（`total/processed/queued/skipped/paused`），支持中途暂停或退出后在 `BackupScreen` 查看进度并点击「继续备份」或「重新开始」；
  - **选图快速跳转年份**：`LocalPickerScreen` 新增年份快跳栏（「最新 / 2025 / 2024 / ...」），通过二分查找直接定位到指定年份媒体区间；
  - **人物识别防建筑误判**：`MainActivity.detectFacesInImage` 将置信度阈值提至 `0.50f`、限制最小眼距 `minEyeDist`，并增加 YCbCr 肤色比例校验（灰度图提高置信度门槛至 `0.56f`），过滤建筑对称窗户/立面误检；
  - **边缘手势退出确认**：`main.dart` 根视图接入 `PopScope` 与各 Tab `navigatorKey`，子页面正常右滑返回，处于根页面时边缘左滑/右滑弹出「退出应用」二次确认；
  - **相册与照片列表缓存**：`MeshImageApiClient` 缓存 `syncAlbums` 列表到内存与 `SharedPreferences`，`GalleryScreen` 与 `AlbumsScreen` 优先秒开本地缓存并在后台静默刷新。
- **验证情况**：
  - 已推送至 `main` 触发 CI 执行 Flutter 测试与 APK 构建发布。

## 2026-12-10（修复 Android 10+ 媒体位置权限与 MediaStore.setRequireOriginal GPS 读取）

- **改动范围**：
  - `clients/mobile/android/app/src/main/kotlin/com/example/meshimage_mobile/MainActivity.kt`
  - `clients/mobile/lib/services/media_metadata.dart`
  - `clients/mobile/lib/screens/local_picker_screen.dart`
  - `clients/mobile/lib/services/backup_sync_service.dart`
- **核心改动**：
  - 在 Android 原生侧新增 `ensureMediaLocationPermission`（显式检查并申请 `ACCESS_MEDIA_LOCATION` 权限）与 `readOriginalMediaLocation`（通过 `MediaStore.setRequireOriginal` + `ExifInterface` / `MediaMetadataRetriever` 读取未脱敏的原始 GPS 经纬度）；
  - `resolveAssetMetadata` 在纯 Dart EXIF 与 `latlngAsync()` 未取到坐标时自动回退原生 `readOriginalMediaLocation`；
  - 在上传链路记录 `GEO` 精简日志到 `AppLogger`，便于后续日志排查。
- **验证情况**：
  - 已推送至 `main` 触发 CI 执行 Flutter 测试与 APK 构建发布。

## 2026-12-10（仅图片视频列表保留下拉刷新、足迹默认全览、传输一键续传、截屏人物与文档卡证识别增强）

- **改动范围**：
  - `clients/mobile/lib/screens/settings_screen.dart`
  - `clients/mobile/lib/screens/albums_screen.dart`
  - `clients/mobile/lib/screens/city_footprints_screen.dart`
  - `clients/mobile/lib/screens/transfers_screen.dart`
  - `clients/mobile/lib/services/transfer_manager.dart`
  - `clients/mobile/lib/screens/local_picker_screen.dart`
  - `clients/mobile/lib/services/backup_sync_service.dart`
  - `clients/mobile/lib/services/media_metadata.dart`
  - `clients/mobile/android/app/src/main/kotlin/com/example/meshimage_mobile/MainActivity.kt`
  - `server/internal/app/album/service.go`
- **核心改动**：
  - **下拉刷新收敛**：移除设置页与相册概览页的 `CupertinoSliverRefreshControl`，仅在图库照片视频列表（`GalleryScreen`）与相册内照片视频列表（`_AlbumDetailScreen`）保留下拉刷新；
  - **足迹默认全览**：`CityFootprintsScreen` 默认以全览模式（`Matrix4.identity()`，Tier 2）打开，不再默认聚焦当前城市（仍保留右上角「当前 / 全览」快捷切换）；
  - **批量续传**：`TransferManager` 新增 `resumeAllPaused`，`TransfersScreen` 存在已暂停任务时展示「全部续传」横幅按钮，支持按全部/上传/下载标签页一键续传；
  - **截屏人物识别**：`BackupSyncService` 与 `LocalPickerScreen` 对截屏图片同样执行 `detectOsFaces`（`MainActivity.detectFacesInImage` 最大边长提至 `1080px`、阈值 `0.40f`），命中人脸后保留 `is_screenshot` 并写入 `face_count` / `has_person`；服务端 `assetBelongsToCategory` 对 `people` 分类同步匹配 `ExifJSON` 中的人脸标记，使含人物截屏同时归入截屏与人物相册；
  - **文档与卡证识别增强**：优化中英文关键词边界匹配（避免 `concert`/`landscape`/`doctor` 误判），并在 Android 原生新增 `analyzeImageContent` 轻量像素启发式分析（亮白低饱和纸张比例 + 文字锐利边缘密度 + 证件长宽比），对无关键词的拍照文档与卡证进行端侧自动归类。
- **验证情况**：
  - 服务端 `make test-server` 全部通过（仅 `TestDriver_LiveOSSConnectivity` 因无 `config.yaml` 跳过）；
  - 已推送至 `main` 触发 CI 执行全量测试与多端构建发布。

## 2026-12-10（城市足迹增加本地缓存，修复双指缩放误触页面滚动）

- **改动范围**：
  - `clients/mobile/lib/services/api_client.dart`
  - `clients/mobile/lib/screens/city_footprints_screen.dart`
- **核心改动**：
  - `FootprintsSummary`、`CountryFootprintStat`、`CityFootprint` 新增 `toJson()`，`CityFootprintsScreen` 使用 `SharedPreferences` 本地缓存各国家足迹数据与当前终端定位城市坐标，再次进入秒开并在弱网/离线时保留缓存展示，后台静默对比刷新；
  - 在地图画布外层通过 `Listener` 追踪多指触控状态，触控地图期间将外层 `CustomScrollView` 切换为 `NeverScrollableScrollPhysics()`，彻底隔离外层垂直滚动对单指平移与双指缩放的抢占误触，同时避免程序化矩阵聚焦重入 `setState`。
- **验证情况**：
  - 已推送至 `main` 触发 CI 执行 Flutter 测试与 APK 发布。

## 2026-12-10（城市足迹默认聚焦当前终端城市，缩小地图时按三级 LOD 逐步渲染并移除下拉刷新）

- **改动范围**：
  - `clients/mobile/lib/screens/city_footprints_screen.dart`
- **核心改动**：
  - 打开城市足迹时自动读取手机近期带 GPS 照片解析当前所在城市（无额外权限弹窗，无则回退照片最多城市），默认 `4.0x` 聚焦当前城市；
  - 新增分级 LOD 渐进栅格化：`scale >= 2.8` 仅渲染当前城市及周边（约 5.5° 范围）、`1.6 <= scale < 2.8` 扩展至区域（13.5°）、`< 1.6` 渲染全量城市区块，每级缓存独立 `3.5x` `ui.Image` 纹理；右上角提供「当前 / 全览」快捷切换；
  - 移除 `CupertinoSliverRefreshControl` 下拉刷新，避免与地图拖拽手势冲突（保留右上角刷新按钮）。
- **验证情况**：
  - 已推送至 `main` 触发 CI 执行 Flutter 测试与 APK 发布。

## 2026-12-10（城市足迹地图改为纯色无文字区块 + 离线栅格化 GPU 纹理极速缩放）

- **改动范围**：
  - `clients/mobile/lib/screens/city_footprints_screen.dart`
- **核心改动**：
  - 移除地图画布上的城市文字标注与点击拦截，仅保留纯色城市区块填色（下钻查看照片统一通过下方城市列表点击）；
  - 将 370 个城市多边形在首次加载时一次性离屏栅格化为 `2.5x` 高清 `ui.Image` GPU 纹理并包裹 `RepaintBoundary`，双指缩放/拖拽每帧仅绘制单张纹理，彻底消除矢量重绘卡顿。
- **验证情况**：
  - 已推送至 `main` 触发 CI 验证与 APK 构建发布。

## 2026-12-10（城市足迹地图升级为真实地级市行政区块填色）

- **改动范围**：
  - 离线边界资源：`clients/mobile/assets/maps/china_cities.json`、`server/internal/gateway/native/ui/china_cities.json`（370 个中国地级市/直辖市/港澳台简化多边形区块，约 222KB）
  - 服务端与 Web：`server/internal/gateway/native/router.go`、`server/internal/gateway/native/ui/myphoto.html`
  - 客户端 APK：`clients/mobile/pubspec.yaml`、`clients/mobile/lib/screens/city_footprints_screen.dart`
- **核心改动**：
  - 将城市足迹地图由圆点标记升级为**真实城市行政区块多边形填色**，未点亮城市呈浅灰描边区块，已点亮城市按照片数 4 档热力色填充整块城市区域，并支持 `Path.contains` 点击城市区块与双指高倍率缩放；
  - 使用 `ui.PictureRecorder` 预录制 370 个城市区块并缓存 `Path` 几何对象，缩放/平移重绘耗时 `< 0.1ms`（单次 GPU `drawPicture` 调用），同时点击命中复用缓存 `Path`，零重复计算；
  - 服务端新增 `GET /app/v1/albums/footprints/map` 提供离线轻量化矢量区块，Web 端同步渲染交互式 SVG 城市区块地图。
- **验证情况**：
  - `make test-server` 与 `make test-web` 通过；重新构建部署 `meshimage-control-plane` 至集群并推送 CI 验证发布。

## 2026-12-10（城市足迹设计文档、服务端足迹聚合接口与 APK/Web 矢量热力地图实现）

- **改动范围**：
  - 设计文档：`docs/city-footprint-design.md`
  - 服务端与 Web：`server/internal/gateway/native/footprints.go`、`server/internal/gateway/native/router.go`、`server/internal/gateway/native/router_test.go`、`server/internal/gateway/native/ui/myphoto.html`
  - 客户端 APK：`clients/mobile/lib/services/api_client.dart`、`clients/mobile/lib/screens/city_footprints_screen.dart`、`clients/mobile/lib/screens/albums_screen.dart`、`clients/mobile/test/api_client_test.dart`
- **核心改动**：
  - 先产出 `docs/city-footprint-design.md` 完成性能与架构设计；
  - 服务端新增 `GET /app/v1/albums/footprints?country=CN`，归一化中英文城市与坐标后缀，计算国家去过城市占比与 5 档热力分级；
  - APK 端在「相册 → 地点」顶部新增「城市足迹」入口，使用零依赖 `CustomPainter` + `InteractiveViewer` 绘制轻量矢量底图与城市热力区块（照片越多颜色越深），支持切换国家（默认中国）、查看点亮百分比与点击城市下钻照片，同时修正 `_cityGroupName` 对带坐标后缀地点的提取；
  - Web 端 `MyPhoto` 地点视图同步增加国家切换与城市足迹看板。
- **验证情况**：
  - `make test-server`（含新增 `TestRouterCityFootprintsEndpoint`）与 `make test-web` 通过；
  - 修正 `api_client_test.dart` 中 `getCityFootprints` mock 响应的 `utf-8` 响应头，并补齐 `clients/mobile/lib/main.dart` 的 `dart:async` 导入后重新触发 CI。

## 2026-12-10（APK 同步前检测非 Wi-Fi 网络并弹窗确认）

- **改动范围**：
  - `clients/mobile/android/app/src/main/AndroidManifest.xml`
  - `clients/mobile/android/app/src/main/kotlin/com/example/meshimage_mobile/MainActivity.kt`
  - `clients/mobile/lib/services/backup_sync_service.dart`
  - `clients/mobile/lib/screens/backup_screen.dart`
  - `clients/mobile/lib/screens/local_picker_screen.dart`
  - `clients/mobile/test/api_client_test.dart`
- **核心改动**：
  - 声明 `ACCESS_NETWORK_STATE` 权限并在 `MainActivity.kt` 新增 `isWifiConnected` 原生检测（基于 `ConnectivityManager` / `NetworkCapabilities.TRANSPORT_WIFI`）；
  - 点击「全部备份」或「自选上传」前检测非 Wi-Fi 时弹窗提示「当前为移动网络，是否继续同步？」；后台自动同步在非 Wi-Fi 下自动跳过以节省流量。
- **验证情况**：
  - 已在 `clients/mobile/test/api_client_test.dart` 补充 `isWifiConnected` 单元测试；改动已保存至 `dev`。

## 2026-12-10（APK 新增「新照片自动同步」持久化开关并继续精简全局按钮与提示文案）

- **改动范围**：
  - `clients/mobile/lib/services/backup_sync_service.dart`
  - `clients/mobile/lib/screens/backup_screen.dart`
  - `clients/mobile/lib/main.dart`
  - `clients/mobile/lib/screens/albums_screen.dart`、`clients/mobile/lib/services/hot_update.dart`、`clients/mobile/lib/services/oidc_service.dart`
  - `server/internal/gateway/native/ui/index.html`
  - `clients/mobile/test/api_client_test.dart`
- **核心改动**：
  - 抽取 `BackupSyncService` 管理全量同步配置持久化（`autoSyncNewMedia` 与截图/文档/证件照三个过滤开关）及增量同步执行；开启「新照片自动同步」后在应用启动/登录与系统相册变更回调时自动增量同步新照片；
  - 精简 `BackupScreen`、报错提示与管理端 `index.html` 文案。
- **验证情况**：
  - `make test-server` 与 `make test-web` 通过；`clients/mobile/test/api_client_test.dart` 补充 `BackupSyncService` 设置持久化单测。

## 2026-12-10（APK 全量同步增加截图/文档/证件照开关，并调用系统原生人脸识别标记人物）

- **改动范围**：
  - `clients/mobile/android/app/src/main/kotlin/com/example/meshimage_mobile/MainActivity.kt`
  - `clients/mobile/lib/services/media_metadata.dart`
  - `clients/mobile/lib/services/api_client.dart`
  - `clients/mobile/lib/screens/backup_screen.dart`
  - `clients/mobile/lib/screens/local_picker_screen.dart`
  - `clients/mobile/test/api_client_test.dart`
- **核心改动**：
  1. **全量同步分类过滤开关（默认全部勾选）**：
     - 在「备份 → 自动备份」卡片新增「同步截图」「同步文档类图片」「同步证件照」三个开关，默认均为开启；关闭某一项后全量同步会自动跳过对应类型。
  2. **系统原生离线人脸识别（`android.media.FaceDetector`）**：
     - 在 `MainActivity.kt` 新增 `detectFaces`，利用 Android 系统内置 `android.media.FaceDetector`（降采样 `RGB_565`、零第三方模型体积、完全离线）在上传同步照片时识别人脸；
     - 识别到人脸后写入 `exif_json`（`face_count` / `has_person`）并归入 `people`（人物）相册，同时 `MediaAsset.matchesAlbumCategory('people')` 也兼容读取 `hasPersonExif`。
- **验证情况**：
  - 已在 `clients/mobile/test/api_client_test.dart` 补充分类过滤与人物 EXIF 单元测试；改动已保存至 `dev`，待触发 CI 验证与打包。

## 2026-12-10（APK 相册「地点」按城市二级分组，图库「年/月」分类支持整组下载）

- **改动范围**：
  - `clients/mobile/lib/screens/albums_screen.dart`
  - `clients/mobile/lib/screens/gallery_screen.dart`
- **核心改动**：
  1. **相册「地点」按城市二级分组**：
     - 点进「地点」时优先展示城市封面卡片网格（如 `广州 (12)`），点击城市卡片后再进入该城市的日期分组图片列表，支持多选、下载与删除。
  2. **图库「年 / 月」支持整组下载**：
     - 切换到「年」或「月」时间轴刻度时，每个年份/月份分组标题栏右侧增加「下载」按钮，确认后将该年或该月全部媒体批量加入下载队列。
- **验证情况**：
  - 改动已提交至 `dev` 分支，待触发 CI 执行 Flutter 测试与 APK 构建发布。

## 2026-12-09（修复服务重启后已接入的外部云存储/OSS 实例与系统配置未从 PostgreSQL 恢复的问题）

- **改动范围**：
  - `server/internal/control/config/store.go`
  - `server/internal/gateway/native/router.go`
  - `server/internal/gateway/native/router_test.go`
  - `server/cmd/control-plane/main.go`
- **根因定位**：
  - `config.NewManager()` 启动时只初始化了内存 map，未从 PostgreSQL `system_configs` 与 `storage_credentials` 表加载已有数据；且 `control-plane` 启动时未将持久化在库里的云存储实例重新注册为集群节点与驱动，导致 Pod 每次重启后控制台「阿里云 OSS / 云存储」列表显示为空。
- **核心改动**：
  - `config.NewManager()` 新增 `loadFromDB()`，启动时自动从 `system_configs` 和 `storage_credentials` 加载所有系统配置与加密云存储凭据，并修正 `SaveCredential` 在 `ON CONFLICT (name) DO UPDATE` 时内存 ID 与数据库 ID 同步；
  - 新增 `RestorePersistedCloudStorages()` 并在 `control-plane` 启动时调用，自动恢复所有外部云存储节点、驱动与配额配置。
- **验证情况**：
  - `make test-server`（含新增 `TestRestorePersistedCloudStorages`）全部通过；
  - 已重新构建并滚动更新 `meshimage-control-plane` 镜像到集群。

## 2026-12-09（Web 端标准 OIDC PKCE 静默单点登录 `prompt=none`）

- **改动范围**：
  - `server/internal/gateway/native/ui/index.html`
  - `server/internal/gateway/native/ui/myphoto.html`
- **核心改动**：
  - 当页面无本地 JWT 时，在每个浏览器标签页首次访问时自动发起一次标准 OIDC Authorization Code + PKCE 静默授权（`prompt=none`），实现 `https://meshimage.kutu.ltd/` 与 `https://myphoto.kutu.ltd/` 之间的跨子域无感 SSO 登录，且不在 URL 中传递 Token；
  - 正确处理 `login_required` / `interaction_required` / `consent_required` 回调并保留显式退出登录防循环标记。
- **验证情况**：
  - `make test-server`、`make test-web` 全部通过；
  - 已重新构建并滚动部署 `meshimage-control-plane` 容器镜像至集群。

## 2026-12-09（APK 诊断日志上报与相册归位链路追踪、Web/APK 登录页折叠账密、文案全面简化）

- **改动范围**：
  - 服务端与 Web：`server/internal/gateway/native/router.go`、`server/internal/gateway/native/router_test.go`、`server/internal/gateway/native/ui/index.html`、`server/internal/gateway/native/ui/myphoto.html`
  - 客户端 APK：`clients/mobile/android/app/src/main/kotlin/com/example/meshimage_mobile/MainActivity.kt`、`clients/mobile/lib/services/app_logger.dart`、`clients/mobile/lib/services/api_client.dart`、`clients/mobile/lib/services/transfer_manager.dart`、`clients/mobile/lib/services/oidc_service.dart`、`clients/mobile/lib/screens/settings_screen.dart`、`clients/mobile/lib/screens/server_setup_screen.dart`、`clients/mobile/lib/screens/local_picker_screen.dart`、`clients/mobile/lib/screens/backup_screen.dart`、`clients/mobile/lib/screens/transfers_screen.dart`、`clients/mobile/lib/widgets/sync_error_view.dart`、`clients/mobile/lib/main.dart`、`clients/mobile/test/api_client_test.dart`
- **核心改动**：
  1. **APK 诊断日志采集与自动/手动上报**：
     - 服务端新增 `POST /app/v1/logs`（接收客户端诊断日志、脱敏敏感头、输出 `[CLIENT_LOG]` 到服务端日志并保留最近 100 批内存环形缓存）与 `GET /api/v1/admin/app/logs`（管理员查询）；
     - Android 原生层新增 `inspectDeviceMediaLayout` 与 `saveToGalleryDetailed`，采集设备型号、`MediaStore` 图像/视频桶分布、`DCIM`/`Pictures` 目录与每一步 `cr.insert`/`IS_PENDING=0`/回查校验的真实 `RELATIVE_PATH`/`BUCKET_DISPLAY_NAME`；
     - Flutter 新增持久化环形日志服务 `AppLogger`，下载保存到相册后自动防抖上报追踪日志，并在设置页提供“上报日志 / 本地日志”入口。
  2. **管理端 MyPhoto 跳转链接修正**：
     - `server/internal/gateway/native/ui/index.html` 新增 `resolveMyPhotoUrl()`，在 `https://meshimage.kutu.ltd/` 等无端口域名访问时将右上角 `MyPhoto` 按钮与跳转链接正确指向 `https://myphoto.kutu.ltd/`（局域网/带端口场景仍回落 `:8081/`）。
  3. **Web 与 APK 账号登录默认折叠**：
     - `index.html`、`myphoto.html` 与 `server_setup_screen.dart` 均优先展示 `OIDC 登录`，点击“账号登录”按钮后再展开用户名/密码输入框。
  4. **Web 与 APK 界面文案全面简化**：
     - 精简各页面提示、错误文案与卡片副标题为短句。
- **验证与发布**：
  - `make test-server`（含新增 `TestRouterClientLogUploadAndAdminRead`）与 `make test-web` 全部通过；
  - 已重新构建并滚动更新 `microk8s` 集群中的 `meshimage-control-plane` 镜像，准备合入 `main` 触发 GitHub Actions CI 全量构建发布。

## 2026-12-08（CI 按变更目录分情况增量测试与构建，仅改 APK 时跳过服务端/桌面/Web）

- **改动范围**：
  - `.github/workflows/release.yml`
- **核心改动**：
  - 将 `actions/checkout@v4` 配置 `fetch-depth: 0`，新增 `Detect Changed Components` 步骤，通过 `git -c core.quotepath=false diff --name-only` 对比 `github.event.before..github.sha` 自动判定受影响模块（`server`、`desktop`、`web`、`mobile`）：
    - 仅修改 `clients/mobile/*`（及 `docs/*` / `*.md` 等文档）时，仅安装 Java 21 与 Flutter、仅执行 `flutter test` 与 `flutter build apk --release`，跳过 Go / Node.js 环境配置与服务端/桌面端/Web 端的测试及构建。
    - 仅修改 `docs/*`、`*.md` 等文档时，跳过全部测试、构建与 Release 发布。
    - 手动触发（`workflow_dispatch`）、Tag 推送（`v*`）或修改共享配置（如 `.github/workflows/*`、`Makefile`、`deploy/*`）时保持全量测试与构建。
  - 新增 `Carry Forward Unchanged Release Assets` 步骤：部分模块跳过构建时，自动从上一个 `Latest` GitHub Release 拉取未变更端产物（如 `meshimage-desktop.exe`、`meshimage-desktop.exe.meta.json`、`control-plane-*`、`storage-agent-*`、`meshimage-web.zip`、`meshimage-android.apk*`）一并打包进新 Release，确保 `/api/v1/downloads` 与 `/api/v1/app/update` 所依赖的 `releases/latest/download/*` 与 `.meta.json` 始终完整且保留各自真实版本号。
- **验证情况**：
  - 本地已通过 Python `yaml.safe_load` 校验 `.github/workflows/release.yml` 语法合法；改动已保存在 `dev` 分支，待确认「要 ci」后合并推送 `main` 验证。

## 2026-12-08（修复 Android MediaStore 写入只读列导致保存失败回退及相机路径识别精准化）

- **改动范围**：
  - `clients/mobile/android/app/src/main/kotlin/com/example/meshimage_mobile/MainActivity.kt`
  - `clients/mobile/lib/services/transfer_manager.dart`
  - `clients/mobile/lib/screens/transfers_screen.dart`
- **根因定位**：
  - Android 11+ 分区存储中 `DATE_ADDED` 和 `DATE_MODIFIED` 属于系统只读列，此前 `saveMediaWithTimestamps()` 在 `insert`/`update(IS_PENDING=0)` 中写入这两列会触发异常被捕获并返回 `false`，导致回退到 `PhotoManager.editor` 且丢失 EXIF 注入与正确目录归位。
  - `detectDefaultCameraRelativePath()` 此前未按条件过滤，容易在最新媒体较少包含相机照片时误命中第三方 `DCIM/*` 子目录。
  - `TransferManager._saveDownloadedToGallery()` 此前在请求相册权限之前就先调用了相机目录识别。
- **核心实现说明**：
  - 从 `saveMediaWithTimestamps()` 的 `insert`/`publish` 中移除 `DATE_ADDED` 和 `DATE_MODIFIED`，`RELATIVE_PATH` 规范为 `"$cleanRel/"`，解除 `IS_PENDING` 后再尽力同步 `lastModified` 与 `DATE_TAKEN`。
  - `detectDefaultCameraRelativePath()` 改为通过 SQL `WHERE` 精准匹配 `Camera` / `相机` / `DCIM/Camera%` / `DCIM/100%`，并排除截图目录。
  - `TransferManager._saveDownloadedToGallery()` 先申请权限再识别目标相册，并在 `TransfersScreen` 完成记录副标题展示实际保存相册路径（如 `DCIM/Camera`）。
  - `saveMediaWithTimestamps()` 在写入 `MediaStore` 前检查目标相册下是否已存在同名非空媒体文件，避免重复下载生成 `(1)` 副本；若检测到由本应用写入的旧副本日期不对则自动替换更新。

---

## 2026-12-08（修复 local_picker_screen.dart 误插入 await 导致的编译错误）

- **改动范围**：`clients/mobile/lib/screens/local_picker_screen.dart`
- **说明**：移除 `if (paths.isEmpty)` `setState()` 内误替换的 `await` 块，保留外层的异步相机目录识别逻辑。

---

## 2026-12-08（自动识别本机默认相机相册并在下载/上传时对齐）

- **改动范围**：
  - `clients/mobile/android/app/src/main/kotlin/com/example/meshimage_mobile/MainActivity.kt`
  - `clients/mobile/lib/services/api_client.dart`
  - `clients/mobile/lib/services/transfer_manager.dart`
  - `clients/mobile/lib/screens/local_picker_screen.dart`
  - `clients/mobile/test/api_client_test.dart`
- **核心实现说明**：
  1. **本机默认相机相册识别**：
     - Android 原生 `meshimage/gallery` 新增 `detectCameraAlbum` 方法，优先查询本机 `MediaStore` 中的 `Camera` / `相机` / `DCIM/*`（自动排除截图目录如 `DCIM/Screenshots`），并结合文件系统目录兜底，返回当前机型实际的相机存储相对路径（如 `DCIM/Camera`、`DCIM/100ANDRO`、`DCIM`）。
     - `TransferManager` 暴露 `detectDefaultCameraAlbumRelativePath()`（带缓存及测试钩子）。
  2. **下载自动归位到本机相机相册**：
     - `MediaAsset` 新增 `belongsToCameraAlbum`（识别 `DCIM/*`、`Camera` 路径及带 `make`/`model` 相机 EXIF 的非截图照片）。
     - 下载归属于相机相册的媒体时自动调用 `detectDefaultCameraAlbumRelativePath()` 放回本机实际相机相册；微信、截图等非相机目录继续放回各自原路径或 `MyPhoto`。
  3. **上传默认定位对齐**：
     - `LocalPickerScreen` 打开时联动 `detectDefaultCameraAlbumRelativePath()` 识别非标准命名相机目录（如 `100ANDRO`）并默认打开。
- **测试与验证**：
  - 在 `api_client_test.dart` 新增相机相册识别、跨机型相机归位与截图/微信排除测试，提交后由 GitHub Actions CI 执行 `flutter test` 与 APK 编译验证。

---

## 2026-12-08（Android 原生 MediaStore 与 EXIF 写入修复无 EXIF 图片下载仍显示今天的问题）

- **改动范围**：
  - `clients/mobile/android/app/build.gradle.kts`
  - `clients/mobile/android/app/src/main/kotlin/com/example/meshimage_mobile/MainActivity.kt`
  - `clients/mobile/lib/services/transfer_manager.dart`
  - `clients/mobile/test/api_client_test.dart`
- **根因定位**：
  - 以 `TITANS_20261201_172931.jpg`（`id = 3`）为例，该文件为纯 JFIF 格式 JPEG，内部不含 EXIF `DateTimeOriginal`。
  - `photo_manager` 插件的 Android 原生实现 `IDBUtils.kt` 在插入 `MediaStore` 时始终把 `DATE_ADDED` 和 `DATE_MODIFIED` 设为当前系统秒级时间，在 `IS_PENDING = 0` 触发系统媒体扫描后，缺少 EXIF 的图片在系统相册中仍按当前日期归类为“今天”。
- **核心实现说明**：
  1. **新增 Android 原生通道 `meshimage/gallery` (`saveToGallery`)**：
     - 对不含 `TAG_DATETIME_ORIGINAL` 的 JPEG 图片，在写入前通过 `androidx.exifinterface.media.ExifInterface` 向临时副本注入 `DateTimeOriginal` / `DateTimeDigitized` / `DateTime`；
     - 插入 Android `MediaStore` 时将 `DATE_TAKEN`、`DATE_ADDED`、`DATE_MODIFIED` 全部设为原拍摄时间，解除 `IS_PENDING` 后再次同步底层文件 `lastModified` 与 `MediaStore` 日期列。
  2. **文件名日期兜底**：
     - `TransferManager._resolveCreationDate()` 在 `captured_at` 与 EXIF 均缺失时，补充解析文件名时间戳（如 `TITANS_20261201_172931.jpg`），并优先走原生通道保存 Android 媒体。
- **测试与验证**：
  - 在 `api_client_test.dart` 补充 `TITANS_20261201_172931.jpg` 文件名时间戳兜底测试，待提交后由 GitHub Actions CI 执行 `flutter test` 与 APK 编译验证。

---

## 2026-12-08（修复相似清理页 `_error` 类型错误并同步友好错误组件）

- **改动范围**：
  - `clients/mobile/lib/screens/albums_screen.dart`
  - `clients/mobile/lib/screens/gallery_screen.dart`
- **说明**：
  - 修复 `_SimilarGroupsScreenState._error` 仍为 `String?` 导致编译报错 `Object can't be assigned to String?` 的问题，统一改为 `Object? _error` 并接入 `SyncErrorStateCard`。

---

## 2026-12-08（会话无感续签、401 自动恢复与友好网络/同步错误提示）

- **改动范围**：
  - `server/internal/gateway/native/router.go`
  - `server/internal/gateway/native/router_test.go`
  - `clients/mobile/lib/services/api_client.dart`
  - `clients/mobile/lib/main.dart`
  - `clients/mobile/lib/widgets/sync_error_view.dart`
  - `clients/mobile/lib/screens/gallery_screen.dart`
  - `clients/mobile/lib/screens/albums_screen.dart`
  - `clients/mobile/lib/screens/server_setup_screen.dart`
  - `clients/mobile/test/api_client_test.dart`
- **根因定位**：
  - 服务端 JWT 默认有效期仅 24 小时且缺少续签接口，移动端启动时只判断本地 `meshimage_jwt_token` 非空便进入主页并吞掉 `getMe()` 的 401 异常，导致超过 24 小时重开 App 后 `syncAlbums` 持续报错 `Sync failed: 401` 且下拉刷新无法恢复。
  - `GalleryScreen` / `AlbumsScreen` 直接把原始异常 `e.toString()` 显示在顶部小红字里，断网或 401 时无中文友好说明、无重试/重新登录按钮，空数据时还误显示「暂无媒体」。
- **核心实现说明**：
  1. **服务端长效会话与续签**（`router.go`、`router_test.go`）：
     - 将会话 JWT 有效期从 24 小时延长至 30 天（`30*24*time.Hour`）；
     - 新增 `POST /app/v1/auth/refresh` 鉴权接口用于签发新 JWT 并返回最新用户信息，补充单元测试 `TestAuthRefreshEndpoint`。
  2. **客户端自动续签与 401/断网区分**（`api_client.dart`、`main.dart`、`server_setup_screen.dart`）：
     - 新增 `ApiException`（区分 `isUnauthorized` / `isNetworkError` / `statusCode`）、15 秒超时包装与 `friendlyApiErrorMessage()`，新增 `refreshSession()`（兼容旧服务 404 时降级校验 `/auth/me`）。
     - `MeshImageApp` 引入 `WidgetsBindingObserver`，启动与回到前台时自动调用 `refreshSession()` 并持久化新 token；仅在明确收到 401 时清理失效 token 跳转登录页并提示「登录状态已过期，请重新登录」，断网时保留本地登录态。
  3. **友好错误提示 UI**（`sync_error_view.dart`、`gallery_screen.dart`、`albums_screen.dart`）：
     - 新增共享组件 `SyncErrorBanner` 与 `SyncErrorStateCard`：区分断网/超时、登录过期与其他异常，提供「重试」「重新登录」按钮；首次同步失败且本地无列表数据时展示居中错误卡片而非「暂无媒体」；补充相册分类详情页 `_refresh()` 的异常捕获与错误横幅。
- **测试与验证**：
  - `make test-server`（含新增 `TestAuthRefreshEndpoint`）与 `make test-web` 全部通过；
  - `api_client_test.dart` 新增 401、断网、`refreshSession()` 单元测试，待 CI 执行 `flutter test`。

---

## 2026-12-08（下载保存至系统相册保留原拍摄时间）

- **改动范围**：
  - `clients/mobile/lib/services/transfer_manager.dart`
  - `clients/mobile/pubspec.yaml`
  - `clients/mobile/test/api_client_test.dart`
- **根因与修复**：
  - 此前 `PhotoManager.editor.saveImageWithPath` / `saveVideo` 未传 `creationDate`，Android MediaStore 新建条目时默认将 `DATE_TAKEN`/`DATE_MODIFIED` 置为当前下载时间，导致从其他手机上传的相机照片下载后在系统相册中显示为“今天”。
  - `TransferTask` 新增持久化字段 `capturedAt`，新增 `_resolveCreationDate()` 优先读取资产 `captured_at`（缺失时再从文件 EXIF/MP4 头提取），在保存前同步更新文件 `lastModified` 并将 `creationDate` 传入 `PhotoManager.editor.saveImageWithPath` / `saveVideo`。
  - `pubspec.yaml` 将 `photo_manager` 下限提升至 `^3.11.0`（对应 `pubspec.lock` 已锁定的 `3.12.0`）。
  - 在 `api_client_test.dart` 补充 `creationDate` 传递校验。
- **测试与验证**：
  - 本机未安装 Flutter SDK，`flutter test` 由推送合并 `main` 后触发的 GitHub Actions CI 执行验证。

---

## 2026-12-07（下载优先放回原相册、上传默认打开原相册并重构相册选择器 UI）

- **改动范围**：
  - `clients/mobile/lib/services/api_client.dart`
  - `clients/mobile/lib/services/transfer_manager.dart`
  - `clients/mobile/lib/screens/local_picker_screen.dart`
  - `clients/mobile/test/api_client_test.dart`
- **核心实现说明**：
  1. **下载优先放回原相册**：
     - `MediaAsset` 新增 `originalRelativePath` 解析上传时写入 `exif_json.relative_path` 的原始目录；`TransferTask` 持久化 `relativePath` 字段。
     - `TransferManager.resolveTargetGalleryRelativePath()` 校验 Android MediaStore 合法根目录（图片允许 `DCIM` / `Pictures`，视频允许 `DCIM` / `Movies` / `Pictures`），优先放回原相册目录；若为空或不合法（或保存失败），自动回退到 `Pictures/MyPhoto` / `Movies/MyPhoto`。
  2. **上传默认打开原相册**：
     - `LocalPickerScreen._loadLocalAssets()` 统计各本地相册数量并过滤空相册，默认优先选中系统相机原相册（`Camera` / `相机` / `DCIM` / `Camera Roll` / `胶卷`），无原相册时再回退 `全部`。
  3. **优化上传相册列表 UI**：
     - 替换原先简陋的 `CupertinoActionSheet` 纯文本弹窗，改为圆角底部抽屉式相册列表（顶部拖拽条、标题与相册总数统计、封面缩略图预览、`原相册` 徽章、媒体计数、高亮边框及蓝色勾选态），并同步美化导航栏顶部相册切换胶囊按钮。
- **测试与验证**：
  - 在 `api_client_test.dart` 更新并扩展下载回原相册与路径清洗测试；本机未安装 Flutter SDK，`flutter test` 待提交后由 GitHub Actions CI 验证。

---

## 2026-12-07（APK 下载完成后自动保存至手机系统相册）

- **改动范围**：
  - `clients/mobile/lib/services/transfer_manager.dart`
  - `clients/mobile/android/app/src/main/AndroidManifest.xml`
  - `clients/mobile/test/api_client_test.dart`
- **根因定位**：
  - `_runDownloadTask()` 仅将文件下载重命名为本地缓存路径（Android 10+ 分区存储下 `/storage/emulated/0/Download/MyPhoto` 不可直接创建，会静默回退到 `Directory.systemTemp/myphoto_downloads` 应用私有缓存），且未调用系统 `MediaStore` / 相册保存接口，导致系统相册无法扫描到已下载照片/视频。
- **核心实现说明**：
  - 在 `TransferManager` 新增 `_saveDownloadedToGallery()` 与 `_finalizeDownload()`：下载完成（含断点续传完成、命中本地去重复用）后，通过 `PhotoManager.requestPermissionExtend()` 校验权限并分别调用 `PhotoManager.editor.saveImageWithPath(..., relativePath: 'Pictures/MyPhoto')` 与 `PhotoManager.editor.saveVideo(..., relativePath: 'Movies/MyPhoto')` 写入系统相册；保存失败时在任务中保留明确权限提示。
  - 在 `AndroidManifest.xml` 补充 `WRITE_EXTERNAL_STORAGE`（`maxSdkVersion="29"`）兼容 Android 9 及以下设备。
  - 在 `api_client_test.dart` 新增下载完成后保存图片/视频到系统相册的单元测试（通过 `createForTest(saveToGallery: ...)` hook 验证）。
- **测试与验证**：
  - 本机未安装 Flutter SDK，`flutter test` 待推送触发 GitHub Actions CI 后由 CI 执行验证。

---

## 2026-12-07（移动端/Web 端空格填充哈希 `.trim()` 兜底与控制面镜像同步）

- **改动范围**：
  - `clients/mobile/lib/services/api_client.dart`
  - `clients/mobile/test/api_client_test.dart`
  - `server/internal/gateway/native/ui/myphoto.html`
- **根因与修复**：
  - 当数据库 `CHAR(64)` 空哈希（64 个 `0x20` 空格）经旧版服务下发时，客户端直接判断 `pairedVideoHash.isNotEmpty`（或 JS 真值判断）会把普通静态图误判为实况图（例如 `2026-12-01` 上传的 `TITANS_20261201_172931.jpg`）。
  - 在 `MediaAsset.fromJson()` 与 `isLivePhoto` 中对 `pairedVideoHash`、`primaryObjectHash`、`thumbSmHash`、`thumbMdHash` 统一执行 `.trim()`，并在 `api_client_test.dart` 新增 64 空格填充哈希测试用例。
  - 在 `myphoto.html` 新增 `normalizeAssetHashes()`，在 `loadGallery()` 与 `openLightbox()` 合并资产数据时统一清洗哈希首尾空白。
- **测试与验证**：
  - `make test-server` / `make test-web` 全量通过，`myphoto.html` 脚本语法校验通过。
  - 重新构建 `localhost:32000/meshimage-control-plane:latest` 并滚动重启 k8s `meshimage-control-plane`，触发 `006_trim_char_hashes_and_size.sql` 迁移。

---

## 2026-12-07（移动端/Web 端实况图播放、格式展示优化与服务端回填晋升）

- **改动范围**：
  - `clients/mobile/lib/screens/asset_viewer_screen.dart`
  - `clients/mobile/lib/screens/gallery_screen.dart`
  - `clients/mobile/lib/screens/albums_screen.dart`
  - `clients/mobile/lib/widgets/asset_metadata_sheet.dart`
  - `server/internal/app/album/service.go`
  - `server/internal/app/album/service_test.go`
  - `server/internal/gateway/native/ui/myphoto.html`
- **问题定位**：
  - 实况图（如 Android Motion Photo）主图在物理存储上本身是内嵌 MP4 的 JPEG 容器（`mime_type: image/jpeg`、`format: JPEG`），上传后服务端已正确写入 `media_type: live_photo` 与 `paired_video_hash`；但移动端 `AssetViewerScreen` 仅在 `mediaType == 'video'` 时初始化播放器，`live_photo` 始终只渲染静态原图与无交互的 `实况` 标签，未调用 `/media/v1/assets/{id}/motion`。
  - 移动端和 Web 端详情面板仅拼接 `format` 与 `mime_type`（显示为 `JPEG · image/jpeg`），未标注实况伴生视频；Web 端上传也未提取 Motion Photo 嵌入 MP4；服务端 `backfillAssetMetadata()` 补齐 `paired_video_hash` 时未将 `media_type` 从 `photo` 同步晋升为 `live_photo`。
- **核心实现说明**：
  1. **移动端实况图播放与角标**：
     - `AssetViewerScreen` 复用 `_initVideo(variant: 'motion')` / `_disposeVideo()` 增加 `_livePlaying` 控制，支持**点击左上角 `实况 / LIVE` 徽章**切换循环播放或**长按画面**播放实况视频，切页或删除时自动清理播放器。
     - `GalleryScreen`（日视图）与 `AlbumsScreen` 网格卡片为 `asset.isLivePhoto` 增加实况徽章。
  2. **格式元信息清晰标注**：
     - `asset_metadata_sheet.dart` 与 `myphoto.html` 的 `fillInspector()` 在实况图场景下将格式展示为 `实况照片 (JPEG + MP4) · image/jpeg`。
  3. **Web 端实况图上传与网格角标**：
     - `myphoto.html` 新增 `extractMotionVideoWeb()`（支持 XMP `MicroVideoOffset`/`MotionPhoto`/`Item:Length`、ISO BMFF `ftyp` 扫描及 `EOI` 反向扫描）和复用上传辅助函数 `uploadAuxBlobWeb()`，并在网格卡片显示 `◎ 实况` 角标。
  4. **服务端幂等回填晋升**（`service.go` / `service_test.go`）：
     - `backfillAssetMetadata()` 在补全 `paired_video_hash` 时同步将原 `photo` 晋升为 `live_photo`，并在 `CommitAsset` 的 `UPDATE media_assets` SQL 中落盘 `media_type`；新增单元测试覆盖。
- **测试与验证**：
  - `make test-server` — 全部通过
  - `make test-web` — 全部通过（2/2）
  - `myphoto.html` 内嵌脚本通过 `node` `Function` 语法校验
  - 移动端 `flutter test` 因本机未安装 Flutter SDK 跳过，待推送后由 GitHub Actions CI 编译测试

---

## 2026-12-08（APK 增加诊断日志上报功能，排查相册归类问题）

- **改动范围**：
  - `clients/mobile/lib/services/diagnostic_logger.dart`（新增）
  - `clients/mobile/lib/services/transfer_manager.dart`
  - `clients/mobile/lib/services/api_client.dart`
  - `clients/mobile/lib/screens/backup_screen.dart`
  - `clients/mobile/lib/screens/settings_screen.dart`
  - `clients/mobile/lib/main.dart`
  - `server/internal/gateway/native/router.go`
- **核心实现说明**：
  1. **DiagnosticLogger 服务**（`diagnostic_logger.dart`）：
     - 结构化日志系统：每条记录包含时间戳、严重级别（debug/info/warn/error）、标签、消息和额外键值数据
     - 本地持久化：通过 SharedPreferences 存储，最多保留 500 条
     - 服务端上报：batch 上传到 `POST /app/v1/diagnostic/report`
     - 导出功能：纯文本格式导出，支持剪贴板复制
  2. **上传流程埋点**（`transfer_manager.dart`）：
     - `upload.enqueue`：记录 album_group、media_type、format、mime_type、is_live_photo 等元数据
     - `upload.commit`：记录提交到服务端的完整 commit payload 关键字段
     - `upload.complete` / `upload.failed`：记录结果和错误详情
  3. **下载流程埋点**（`transfer_manager.dart`）：
     - `download.complete`：记录本地保存路径、文件大小
     - `download.failed`：记录错误信息
  4. **备份流程埋点**（`backup_screen.dart`）：
     - `backup.asset`：记录每个资源的解析元数据（album_group、relative_path、格式、GPS 等）
  5. **API 层埋点**（`api_client.dart`）：
     - `api.sync`：记录 syncAlbums 返回的 album_group 和 media_type 分布统计
     - `api.commit`：记录提交请求的关键字段
  6. **设置界面诊断入口**（`settings_screen.dart`）：
     - 「诊断日志」分组：查看日志（全功能日志查看器）、上报日志（发送到服务器）、复制日志（剪贴板）、清空日志
  7. **服务端日志接收**（`router.go`）：
     - `POST /app/v1/diagnostic/report`：接收客户端日志，输出到 stdout 并持久化到 `MESHIMAGE_DIAG_DIR` 目录
- **测试与验证**：
  - `make test-server` — 全量通过
  - `make test-desktop` — 全量通过
  - `make test-web` — 全量通过
  - 已合并至 `main` 和 `dev` 分支，推送触发 GitHub Actions CI

---

## 2026-12-07（修复实况图/Motion Photo 上传被误识别为普通 JPEG）

- **改动范围**：
  - `clients/mobile/lib/services/media_metadata.dart`
  - `clients/mobile/lib/services/transfer_manager.dart`
  - `clients/mobile/lib/screens/backup_screen.dart`
  - `clients/mobile/lib/screens/local_picker_screen.dart`
- **根因定位**：
  - APK 上传实况图（Android Motion Photo）时，`entity.originBytes` 仅返回 JPEG 静态帧字节，`extractFullMediaMetadata()` 检测到 JPEG 魔数后将格式标记为 `JPEG`、`media_type` 设为 `photo`，嵌入的 MP4 视频部分被完全丢弃，`paired_video_hash` 始终为空。
  - 服务端 `CommitRequest` 已支持 `live_photo` 类型和 `paired_video_hash`，但客户端从未填充。
- **核心实现说明**：
  1. **Motion Photo 检测**（`media_metadata.dart`）：
     - 新增 `findMotionPhotoVideoOffset()` — 在 JPEG 字节中扫描嵌入的 ISO BMFF `ftyp` box（跳过前 1KB 避免匹配 EXIF/XMP 文本），通过 box size 合法性和 brand 可打印 ASCII 验证排除误报。
     - 新增 `extractMotionVideoBytes()` — 从检测到的偏移处提取嵌入 MP4 视频字节。
     - `ExtractedMediaMetadata` 新增 `isLivePhoto` 布尔字段，在 `extractFullMediaMetadata()` 和 `resolveAssetMetadata()` 中传递。
  2. **实况图视频上传**（`transfer_manager.dart`）：
     - `enqueueUpload()` 新增 `motionVideoBytes` 参数。
     - `TransferTask` 新增 `_motionVideoBytes` 临时内存字段。
     - 当传入 motion video bytes 时，`commit_metadata['media_type']` 设为 `live_photo`（而非 `photo`）。
     - `_attachThumbnailsAndCommit()` 在提交前将 motion video 作为独立 storage object 分片上传（含 batchCheck 去重），并将其 sha256 写入 `commitPayload['paired_video_hash']`。
  3. **上传入口联动**（`backup_screen.dart` / `local_picker_screen.dart`）：
     - 在 `resolveAssetMetadata()` 之后检查 `meta.isLivePhoto`，如为 true 则调用 `extractMotionVideoBytes()` 提取视频字节并传入 `enqueueUpload(motionVideoBytes: ...)`。
- **增强补丁（同日）**：
  - 增加 XMP 元数据检测：解析 `GCamera:MicroVideoOffset`（Google Pixel）、`MotionPhoto=1` / `MicroVideo=1`（Samsung 等）标记
  - 增加反向 EOI 扫描：从文件末尾向前查找 JPEG EOI（`0xFF 0xD9`）后紧跟的 ISOBMFF 数据（`mdat`/`moov`/`free`）
  - 优化：复用初次 `_parseJpegMetadata()` 结果避免三重解析 JPEG 头
  - `_ParsedJpeg` 新增 `isMotionPhoto` / `motionVideoOffset` 字段
  - 检测阈值从 4096 降低到 1024 字节
- **测试与验证**：
  - `make test-server` — 全量通过（含 router_test.go 新增用例）
  - `make test-desktop` — 全量通过
  - `make test-web` — 全量通过
  - 已合并至 `main` 分支并推送触发 GitHub Actions CI

---

## 2026-12-07（APK 客户端双档缩略图上传持久化与展示缓存可靠性修复）

- **改动范围**：
  - `clients/mobile/lib/services/local_thumb_helper.dart`（新增）
  - `clients/mobile/lib/services/transfer_manager.dart`
  - `clients/mobile/lib/screens/backup_screen.dart`
  - `clients/mobile/lib/screens/local_picker_screen.dart`
  - `clients/mobile/lib/services/api_client.dart`
  - `clients/mobile/lib/services/media_cache.dart`
  - `clients/mobile/lib/services/video_thumb_service.dart`
  - `clients/mobile/lib/widgets/cached_media_image.dart`
  - `clients/mobile/lib/screens/gallery_screen.dart`
  - `clients/mobile/lib/screens/albums_screen.dart`
  - `clients/mobile/lib/screens/asset_viewer_screen.dart`
  - `clients/mobile/test/api_client_test.dart`
  - `server/internal/gateway/native/router.go`
  - `server/internal/gateway/native/router_test.go`
- **根因定位与核心实现说明**：
  1. **客户端双档缩略图提取与持久化上传**：
     - 新增 `local_thumb_helper.dart`（`extractLocalThumbnails`），在 `BackupScreen` 与 `LocalPickerScreen` 入队上传前统一提取 `thumb_sm`（360px）和 `thumb_md`（960px）两档缩略图。
     - `TransferTask` 新增 `localThumbSmPath` / `localThumbMdPath` 持久化字段，将待上传缩略图写入临时目录并在完成后自动清理，同时增加上传并发限制（最多 3 路）与本地可读文件释放内存机制，避免暂停/重启丢缩略图与批量备份内存暴涨。
     - `_uploadThumbnailBlob` 增加自动重试（最多 2 次），并与 `uploadInit` 直传模式对齐（支持直传 OSS/S3 后在 `commit` 携带 `thumb_sm_storage_node_id` / `thumb_md_storage_node_id` 注册外部对象，失败则自动回退分片中转上传）。
  2. **服务端 `thumb_md` 降级与视频流误回退防护（`server/internal/gateway/native/router.go`）**：
     - `POST /app/v1/backup/commit` 支持注册直传上传的 `thumb_sm` / `thumb_md` 外部对象元数据。
     - `GET /media/v1/assets/{id}/{variant}` 在请求 `thumb_md` 但缺失对应对象且实时生成失败（如视频、HEIC 或 >24MB 原图）时，优先降级返回已有的 `thumb_sm`；若为视频且无任何缩略图对象，返回 `404` JSON 而非把整段 MP4 原视频当作缩略图下发。
  3. **移动端缩略图缓存隔离、并发限流与刷新恢复**：
     - `MediaAsset.thumbCacheKey` 将 `thumb_sm_hash` / `thumb_md_hash` 纳入缓存键版本，云端补全封面后自动失效旧缓存。
     - `MediaCacheService.getOrFetch` 增加最多 6 路并发限流与同 Key 请求去重，并校验缩略图响应 `Content-Type`（拒绝 `video/*` 等非图片）与魔数/体积上限（`<= 12MB`），自动清理已毒化的无效磁盘缓存。
     - `CachedMediaImage` 新增 `refreshRevision` 修复重试耗尽后下拉刷新卡死在 `_failed` 态的缺陷，并在 `Image.memory` 解码失败时自动驱逐损坏缓存；图库、相册与查看器同步接入。
- **测试与验证结果**：
  - `cd server && go test -count=1 ./...`：全量服务端单元测试通过（`router_test.go` 新增视频 `thumb_md -> thumb_sm` 降级与无封面视频 `404` 回归用例）。
  - `cd clients/mobile && flutter analyze --no-pub && flutter test`：静态分析无错误，19 项单元测试全部通过（含 `MediaAsset.thumbCacheKey`、`MediaCacheService` 防毒化自愈、`TransferManager` 重启续传双档缩略图 3 项新增测试）。

---

## 2026-12-03（修复 PostgreSQL `CHAR(64)` 空格填充导致的缩略图 404 与回退兜底）

- **改动范围**：
  - `server/internal/store/migrations/006_trim_char_hashes_and_size.sql`（新增）
  - `server/internal/app/album/service.go`
  - `server/internal/gateway/native/router.go`
  - `server/internal/gateway/native/router_test.go`
- **根因定位与核心实现说明**：
  1. **PostgreSQL `CHAR(64)` 空格填充修复（`006_trim_char_hashes_and_size.sql`）**：
     - `001_init.sql` 将 `media_assets` 的 `primary_object_hash`、`paired_video_hash`、`thumb_sm_hash`、`thumb_md_hash` 设为定长 `CHAR(64)`，导致空哈希在 PostgreSQL 中被补足为 64 个空格，进而在 `GET /media/v1/assets/{id}/thumb_sm` 绕过 `thumb_sm_hash == ""` 判断并尝试按 64 空格查询对象，最终返回 `404 {"error":"object not found"}`。
     - 新增幂等迁移脚本将上述 4 个列转换为 `VARCHAR(64)` 并执行 `BTRIM` / `NULLIF(..., '')` 清洗历史脏数据，清理 `paired_video_hash` 为空时的残留 `paired_video_path`，并补充持久化字段 `media_assets.size_bytes`（从 `objects` 表回填已有记录的大小）。
  2. **相册服务清洗与持久化补全（`server/internal/app/album/service.go`）**：
     - `NewServiceWithDB` 查询 `media_assets` 时对哈希列执行 `BTRIM` 与 `strings.TrimSpace` 归一化，读取 `COALESCE(size_bytes, 0)`，当 `paired_video_hash` 为空时清空 `paired_video_path`。
     - `CommitAsset`、`backfillAssetMetadata` 与 `BackfillAssetMetadata` 统一对哈希入参与现有值做 `strings.TrimSpace`，并在写入 `media_assets` 时持久化 `size_bytes`。
  3. **媒体分发路由兜底（`server/internal/gateway/native/router.go`）**：
     - `GET /media/v1/assets/{id}/{variant}` 对 `PrimaryObjectHash`、`ThumbSMHash`、`ThumbMDHash`、`PairedVideoHash` 执行 `strings.TrimSpace`。
     - 请求 `thumb_sm` / `thumb_md` 时，校验对应缩略图对象在 `migrator.Service.GetObjectMeta` 中真实存在；若缩略图哈希为空或存储对象缺失，自动回退到原图并用 `serveGeneratedThumbnail` 实时生成 JPEG 缩略图。
- **测试与验证结果**：
  - `server/internal/gateway/native/router_test.go` 新增回归测试 `TestThumbnailFallbackWhenHashesWhitespacePaddedOrMissing`（覆盖 64 空格哈希、缺失缩略图对象回退与无 `paired_video_hash` 的 `motion` 404 校验）。
  - `make test-server`：全量服务端包均 `PASS`（`server/agent` 3 tests、`internal/app/album` 4 tests、`internal/app/auth` 2 tests、`internal/gateway/native` 12 tests 等全部通过）。
  - `clients/desktop` (`go test -count=1 ./...`)：全量通过；`clients/web` (`npm test`)：`pass 2, fail 0`。
  - `make build`：服务端与桌面/Web 产物构建成功。

## 2026-12-03（APK 与 Web 端无封面视频懒抽帧与服务端封面回填）

- **改动范围**：
  - `server/internal/gateway/native/router.go`
  - `server/internal/gateway/native/router_test.go`
  - `clients/mobile/android/app/src/main/kotlin/com/example/meshimage_mobile/MainActivity.kt`
  - `clients/mobile/lib/services/api_client.dart`
  - `clients/mobile/lib/services/media_cache.dart`
  - `clients/mobile/lib/services/video_thumb_service.dart`
  - `clients/mobile/lib/widgets/cached_media_image.dart`
  - `clients/mobile/lib/screens/gallery_screen.dart`
  - `clients/mobile/lib/screens/albums_screen.dart`
  - `clients/mobile/lib/screens/asset_viewer_screen.dart`
  - `clients/mobile/test/api_client_test.dart`
  - `server/internal/gateway/native/ui/myphoto.html`
- **核心实现说明**：
  1. **服务端支持封面 Hash 回填**：扩展 `PATCH /app/v1/assets/{id}` 接收 `thumb_sm_hash` 与 `thumb_md_hash`，经所有者鉴权后调用 `BackfillAssetMetadata` 持久化（`TestAssetUpdateCRUD` 验证通过）。
  2. **Android APK 原生按需抽帧与回传**：
     - `MainActivity.kt` 新增 `meshimage/video_thumb` `MethodChannel`（`extractThumbnail`），基于 Android `MediaMetadataRetriever` 按需抽取关键帧并压缩为 `360px` JPEG。
     - 新增 `VideoThumbnailService`（并发限流 `2`、本地缓存写入 `MediaCacheService.putCached`、分片上传封面后通过 `PATCH /app/v1/assets/{id}` 回填）；图库网格、年封面、分类相册、相似清理及大图查看器统一接入，避免再对无封面视频错误下载原视频流解码（冷归档除外）。
  3. **Web MyPhoto Canvas 懒抽帧回填**：
     - `renderThumbMedia` 与 Lightbox 播放器在无封面视频触发 `onloadeddata` / `onseeked` 时通过 `backfillWebVideoCover` 限流截取首帧并回填服务端 `thumb_sm_hash`。
- **测试与验证结果**：
  - 执行 `make test-server`、`clients/desktop` `go test -count=1 ./...`、`clients/web` `npm test` 与 `make build` 验证通过；并修复 `gallery_screen.dart` 与 `cached_media_image.dart` 中非 `const` 表达式误标 `const` 导致的 Flutter 编译错误，交由 `main` CI 流水线全量测试与多端构建。

---

## 2026-12-02（多端同账号上传/下载幂等去重改造 + 图片与视频「相似整理」聚合设计文档）

- **改动范围**：
  - `server/internal/app/album/service.go`
  - `server/internal/app/album/service_test.go`
  - `clients/mobile/lib/services/media_cache.dart`
  - `clients/mobile/lib/services/transfer_manager.dart`
  - `clients/mobile/lib/screens/backup_screen.dart`
  - `clients/mobile/lib/screens/local_picker_screen.dart`
  - `clients/mobile/test/api_client_test.dart`
  - `server/internal/gateway/native/ui/myphoto.html`
  - `docs/similar-cleanup-design.md`、`docs/structure.md`
- **核心实现与设计说明**：
  1. **服务端 `CommitAsset` 同账号 + 同 Hash 幂等去重**：
     - `album.Service.CommitAsset`（及新增辅助方法 `backfillAssetMetadata`）在写入前校验是否存在同 `OwnerID`、同 `PrimaryObjectHash` 且未删除的活跃资产；若存在则直接复用已有资产并补全缺失元信息，不新建重复记录、不重复扣除用户配额；新增 `TestAlbumService_CommitIdempotentAcrossDevicesAndDeletedRecommit` 覆盖跨端重传、配额满时复用、跨用户隔离及删除后重传场景。
  2. **客户端上传预检与下载哈希去重**：
     - **APK 端**：`MediaCacheService` 新增只读缓存查询 `getCachedOnly`；`TransferManager` 新增 `_downloadedHashes` 持久化索引与下载目录/缓存原图 `SHA-256` 校验（本地已有同 Hash 文件时免网络直接复用），同时阻止队列内重复上传/下载任务；`BackupScreen` 与 `LocalPickerScreen` 上传前同步云端 `primaryObjectHash` 集合并跳过重复项；新增 `TransferManager.enqueueDownload reuses local file matching primaryObjectHash without network` 单元测试。
     - **Web MyPhoto 端**：`openUploadPicker` 异步计算待选文件 `SHA-256` 与云端已有 Hash 比对，自动标记 `已备份` 并默认取消勾选重复项；`queueWebUploads` 过滤重复上传；新增 `downloadedHashes`（`myphoto_dl_hashes_v1`）与下载去重（批量跳过已下载、单张重复点击确认）。
  3. **图片与视频「相似整理」聚合设计文档**：
     - 新建 `docs/similar-cleanup-design.md`，规划图片（64-bit pHash/dHash + 清晰度）与视频（15%/50%/85% 多关键帧指纹 + 时长容差）、LSH 分桶 + 有界并查集、4 大分组类型（完全重复/连拍/跨端重复/相似视频）、多维度「保留最佳」综合评分、API 契约（含 `similar-groups/ignore`）及 APK/Web 交互规范，并在 `docs/structure.md` 建立索引。
- **测试与验证结果**：
  - 执行 `make test-server`、`clients/desktop` `go test -count=1 ./...`、`clients/web` `npm test` 与 `make build` 验证通过。

---

## 2026-12-02（修复「图片-年」视图滚动条拉到底部年份指示偏移问题）

- **改动范围**：
  - `clients/mobile/lib/screens/gallery_screen.dart`
  - `server/internal/gateway/native/ui/myphoto.html`
- **问题定位与修复说明**：
  - APK `gallery_screen.dart` 原 `_onScroll` / `_scrubToFraction` 直接将列表偏移量 `off` 与区段起始位移 `startOffset` 比较，且手势高度误用容器全高 `railHeight` 导致拖动不到底部且最后一个年份（如 `2022`）卡片位于底屏时无法命中，气泡误停在倒数第二个年份（如 `2023`）。
  - 新增 `_resolveSectionForScroll` 按比例探测并支持底端吸附（`off >= maxExtent - 2` / `frac >= 0.995`），同时改用 `LayoutBuilder` 测得滚动条真实可拖高度映射 `0.0..1.0`，且「年」视图直接展示年份标签。
  - Web `myphoto.html` 的 `setupTimelineScrubber` 同步改为基于轨道可用高度 `rect.height - 34` 计算 `frac` 并按 `Math.round(frac * (N - 1))` 精确定位至末个分区（`2022年`）。
- **测试与验证结果**：
  - 执行 `make test-server`、`clients/desktop` `go test -count=1 ./...`、`clients/web` `npm test` 与 `make build` 验证通过。

---

## 2026-12-02（原图上下滑动切换、文案精简与视频倍速播放）

- **改动范围**：
  - `clients/mobile/lib/screens/asset_viewer_screen.dart`
  - `clients/mobile/lib/screens/gallery_screen.dart`
  - `clients/mobile/lib/screens/albums_screen.dart`
  - `clients/mobile/lib/screens/local_picker_screen.dart`
  - `clients/mobile/lib/screens/backup_screen.dart`
  - `clients/mobile/lib/screens/transfers_screen.dart`
  - `clients/mobile/lib/screens/settings_screen.dart`
  - `clients/mobile/lib/screens/pre_login_settings_screen.dart`
  - `clients/mobile/lib/screens/server_setup_screen.dart`
  - `clients/mobile/lib/screens/groups_screen.dart`
  - `server/internal/gateway/native/ui/myphoto.html`
- **核心实现说明**：
  1. **原图/大图查看器上下滑动切换**：
     - APK `AssetViewerScreen` 接收 `assets` 与 `initialIndex`，改为纵向 `PageView.builder`（`scrollDirection: Axis.vertical`），未放大时上下滑动即可切换上/下一个文件（支持双击缩放与缩放状态平移隔离）；`gallery_screen.dart` 与 `albums_screen.dart` 传入有序资产列表，`local_picker_screen.dart` 的本地预览 `_LocalAssetPreviewScreen` 同步支持纵向滑动切换。
     - Web MyPhoto `#lightbox` 新增触控/指针纵向拖拽与滚轮手势监听以及 `ArrowUp`/`ArrowDown` 键盘快捷键，支持上下切换上/下一个文件。
  2. **视频倍速播放**：
     - APK `AssetViewerScreen` 播放控制条右侧增加倍速切换按钮（`0.5x / 1x / 1.25x / 1.5x / 2x` 循环切换并调用 `setPlaybackSpeed`）。
     - Web MyPhoto Lightbox 视频播放器顶部新增倍速胶囊栏（`.lb-speed-bar`），支持 `0.5x / 1x / 1.25x / 1.5x / 2x` 一键切换并在切集时保持倍速设定。
  3. **客户端按钮名称、描述与提示语精简**：
     - 精简 APK 各页面与 Web MyPhoto 导航标题、空状态说明、操作按钮（如「全部备份」「自选上传」「留最佳」「解冻」「重试」等）及提示文案。
- **测试与验证结果**：
  - 执行 `make test-server`、`clients/desktop` `go test -count=1 ./...`、`clients/web` `npm test` 与 `make build` 验证通过。

---

## 2026-12-02（Web MyPhoto 对齐 APK 全量设计：账号浮层、分层精选集、实况播放、上传预选与传输中心）

- **改动范围**：
  - `server/internal/gateway/native/ui/myphoto.html`
- **核心实现说明**：
  1. **右上角账号浮层与全局状态同步**：顶部头像胶囊增加真实 `avatar_url` 渲染、传输进行中绿色提示点（`#topAvatarDot`）及点击弹出的账号浮层（`#accountPopover`），展示角色/会员等级、邮箱、区服、媒体总量、配额进度条及传输/设置快捷入口，并与设置页（`viewSettings`）实时联动。
  2. **iOS 18 分层合集导航（Collections）**：将 `#albumsOverview` 升级为 `精选推荐` 2×2 大卡网格（`相机`、`视频`、`人物`、`地点`）、`媒体类型与实用工具` 列表（`截图`、`自拍`、`文档`、`卡证`）以及 `共享协作与清理` 入口（`共享相册群组`、`相似照片整理`）。
  3. **Lightbox 与实况/解冻交互升级**：新增 `LIVE 实况` 开关与 `/media/v1/assets/{id}/motion` 伴生视频播放、`ARCHIVE` 归档解冻提示条（`解冻原图` 调用 `/app/v1/assets/{id}/restore`）、点击媒体切换沉浸模式（`lightbox.immersive`）、左右切换按钮/键盘快捷键（`ArrowLeft`/`ArrowRight`/`Escape`/`I`）以及视频播放异常兜底与 `重试播放` 按钮。
  4. **上传预选弹窗（Pre-Upload Staging Picker）**：选择本地文件后先弹出 `#uploadPickerModal`，按日期倒序分组展示（点击 `YYYY年M月D日` 整组反选），支持 `全选 / 取消全选`、点击缩略图放大预览（`#upPreviewPane`）以及勾选确认后加入传输队列。
  5. **群组协作批量共享与传输实时速率**：多选工具栏新增 `分享到群组`（`#batchShareBtn` -> `/app/v1/groups/{id}/share`），群组页补充添加成员表单（`addGroupMemberWeb`）；上传/下载任务计算并展示实时传输速率（`speedBps`），单任务增加 `移除`（`removeSingleTransfer`）与全量/失败重试操作。
- **测试与验证结果**：
  - 执行 `make test-server`、`clients/desktop` `go test -count=1 ./...`、`clients/web` `npm test` 与 `make build` 验证通过。

---

## 2026-12-02（APK 年份跳转定位、全局用户信息同步、原生视频播放与传输一键重试失败）

### 变更内容
- **年份点击精确定位**：`clients/mobile/lib/screens/gallery_screen.dart`（`_jumpToYear`）与 `server/internal/gateway/native/ui/myphoto.html`（`jumpToYearWeb`）在「年」视图点击任意年份卡片时，切换为「月」视图后自动计算偏移并滚动定位到该年份的首个月份分区。
- **全局用户信息实时同步**：`clients/mobile/lib/services/api_client.dart` 新增共享状态 `MeshImageApiClient.sharedProfile`（`ValueNotifier<UserProfile?>`），`getMe()`、登录与登出在 `main.dart`、`gallery_screen.dart`（右上角头像及同步浮层）与 `settings_screen.dart` 间统一响应更新，避免失败回退覆盖真实账号与配额。
- **APK 原生视频播放**：`clients/mobile/pubspec.yaml` 引入 `video_player: ^2.9.2`；`clients/mobile/lib/screens/asset_viewer_screen.dart` 在查看 `media_type == video` 资产时使用 `VideoPlayerController.networkUrl` 携带鉴权头进行原片流式播放，支持点击播放/暂停、进度条拖动与加载失败重试（不再误走图片组件显示图片图标）。
- **传输一键重试失败**：`clients/mobile/lib/services/transfer_manager.dart` 新增 `retryFailed`；`transfers_screen.dart` 与 `myphoto.html` 在存在失败任务时展示显著的「一键重试失败」按钮，支持按当前页签一键恢复所有失败上传/下载任务。

### 验证结果
- 已执行 `make test-server`、`clients/desktop` `go test`、`clients/web` `npm test` 与 `make build`。

---

## 2026-12-02（全写操作视图统一补齐批量多选与全选控制）

### 变更内容
- **MyPhoto APK 全写操作批量化**：
  - `clients/mobile/lib/screens/gallery_screen.dart`：多选底部操作栏新增「批量下载」（与「全选 / 取消全选」「删除」并列）。
  - `clients/mobile/lib/screens/albums_screen.dart`：为 `_AlbumCategoryDetailScreen`（8 大智能分类详情页）新增「选择 / 完成」「全选 / 取消全选」、点击日期或地点分组头一键选中整组、以及底部「下载 / 删除」批处理栏；为 `_SimilarGroupsScreen`（相似照片整理）新增「选择 / 全选 / 清理所选」批量操作。
  - `clients/mobile/lib/screens/transfers_screen.dart`：为「传输中心」新增「选择 / 完成」「全选 / 取消全选」及批量「暂停 / 续传 / 移除」操作栏。
- **MyPhoto Web 全写操作批量化**：
  - `server/internal/gateway/native/ui/myphoto.html`：顶栏选择模式支持「图片」与「相册详情页」联动（含「全选 / 取消全选」「下载 (N)」「删除 (N)」），相册详情页按地点或日期支持点击分组头一键全选；「相似照片整理」新增「选择 / 全选 / 清理所选」；「传输中心」新增「选择 / 全选 / 批量暂停 / 批量续传 / 批量移除」。
- **MeshImage 管理控制台 Web 全写操作批量化**：
  - `clients/web/index.html` & `clients/web/src/main.js`：为「节点管理」补齐复选框、「全选节点」与「批量迁移下线」；为「云存储文件管理」补齐表头/行复选框、「全选」与「批量删除」；为「相册画廊」补齐卡片勾选框、「全选」与 `#batchDeleteBtn` 批量删除联动。

### 验证结果
- 已通过 `make test-server`、`clients/desktop` `go test`、`clients/web` `npm test` 与 `make build`。

---

## 2026-12-02（APK 全屏去遮挡、网页缩略图补全、全选与按日全选、以及 EXIF/MP4/HEIC 地理坐标和地点补全）

### 变更内容
- **APK 全屏看图去底栏遮挡**：`clients/mobile/lib/screens/gallery_screen.dart` 与 `albums_screen.dart` 打开 `AssetViewerScreen` 与 `LocalPickerScreen` 时改用 `Navigator.of(context, rootNavigator: true).push(...)`，彻底隐藏底部 `CupertinoTabBar` 避免遮挡详情/下载/删除胶囊；`asset_viewer_screen.dart` 底部控制胶囊同步适配 `MediaQuery.of(context).padding.bottom` 安全区。
- **MyPhoto 网页端列表缩略图与上传缩略图生成**：
  - `server/internal/gateway/native/media_meta.go` & `router.go`：当资源未单独上传 `thumb_sm_hash`/`thumb_md_hash` 时，服务端对可解码图片按需缩放生成带 EXIF 方向矫正的 JPEG 缩略图并 LRU 缓存；
  - `clients/mobile/lib/screens/local_picker_screen.dart`、`backup_screen.dart`、`services/transfer_manager.dart` 与 `server/internal/gateway/native/ui/myphoto.html`：移动端与 Web 端上传图片/视频时同步生成并上传 `360px` 缩略图（`thumb_sm_hash`），Web 图库卡片/相册封面/传输中心列表支持 `<video>` 首帧缩略图与传输缩略图展示。
- **双端「全选」与「点击日期选中当日全部文件」**：
  - `clients/mobile/lib/screens/gallery_screen.dart`（选择模式）、`local_picker_screen.dart`（本地选图按日期分组）及 `myphoto.html`（选择模式）均新增「全选 / 取消全选」按钮，并将每个日期标题（如 `2026年11月15日`、`2025年9月20日`）设为可点击，一键全选/取消该日期下所有文件。
- **照片地点与地理坐标空值修复**：
  - `clients/mobile/lib/services/media_metadata.dart`、`myphoto.html` 与 `server/internal/gateway/native/media_meta.go`、`app/album/service.go`：扩展 JPEG APP1 EXIF（含 SRATIONAL / XMP）、HEIC 内嵌 `Exif\0\0` 及 MP4/MOV `©xyz` ISO-6709 GPS 解析，内置离线常见城市反查与坐标格式化；`POST /app/v1/backup/commit`、`GET /app/v1/albums/sync` 与新增 `GET /app/v1/assets/{id}` 自动对缺失地理位置/分辨率的已有对象回填元数据并在查看详情时即时刷新。
- **单元测试补充**：`server/internal/gateway/native/router_test.go` 新增 `TestMediaMetadataExtractionAndThumbGeneration`；`clients/mobile/test/api_client_test.dart` 新增城市地理与 MP4 GPS 解析单测。

### 验证结果
- 已执行 `make test-server`、桌面端与 Web 单测及 `make build`；本地尚未安装 Flutter SDK，`flutter test` 与新版 APK 编译随 `main` 分支 CI 自动验证发布。

---

## 2026-12-02（对齐 main 修复并修复 Flutter 断点下载空安全编译错误）

### 变更内容
- **合入 `main` 上游修复**：将 `main` 分支的 Kubernetes PVC 持久化配置（`deploy/k8s/03-control-plane.yaml`）与 Web 图片 404 防循环加载修复（`server/internal/gateway/native/ui/myphoto.html`）对齐合并至 `dev`。
- **修复 Flutter 断点下载空安全错误**：`clients/mobile/lib/services/transfer_manager.dart` 在 `_runDownloadTask` 中将打开的 `RandomAccessFile` 先绑定到局部非空变量 `fileHandle` 再写入/刷盘/关闭，修复 GitHub Actions `flutter test` 中 `RandomAccessFile?` 空安全提升失败导致的编译中断。

### 验证结果
- 已执行 `make test-server && make build`（服务端测试与多端编译打包通过）；将合并推送 `main` 由 GitHub Actions CI 验证 `flutter test` 及全平台构建发布。

---

## 2026-12-02（依据 iOS 18 相册与 iCloud Photos 设计规范重构 APK 与 MyPhoto Web 端）

### 变更内容
- **APK 端（iOS 18 Photos 体验落地）**：
  - `clients/mobile/lib/screens/gallery_screen.dart`：重构「图片」页为 2px 极窄缝无边框边缘贴合网格 + 滚动吸顶日期标签；底部增加悬浮毛玻璃「年 / 月 / 日」时间尺度切换胶囊与快速筛选菜单（全部 / 仅照片 / 仅视频 / 隐藏截图）；右上角增加个人头像同步与空间摘要浮层按钮。
  - `clients/mobile/lib/screens/albums_screen.dart` & `api_client.dart`：重构「相册」为 iOS 18 层次布局——顶部「精选合集」2×2 大卡（相机 / 视频 / 人物 / 地点），下方「媒体类型与实用分类」分组列表（截图 / 自拍 / 文档 / 卡证），并新增 `getSimilarGroups` 与「相似照片整理（Keep Best）」及「共享相册群组」入口。
  - `clients/mobile/lib/screens/asset_viewer_screen.dart`：升级为轻触切换全屏沉浸览图、上滑呼出完整元信息详情，配合底部毛玻璃三键控制胶囊（详情 / 断点下载 / 删除）。
- **MyPhoto Web 端（iCloud.com Photos 桌面三段式体验落地）**：
  - `server/internal/gateway/native/ui/myphoto.html`：重构为 iCloud.com Photos 桌面左侧持久化分类栏 + 顶部毛玻璃「年 / 月 / 日」控制栏与头像空间胶囊 + 极窄缝吸顶图库与右侧时间线游标；大片灯箱升级为可折叠「右侧常驻元信息抽屉（Split Inspector Drawer）」，并同步支持「相似照片整理」与「传输中心」断点续传。
- `clients/mobile/test/api_client_test.dart`：新增 `getSimilarGroups` 单元测试。

### 验证结果
- 已执行 `make test-server && make build`（服务端测试与多端服务端/Web 构建通过；Windows 本地未安装 Flutter SDK，`flutter test` 与新版 APK 编译将在合入 `main` 后由 GitHub Actions CI 执行）。

---

## 2026-12-02（新增 iOS 18 相册与 iCloud Photos 界面设计分析文档）

### 变更内容
- `docs/ios18-icloud-photos-design.md`（新增）：深入拆解 iOS 18 Photos（单一连续流、Collections、年/月/日时间线与毛玻璃胶囊、Media Types / Utilities、人物/地点/文档等智能合集、顶部头像状态）与 iCloud.com Photos Web（桌面三段式壳层、左侧栏、自适应网格、右侧元信息抽屉）界面与交互设计，并给出与 MyPhoto（APK + Web）现有模块的完整映射及下一阶段优化建议。
- `docs/structure.md` & `docs/app.md`：补充交叉引用索引。

### 验证结果
- 文档已提交并推送至 `dev` 分支。

---

## 2026-12-02（APK/Web UI 全面升级、专用传输中心与断点续传、选图时间倒序及点击放大预览勾选）

### 变更内容
- **服务端断点续传（`HTTP Range` + 分片续传）**：
  - `server/internal/control/migrator/service.go` & `server/internal/gateway/native/{transfers.go,router.go}`：新增 `GetObjectRange` 与 `serveObjectWithRange`，为 `/media/v1/assets/{id}/{variant}` 与 `/api/v1/objects/{hash}` 提供 `Accept-Ranges: bytes` 及 `206 Partial Content` 分段下载；新增 `/app/v1/backup/chunks/{init,{index},complete}` 服务端分片断点续传接口。
- **APK 专用传输管理与断点续传**：
  - `clients/mobile/lib/services/transfer_manager.dart`、`api_client.dart`、`screens/transfers_screen.dart`：新增持久化 `TransferManager` 与底部「传输」页，实时显示上传/下载进度百分比、已传字节、分片进度与速率，支持暂停、分片续传上传及 `Range` 断点续传下载；大图预览与长按菜单均支持加入下载队列。
- **APK 设备选图倒序与放大预览后再勾选**：
  - `clients/mobile/lib/screens/local_picker_screen.dart` & `backup_screen.dart`：强制按创建拍摄时间倒序（`OrderOption(type: OrderOptionType.createDate, asc: false)` + 客户端二次排序）显示手机图片与视频；列表保留右上角快捷勾选圆点，同时点击缩略图进入可缩放全屏预览（支持左右滑切换与底部直接勾选）。
- **APK UI 全面美化 & MyPhoto Web 端同步升级**：
  - `clients/mobile/lib/theme/ios_theme.dart`、`main.dart`、`gallery_screen.dart`、`albums_screen.dart`、`groups_screen.dart`：统一 CloudShelf + iOS Photos 视觉规范（圆角卡片、浅色阴影、渐变主按钮、叠加蒙层相册封面与共享相册入口），底部导航整合为「图片 / 相册 / 传输 / 备份 / 设置」。
  - `server/internal/gateway/native/ui/myphoto.html`：将 APK 全部设计同步应用到 MyPhoto Web 端，支持浅色/深色主题切换、「图片」（年月日时间线 + 右侧拖拽游标）、「相册」（8 大分类组 + 地点聚合）、「群组」、「传输中心」（分片上传 & Range 下载断点续传）及「设置」（个人信息 + 配额条 + 架构说明），并内置浏览器端 EXIF/分辨率/时间/GPS 解析与「详情」弹窗。
- `server/internal/gateway/native/router_test.go` & `clients/mobile/test/api_client_test.dart`：新增 `TestChunkedResumableUploadAndRangeDownload` 及移动端 `TransferManager` 断点续传上传/下载测试。

### 验证结果
- 已执行 `make test-server && make build`（服务端 Go 测试与二进制/Web 构建通过；Windows 本地无 Flutter SDK，`flutter test` 与 APK 打包待合入 `main` 由 GitHub Actions CI 执行）。

---

## 2026-12-02（修复 media_metadata.dart 可空 LatLng 编译报错）

### 变更内容
- `clients/mobile/lib/services/media_metadata.dart`：将 `ll.latitude` / `ll.longitude` 修复为 `ll?.latitude ?? 0.0` / `ll?.longitude ?? 0.0` 以兼容 `photo_manager 3.12.0` 返回的可空 `LatLng?`，修复 CI Run `#46800843454` `flutter test` 编译错误。

### 验证结果
- 已推送 `dev` 并合入 `main` 重新触发 GitHub Actions CI。

---

## 2026-12-02（APK 图片详情增加地理坐标展示）

### 变更内容
- `clients/mobile/lib/services/api_client.dart`：
  - `MediaAsset.fromJson` 支持从顶层 `latitude` / `longitude` 及 `exif_json` 兜底提取经纬度，并新增 `hasCoordinates` 与 `displayCoordinates`（展示十进制度数与 `°N/°S, °E/°W` 经纬度格式）。
- `clients/mobile/lib/widgets/asset_metadata_sheet.dart`：
  - 详情弹窗在「地点」下方新增「地理坐标（Coordinates）」展示行，清晰呈现媒体文件的经纬度坐标。
- `clients/mobile/test/api_client_test.dart`：补充 `displayCoordinates` 与 `exif_json` 坐标兜底解析单元测试。

### 验证结果
- 已提交并推送至 `dev` 分支（Windows 本地未安装 Flutter SDK，`flutter test` 与 APK 编译将在合入 `main` 后由 GitHub Actions CI 执行）。

---

## 2026-12-02（MeshImage 基座与 MyPhoto 应用解耦、全量媒体选择、全元信息解析及「图片/相册」双栏拆分）

### 变更内容
- **架构严格分层与文档留痕**：
  - `docs/architecture.md`、`docs/app.md`、`docs/structure.md`：正式明确 **MeshImage（底层存储基座）** 与 **MyPhoto（上层智能云相册应用）** 的单向依赖与零语义耦合规范。
  - `server/internal/gateway/native/myphoto_app.go`（新增）& `router.go`：拆分并显式隔离 MyPhoto 应用扩展端点（`/app/v1/albums/categories`、`/app/v1/meta/architecture`），MeshImage 底座 `/api/v1/objects` 改以传输层提示头解耦接收调度信息。
- **MyPhoto 元信息扩展（时间、分辨率、地点、格式）**：
  - `server/internal/store/migrations/005_myphoto_metadata.sql`（新增）& `server/internal/app/album/{model.go,service.go}`：`media_assets` 表与模型新增 `format`、`location`、`latitude`、`longitude`、`exif_json` 与 `album_group` 智能分类字段（严禁污染基座 `objects` 表）。
  - `clients/mobile/lib/services/media_metadata.dart` & `api_client.dart` & `android/app/src/main/AndroidManifest.xml`：新增 `ACCESS_MEDIA_LOCATION` 权限；上传前完整解析原图/视频创建拍摄时间（EXIF `DateTimeOriginal` / MP4 `mvhd` / `AssetEntity.createDateTime`）、像素分辨率（JPEG SOF+Orientation / PNG IHDR / WebP / GIF / MP4 tkhd）、GPS 坐标地点与格式 MIME 后再提交入库；「详情」弹窗与图库统一展示原图时间而非上传时间。
- **修复手机全部图片与视频选择**：
  - `clients/mobile/lib/screens/local_picker_screen.dart` & `backup_screen.dart`：显式使用 `RequestType.common` + `mediaLocation: true`，兼容部分授权提示「全部授权」，支持切换设备相册目录，并通过 200/页自动滚动加载与「加载全部」遍历手机全部图片与视频，不再截断于 120 项。
- **APK 底部导航「图片」与「相册」拆分**：
  - `clients/mobile/lib/main.dart`、`gallery_screen.dart`、`albums_screen.dart`（新增）：底部拆分为「图片」（纯粹按 **年月日** 分区及右侧丝滑时间线）与「相册」（按 **相机 / 视频 / 截图 / 人物 / 地点 / 文档 / 卡证 / 自拍** 8 大分类组区分，其中「地点」支持按地理坐标聚合展示）。
- `server/internal/gateway/native/router_test.go` & `clients/mobile/test/api_client_test.dart`：新增 `TestMyPhotoMetadataAndSmartCategories` 及 PNG/JPEG 分辨率、GPS 与 8 分类匹配测试。

### 验证结果
- 已执行 `make test-server && make build`（服务端全量 Go 单元测试与二进制构建通过；Windows 本地无 Flutter SDK，`flutter test` 与新版 APK 打包在合入 `main` 后由 GitHub Actions CI 执行）。

---

## 2026-12-02（APK 图库移除搜索与编辑，新增详情元信息弹窗）

### 变更内容
- `clients/mobile/lib/services/api_client.dart`：
  - `MediaAsset` 补充解析 `asset_category`、`mime_type`、`width`、`height`、`duration_ms`、`primary_object_hash`、`device_id`、`archive_after_at` 元信息字段。
- `clients/mobile/lib/widgets/asset_metadata_sheet.dart`（新增）：
  - 新增 `showAssetMetadataSheet` 详情弹窗组件，展示文件名、创建时间、上传时间、媒体类型/MIME、分辨率、视频时长、文件大小、存储层级、设备来源与 SHA-256 哈希。
- `clients/mobile/lib/screens/gallery_screen.dart` & `asset_viewer_screen.dart`：
  - 移除图库顶部搜索框及网格/预览页的重命名（编辑）功能；长按菜单与大图预览右上角均改为提供「详情（Info）」入口，同时保留「删除 / 多选批量删除」。
- `clients/mobile/test/api_client_test.dart`：补充 `MediaAsset.fromJson` 完整元信息字段解析断言。

### 验证结果
- 已检查 `git grep` 与变更差异并推送 `dev` 分支（Windows 本地未安装 Flutter SDK，`flutter test` 与 APK 编译将在合入 `main` 后由 GitHub Actions CI 执行）。

---

## 2026-12-02（APK 上传保留图片/视频文件原始创建时间并以创建时间展示）

### 变更内容
- `clients/mobile/lib/services/media_metadata.dart`（新增）：
  - 新增纯 Dart 媒体创建时间解析与合并工具 `extractMediaCreationTime` / `resolveAssetCreationTime`：上传前优先提取 JPEG EXIF（`DateTimeOriginal` / `DateTimeDigitized` / `DateTime`）与 MP4/MOV（`moov/mvhd` `creation_time`）内嵌创建时间戳，依次兜底系统相册 `AssetEntity.createDateTime`、`modifiedDateTime` 与原文件 `lastModified()`。
- `clients/mobile/lib/services/api_client.dart`、`screens/local_picker_screen.dart`、`screens/backup_screen.dart`：
  - `uploadBytesAndCommit` 新增 `capturedAt` / `width` / `height` / `durationMs` 参数，未显式传入 `capturedAt` 时自动从文件字节提取并随 `POST /app/v1/backup/commit` 写入服务端 `captured_at` 元数据；`MediaAsset.displayTime` 过滤无效零值时间并始终优先使用 `capturedAt`（仅在缺失时兜底 `uploadedAt`）。
- `clients/mobile/lib/screens/asset_viewer_screen.dart` & `gallery_screen.dart`：
  - 图库日期分组、排序、右侧时间线游标及大图预览标题副标题均以文件本身创建时间（`displayTime` / `captured_at`）显示，不再使用上传时间。
- `server/internal/gateway/native/router.go`：
  - `/app/v1/backup/commit` 补充支持 `created_at` 到 `captured_at` 的字段别名兼容，与 `uploaded_at` 严格区分持久化。
- `clients/mobile/test/api_client_test.dart` & `server/internal/gateway/native/router_test.go`：新增 JPEG EXIF / MP4 `mvhd` 创建时间提取、`uploadBytesAndCommit` 自动上报 `captured_at` 与服务端 `TestCommitPreservesFileCapturedAt` 单元测试。

### 验证结果
- 已执行 `make test-server && make build`（服务端测试与多端服务端/Web 构建通过；Windows 本地未安装 Flutter SDK，`flutter test` 与 APK 打包在合入 `main` 后由 GitHub Actions CI 执行）。

---

## 2026-12-01（APK 图库 CRUD、iPhone 相册右侧时间线拖拽定位及设置个人信息与空间统计）

### 变更内容
- `server/internal/app/album/service.go` & `server/internal/gateway/native/router.go`：
  - 新增 `UpdateAsset` 与 `PATCH / PUT /app/v1/assets/{id}`，校验资产归属权后支持用户修改自己的照片/视频文件名及截屏分类标记（非本人返回 `403 Forbidden`）。
- `clients/mobile/lib/services/api_client.dart`：
  - 新增 `UserProfile` 模型及 `getMe()`、`updateAsset()`、`deleteAssets()` 方法；`MediaAsset` 补充解析 `captured_at` / `uploaded_at` / `created_at` 并提供 `displayTime` 用于时间分组与时间线定位。
- `clients/mobile/lib/screens/gallery_screen.dart` & `asset_viewer_screen.dart`：
  - 图库重构为 iOS Photos 风格日期分组视图（今天 / 昨天 / 日期），支持顶部筛选（全部 / 照片 / 视频 / 截屏）、文件名搜索、长按或详情页重命名/删除及多选批量删除（完整 CRUD）。
  - 图库最右侧新增可丝滑拖动的时间线游标条（Timeline Scrubber），配合毛玻璃悬浮时间气泡与震动反馈，拖动即可实时计算并定位到对应时间点的媒体列表位置。
- `clients/mobile/lib/screens/settings_screen.dart`：
  - 设置页顶部新增当前登录用户个人信息卡片（头像、用户名、角色/会员等级、邮箱、最近区域）与存储空间进度条（已用 / 总配额 / 剩余可用字节），支持下拉即时刷新。
- `server/internal/gateway/native/router_test.go` & `clients/mobile/test/api_client_test.dart`：新增资产 `PATCH` 权限测试及移动端 `getMe` / `updateAsset` / `deleteAssets` 单元测试。

### 验证结果
- 已执行 `make test-server && make build`（服务端测试与多端服务端/Web 构建通过；Windows 本地未安装 Flutter SDK，APK 构建与 `flutter test` 由 GitHub Actions CI 执行）。

---

## 2026-12-01（修复 Flutter media_cache.dart 缺少 foundation.dart 导入导致的 CI 编译失败）

### 变更内容
- `clients/mobile/lib/services/media_cache.dart`：补充 `package:flutter/foundation.dart` 导入以提供 `ValueNotifier`，修复 GitHub Actions CI Run #21（`flutter test`）编译失败问题。

### 验证结果
- 已推送 `dev` 并合入 `main` 重新触发 GitHub Actions CI。

---

## 2026-12-01（外部存储支持按实例切换「服务器中转 / 客户端直传」模式）

### 变更内容
- `server/internal/control/migrator/service.go` & `control/config/yaml.go` & `cmd/control-plane/main.go`：新增 `PresignPutForNode`、`PresignGetForObject` 与 `RegisterExternalObject`，支持为云存储实例配置 `direct_transfer`（默认 `false` 即服务器中转）。
- `server/internal/gateway/native/router.go`：
  - 新增 `PUT /api/v1/external-storages/{id}/transfer-mode`，并在 `POST/GET /api/v1/external-storages` 读写 `direct_transfer` 状态。
  - 当目标外部存储开启客户端直传时，`POST /app/v1/backup/upload-init` 下发预签名 `upload_url` 与 `direct_upload: true`；`POST /app/v1/backup/commit` 支持登记客户端直传后的 `storage_node_id`；`GET /media/v1/assets/{id}/{variant}` 自动签发 302 重定向直链。
- `server/internal/gateway/native/ui/index.html`、`myphoto.html` & `clients/mobile/lib/services/api_client.dart`：`meshimage-admin` 外部存储新建与概览页支持切换中转/直传模式，APK 与 `MyPhoto` 上传自动识别并执行客户端直传。
- `server/internal/gateway/native/router_test.go` & `clients/mobile/test/api_client_test.dart`：新增中转与直传全流程单元测试。

### 验证结果
- `make test-server`、`make test-web` 与 `make build` 通过，已重启本地控制面并推送至 `dev` 分支。

---

## 2026-12-01（全项目按钮与描述文案简约化重构）

### 变更内容
- `clients/mobile/lib/screens/*`：精简移动客户端所有屏幕的按钮与提示文案（登录页、`MeshImage / 个人云相册`、`设置 / 保存 / 清除缓存 / 检查更新`、备份页 `手动上传 / 增量备份`、图库空态 `暂无备份 / 上传`、群组 `新建群组 / 创建`）。
- `server/internal/gateway/native/ui/index.html`、`myphoto.html` & `clients/web/index.html`：精简 `meshimage-admin`、`MyPhoto` 与独立 Web 端的顶栏、导航、登录卡片、上传/下载/刷新/退出等按钮与引导文案。

### 验证结果
- `make test-server`、`make test-web` 与 `make build` 全部通过，本地控制面已重启并推送至 `dev` 分支。

---

## 2026-12-01（APK 新增本地磁盘图片缓存机制及设置页缓存统计与清除缓存功能）

### 变更内容
- `clients/mobile/android/app/src/main/kotlin/com/example/meshimage_mobile/MainActivity.kt`：在 `meshimage/updater` 通道新增 `getCacheDir` 返回应用专属 `cacheDir/media_cache` 路径。
- `clients/mobile/lib/services/media_cache.dart` & `lib/widgets/cached_media_image.dart`：实现 `MediaCacheService` 与 `CachedMediaImage`，按 `baseUrl + assetId + variant` 作为缓存键（不受 JWT 刷新影响），将已加载的缩略图（`thumb_sm`）与原图/预览图（`original`/`thumb_md`）持久化落盘并带内存 LRU 加速。
- `clients/mobile/lib/screens/gallery_screen.dart` & `asset_viewer_screen.dart`：图库缩略图与大图浏览全部接入 `CachedMediaImage`。
- `clients/mobile/lib/screens/settings_screen.dart` & `pre_login_settings_screen.dart`：设置页新增「图片缓存」栏位，实时统计展示磁盘缓存总大小与文件数量，点击「清除缓存」真实删除磁盘全部缓存图片并清理内存图像缓存。
- `clients/mobile/test/api_client_test.dart`：新增 `MediaCacheService` 磁盘落盘命中、跨实例读取与真实清除缓存单元测试。

### 验证结果
- 已推送至 `dev` 分支并同步更新文档。

---

## 2026-12-01（修复 APK 图库缩略图 401 无法加载问题，并重构下方「设置」Tab 与极简检查更新）

### 变更内容
- `clients/mobile/lib/services/api_client.dart`、`screens/gallery_screen.dart`、`screens/asset_viewer_screen.dart`：`mediaUrl` 自动携带 `?token=` 参数并补充 `authHeaders()` 请求头，修复图库缩略图（`thumb_sm`）及原图加载返回 401 导致无法显示的问题，同时为视频类型提供独立占位标识。
- `clients/mobile/lib/screens/settings_screen.dart` & `main.dart`：底部导航栏新增第 4 个「设置」Tab（`图库 / 群组 / 备份 / 设置`），将「外观与语言（白天黑夜 + 中英文）」、「服务器连接」和「应用更新」统一收拢进设置页；更新功能仅保留唯一「检查更新」入口，检测到新版本后直接后台静默下载安装。
- `clients/mobile/lib/screens/server_setup_screen.dart`、`pre_login_settings_screen.dart`、`backup_screen.dart`：移除首页独立的主题/语言按钮，统一收拢进登录前/登录后设置页；`BackupScreen` 专注相册上传与增量备份。
- `clients/mobile/test/api_client_test.dart`：补充 `mediaUrl` 自动附加认证 `token` 断言。

### 验证结果
- 已推送至 `dev` 分支并同步更新文档。

---

## 2026-12-01（全量同步文档与 AGENTS.md：补齐 Phase 7 路线图、目录结构、架构与变更记录）

### 变更内容
- `AGENTS.md`：新增第 4 条「CI 触发规则」——当用户说「要 ci」时，自动将当前分支合并到主分支（`master` / `main`）并推送以触发 GitHub Actions CI，随后切回原工作分支。
- `docs/roadmap.md`：新增 Phase 7 / Task 7，记录默认 1GB 本地存储节点（`default-local-1gb`）、`deploy/k8s/` + `Dockerfile` 容器化与 TLS Ingress 部署、APK 内置 WebView Logto OIDC、登录前设置与更新、白天/黑夜主题与中英文切换、持久化签名等成果。
- `docs/structure.md`：补充 `Dockerfile`、数据库迁移 `004_user_tier_region_storage.sql` 及 `clients/mobile/` 完整模块树（`oidc_service.dart`、`pre_login_settings_screen.dart`、双主题与双语 `ios_theme.dart`、Android WebView OIDC 与持久化签名）。
- `docs/architecture.md`：补充默认 1GB 存储节点、用户级别/单一外部存储绑定调度约束及 `:8080`/`meshimage-admin` 与 `:8081`/`MyPhoto` 双端口隔离架构说明。

### 验证结果
- 已核对近期所有提交记录并完成 `docs/` 全量对齐，提交并推送至 `dev` 分支。

---

## 2026-12-01（AGENTS.md 新增「要 ci」合并主分支触发 CI 规则）

### 变更内容
- `AGENTS.md`：新增第 4 条规则——当用户说「要 ci」时，自动将当前工作分支合并到主分支（`master` / `main`）并推送以触发 GitHub Actions CI 构建发布，随后切回原工作分支。

### 验证结果
- 已提交并推送至 `dev` 分支。

---

## 2026-12-01（APK 首页右上角新增白天/黑夜主题切换与中英文切换按钮）

### 变更内容
- `clients/mobile/lib/theme/ios_theme.dart` & `main.dart`：新增响应式白天/黑夜双主题（Light / Dark）与中英文切换（`IOSTheme.tr`），并通过 `SharedPreferences` 持久化保存用户偏好，全局即时刷新所有页面。
- `clients/mobile/lib/screens/server_setup_screen.dart`：在首页右上角「设置」按钮旁新增「白天 / 黑夜」主题切换按钮与「中 / EN」语言切换按钮。
- `clients/mobile/lib/screens/pre_login_settings_screen.dart`、`gallery_screen.dart`、`groups_screen.dart`、`backup_screen.dart`：适配双主题颜色令牌与中英文双语文案。
- `clients/mobile/test/api_client_test.dart`：新增主题与语言切换持久化单元测试。

### 验证结果
- 已推送至 `dev` 分支并同步更新变更日志。

---

## 2026-12-01（调整登录校验顺序：发起请求前优先检查用户名与密码非空）

### 变更内容
- `clients/mobile/lib/screens/server_setup_screen.dart`：点击「登录」按钮时，在校验服务器地址及发起任何网络请求前优先检查用户名与密码是否为空，若为空立即拦截并提示「请输入用户名和密码 / 请输入用户名 / 请输入密码」。

### 验证结果
- 已推送 `main` 触发 GitHub Actions CI 执行测试并构建发布新版 APK。

---

## 2026-12-01（精简 APK 登录页：移除重复服务器地址框、优化按钮文案为「登录」/「OIDC登录」）

### 变更内容
- `clients/mobile/lib/screens/pre_login_settings_screen.dart` & `main.dart`：在设置页中持久化保存控制面服务器地址（`SharedPreferences`）。
- `clients/mobile/lib/screens/server_setup_screen.dart`：移除登录页重复的服务器地址输入框（仅保留状态提示条可点击跳转设置），并将登录按钮文案精简为「登录」与「OIDC登录」。

### 验证结果
- 已推送 `main` 触发 GitHub Actions CI 执行 `flutter test` 与新版 APK 构建发布。

---

## 2026-12-01（APK 内置全屏 WebView 完成 Logto OIDC 登录，无需跳转外部浏览器）

### 变更内容
- `clients/mobile/android/app/src/main/kotlin/com/example/meshimage_mobile/MainActivity.kt` & `lib/services/oidc_service.dart`：将 `launchOidcAuth` 由 `Intent.ACTION_VIEW` 跳转外部浏览器重构为应用内置全屏暗色 WebView 登录弹窗（支持加载进度条、Cookie/DOM Storage 与取消回调），自动拦截 `meshimage://oidc-callback` 授权码并在 APK 内直接完成认证登录。

### 验证结果
- 已推送 `main` 触发 GitHub Actions CI 执行 `flutter test` 并自动构建发布新版 APK。

---

## 2026-12-01（APK 登录页右上角增加「设置」入口与登录前更新 APK 功能）

### 变更内容
- `clients/mobile/lib/screens/pre_login_settings_screen.dart`：新增登录前「设置与更新」页面，支持查看当前版本、检查更新以及不登录直接后台下载并安装最新 APK。
- `clients/mobile/lib/screens/server_setup_screen.dart`：在未进入相册的登录/服务器配置界面右上角新增「设置」按钮，点击即可进入更新页面。

### 验证结果
- 已推送 `main` 触发 GitHub Actions CI 执行 `flutter test` 并自动构建发布新版 APK。

---

## 2026-12-01（Android APK 接入 Logto OIDC Authorization Code + PKCE 登录）

### 变更内容
- `clients/mobile/android/app/src/main/AndroidManifest.xml` & `MainActivity.kt`：注册 `meshimage://oidc-callback` Deep Link 回调，并新增 `meshimage/oidc` 通道拉起系统浏览器与接收授权码。
- `clients/mobile/lib/services/oidc_service.dart`、`main.dart`、`screens/server_setup_screen.dart`：实现 PKCE `S256` 校验对生成、读取服务端 `/app/v1/auth/oidc/config`、在登录页增加「使用 Logto OIDC 登录」按钮并自动兑换会话 JWT 登录。
- `clients/mobile/test/api_client_test.dart`：新增 `OidcService` PKCE 与授权 URL 构建单元测试。

### 验证结果
- 已推送 `main` 触发 GitHub Actions CI 执行 `flutter test` 并自动构建发布新版 APK。

---

## 2026-12-01（控制面默认内置并注册 1GB 本地存储节点，同步更新 K8s 部署清单与文档）

### 变更内容
- `server/cmd/control-plane/main.go`：控制面启动时默认自动初始化并注册 `1 GB` 本地存储节点 `default-local-1gb`（目录默认 `./data/local-storage-1gb`，可通过 `MESHIMAGE_LOCAL_STORAGE_DIR` 配置或 `MESHIMAGE_DISABLE_DEFAULT_LOCAL_NODE=true` 关闭），并纳入 10 秒心跳保活循环。
- `deploy/k8s/01-config-secret.yaml`、`03-control-plane.yaml`、`README.md`：为 K8s 控制面 Pod 挂载 `/data/local-storage-1gb`（`emptyDir sizeLimit: 1Gi`）并更新部署文档说明。

### 验证结果
- `make test-server` 与 `make build` 全部通过，本地控制面已重启并推送 `main`。

---

## 2026-12-01（移除 meshimage-admin 本地新建用户表单，普通用户统一由 Logto OIDC 注册登录）

### 变更内容
- `server/internal/gateway/native/ui/index.html`：移除「新建用户」本地创建表单，普通用户统一通过 Logto OIDC 登录后自动建档，管理员在用户列表管理其空间配额、级别与指定外部存储。

### 验证结果
- `make test-server && make build` 通过，本地控制面已重启并推送 `main`。

---

## 2026-12-01（新增用户登录 Region 分析记录、用户级别 Tier 管理与指定单一外部存储约束）

### 变更内容
- **数据库与模型层**（`server/internal/store/migrations/004_user_tier_region_storage.sql`、`server/internal/app/album/model.go`、`service.go`）：
  - `users` 表新增 `tier`（`free` / `pro` / `vip` / `enterprise`）、`last_login_ip`、`last_login_region`、`last_login_at`、`pinned_storage_id` 字段；新增 `RecordLoginLocation`、`UpdateUserTier`、`UpdateUserPinnedStorage`。
- **调度与存储隔离**（`server/internal/control/migrator/service.go`、`server/internal/gateway/native/router.go`）：
  - 新增 `PutObjectToNode` 严格单节点写入；当用户被管理员设置了 `pinned_storage_id` 时，`PUT /api/v1/objects` 与 `POST /app/v1/backup/upload-init` 强制将文件仅存入该指定外部存储（不跨节点多副本扩散）。
  - 登录（密码登录 / Logto OIDC 回调）自动分析客户端 IP/Header 所在 Region（内网识别为 `local-lan`，公网 IP 结合缓存地理解析）并记录至用户档案；未指定 `pinned_storage_id` 时，上传自动优先调度至用户最近登录 Region。
  - 新增管理员接口：`PUT /api/v1/admin/users/{id}/tier`、`PUT /api/v1/admin/users/{id}/storage`。
- **管理后台界面**（`server/internal/gateway/native/ui/index.html`）：
  - 「用户管理 (Users)」面板新增「登录区域 / IP」展示、「级别 (Tier)」与「指定外部存储」下拉配置及保存按钮。

### 验证结果
- `make test-server`（含新增 `TestUserTierLoginRegionAndPinnedExternalStorage`）与 `make build` 全部通过，本地控制面已重启，代码已推送 `main`。

---

## 2026-12-01（修复 APK 更新弹窗未关闭/页面变白问题，并配置持久化 CI 签名密钥解决覆盖安装冲突）

### 变更内容
- `clients/mobile/lib/screens/backup_screen.dart`：修复 `_showUpdateDialog` 中使用外层 `context` 调用 `Navigator.of(context).pop()` 导致将 `CupertinoTabView` 内 `BackupScreen` 误弹出（页面变白）且根导航器弹窗未关闭的问题，改为使用 `Navigator.of(dialogCtx).pop()`。
- `clients/mobile/android/app/build.gradle.kts` & `.github/workflows/release.yml`：新增 `release` 签名配置与 GitHub Secrets 持久化 Keystore 注入（`ANDROID_KEYSTORE_BASE64` 等），解决每次 CI 构建生成随机 debug 密钥导致 APK 覆盖安装提示「与现有软件包冲突」的问题。

### 验证结果
- 已生成持久化签名密钥并上传至 GitHub Secrets，推送 `main` 触发 GitHub Actions CI 构建与测试。

---

## 2026-11-30（新增 Kubernetes 部署清单 deploy/k8s/ & 美化 Flutter APK 暗色设计系统 UI）

### 变更内容
- **Kubernetes 部署清单（`deploy/k8s/`）**：
  - 新增 `00-namespace.yaml`、`01-config-secret.yaml`、`02-postgres.yaml`（PostgreSQL 16 StatefulSet + PVC）、`03-control-plane.yaml`（控制面 Deployment + 独立 `meshimage-admin:8080` 与 `myphoto:8081` Service）、`04-ingress.yaml`、`kustomization.yaml` 与 `README.md`。
- **Flutter APK 界面美化（遵循 CloudShelf Design System）**：
  - `clients/mobile/lib/theme/ios_theme.dart`、`main.dart`、`screens/server_setup_screen.dart`、`screens/gallery_screen.dart`、`screens/backup_screen.dart`：全面升级为暗色现代设计系统（`#0F1117` / `#151822` / `#1C2030` / `#5B8CFF`），重构登录连接卡片（顶部强调光晕 + 渐变品牌标识 + 内凹输入框）、圆角图库网格与空状态引导卡片。

### 验证结果
- `make test-mobile` / `make test-server` 通过，已推送 `main` 触发 GitHub Actions CI 构建最新 APK。

---

## 2026-11-30（双 Web 端架构升级：meshimage-admin 与 MyPhoto、用户角色与 5GB 配额体系、GitHub Release 版本校验修复）

### 变更内容
- **禁止本地构建 APK，统一由 GitHub Actions CI 发布**：
  - `Makefile`：`build-mobile` 改为跳过提示，APK 统一由 `.github/workflows/release.yml` 在云端自动构建并发布到 GitHub Releases。
- **修复 APK / 桌面端版本检查误报旧版本问题**：
  - `server/internal/gateway/native/router.go`：`GET /api/v1/app/update` 与 `GET /api/v1/downloads` 改为优先拉取并缓存 GitHub Releases `/releases/latest/download/*.meta.json`（失败时回退本地 `.meta.json`），并引入 `compareSemver` 进行语义化版本号比较，仅当远端版本严格高于当前版本时才提示更新。
- **用户系统、角色权限隔离与默认 5GB 配额**：
  - `server/internal/app/album/service.go`：定义 `DefaultUserQuotaBytes`（5 GB）与 `DefaultAdminQuotaBytes`（50 GB）；`EnsureInitialAdmin` 初始化系统管理员（`admin`）；`FindOrCreateByOIDC`（Logto 登录）默认创建普通用户（`user`）并分配 5 GB 空间；新增 `ListUsers`、`UpdateUserQuota`、`UpdateUserRole`、`CanAccessAsset`，并在 `BatchDelete` 中同步持久化 `used_bytes` 与软删除状态。
  - `server/internal/gateway/native/router.go`：完善基于上下文的用户角色与资源归属隔离：
    - 管理接口（`/api/v1/nodes/*`、`/api/v1/cluster/reconcile`、`/api/v1/objects`、`/api/v1/external-storages*`、`PUT /api/v1/app/hot-config`、`PUT /app/v1/auth/oidc/config`、`/api/v1/admin/users*`）严格校验 `role == "admin"`，普通用户返回 `403 Forbidden`。
    - 相册/媒体接口（`/app/v1/albums/sync`、`/app/v1/backup/commit`、`/app/v1/assets/batch-delete`、`/media/v1/assets/{id}/{variant}`）强制绑定已认证用户 `ID` 与归属权校验，配额超限返回 `413`。
- **双 Web 端端口完全隔离 & 初始管理员密码存 PostgreSQL**：
  - `server/cmd/control-plane/main.go` & `server/internal/control/config/yaml.go`：移除本地磁盘 `data/initial-admin.txt` 明文文件写入，初始管理员密码哈希直接持久化至 PostgreSQL `users` 表（并在 `system_configs` 记录 `auth.initial_admin_id`）；新增独立监听端口 `MESHIMAGE_MYPHOTO_ADDR`（默认 `:8081`）。
  - `server/internal/gateway/native/router.go`：新增 `NewMyPhotoRouter` 仅在 `:8081` 根路径 `/` 提供 `MyPhoto` 普通用户端及个人媒体接口，管理接口在 `:8081` 全部返回 `404`；`:8080` 仅服务 `meshimage-admin`。
- **文档同步**：同步更新 `docs/roadmap.md`、`docs/structure.md`、`docs/app.md` 与 `docs/changelog.md`。

### 验证结果
- `cd server && go test -count=1 ./...` 全部通过（含新增 `TestRoleIsolationAndQuota`、`TestAppUpdateSemverFromReleaseMeta`）。
- `cd clients/web && npm test` 与 `cd clients/desktop && go test -count=1 ./...` 全部通过。

---

## 2026-11-30（修复 HTTP 局域网访问下 Logto PKCE 报 crypto.subtle.digest undefined 问题）

### 变更内容
- `server/internal/gateway/native/ui/index.html` & `clients/web/src/main.js`：增加纯 JS SHA-256 回退实现（`sha256FallbackBytes`），解决非 HTTPS/localhost 环境下浏览器 `window.crypto.subtle` 为 `undefined` 导致 Logto OIDC PKCE 报错问题。

### 验证结果
- `make test-server && make test-web && make build-server && make build-web` 通过，重启控制面与存储节点并推送 `main`。

---

## 2026-11-30（移除 APK 登录页冗余用户 ID 输入框，登录自动解析 user_id）

### 变更内容
- `clients/mobile/lib/screens/server_setup_screen.dart`、`lib/services/api_client.dart`、`lib/main.dart`：移除「用户 ID」输入框，仅需填写服务器地址、用户名与密码，登录后自动使用服务端返回的 `user_id`。

### 验证结果
- `flutter test`（3/3 用例）通过并推送 `main` 触发 GitHub Actions 自动打包。

---

## 2026-11-30（APK 应用内后台静默下载与系统安装器拉起，免跳转浏览器）

### 变更内容
- `clients/mobile/android/app/src/main/AndroidManifest.xml` & `res/xml/file_paths.xml`：新增 `REQUEST_INSTALL_PACKAGES` 权限与 `FileProvider` 配置。
- `clients/mobile/android/app/src/main/kotlin/com/example/meshimage_mobile/MainActivity.kt`：`meshimage/updater` 通道新增 `downloadAndInstall` 方法，后台线程自动跟随 GitHub Release 302 重定向下载 APK 至应用缓存目录，实时回传下载百分比，下载完成后通过 `FileProvider` 直接拉起 Android 系统安装器。
- `clients/mobile/lib/services/hot_update.dart` & `lib/screens/backup_screen.dart`：接入 `downloadAndInstallApk` 与实时进度显示，无需跳转浏览器。

### 验证结果
- `flutter test` 与 `flutter build apk --release` 全部通过，已推送 `main` 触发 GitHub Actions 自动构建发布。

---

## 2026-11-30（新增 GitHub Actions CI/CD 自动测试、多端构建与 Release 发布流水线）

### 变更内容
- 新增 `.github/workflows/release.yml`：每次推送到 `master` / `main` 分支或 `v*` 标签时，自动在 GitHub Actions 云端执行全量测试（Go / Web / Flutter）并构建 `control-plane`（Windows/Linux）、`storage-agent`（Windows/Linux）、`meshimage-desktop`（Windows/Linux）、`meshimage-web.zip` 与 `meshimage-android.apk`（含 `.meta.json`），自动发布为正式 GitHub Release。

---

## 2026-11-30（修复 APK 未持久化 JWT 导致 401 同步失败，新增退出登录入口，发布 v1.0.2）

### 变更内容
- `clients/mobile/lib/main.dart`：持久化 `meshimage_jwt_token`；启动时若缺少有效 Token 自动回到服务器登录页进行密码/JWT 认证。
- `clients/mobile/lib/screens/backup_screen.dart`：新增「退出登录 / 重新认证」入口。

### 验证结果
- `make all && make build-mobile` 全部 PASS，已发布 GitHub Release `v1.0.2`。

---

## 2026-11-30（AGENTS.md 关联 git.md/ui.md、APK 跳转 GitHub Release 下载、双端热更新与点击更新）

### 变更内容
- `AGENTS.md`：顶部新增关联全局规范 `D:\code\git.md` 与 `D:\code\ui.md`。
- `server/internal/gateway/native/router.go`、`ui/index.html`、`clients/web/`：
  - `GET /api/v1/downloads` 中 Android APK 下载链接切换为 GitHub Releases（`/releases/latest/download/meshimage-android.apk`）并附带 `release_url`。
  - 新增 `GET /api/v1/app/update`（支持 `platform=android|desktop`）与 `PUT /api/v1/app/hot-config` 热更新配置接口。
- `clients/mobile/`：新增 `lib/services/hot_update.dart`、`MainActivity.kt` `meshimage/updater` 通道与 `BackupScreen` 热更新检查 + 点击更新 APK 弹窗。
- `clients/desktop/`：`syncer.go` 与 `main.go` 新增 `CheckHotUpdate` 启动拉取热更新配置与 GitHub Release 新版提示。

### 验证结果
- `make all && make build-mobile` 全部 PASS，重启部署服务并发布新版本至 GitHub Release `v1.0.1`。

---

## 2026-11-30（8080 控制台强制登录守卫、退出登录与首次初始化自动生成管理员账号）

### 变更内容
- `server/internal/app/album/model.go` & `service.go`：新增 `PasswordHash`、加盐 SHA-256 密码校验 `VerifyPassword` 与 `EnsureInitialAdmin`。
- `server/cmd/control-plane/main.go`：首次启动检测到 0 个用户时自动生成 `admin` 账号与随机强密码（打印到启动日志并写入 `server/data/initial-admin.txt`），同时启用 `RequireAuth: true`。
- `server/internal/gateway/native/router.go`：对 `/api/v1/*`、`/app/v1/*`、`/media/v1/*` 强制校验 Bearer JWT/OIDC（放行登录、OIDC 回调、APK 下载与 Storage Agent 心跳注册）。
- `server/internal/gateway/native/ui/index.html` & `clients/mobile/`：控制台新增强制登录遮罩与「退出登录」按钮，APK 服务器连接页新增密码输入框。

### 验证结果
- `make all && make build-mobile` 全部 PASS，控制面、节点、Git 推送与 GitHub Release `v1.0.0` 已同步更新。

---

## 2026-11-30（Phase 5 完成：Logto OIDC 账号系统全端落地，Roadmap 100% 完成）

### 变更内容
- **配置与数据库迁移**：`server/internal/control/config/yaml.go`、`store.go`（`GetString`）与 `server/internal/store/migrations/003_oidc_users.sql` 新增 Logto 配置与 `users.oidc_sub` / `email` / `avatar_url` / `role` 字段。
- **服务端 OIDC 验签与接口**：`server/internal/app/auth/oidc.go`、`oidc_test.go` 实现 Logto Discovery + JWKS `RS256`/`ES256` 验签与 Authorization Code + PKCE 换取；`server/internal/app/album/service.go` 实现 `FindOrCreateByOIDC` 自动建档；`router.go` 新增 `/app/v1/auth/oidc/config`、`/app/v1/auth/oidc/callback`、`/app/v1/auth/me`。
- **多端 OIDC 登录接入**：`clients/web` & `ui/index.html` 新增 PKCE 登录与 Logto 配置页；`clients/mobile` 新增 `getOIDCConfig`/`loginWithOIDC`；`clients/desktop` 新增 `-oidc-token` 登录支持。
- **文档与构建物**：`docs/roadmap.md` 更新 Phase 5 至 `100%`，并同步重新打包上传 GitHub Release `v1.0.0`。

### 验证结果
- `make all && make build-mobile` 全部 PASS（含 `TestOIDCVerifier_VerifyRS256TokenAndExchangeCode`、Desktop/Web/Flutter 全量单测）。

---

## 2026-11-30（Roadmap 新增 Phase 5：Logto OIDC 账号系统规划）

### 变更内容
- `docs/roadmap.md`：新增 **Phase 5：账号系统与 Logto OIDC 统一认证**（Task 5），规划 Logto 配置接入、服务端 OIDC/JWKS 验签与 `oidc_sub` 自动建档，以及 Web / Flutter / Desktop 三端 PKCE/Device Flow 登录。

---

## 2026-11-30（发布 GitHub Release v1.0.0 并在 AGENTS.md 新增构建物发布规范）

### 变更内容
- `AGENTS.md`：新增第 3 条强制规则「构建产物必须同步发布到 GitHub Release」。
- 打包 `bin/meshimage-web.zip` 并创建 GitHub Release `v1.0.0`，上传全部构建物（`control-plane.exe`、`storage-agent.exe`、`meshimage-desktop.exe`、`meshimage-android.apk`、`meshimage-web.zip` 及 `.meta.json`）。

### 验证结果
- `gh release view v1.0.0` 确认全部构建物已成功上传。

---

## 2026-11-30（外部云存储配额上限配置、超限阻断与总览容量展示）

### 变更内容
- `server/internal/gateway/native/router.go`：
  - `GET /api/v1/external-storages` 新增返回 `total_bytes`、`used_bytes`、`free_bytes`、`usage_pct`。
  - 新增 `PUT /api/v1/external-storages/{id}/quota` 支持动态调整外部云存储容量上限（GB / Bytes）。
  - `POST /api/v1/external-storages/{id}/objects` 上传前校验 `used_bytes + size <= total_bytes`，超限返回 `507 Insufficient Storage` 拒绝写入，上传成功后实时累加已用容量。
- `server/internal/gateway/native/ui/index.html` 与 `clients/web/`：
  - 首页「总览」外部存储摘要新增 **已用 / 存储上限** 与使用率展示。
  - 外部存储「概览」子页新增容量进度条与 **保存存储上限 (GB)** 设置。

### 验证结果
- `make all` 全量测试与编译通过，重启部署控制面与 4 个本地节点并实测 `PUT /api/v1/external-storages/1/quota` 与超限拦截。

---

## 2026-11-30（修复 backup/commit 400 错误 + APK 新增手动选图上传功能）

### 变更内容
1. **修复 `/app/v1/backup/commit` 400 错误**
   - 原因：客户端提交字段为 `user_id` 而服务端 `CommitRequest` 绑定 `owner_id`，且内存模式默认未创建 ID=1 用户导致 `ErrNotFound`。
   - 修复：统一 Flutter（`api_client.dart`）、Web（`main.js`）、Desktop（`syncer.go`）发送 `owner_id`；`router.go` 同时兼容 `user_id` 回退；`cmd/control-plane/main.go` 内存模式启动时自动初始化默认用户 `admin`（50GB 配额）。
2. **APK 新增手动选图上传（`clients/mobile/lib/screens/local_picker_screen.dart`）**
   - 支持浏览本机相册缩略图、多选照片/视频并显示上传进度；在「图库」右上角 `+` 按钮与「备份」页均已提供入口。

### 验证结果
- `make all && make build-mobile` 全部通过，控制面、存储节点与最新 APK 重新构建部署上线。

---

## 2026-11-30（客户端构建注入版本号与构建时间并在下载页展示）

### 变更内容
- `Makefile` & `clients/desktop/cmd/meshimage-desktop/main.go`：构建时自动生成 `VERSION`（`1.0.0+<git_sha>`）与 `BUILD_TIME`，注入桌面端 `-ldflags`（支持 `-version`）与 Flutter `--build-name`/`--build-number`，并写入 `.meta.json`。
- `server/internal/gateway/native/router.go`：`GET /api/v1/downloads` 读取 `.meta.json` 返回 `version` 与 `build_time`。
- `server/internal/gateway/native/ui/index.html` 与 `clients/web/`：客户端下载列表新增 **版本号** 与 **构建时间** 列。

### 验证结果
- `make all && make build-mobile` 全部通过，实测 `GET /api/v1/downloads` 返回两端的版本号与构建时间。

---

## 2026-11-30（APK 首次启动服务器 IP 配置页 + Android 权限与明文 HTTP 支持）

### 变更内容
- `clients/mobile/lib/screens/server_setup_screen.dart`：新增首次启动「连接 MeshImage 服务器」引导页，支持输入局域网 IP（自动补全 `http://` 与 `:8080`）、用户 ID/用户名并先探测 `/healthz` 连通性。
- `clients/mobile/lib/main.dart`、`lib/screens/backup_screen.dart`、`pubspec.yaml`：接入 `shared_preferences` 持久化控制面地址，并在「备份」页支持随时切换服务器地址。
- `clients/mobile/android/app/src/main/AndroidManifest.xml`：补充 `INTERNET`、`READ_MEDIA_IMAGES`、`READ_MEDIA_VIDEO`、`READ_EXTERNAL_STORAGE` 权限与 `android:usesCleartextTraffic="true"`，允许手机直连局域网 `http://<IP>:8080`。

### 验证结果
- `flutter test`（含 `normalizeServerUrl` 与 `MeshImageApiClient` 用例）与 `flutter build apk --release` 通过，已更新 `bin/downloads/meshimage-android.apk`。

---

## 2026-11-30（安装 Flutter & Android SDK 并完成 Android Release APK 编译与下载验证）

### 变更内容
- 安装并配置 `Flutter 3.50.1`（`D:\tools\flutter`）与 `Android SDK`（`D:\tools\android-sdk`，含 `android-34/35/36` 与 `build-tools`）。
- `clients/mobile/`：生成 `android/` Gradle 工程，修复 `lib/main.dart` 图标名（`CupertinoIcons.cloud_upload`），在 `android/gradle.properties` 添加 `kotlin.incremental=false` 规避 Windows 增量缓存锁。
- 执行 `flutter test`（PASS）与 `flutter build apk --release`，成功导出 `bin/downloads/meshimage-android.apk`（46,851,156 字节）。

### 验证结果
- `flutter test`：All tests passed!
- `GET /api/v1/downloads`：`meshimage-android.apk` 与 `meshimage-desktop.exe` 均已就绪，`HEAD /downloads/meshimage-android.apk` 返回 `200 OK`。

---

## 2026-11-30（Web 控制台移动端响应式适配）

### 变更内容
- `clients/web/`（`index.html`、`src/styles.css`、`src/main.js`）与 `server/internal/gateway/native/ui/index.html`：
  - 新增 `@media (max-width: 768px)` 响应式布局与左上角汉堡菜单抽屉导航（点击遮罩或菜单项自动收起）。
  - 优化移动端 KPI 双列卡片、单列管理面板、可横向滚动的 4 维子标签页（概览 / 文件管理 / 权限控制 / 数据安全）、横向可滚动数据表及触控友好按钮高度（`min-height: 38px`）。

### 验证结果
- `make all` 全量测试与编译通过，控制面与存储节点重新部署上线。

---

## 2026-11-30（Web 控制台新增客户端安装包 / Android APK 下载中心）

### 变更内容
- `server/internal/gateway/native/router.go`：新增 `GET /api/v1/downloads`（查询 `bin/` 与 `bin/downloads/` 下 `meshimage-android.apk` 与 `meshimage-desktop.exe` 的构建状态与文件大小）和 `GET /downloads/{filename}` 下载接口。
- `Makefile`：`build-mobile` 在执行 `flutter build apk --release` 后自动归档至 `bin/downloads/meshimage-android.apk`。
- `server/internal/gateway/native/ui/index.html` 与 `clients/web/`：左侧导航新增 **「客户端下载 (APK)」** 页面，展示 Android APK 与桌面端安装包的构建状态与一键下载链接。

### 验证结果
- `make all` 全量测试与构建通过，`GET /api/v1/downloads` 返回 `meshimage-desktop.exe`（已就绪可下载）与 `meshimage-android.apk`（等待在安装 Flutter/Android SDK 的环境执行 `make build-mobile`）。

---

## 2026-11-30（控制台改版：总览首页 + 左侧多云导航 + 外部存储四维管理）

### 变更内容
1. **后端多云驱动与外部存储策略/文件接口**
   - `server/internal/driver/aliyunoss/driver.go`：新增 `ListObjects`、`ApplyACL`、`ApplyReferer`、`ApplyCORS` 对接阿里云 OSS SDK。
   - `server/internal/control/config/store.go`：新增 `StoragePolicy`（ACL、阻止公共访问、Bucket Policy、防盗链 Referer 白/黑名单、CORS、最低 TLS 版本与强制 HTTPS）及 `GetStoragePolicy` / `SaveStoragePolicy`。
   - `server/internal/gateway/native/router.go`：支持 `ALIYUN_OSS`、`AWS_S3`、`MINIO`、`CLOUDFLARE_R2` 四类外部存储，并新增 `/api/v1/external-storages/{id}/objects`（列表/上传<=10MB/下载/删除）与 `/api/v1/external-storages/{id}/policy`（权限与安全策略读写及同步）。
2. **Web 控制台改版（参考阿里云 OSS 控制台，双端同步上线）**
   - `clients/web/`（`index.html`、`src/styles.css`、`src/api.js`、`src/main.js`）与控制面内嵌页面 `server/internal/gateway/native/ui/index.html`：
     - 首页默认展示 **总览 (Overview)**（在线节点、集群容量、外部云存储数、全网对象数及外部存储健康摘要）。
     - 左侧导航栏分为：**节点管理** / **阿里云 OSS** / **AWS S3** / **MinIO** / **Cloudflare R2** / **全网存储对象**。
     - 每个外部云存储页面提供 4 个子页：**概览 (存储总览)**、**文件管理**、**权限控制 (ACL & Policy)**、**数据安全 (防盗链 + CORS + TLS 版本)**。

### 验证结果
- `make all` 全量测试与编译通过，控制面及 4 个本地节点重新部署并实测 `policy` / `objects` / `nodes` 接口正常。

---

## 2026-11-30（修复 OSS 云节点离线状态 + 外部云存储 OSS/S3 管理后台）

### 变更内容
1. **修复 `oss-meshimage` 云存储节点误标 `OFFLINE` 问题**
   - `server/internal/control/node/manager.go`：`MarkStaleOffline` 跳过 `DiskCloudObject` 云对象存储节点（不依赖 Storage Agent 主动心跳）。
   - `server/cmd/control-plane/main.go`：在 10 秒后台巡检循环中主动调用已注册云驱动的 `ProbeHealth` 并刷新节点心跳，确保实时连通时保持 `ACTIVE`。
2. **新增外部云存储（OSS / S3 / MinIO / R2）后端管理接口与加密存储**
   - `server/internal/control/config/store.go`：新增 `ListCredentials`（AccessKey 脱敏，绝不返回明文 Secret）、`GetCredential`、`DeleteCredential`。
   - `server/internal/gateway/native/router.go`：新增 `NewRouterWithConfig` 与 `/api/v1/external-storages` 系列接口（`GET` 列表、`POST` 连通性探测+AES-256-GCM 加密接入并注册节点/驱动、`POST /{id}/probe` 实时探测、`DELETE /{id}` 删除）。
3. **新增外部云存储管理界面（双端控制台同步上线）**
   - `server/internal/gateway/native/ui/index.html`（控制面内嵌管理台 `http://127.0.0.1:8080/`）与 `clients/web/`（独立控制台 `外部存储 (OSS/S3)` 标签页）均已支持查看已接入的 OSS/S3 实例、在线探测连通性、新增与删除外部存储。

### 验证结果
- `make all` 全量测试与编译通过。
- 实测 `GET /api/v1/nodes` 中 `oss-meshimage` 与 4 个本地节点均为 `ACTIVE`，`GET /api/v1/external-storages` 与 `POST /api/v1/external-storages/1/probe` 返回健康。

---

## 2026-11-30（Flutter 重构 + Makefile + 全量重建部署）

### 变更内容
1. **移动端重构为 Cupertino iOS 风格 Flutter 工程（`clients/mobile/`）**
   - 替换原 JS 原型为标准 Flutter 工程：`pubspec.yaml`、`analysis_options.yaml`、`lib/main.dart`（`CupertinoTabScaffold` 三栏架构）、`lib/theme/ios_theme.dart`（毛玻璃胶囊与 iOS 排版）、`lib/services/api_client.dart`、`lib/screens/gallery_screen.dart`（大标题折叠 + Hero 动画图库）、`lib/screens/asset_viewer_screen.dart`（实况标记与 `ARCHIVE` 一键解冻）、`lib/screens/groups_screen.dart`、`lib/screens/backup_screen.dart`（`photo_manager` 增量备份）及 `test/api_client_test.dart`。
2. **新增根目录 `Makefile` 与构建忽略配置**
   - `Makefile`：提供 `all`、`build`、`build-server`、`build-desktop`、`build-web`、`build-mobile`、`test`、`test-server`、`test-desktop`、`test-web`、`test-mobile`、`clean` 目标，统一产出物至 `bin/`（已将 `bin/` 加入 `.gitignore`）。
3. **全量重编与服务重部署**
   - 执行 `make all` 与 `make build` 生成 `bin/control-plane.exe`、`bin/storage-agent.exe`、`bin/meshimage-desktop.exe`、`bin/web/`。
   - 重启部署 `control-plane.exe`（`:8080`，自动加载 `config.yaml` 注册 `oss-meshimage` 云节点）及 4 个本地 `storage-agent.exe` 节点（`:9091`、`:9092`、`:9094`、`:9095`）。

### 验证结果
- `make all`（含 `server` 16 个测试包、`clients/desktop` 2 个测试包、`clients/web` 2 个用例）全部 PASS（`clients/mobile` 因本机未安装 Flutter SDK 自动跳过二进制构建）。
- 线上验证 `GET http://127.0.0.1:8080/healthz` 与 `/api/v1/nodes` 返回 `oss-meshimage` 及 4 个节点均在线。

---

## 2026-11-30（续）：三端客户端全面补全（Web 控制台、Desktop 双向同步守护进程、Mobile 模块化核心）

### 变更内容
1. **Web 管理后台与轻相册（`clients/web/`）**
   - 新增完整界面样式 `src/styles.css`、完整 API 客户端 `src/api.js` 与单测 `src/api.test.js`，重构 `index.html` 与 `src/main.js`：
     - 相册画廊：JWT 登录/建户、增量同步、截图过滤、浏览器端 SHA-256 秒传上传、批量删除、相似废片聚类、`ARCHIVE` 归档一键解冻。
     - 家庭群组：创建群组、成员权限配置（`can_restore`）、零拷贝分享与群组相册同步。
     - 集群拓扑与运维：节点列表与 85% 水位高亮、邀请链接生成、下线评估报告、启动迁移下线、节点移除与副本自愈/裁剪。
     - 存储对象与端点：全网对象分布表与 `/s3/`、`/oss/` 北向协议说明。
2. **Desktop 双向同步端（`clients/desktop/`）**
   - 新增 `internal/syncer/syncer.go` 与 `syncer_test.go`：实现 JWT 登录、`batch-check` 秒传预检、`upload-init`、`PUT /api/v1/objects` 上传、`commit` 元数据提交、`albums/sync` 下行增量拉取（自动跳过未解冻 `ARCHIVE` 对象）与本地 `.meshimage-sync-state.json` 断点状态持久化。
   - 升级 `cmd/meshimage-desktop/main.go`：支持单次同步或 `-interval` 持续守护轮询及 `-pull` 双向同步。
3. **Mobile 模块化核心（`clients/mobile/`）**
   - 新增 `src/processor.js`（9x8 灰度采样 `computeDHashFromSamples` 感知哈希与缩略图规格生成）、`src/album.js`（增量游标 `AlbumStore` 与按日期分组）、`src/group.js`（群组与共享服务）、`src/app.js`（`MeshImageMobileApp` 编排器）及 `src/mobile.test.js`。
4. **文档同步**
   - 同步更新 `docs/changelog.md`、`docs/structure.md` 与 `docs/phase3-4-test-report.md`。

### 验证结果
- `clients/web`：`npm test`（`node --test src/*.test.js`）2/2 PASS。
- `clients/mobile`：`npm test`（`node --test src/*.test.js`）5/5 PASS。
- `clients/desktop`：`go test -v -count=1 ./...`（`watcher` + `syncer`）与 `go build ./...` 全部 PASS。

---

## 2026-11-30：Roadmap 全量补齐、阿里云 OSS 真实连通性与多端客户端落地

### 变更内容
1. **阿里云 OSS 真实 SDK 驱动与连通性验证**
   - `server/internal/driver/aliyunoss/driver.go`、`driver_test.go`：接入 `github.com/aliyun/aliyun-oss-go-sdk` v3.0.2（`Put`、`Get`、`Stat`、`Delete`、`PresignPut`、`PresignGet`、`ProbeHealth`、`ChangeStorageClass`、`RestoreObject`、`GetRestoreStatus`），使用 `oss.ObjectStorageClass` 实现冷热存储类型转换与解冻。
   - `server/internal/control/config/yaml.go`：新增 `LoadYAMLConfig` 读取根目录 `config.yaml` 的 OSS 配置；`.gitignore` 新增 `config.yaml` 与 `*.local.yaml` 防止密钥泄漏。
   - `TestDriver_LiveOSSConnectivity` 实测通过（`OSS ProbeHealth OK: latency=48ms`，上传 36 字节 `< 10MB` 对象并自动清理）。
2. **AWS S3 SigV4 驱动与北向 OSS 适配器**
   - `server/internal/driver/awss3/driver.go`、`driver_test.go`：纯 Go 实现 AWS Signature V4 签名与 S3 兼容读写/预签名。
   - `server/internal/gateway/ossadapter/adapter.go`、`adapter_test.go`：实现阿里云 OSS 北向 HTTP 协议适配，并在 `server/internal/gateway/native/router.go` 挂载至 `/oss/`。
   - `server/internal/control/migrator/service.go`：新增 `RegisterDriver(nodeID, drv)` 支持动态注册云存储驱动。
3. **控制面相册 PostgreSQL 持久化与自动归档/清理任务**
   - `server/internal/app/album/service.go`：新增 `NewServiceWithDB(db *sql.DB)`（持久化 `users`、`user_groups`、`group_members`、`media_assets`、`group_shared_assets`）及 `PurgeExpiredAssets(now)`。
   - `server/cmd/control-plane/main.go`：启动时自动加载 `../config.yaml` 注册阿里云 OSS 云节点与加密凭据，使用 `album.NewServiceWithDB(db)`，并启动每小时执行 `RunArchiveSweep` 与 `PurgeExpiredAssets` 的 Cron 协程。
4. **多端客户端工程落地**
   - `clients/web/`（`package.json`、`index.html`、`src/api.js`、`src/main.js`）：独立 Web 画廊与节点管理控制台。
   - `clients/mobile/`（`package.json`、`src/scanner.js`、`src/uploader.js`、`src/scanner.test.js`、`native-bridge/ios/PhotoKitBridge.swift`、`native-bridge/android/MediaStoreBridge.kt`）：移动端增量扫描、SHA-256 秒传上传队列及 iOS/Android 原生相册桥接。
   - `clients/desktop/`（`go.mod`、`cmd/meshimage-desktop/main.go`、`internal/watcher/watcher.go`、`watcher_test.go`）：桌面端目录增量扫描与并发备份工具。
5. **项目规范与文档更新**
   - 新增根目录 `AGENTS.md`，规定每次代码变更必须在 `docs/` 下留痕。
   - 同步更新 `docs/roadmap.md`、`docs/phase3-4-test-report.md`、`docs/structure.md` 并新增本 `docs/changelog.md`。

### 验证结果
- `server`：`go test -v -cover -count=1 ./...` 全部 16 个测试包 PASS，`go build ./...` 通过。
- `clients/desktop`：`go test -v -count=1 ./...` 与 `go build ./...` 通过。
- `clients/mobile`：`node --test src/scanner.test.js` 2/2 通过。

---

## 2026-11-28：Phase 3–4 核心能力、故障自愈与回归测试

### 变更内容
- `server/internal/control/config/`：实现 `system_configs` 配置管理与 AES-256-GCM 云存储凭据加密（`storage_credentials`）。
- `server/internal/control/cache/`：实现本地缩略图 LRU 缓存淘汰。
- `server/internal/app/auth/`、`server/internal/gateway/native/router.go`：实现 HS256 JWT 鉴权、登录接口及媒体直传/分规格读取路由。
- `server/internal/gateway/s3adapter/`：实现北向 S3 兼容协议适配器（挂载于 `/s3/`）。
- `server/agent/scrubber.go`：实现 Storage Agent 静默坏块 SHA-256 巡检。
- `server/internal/control/migrator/service.go`：实现节点崩溃补齐副本与恢复后多余副本自动裁剪（`ReconcileReplicas`）。

### 验证结果
- 详见 [`docs/phase3-4-test-report.md`](./phase3-4-test-report.md)：15 个测试包、28 个测试用例 100% PASS，`-race` 0 data race。
