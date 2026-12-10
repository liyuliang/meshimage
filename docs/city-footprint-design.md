# MeshImage 城市足迹（City Footprints）设计文档

## 1. 背景与目标

在已有离线地理信息提取（`location` / `latitude` / `longitude`）与「地点」城市分组的基础上，增加**城市足迹**可视化界面，帮助用户直观查看照片的地理分布：

1. **国家筛选（默认中国）**：支持切换国家（默认选中 `中国 (CN)`），并展示当前国家的去过城市数量、国家城市总基数及**点亮百分比**（如 `6 / 44 · 13.6%`）。
2. **按照片数量分级着色**：某个城市下照片越多，对应区块/热力标记颜色越深（分 5 档渐变：未点亮、1–5、6–20、21–100、100+）。
3. **交互下钻**：点击地图上的城市区块或下方城市排行项，直接进入该城市的全部照片列表（支持预览、下载、删除）。
4. **轻量高性能**：零第三方地图 SDK、零在线瓦片依赖，在千元机与 Web 端均保持 60fps 流畅交互。

---

## 2. 架构与接口设计

### 2.1 服务端聚合接口：`GET /app/v1/albums/footprints`

- **请求参数**：
  - `user_id`（可选，由登录态自动解析）
  - `country`（可选，默认 `CN`；传 `ALL` 表示全球汇总）
- **响应结构**：
```json
{
  "country": "CN",
  "country_name": "中国",
  "total_cities": 44,
  "visited_cities": 5,
  "visited_pct": 11.4,
  "total_photos": 182,
  "countries": [
    {"code": "CN", "name": "中国", "total_cities": 44, "visited_cities": 5},
    {"code": "JP", "name": "日本", "total_cities": 5, "visited_cities": 1}
  ],
  "cities": [
    {
      "city": "广州市",
      "country": "CN",
      "lat": 23.1291,
      "lng": 113.2644,
      "count": 86,
      "level": 3,
      "cover_asset_id": 1024
    }
  ]
}
```
- **城市归一化规则**：
  1. 去除 `location` 末尾自带的坐标括号（如 `中国 · 广州市 (23.1291°N, 113.2644°E)` → `中国 · 广州市`）；
  2. 按 `·` 分隔提取国家与城市，若仅有经纬度则通过内置离线城市表匹配最近城市（`dist <= 0.65`）；
  3. 仅统计未放入回收站（`!IsDeleted`）的媒体资产，按用户权限隔离。
- **分级规则（`level`）**：
  - `0`：未点亮（`count == 0`）
  - `1`：`1 <= count <= 5`
  - `2`：`6 <= count <= 20`
  - `3`：`21 <= count <= 100`
  - `4`：`count > 100`

### 2.2 国家与城市基数表

为确保「去过城市百分比」准确且客户端零体积膨胀，服务端维护轻量化标准城市目录（覆盖中国 44 座主要地级以上城市与港澳台，及日/韩/新/美/英/法/澳主要城市），并随接口下发 `total_cities` 与城市坐标。

---

## 3. 终端渲染与交互设计

### 3.1 APK 端（Flutter `CustomPainter` + `InteractiveViewer`）

1. **入口位置**：在 `相册 -> 地点` 页面顶部提供 **「城市足迹」** 看板卡片（点击打开全屏 `CityFootprintsScreen`）。
2. **视觉与交互**：
   - 顶部国家选择器（横向胶囊：`中国` 默认选中、`日本`、`美国`、`英国`、`全部` 等）；
   - 概览指标卡：已点亮城市数 / 城市总数、点亮百分比进度条、足迹照片总数；
   - **离线矢量地图画布**：使用 Flutter `CustomPainter` 绘制轻量矢量国家轮廓（China 边界抽稀轮廓点集，仅 ~2KB）+ 全量基准城市区块（未点亮呈浅灰微点，已点亮城市按 `level` 渲染 4 档蓝色/靛青热力区块 + 光晕，照片越多区块越大越深）；支持双指缩放与拖拽；
   - 点击画布中任一已点亮城市区块（带命中容差半径）或下方城市排行卡片，直接推入 `_AlbumCategoryDetailScreen(locationGroup: city)` 查看该城市照片。
3. **性能指标**：
   - 额外包体积 < 15 KB；内存增量 < 8 MB；单帧绘制耗时 < 2ms（60fps）。

### 3.2 Web 端（`MyPhoto`）

- 在 `myphoto.html` 的「地点」视图顶部新增轻量化 **城市足迹** 面板，调用同一 `/app/v1/albums/footprints` 接口展示国家切换、百分比进度与城市热度卡片。

---

## 4. 验证与测试计划

1. **服务端单测**：在 `server/internal/gateway/native/router_test.go` 验证 `/app/v1/albums/footprints` 的国家默认/切换、百分比计算、城市归一化（含带坐标后缀的 `location`）及回收站资产过滤。
2. **移动端单测**：在 `clients/mobile/test/api_client_test.dart` 验证 `getCityFootprints` 解析与 `_cityGroupName` 对带坐标后缀 `location` 的提取。
3. **构建与 CI**：执行 `make test-server`、`make test-web`，重新部署集群 `meshimage-control-plane` 镜像，合并 `main` 触发 CI 完成全量/增量测试与 APK 发布。
