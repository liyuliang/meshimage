# iOS 18 相册与 iCloud Photos 界面设计分析及 MyPhoto 演进规范

> 相关文档：底层存储基座见 [architecture.md](./architecture.md)；MyPhoto 上层应用业务设计见 [app.md](./app.md)；CloudShelf 视觉规范见 [`D:\code\ui.md`](file:///D:/code/ui.md)。
>
> **架构前提**：本文档所有界面、交互与精选合集逻辑均属于 **MyPhoto 上层应用**（APK 与 `:8081` Web 端），与 **MeshImage 存储基座**（内容寻址 `objects`、节点调度、云存储驱动）严格解耦，绝不向基座渗入相册/UI 语义。

---

## 1. 设计背景与整体架构哲学

Apple 在 **iOS 18 相册（Photos App）** 中完成了自初代 iPhone 发布以来幅度最大的一次重构，而 **iCloud.com 网页版相册（iCloud Photos Web）** 则将这套视觉语言延伸至桌面与跨平台浏览器。两者在**内容至上（Content-First）、连续空间感、智能精选（Collections）与元数据可查性**上高度一致，同时针对「触控单手操作」与「桌面大屏工作流」做了各自最优的载体适配。

```mermaid
flowchart TB
    subgraph AppleRef["Apple 双端参考范式"]
        IOS18["iOS 18 原生相册<br/>单一连续流 · Collections · 捏合缩放 · 悬浮胶囊"]
        ICLOUD["iCloud.com Photos<br/>桌面左侧栏 · 自适应图墙 · 快捷日期跳转 · 右侧元信息抽屉"]
    end

    subgraph MyPhotoApp["MyPhoto 上层应用（APK + Web :8081）"]
        MobileUI["APK 客户端（CloudShelf + iOS Photos）<br/>图片(年月日时间线) · 相册(8分类) · 传输(断点续传) · 备份 · 设置"]
        WebUI["MyPhoto Web（CloudShelf + iCloud Web）<br/>时间线游标 · 8分类相册 · 传输中心 · 详情面板 · 深浅主题"]
    end

    Base["MeshImage 存储基座（仅对象存储/调度/多云驱动）"]

    IOS18 --> MobileUI
    ICLOUD --> WebUI
    MobileUI --> Base
    WebUI --> Base
```

---

## 2. iOS 18 原生相册（Photos App）界面与交互深度拆解

### 2.1 信息架构演进：单一连续流 vs 经典底部栏
iOS 18 取消了沿用十余年的底部 4 Tab（图库 / 为你推荐 / 相簿 / 搜索），将全部能力整合进**一个可上下连续滚动的视图**：
- **上半区（图库网格）**：默认即打开照片网格，最新拍摄的照片位于视口底部/最易触达区，向上滑即可浏览多年积累的完整图库。
- **下半区（Collections 合集流）**：向下滑（或点击分类标题）依次展示精选合集卡片，包括：
  1. **最近几天（Recent Days）**：按日期聚类，自动折叠/过滤截图与票据噪点，呈献纯净回忆流。
  2. **人物与宠物（People & Pets）**：端侧视觉模型聚类的面孔合集卡片。
  3. **旅行与地点（Trips & Places）**：结合 GPS 地理坐标与跨天时间聚类出游记忆，支持地图聚合浏览。
  4. **回忆（Memories）**：全幅自动轮播封面与配乐故事卡片。
  5. **媒体类型（Media Types）**：视频（Videos）、自拍（Selfies）、实况照片（Live Photos）、人像（Portrait）、连拍（Bursts）、截屏（Screenshots）、动图（Animated）、RAW 等入口列表。
  6. **更多项目（Utilities）**：文档/手写字（Documents / Handwriting）、收据/票证（Receipts）、二维码（QR Codes）、重复项目（Duplicates）、已隐藏（Hidden）、最近删除（Recently Deleted）。
  7. **已置顶合集（Pinned Collections）** & 底部 **自定义与重新排序（Customize & Reorder）**。

> **关键设计反思（为何 MyPhoto 采用「图片 + 相册」显式双栏）**：
> iOS 18 发布初期，大量用户反馈单页上下混排容易迷失方位（不知当前在看全局图库还是合集）。因此 Apple 后续持续调优返回动效与筛选入口；**MyPhoto 则取其精华、避其晦涩**：保留清晰的两大核心底栏入口——**「图片」（纯时间线）**与**「相册」（8 大分类 + 共享群组）**，同时加入专用**「传输」**中心，降低学习成本。

### 2.2 时间线尺度切换与毛玻璃悬浮胶囊（Pills & Scrubber）
- **年 / 月 / 全部（Years / Months / All）**：
  - 网格底部或侧边配备毛玻璃悬浮胶囊（Frosted Pill），点击或双指捏合（Pinch-to-Zoom）可在「年视图封面」「月度聚合」「全量密铺日视图」之间无缝缩放。
- **筛选与排序胶囊（Filter & Sort Pill）**：
  - 一键按「收藏 / 已编辑 / 照片 / 视频 / 隐藏截图」过滤当前网格，同时支持按「最近添加（上传时间）」或「拍摄日期（原图时间）」排序。
- **右侧高效时间线游标（Fast Timeline Scrubber）**：
  - 长列表场景下，手指在屏幕最右侧边缘垂直拖拽即可跨越数千张照片，配合 `HapticFeedback` 轻震动反馈与悬浮毛玻璃时间气泡实时显示当前 `YYYY年M月D日`。
- **个人头像即同步与配额中心（Top-Right Profile Pill）**：
  - 将原图库底部的「多少张照片/已暂停同步/iCloud 空间已满」文字提示全部收拢至右上角头像按钮内，保持主画布 100% 视觉纯净。

### 2.3 网格密度、圆角与视觉降噪原则
- **极窄缝无边框（Edge-to-Edge Micro-Gap Grid）**：
  - 缩略图之间仅保留 `1.5px ~ 2.5px` 缝隙，去掉沉重卡片边框与多余文字叠加，仅在视频右下/左下角展示半透明时长胶囊（`00:18`）或极简图标角标。
- **大图预览（Asset Viewer）沉浸化**：
  - 黑色背景全屏呈现，轻点隐藏顶部/底部毛玻璃导航条；顶部显示文件名与**原图拍摄时间**；向上轻扫呼出完整**元信息抽屉**（时间、设备、镜头、分辨率、文件格式、大小、地理位置与经纬度坐标）。

---

## 3. iCloud.com 网页版相册（iCloud Photos Web）界面分析

### 3.1 桌面级三段式网页壳层（Desktop App Shell）
iCloud.com 网页端在深色/浅色 CloudShelf 风格下，采用更契合键鼠浏览与批量整理的三区布局：
1. **顶栏（Sticky Glass Topbar）**：
   - 左侧品牌标识（MyPhoto）与当前视图标题/数量徽章；
   - 中部或右侧整合**快捷视图切换、搜索/筛选、全量上传、批量选择/删除、传输状态指示与主题切换**。
2. **左侧持久化分类侧边栏（Sidebar，移动端折叠为顶/底导航）**：
   - 将 **图库（按年月日）**、**相册分类（相机/视频/截图/人物/地点/文档/卡证/自拍）**、**共享相册群组**、**传输中心** 与 **账号设置** 清晰陈列。
3. **主画廊区 + 右侧时间跳跃游标**：
   - 采用 CSS Grid 自适应列宽（桌面 `160px~180px` 响应式平铺，手机端自动切换 `3 列` 紧凑网格），按原图创建日期分块展示。

### 3.2 网页端元信息详查面板（Inspector / Metadata Panel）
- iCloud Web 在浏览大图或悬停卡片时，可通过「详情（`i` 按钮）」打开右侧/悬浮元信息面板：
  - **原图时间（Captured）**：严格展示照片/视频 EXIF 或封装头自带创建时间（而非服务端入库上传时间），并支持清晰对比。
  - **媒体属性**：格式（JPEG / HEIC / PNG / MP4 / MOV）、MIME 类型、像素分辨率（`W × H`）、视频时长、文件字节大小。
  - **地点与地理坐标（Location & Coordinates）**：展示解析到的地点及精确经纬度坐标（如 `31.230400, 121.473700` / `31.2304°N, 121.4737°E`）。
  - **拍摄设备与检验信息**：相机型号 / 镜头参数（EXIF `Make/Model/LensModel`）、存储冷热层级（`STANDARD` / `ARCHIVE`）与内容指纹 `SHA-256`。

### 3.3 大文件上传与云端取回体验
- **非阻塞式传输队列**：Web 端与移动端的上传/原图下载不阻断画廊浏览，统一收敛进「传输中心」面板，支持分片断点续传上传（Chunked Upload）与基于 `HTTP Range`（`206 Partial Content`）的断点续传下载，直观展示进度百分比、分片数与实时速率。

---

## 4. iOS 18 / iCloud Photos 与 MyPhoto 功能映射对照

| 设计维度 | iOS 18 / iCloud Photos 做法 | MyPhoto 当前落地实现（APK + Web） | 对应核心模块 / 文件 |
| :--- | :--- | :--- | :--- |
| **核心导航拆分** | 顶网格 + 下合集（Web 配侧边栏） | 底部/顶部清晰拆分：**图片**（年月日时间线）+ **相册**（8 大分类 + 共享群组）+ **传输** + **备份** + **设置** | [`main.dart`](file:///D:/code/src/meshimage/clients/mobile/lib/main.dart)、[`myphoto.html`](file:///D:/code/src/meshimage/server/internal/gateway/native/ui/myphoto.html) |
| **时间基准排序** | 严格按 `DateTimeOriginal` / 创建日期倒序 | 上传前解析 JPEG EXIF / MP4 `mvhd` / `AssetEntity.createDateTime`，写入 `captured_at` 并按原图时间倒序排序分组 | [`media_metadata.dart`](file:///D:/code/src/meshimage/clients/mobile/lib/services/media_metadata.dart)、[`gallery_screen.dart`](file:///D:/code/src/meshimage/clients/mobile/lib/screens/gallery_screen.dart) |
| **右侧时间线游标** | 边缘拖拽定位，实时显示年月气泡 | 图片页右侧内置丝滑拖拽时间线轨道 + 毛玻璃悬浮时间气泡 + 轻触震动反馈 | [`gallery_screen.dart`](file:///D:/code/src/meshimage/clients/mobile/lib/screens/gallery_screen.dart)、[`myphoto.html`](file:///D:/code/src/meshimage/server/internal/gateway/native/ui/myphoto.html) |
| **智能分类相册** | Media Types + Collections + Utilities | **8 大标准分类组**：相机、视频、截图、人物、地点（按坐标聚类）、文档、卡证、自拍 | [`albums_screen.dart`](file:///D:/code/src/meshimage/clients/mobile/lib/screens/albums_screen.dart)、[`service.go`](file:///D:/code/src/meshimage/server/internal/app/album/service.go) |
| **本地选图交互** | 最新拍照在最前、可预览放大再选中 | 设备选图按拍摄时间倒序分页全量加载，支持列表圆点直接勾选或点击放大左右滑动预览再勾选 | [`local_picker_screen.dart`](file:///D:/code/src/meshimage/clients/mobile/lib/screens/local_picker_screen.dart) |
| **元信息详情面板** | Info 抽屉含时间/相机/分辨率/地图坐标 | 详情弹窗统一呈现原图时间、格式、分辨率、地点、**地理坐标**、相机 EXIF、大小与 `SHA-256` | [`asset_metadata_sheet.dart`](file:///D:/code/src/meshimage/clients/mobile/lib/widgets/asset_metadata_sheet.dart) |
| **传输与断点续传** | 后台静默同步 + 右上角状态徽章 | 专用「传输」页面 + 角标计数，支持 512KB 分片上传续传与 `Range` 下载续传 | [`transfer_manager.dart`](file:///D:/code/src/meshimage/clients/mobile/lib/services/transfer_manager.dart)、[`transfers_screen.dart`](file:///D:/code/src/meshimage/clients/mobile/lib/screens/transfers_screen.dart) |
| **用户空间与设置** | 头像菜单查看个人账号与 iCloud 配额条 | 设置页展示用户头像、角色/会员等级、登录区域与「已用 / 总配额 / 可用」渐变进度条 | [`settings_screen.dart`](file:///D:/code/src/meshimage/clients/mobile/lib/screens/settings_screen.dart) |

---

## 5. 视觉规范统一：CloudShelf × Apple Photos 设计令牌

MyPhoto 兼顾 [CloudShelf Design System](file:///D:/code/ui.md) 的工程清晰度与 Apple Photos 的通透呼吸感：
- **双色系支持**：深色模式以 `#0F1117` 为画布底、`#151822` 为面板底；浅色模式以 `#F4F6FB` 为画布底、`#FFFFFF` 为纯白卡片底（搭配柔和投影）。
- **品牌与状态渐变**：主行动按钮与品牌标识统一采用 `linear-gradient(135deg, #5B8CFF, #8B6BFF)`；危险操作 `#F85149`、成功 `#3FB950`、归档警示 `#D29922`。
- **毛玻璃（Frosted Glass）**：导航栏、图片角标胶囊与时间线悬浮气泡统一使用 `backdrop-filter: blur(14px)` / `BackdropFilter(sigma: 14)`，既保证文字可读性，又不遮挡照片色彩延续感。

---

## 6. 下一阶段 UI/UX 精细化演进建议（Roadmap 参考）

基于上述 iOS 18 与 iCloud Photos 分析，MyPhoto 后续可继续迭代以下细节体验：
1. **网格极简去边框与「年 / 月 / 日」缩放切换**：将图片页缩略图外框从 `1px` 卡片线改为纯无边框贴合（仅保留 `2px` 缝隙），在底部增加「年 / 月 / 日」毛玻璃分段胶囊或双指捏合切换网格列数（`3列 ↔ 5列`）。
2. **日期吸顶标题（Sticky Date Headers）**：在滚动大量照片时，当前所处的 `YYYY年M月D日` 分组标题自动吸顶并附带当日地点摘要（如 `2025年10月3日 · 上海市`）。
3. **顶部头像空间状态胶囊**：在「图片」页右上角放入当前用户头像微标与环形配额指示，点击直接弹出配额与传输摘要浮层。
4. **iCloud Web 桌面端固定侧边栏与右侧抽屉**：当浏览器宽度 `>= 1024px` 时，将导航切换为左固定 `240px` 侧边栏（类似 iCloud.com Photos），大图灯箱右侧提供可折叠常驻「详情抽屉」，边看图边查坐标与 EXIF 参数。
5. **相似照片整理与回收站入口**：在「相册」页面下方增加「更多实用工具（Utilities）」分组，直接接入后端已实现的 [`GET /app/v1/albums/similar-groups`](file:///D:/code/src/meshimage/server/internal/app/album/service.go) 相似聚类与回收站找回界面。
