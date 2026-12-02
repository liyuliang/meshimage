# MeshImage & MyPhoto 图片与视频「相似整理」聚合设计方案（`similar-cleanup-design.md`）

> **状态**：设计已完成，待后续迭代开发（当前仓库已有初版 `PHash` 与 `GET /app/v1/albums/similar-groups` 基础骨架）。  
> **关联文档**：[app.md](./app.md) · [architecture.md](./architecture.md) · [ios18-icloud-photos-design.md](./ios18-icloud-photos-design.md) · [structure.md](./structure.md)

---

## 1. 设计目标与现状差距

### 1.1 现有基础与痛点
当前 [`server/internal/app/album/service.go`](../server/internal/app/album/service.go) 已提供 `FindSimilarGroups(userID)`、`SimilarGroup` 模型与 `/app/v1/albums/similar-groups` 接口，但存在 5 个核心局限：

1. **真实上传链路尚未自动计算指纹**：端侧（Android / iOS / Web）与服务端入库时均未生成图片 `pHash` 或视频关键帧指纹，`PHash == 0` 的真实资产会被 `FindSimilarGroups` 直接跳过。
2. **仅覆盖单帧 `pHash`，无法准确识别相似视频**：目前仅凭单一 `PHash` + 时长差 `≤ 1s` 判断视频相似，片头相似但正文不同的视频易误聚；转码/裁剪前后的视频缺乏多点采样比对。
3. **跨端转发场景误漏**：跨端（如 Android 原图 vs iPhone 压缩/转码、微信转发重存）常导致 `captured_at` 丢失或偏移超过 `10s`，现有时间窗规则会直接拆散，而完全相同字节的历史旧资产（即使已存在多条 `MediaAsset`）也未被聚合提示。
4. **“留最佳”策略过于单一**：目前仅按 `SizeBytes` 最大推荐保留，未综合分辨率（`width × height`）、Live Photo 配对完整度、EXIF/GPS 元信息完整度与格式代际（如 HEIC vs 重压缩 JPEG）。
5. **交互与防误删能力不足**：尚缺乏分组原因分类、可释放空间预估、“忽略此组（不视为相似）”持久化以及视频/图片对比预览交互。

### 1.2 设计原则
- **零云端 AI 推理成本**：全部特征在**端侧上传时**或**服务端异步缩略图流水线（基于纯图像灰度 dHash/pHash + 多关键帧指纹）**零成本提取，不依赖 GPU/外部视觉大模型。
- **宁缺毋滥，误聚可退**：高置信度（完全同 Hash / 高相似低汉明距离）默认推荐清理；低置信度仅建议查看并允许用户一键「忽略分组」。
- **基座与上层解耦**：指纹提取与相似聚合归属于 **MyPhoto 应用层**，**MeshImage 存储基座** 仅提供对象读取与缩略图缓存。

---

## 2. 多模态媒体指纹模型（图片 + 视频）

### 2.1 数据结构扩展（拟变更 `media_assets` / `MediaAsset`）

| 字段名 | 类型 | 适用范围 | 说明 |
| :--- | :--- | :--- | :--- |
| `dhash` / `phash` | `uint64` (BIGINT) | 图片 / 视频首帧 | 64 位差值哈希（dHash）或 DCT 感知哈希，兼容已有 `phash` 字段 |
| `video_frame_hashes` | `[]uint64` (JSONB) | 视频 / Live Photo | 在时长 `15%`、`50%`、`85%` 处采样 3 帧（长视频 5 帧：`10%/30%/50%/70%/90%`）计算的 64 位视觉指纹序列 |
| `aspect_ratio_bp` | `int` | 图片 / 视频 | `round((width / height) * 1000)`，防止横竖屏裁切图误匹配 |
| `sharpness_score` | `float32` | 图片 | 拉普拉斯梯度方差估计（缩略图 128×128 局部计算），辅助连拍选清晰度最高一张 |

> PostgreSQL 持久化将通过新增迁移脚本扩展列，并允许对历史 `phash = 0` 的存量资产通过后台 Worker（利用已生成的 `thumb_md` / `thumb_sm`）惰性回填，无需重新下载原图。

### 2.2 端侧与服务端协同提取流水线

```text
[客户端选图 / 上传]
  ├── 图片：解码缩略图 (32×32 -> DCT 64bit pHash 或 9×8 灰度 dHash) + 计算清晰度分值
  └── 视频：利用原生解码 / 浏览器 <video> canvas seek 至 15%、50%、85% 提取 3 帧缩略图指纹
          │
          ▼  (随 POST /app/v1/backup/commit 上报；若端侧未传则由服务端兜底)
[服务端 Metadata/Thumb Worker]
  ├── 图片：若 req.PHash == 0，解码 ThumbMD / 原图生成标准 64-bit pHash
  └── 视频：可选抽帧或由客户端补上报，保证跨端(Web/Android/iOS)算法口径一致（统一 9×8 dHash + 8×8 DCT pHash）
```

> **口径一致性约束**：由于不同端解码色彩空间微小差异，采用 **BT.601 灰度（`0.299R + 0.587G + 0.114B`）+ 双线性缩放** 作为标准前置流程，确保同一张照片在 Android、iOS、Web 端产出的指纹汉明距离 `≤ 2`。

---

## 3. 相似聚类规则与分组类型（Clustering Rules）

为兼顾准确率与性能，服务端将相似组分为 4 个明确类别（`group_type`），并按照以下矩阵判定两条未删除资产 `A`、`B`（同 `OwnerID`）是否相似：

### 3.1 分组类型与判定阈值

| 分组类型 `group_type` | 中文标签 | 适用媒体 | 核心判定条件 |
| :--- | :--- | :--- | :--- |
| `EXACT_DUP` | 完全重复 | 图片 / 视频 | 历史遗留同 `PrimaryObjectHash`（相同字节）的活跃记录 |
| `BURST_PHOTO` | 连拍与微调 | 图片 / 实况 | 同画幅方向（`abs(aspectA - aspectB) <= 80`）且 `Hamming(pHashA, pHashB) <= 6` 且拍摄时间差 `<= 15s`（或 `location` GPS 距离 `< 200m` 且 `Hamming <= 4`） |
| `TRANSCODE_DUP` | 跨端重复 | 图片 | 不限拍摄时间差，满足极严视觉一致性：`Hamming(pHashA, pHashB) <= 2` 且尺寸长宽比偏差 `<= 5%`（专门捕获微信/AirDrop 转发、HEIC↔JPG 转码去 EXIF 副本） |
| `SIMILAR_VIDEO` | 相似视频 | 视频 | 时长相近（`abs(durA - durB) <= max(1500ms, 5% * minDur)`），画幅比例相近，且对应关键帧序列满足 **平均汉明距离 `<= 6`** 且 **任意对齐帧最大距离 `<= 10`**（若仅有主 `PHash` 时退化为 `Hamming <= 4`） |

### 3.2 大规模资产的高效聚类算法（替代全量 O(N²)）
当用户图库增长至 `10,000 ~ 100,000+` 张时，O(N²) 逐对比较会出现明显延迟，设计采用 **Multi-Index Hashing (MIH) + 有界并查集（Bounded Union-Find）**：

1. **分桶预筛（LSH Banding）**：
   - 将每个 64 位指纹拆分为 **4 段各 16 位** 子串分别建立倒排桶 `bucket[band][subHash16] -> []assetIdx`。
   - 根据抽屉原理，任何汉明距离 `≤ 3` 的指纹对**必然至少命中 1 个相同子桶**；对于连拍场景则直接先按**拍摄时间滑动窗口（15s）**切片再局部比较。
2. **并查集聚合与链式漂移防护**：
   - 使用 Union-Find 合并相似对形成连通分量；
   - **直径约束（Diameter Guard）**：合入新成员前要求与当前簇代表帧（Cluster Medoid）的汉明距离 `<= 阈值 + 2`，防止 `A~B~C~D` 连拍长链把头尾完全不同的场景误合并进同一组。
3. **忽略列表过滤（Dismissed Pairs / Groups）**：
   - 用户点击「全部保留 / 不是相似」后，写入持久化表 `ignored_similar_groups(owner_id, signature_hash)`；每次聚类返回前剔除被忽略的组（只有新增第三张相似文件时才会重新触发提醒）。

---

## 4. 「保留最佳」综合评分算法（Best-Keep Scoring）

不再只看文件字节数，对同组内每个候选资产 `c` 计算综合推荐分 `Score(c)`（选最高分作为 `recommended_keep_id`）：

$$\text{Score}(c) = W_{\text{res}} \cdot \text{PixelRank}(c) + W_{\text{meta}} \cdot \text{MetaScore}(c) + W_{\text{tech}} \cdot \text{QualityScore}(c) + W_{\text{size}} \cdot \text{SizeBonus}(c)$$

具体权重与加分项：
1. **分辨率优先（`+40` 分归一化）**：`width × height` 越高分越高；明显低于同组最大分辨率 `< 50%` 的低清缩略/转发图大幅降权。
2. **原图格式与动态完整度（`+25` 分）**：
   - 照片：`RAW / DNG (+25)` > `HEIC / PNG (+20)` > `JPEG (+15)` > `WEBP (+10)`；
   - 带 `PairedVideoHash` 的 Live Photo 额外 `+10`（避免只留静态副本丢实况动态）；
   - 视频优先保留高分辨率（4K > 1080P > 720P）与原封装格式。
3. **元信息完整度（`+20` 分）**：
   - 具备有效 `captured_at`（`+8`）、具备地理坐标 `latitude/longitude`（`+6`）、具备相机 EXIF 参数（`+6`），优先淘汰被社交软件抹除元信息的副本。
4. **画面清晰度 / 存储状态 / 体积兜底（`+15` 分）**：
   - 非截图 (`!is_screenshot`) `+5`，`STANDARD` 热层相比 `ARCHIVE` `+3`（便于即点即看），清晰度分值与 `size_bytes` 归一化加权 `+7`。

同时为每个资产生成简洁的 **推荐标签（`keep_reason`）**：如 `分辨率更高 · 含原始位置与时间`、`清晰度最佳 · Live 实况完整`，便于用户在界面上直观判断。

---

## 5. API 契约扩展规划（后续开发对齐）

### 5.1 查询相似组：`GET /app/v1/albums/similar-groups`
- **新增查询参数**：
  - `user_id`（默认当前登录态）
  - `media_type`：`all`（默认） | `photo` | `video`
  - `group_type`：可选按 `EXACT_DUP` / `BURST_PHOTO` / `TRANSCODE_DUP` / `SIMILAR_VIDEO` 过滤
- **响应结构升级**（向后兼容旧版 `recommended_keep_id` 与 `assets`）：
  ```json
  {
    "summary": {
      "total_groups": 12,
      "photo_groups": 9,
      "video_groups": 3,
      "reclaimable_bytes": 184549376
    },
    "groups": [
      {
        "group_key": "burst_102_104",
        "group_type": "BURST_PHOTO",
        "group_label": "连拍相似",
        "recommended_keep_id": 102,
        "keep_reason": "分辨率最高 · 含地理坐标",
        "reclaimable_bytes": 12582912,
        "assets": [ ... ]
      }
    ]
  }
  ```

### 5.2 忽略相似组：`POST /app/v1/albums/similar-groups/ignore`
- **请求体**：`{ "asset_ids": [101, 102, 103] }`
- **行为**：计算排序后的资产 ID 签名并落库 `ignored_similar_groups`，后续 `similar-groups` 不再返回完全一致的该集合。

---

## 6. 客户端 UI / UX 交互规范（APK & Web MyPhoto 统一）

延续 [ios18-icloud-photos-design.md](./ios18-icloud-photos-design.md) 的极简设计语言：

1. **顶部摘要与筛选栏**：
   - 分段切换：`全部` / `图片` / `视频`；
   - 精简提示：`N 组 · 可释放 XX MB`（支持一键进入「选择 / 全选 / 清理」批处理）。
2. **单组卡片交互升级**：
   - 展示组类型徽章（如 `连拍`、`跨端重复`、`相似视频`）与预计可释放空间（`省 12.4 MB`）；
   - 横向滑动或对比并排卡片中，点击任意照片/视频右下角勾选即可**手动切换保留目标（默认高亮 `最佳` 徽章）**；点击缩略图支持**直接全屏/双栏对比预览**（视频支持原片播放与倍速对比画质）；
   - 卡片操作：简洁双按钮「忽略」与「清理（留最佳）」。
3. **批量安全删除与防误删保障**：
   - 删除调用现有 `POST /app/v1/assets/batch-delete`（遵循 `ARCHIVE < 60 天` 延迟物理销毁保护，避免云存储提前删除违约金）。

---

## 7. 后续分阶段实施计划（Todo Checklist）

- [ ] **Step 1：DB 与核心指纹结构**：新增 PostgreSQL 迁移（`dhash`、`video_frame_hashes`、`aspect_ratio_bp`、`sharpness_score`、`ignored_similar_groups`）。
- [ ] **Step 2：端侧 & 服务端指纹提取**：APK（Dart 图像采样 dHash + `video_player` / 缩略图抽帧）与 Web Canvas、服务端 Go `image` 包补全统一 `pHash` / `dHash` 计算与存量惰性回填。
- [ ] **Step 3：服务端聚类引擎与综合评分**：用 LSH 分桶 + 有界并查集 + 4 维 Best-Keep 评分升级 `FindSimilarGroups`，新增视频多帧匹配与 `similar-groups/ignore` 接口及单测。
- [ ] **Step 4：APK 与 Web MyPhoto 界面升级**：接入「全部 / 图片 / 视频」筛选、可释放空间统计、手动切换保留项、对比预览与「忽略」操作。
