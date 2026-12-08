# APK 移动端术语表（`apk.md`）

## 相机胶卷 / Camera Roll 相关术语

| 平台/语境 | 英文术语 | 中文 | 说明 |
|-----------|---------|------|------|
| **iOS（早期）** | **Camera Roll** | 相机胶卷 | iOS 7 及之前的默认相册名称 |
| **iOS（现代）** | **Recents** / **All Photos** | 最近项目 / 所有照片 | iOS 8+ 引入 iCloud 照片图库后替代了 Camera Roll |
| **Android MediaStore** | **DCIM/Camera** | — | `DCIM` = **Digital Camera IMages**（数码相机影像），是 DCF 标准定义的目录 |
| **Android 相册 API** | **Camera bucket** | 相机存储桶 | MediaStore 中 `BUCKET_DISPLAY_NAME = "Camera"` 的分组 |
| **photo_manager (Flutter)** | **AssetPathEntity** with `isAll` | — | 代表「所有照片」或特定相册路径 |
| **行业标准** | **DCF (Design rule for Camera File system)** | 相机文件系统设计规则 | JEITA CP-3461 标准，规定了 `DCIM/` 目录结构 |

### 关键术语详解

- **Camera Roll** — 最广泛使用的通用术语，源自 iOS，泛指设备相机拍摄的照片存储位置
- **DCIM** — **Digital Camera IMages** 的缩写，是 DCF 标准（JEITA CP-3461）规定的顶层目录名，所有数码相机和智能手机都遵循此标准
- **Camera bucket** — Android MediaStore 的术语，指 `BUCKET_DISPLAY_NAME` 为 `Camera` 的媒体分组
- **belongsToCameraAlbum** — MeshImage 项目内部术语，通过检查 `DCIM/` 路径和相机 EXIF（make/model）判断资产是否来自相机胶卷

---

## 上传选择器默认相册行为

上传照片时，`LocalPickerScreen` 默认打开**相机胶卷（Camera Roll）**相册：

1. 获取设备所有相册列表（`PhotoManager.getAssetPathList`）
2. 通过 `_isPrimaryCameraAlbum()` 识别相机胶卷，匹配规则：
   - 相册名称为 `camera`、`相机`、`dcim`、`camera roll`、`胶卷`、`本机照片`
   - 或与 `detectDefaultCameraAlbumRelativePath()` 检测到的设备相机目录名匹配
3. 排列顺序：**相机胶卷 → 全部照片（All Photos） → 其他相册**（按数量降序）
4. 默认选中第一个有照片的相机胶卷，无相机相册时回退到「全部照片」

---

## Android MediaStore 存储路径约定

| 路径 | 用途 | 对应系统相册 |
|------|------|------------|
| `DCIM/Camera/` | 相机拍摄的照片和视频 | 相机 |
| `DCIM/Screenshots/` | 系统截图 | 截图 |
| `Pictures/` | 通用图片存储 | 图库 |
| `Pictures/WeiXin/` | 微信保存的图片 | 微信 |
| `Movies/` | 视频文件 | 视频 |
| `Movies/MyPhoto/` | MeshImage 下载的视频默认路径 | MyPhoto |
| `Pictures/MyPhoto/` | MeshImage 下载的图片默认路径 | MyPhoto |
| `Download/MyPhoto/` | MeshImage 下载到本地的文件 | 下载 |

---

## MeshImage 相册分类（albumGroup）

| 分类键值 | 中文 | 英文 | 判定规则 |
|----------|------|------|---------|
| `camera` | 相机 | Camera | 服务端默认分类，非视频、非截图的照片 |
| `video` | 视频 | Videos | `media_type == 'video'` |
| `screenshot` | 截图 | Screenshots | 文件名或路径包含 `screenshot` |
| `people` | 人物 | People | 文件名/路径包含 `people`、`portrait`、`face` 等 |
| `selfie` | 自拍 | Selfie | 文件名/路径/镜头信息包含 `selfie`、`front`、`自拍` |
| `document` | 文档 | Documents | 文件名/路径包含 `doc`、`scan`、`receipt` 等 |
| `idcard` | 卡证 | ID Cards | 文件名/路径包含 `idcard`、`passport`、`license` 等 |
| `location` | 地点 | Location | 有 GPS 坐标 |

---

## 媒体类型（MediaType）

| 类型值 | 中文 | 说明 |
|--------|------|------|
| `photo` | 照片 | 普通静态图片 |
| `live_photo` | 实况照片 | Live Photo / Motion Photo（JPEG + 嵌入 MP4） |
| `animated` | 动图 | GIF / 动态 WebP |
| `video` | 视频 | MP4 / MOV / MKV 等 |
| `raw` | RAW | DNG / RAW 等原始格式 |

---

## 图片格式与 MIME 类型

| 格式 | MIME 类型 | 魔数（Magic Bytes） |
|------|-----------|-------------------|
| JPEG | `image/jpeg` | `0xFF 0xD8` |
| PNG | `image/png` | `0x89 0x50 0x4E 0x47` |
| GIF | `image/gif` | `GIF87a` / `GIF89a` |
| WebP | `image/webp` | `RIFF....WEBP` |
| HEIC | `image/heic` | ISO BMFF `ftyp heic` |
| HEIF | `image/heif` | ISO BMFF `ftyp mif1` |
| MOV | `video/quicktime` | ISO BMFF `ftyp qt` |
| MP4 | `video/mp4` | ISO BMFF `ftyp isom/mp41` |

---

## Motion Photo / 实况照片检测

### XMP 元数据标记

| 标记 | 来源设备 | 说明 |
|------|---------|------|
| `GCamera:MicroVideoOffset=N` | Google Pixel | N = 视频从文件末尾的字节偏移 |
| `GCamera:MotionPhoto=1` | Google / 通用 | 标记为动态照片 |
| `MicroVideo=1` | Samsung 等 | 标记为微视频 |
| `Container:Item:Length=N` | 通用 | 嵌入视频的字节长度 |

### 二进制检测方法

1. **XMP 标记扫描** — 解析 JPEG APP1 段中的 XMP 数据，查找上述标记
2. **ftyp box 扫描** — 在 JPEG 1KB 之后扫描 ISO BMFF `ftyp` box
3. **反向 EOI 扫描** — 从文件末尾向前查找 JPEG EOI（`0xFF 0xD9`），检查其后是否有 `mdat`/`moov`/`free`/`ftyp` 数据

---

## Android versionCode 与版本管理

| 概念 | 说明 |
|------|------|
| `versionCode` | Android 系统用于比较版本高低的**整数**，高 versionCode 不能被低 versionCode 覆盖安装 |
| `versionName` | 用户可见的版本字符串（如 `1.0.57`），仅用于展示 |
| `--build-number` | Flutter 构建参数，对应 Android `versionCode` |
| `--build-name` | Flutter 构建参数，对应 Android `versionName` |
| `GITHUB_RUN_NUMBER` | CI 中使用的自增序号，作为 `versionCode` 和 `versionName` 的 patch 版本号 |

---

## 热更新与版本检查

| 术语 | 说明 |
|------|------|
| **Hot Update Manifest** | 服务端下发的配置清单，包含 gallery 分页大小、上传并发数等可热更新参数 |
| **compareSemver** | 语义化版本比较函数，去除 `+build` 后缀后按 `major.minor.patch` 数值比较 |
| **Latest Release** | GitHub Release 中标记为 "Latest" 的版本，`/releases/latest/download/` URL 指向它 |
| **Carry Forward** | CI 增量构建时，未变更组件的产物从上一个 Release 拷贝而非重新构建 |
