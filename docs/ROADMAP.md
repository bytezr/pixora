# Pixora 产品路线：对比 Adobe Bridge

> 现状基线见 `Native/README.md`，界面约定见 `Native/Design/DESIGN-SYSTEM.md`。
> 本文只回答两个问题：**和 Bridge 比缺什么**、**我们独有什么**，以及由此得出的实现顺序。

## 1. 定位差异

Pixora 目前是**目录作用域内的快速挑片器**，Bridge 是**跨目录的资产中枢**。差距的大头不是按钮数量，而是三处结构性缺口。

## 2. 结构性缺口

| # | 缺口 | 现状 | 影响 |
| --- | --- | --- | --- |
| A | **只有目录作用域** | `PhotoQuery.directory` 只匹配直接子项，UI 永远钉在当前目录；未选目录时不显示照片 | 「找出全库 5 星」做不到 |
| B | **没有关键词** | `tags` / `asset_tags` 表含 `parent_id`，无 UI | 只能靠文件名搜索 |
| C | **标记不出库** | 评分/旗标/色标只写 SQLite，从不碰原文件 | Lightroom / Camera Raw / Capture One 看不见挑片结果 |

C 同时是优点（见第 4 节），代价是互通性。

## 3. 功能缺口清单

| Bridge 有 | Pixora | 难度 |
| --- | --- | --- |
| Collections / Smart Collections | 无 | 中 |
| 关键词分层面板 | 机器分类已用上 `tags` / `asset_tags`，手工关键词仍无 UI | 中 |
| XMP / sidecar 读写 | 无 | 中（单向导出较易） |
| 堆栈（手动 + HDR/全景自动） | 无 | 中 |
| 批量重命名（令牌模板） | 仅单个重命名 | 低（可复用 CLI 的 `Template.swift`） |
| 导出 / Output（多格式、PDF 印样） | 无 | 中（CLI 已有管线，缺连线） |
| Review Mode / 对比视图 | ✅ 沉浸式全屏查看，单张与 2–4 张对比同一功能 | — |
| 筛选面板带分面计数（相机 / ISO / 日期…） | 仅评分 / 旗标 / 色标 | 中 |
| IPTC 元数据编辑 | EXIF 只读 | 中 |
| Camera Raw 调整 | 无（CLI 独立未连通） | 高 |
| 多格式（PSD / AI / PDF / 视频） | 仅照片，RAW 只读内嵌预览 | 高 |
| 工作区布局保存 | 布局固定 | 低 |
| Favorites / 最近目录 | 仅 roots | 低 |
| 排序升降序切换 | 4 个排序键，无方向 | 很低 |
| 重复检测 / 地图 / 幻灯片 / 发布 | 无 | — |

`assets.favorite` 列同样建好未用。

## 4. Pixora 独有 / 明显更好

1. **浏览器内置直方图**（亮度 + RGB）。Bridge 没有，它的直方图只在 Camera Raw 里。判断曝光不必进编辑器。
2. **永不写原文件**。不产生 XMP、不撒 sidecar；移动 / 重命名后标记靠数据库身份保留。
3. **真索引而非每目录缓存**。SQLite 加 `(rating,flag,label)`、`(capture_time)`、`(root_id,parent_path,filename)` 三个索引，300/页分页。Bridge 在大目录上慢是共识。
4. **键盘直给的挑片手感**：`0–5`、`P`/`X`/`U` 单键无修饰符（Bridge 需 ⌘1–⌘5）。
5. **画廊 + 胶片条与网格共享选择和标记**，切视图不丢状态。
6. **系统原生**：Quick Look 预览、沙盒 + 目录授权、Liquid Glass、Icon Composer 图标，4 MB 的 App。
7. **配套 CLI**（`xpix adjust/crop/resize/watermark/lut/process`）：胶片 LUT、EXIF 模板水印、可脚本化批处理。Bridge 只有 Photoshop 自动化，没有 CLI。

## 5. 计划中的功能

### 5.1 曝光检测与筛选（新增）

按曝光问题筛选照片：过曝 / 欠曝 / 正常。

- 统计已有：`HistogramService` 已在算 R/G/B + Rec.709 亮度四条 256 bin 曲线，并已提供 `shadowClipping` / `highlightClipping` / `tonalShare`。
- 缺的是**把这些数落进索引**：现在直方图是选中单张时按需计算并缓存 256 条，没有入库，因此无法参与查询。
- 实现路径：扫描时（或首次生成缩略图时）顺带算出溢出比例与调性分布，写进 `assets` 的新列；筛选面板增加「曝光」一项；需要一次 schema 迁移。
- 与缺口 A 相关：曝光筛选在单目录内价值有限，配合全库作用域才成立。

### 5.2 智能分类（新增）

调用系统能力识别照片内容（人像 / 风光 / 城市 / 动物…），据此分类与筛选。

- 系统能力：Vision 的 `VNClassifyImageRequest` 提供离线的图像分类标签，人脸另有 `VNDetectFaceRectanglesRequest`；`VNGenerateImageFeaturePrintRequest` 还能做相似度聚类（可延伸到重复检测）。全部本地运行，不联网，符合沙盒与隐私取向。
- 数据落点：`tags` / `asset_tags` 两张表已经为此建好（含 `parent_id` 支持层级），机器标签与将来的手工关键词可以共用，用来源字段区分。
- 成本：分类在缩略图（512 px）上跑即可，与直方图同批，不额外解码。
- 与缺口 B 相关：这项做完，关键词 UI 就有了第一批内容，两件事应该合并设计。

## 6. 实现顺序

| 顺序 | 功能 | 状态 | 说明 |
| --- | --- | --- | --- |
| 1 | **全库 / 递归作用域** | ✅ 已实现 | 缺口 A。查询层本就支持，UI 改动极小 |
| 2 | **XMP 边车单向导出** | ✅ 已实现 | 缺口 C。可选、不改原文件，一步打通 LR / C1 |
| 3 | 对比视图 | ✅ 已实现 | 与单张全屏合并为一个「查看」功能：沉浸式全屏，1 张铺满 / 2–4 张并排，hover 浮出玻璃标记条 |
| 4 | 批量重命名 | 待做 | 复用 CLI 的模板引擎 |
| 5 | 智能分类（5.2） | ✅ 已实现 | 侧栏「分类」标签页；9 个固定类别，写入 `tags` / `asset_tags` |
| 6 | 曝光检测与筛选（5.1） | 待做 | 需 schema 迁移，依赖顺序 1 才有价值 |
| 7 | 关键词 UI | 待做 | 表已就绪；做完才算资产管理 |

排序方向切换、Favorites 这类边角随手可加，不占路线图位置。

## 7. 参考

- [Bridge 工作区与面板](https://helpx.adobe.com/bridge/desktop/workspaces-and-panels/overview-of-the-workspace.html)
- [Collections](https://helpx.adobe.com/bridge/desktop/organize-and-find-files/organize-files-and-folders/use-collections.html)
- [Keywords](https://helpx.adobe.com/bridge/desktop/organize-and-find-files/tag-and-find-files/use-keywords.html)
- [Stacks](https://helpx.adobe.com/bridge/desktop/organize-and-find-files/organize-files-and-folders/stack-files.html)
- [元数据与 XMP](https://helpx.adobe.com/sk/bridge/using/metadata-adobe-bridge.html)
