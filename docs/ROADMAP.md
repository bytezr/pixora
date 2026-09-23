# Pixora 产品路线

> 现状基线见 `Native/README.md`，界面约定见 `Native/Design/DESIGN-SYSTEM.md`。
> 本文合并了原 `NATIVE-ROADMAP.md`（阶段目标、产品原则、性能目标）与对 Adobe Bridge 的功能对比，是原生 App 唯一的路线图。
>
> 历史背景：需求以 2026-09-21 的图片管理 PRD 为准，iOS 由用户决定延后。`PROJECT-STATUS.md` / `HANDOFF-SWIFT.md` 里「CLI、无需 GUI、优先富士 RAW」是移植期的约束，不再适用于原生 App；旧 CLI 仍独立保留。

## 1. 产品原则

- 用户现有目录优先；**不托管、不复制原图**。
- 普通标记只写本地索引，**从不修改原文件**；导出到 XMP 边车是显式的、单向的。
- 文件操作必须由用户发起，且移动/重命名后标记随 Asset 身份保留。
- Asset 身份不依赖路径；文件缺失不自动删除记录。
- 浏览与挑片优先于编辑。
- 日期不是 Tag；Rating / Flag / Label 是三个独立维度，不得合并成一个分类字段。

## 2. 定位：对比 Adobe Bridge

Pixora 是**挑片器**，Bridge 是**跨目录的资产中枢**。差距的大头不是按钮数量，而是三处结构性缺口——其中两处已补。

| # | 缺口 | 状态 |
| --- | --- | --- |
| A | 只有目录作用域 | ✅ 已补：`PhotoQuery.scope` 三档（当前文件夹 / 含子文件夹 / 整个资料库） |
| B | 没有关键词 | 部分：机器分类已写入 `tags` / `asset_tags`，**手工关键词仍无 UI** |
| C | 标记不出库 | ✅ 已补：XMP 边车单向导出。不出库同时是原则（见 §1），导出是可选的桥 |

### 仍缺的功能

| Bridge 有 | Pixora | 难度 |
| --- | --- | --- |
| Collections / Smart Collections | 无 | 中 |
| 关键词分层面板（手工） | 表已就绪，无 UI | 中 |
| XMP 读回 | 仅单向导出 | 中 |
| 堆栈（手动 + HDR/全景自动） | 无 | 中 |
| 批量重命名（令牌模板） | 仅单个重命名 | 低（复用 CLI 的 `Template.swift`） |
| 导出 / Output（多格式、PDF 印样） | 无 | 中（CLI 已有管线，缺连线） |
| 筛选面板带分面计数（相机 / ISO / 日期…） | 仅评分 / 旗标 / 色标 / 分类 | 中 |
| IPTC 元数据编辑 | EXIF 只读 | 中 |
| Camera Raw 调整 | 无（CLI 独立未连通） | 高 |
| 多格式（PSD / AI / PDF / 视频） | 仅照片，RAW 只读内嵌预览 | 高 |
| 工作区布局保存 | 布局固定 | 低 |
| Favorites / 最近目录 | 仅 roots | 低 |
| 排序升降序切换 | 4 个排序键，无方向 | 很低 |
| 重复检测 / 地图 / 幻灯片 / 发布 | 无 | — |

`assets.favorite` 列建好未用。

### Pixora 独有 / 明显更好

1. **浏览器内置直方图**（亮度 + RGB）。Bridge 没有，它的直方图只在 Camera Raw 里。
2. **永不写原文件**。不撒 sidecar；移动 / 重命名后标记靠数据库身份保留。
3. **真索引而非每目录缓存**。SQLite 加 `(rating,flag,label)`、`(capture_time)`、`(root_id,parent_path,filename)` 三个索引，300/页分页。
4. **键盘直给的挑片手感**：`0–5`、`P`/`X`/`U` 单键无修饰符（Bridge 需 ⌘1–⌘5）。
5. **查看器单张全屏与 2–4 张对比是同一功能**，缩放与平移同步；画廊 + 胶片条与网格共享选择和标记。
6. **本机图像分类**（Vision，9 个类别，不联网）。
7. **系统原生**：Quick Look、沙盒 + 目录授权、Liquid Glass、Icon Composer 图标，4 MB 的 App。
8. **配套 CLI**（`xpix adjust/crop/resize/watermark/lut/process`）：胶片 LUT、EXIF 模板水印、可脚本化批处理。Bridge 只有 Photoshop 自动化，没有 CLI。

## 3. 阶段进度

| 阶段 | 目标 | 状态 |
| --- | --- | --- |
| 原型 | 授权 → 扫描 → SQLite → 原生网格 → JPEG/RAW 内嵌预览 | ✅ 可运行 |
| V0.1 | 可靠的目录 / 身份 / 增量索引 / EXIF / 分级预览 / 文件操作 | 基本完成；**原图 100% 规模、异常卷、完整 UI 验收待补** |
| V0.2 | Rating / Flag / Label / AND 筛选 / 排序 / 批量 / 键盘 / 重启持久化 | 基本完成；大规模与交互验收待补 |
| V0.3 | 独立 Tag、父子模型、Timeline、组合筛选 | 部分：机器分类已用上标签表；**手工 Tag、父子 UI、Timeline 未做** |
| V0.4 | 层级 Tag、Smart Collection、高级检索、XMP | 部分：XMP 单向导出已做；其余未做 |
| V0.5 | 批量重命名 / 移动、去重、联系表、导出、工作区 | 部分：移动已做；其余未做 |
| V1.0 | 100k 规模、NAS / 外接 SSD、崩溃恢复、元数据完整性 | 长期目标，非现阶段承诺 |
| V2 | Original + Adjustment Parameters 非破坏编辑 | 旧处理核心保留为未来能力，尚未接入 App |
| iOS | Files / 图库入口与触屏工作流 | 用户决定延后 |

## 4. 计划中的功能

### 4.1 曝光检测与筛选

按曝光问题筛选：过曝 / 欠曝 / 正常。

- 统计已有：`HistogramService` 已在算 R/G/B + Rec.709 亮度四条 256 bin 曲线，并提供 `shadowClipping` / `highlightClipping` / `tonalShare`。
- 缺的是**把这些数落进索引**：现在是选中单张时按需计算并缓存，没有入库，无法参与查询。
- 路径：扫描或首次生成缩略图时顺带算出溢出比例与调性分布，写进 `assets` 新列；筛选面板加「曝光」一项；需要一次 schema 迁移。
- 依赖作用域（缺口 A）才有价值——单目录内筛曝光意义有限。

### 4.2 关键词 UI（与已实现的分类合并设计）

- 机器分类已经在写 `tags` / `asset_tags`（`tags.id` 即类别名，表含 `parent_id` 支持层级）。
- 手工关键词应与机器标签**共用同两张表**，用来源字段区分，否则会出现两套互不相认的标签体系。
- 做完这项才算得上「资产管理」，而不只是挑片器。

### 4.3 导出（已实现）

把 CLI 的处理核心接进 App：胶片预设（LUT）、文字水印、以及用同一套模板引擎做的**批量重命名**，合成一个「导出」动作。

- App 直接链接根包的 `XpixCore` 产品，不复制实现；预设是内置的（`FilmSimulation.presets`），不依赖沙盒外的 `.cube` 文件。
- 水印是文字 + EXIF 模板变量，也不需要外部文件。
- 参数在导出界面里编辑：水印（开关 / 文字 / 字体 / 字号 / 颜色 / 不透明度 / 底板 / 位置）、文件名模板、输出格式与质量；改动写回 App 容器内的 `export.toml`，格式与 CLI 的 TOML 一致，两边仍读同一个文件。
- 导出抽屉**实时预览全部预设**；水印覆盖在大图上，可自由拖动定位（松手归位到最近的命名锚点 + 偏移量），带可选的胶囊底板。
- CLI 侧同步扩展：`[watermark]` 新增 `offset_x` / `offset_y` / `plate` / `plate_color` / `plate_opacity` / `plate_padding` / `plate_radius`，并修正了文字水印在贴边位置会溢出画面的定位错误。

### 4.4 扩充胶片预设

现在只有 5 个（`NN` / `NEG` / `NCG` / `VV` / `VV2`），都来自富士机内配方体系（参数表见 `docs/PROJECT-STATUS.md` §6）。想扩到 10 个上下，但有三件事必须先做，否则扩了也白扩：

- **`sharpness < 0` 目前被静默丢弃**（`Sources/XpixCore/FilmSimulation.swift:76` 是 `if sharpness > 0`）。柔化只有 `clarity` 负值这一条路生效。旧 Go 版的 `<0` 走高斯模糊（§6 第 7 条），Core Image 侧要补一条对应分支，或者明确规定这个字段只取非负值、柔化统一交给 clarity。不定这个，任何带"柔"意图的新预设都是在调一个不生效的旋钮。
- **黑白预设需要通道混合。** 靠 `saturation: 0` 得到的是 Rec.709 加权灰，所有黑白预设只会在反差和颗粒上有区别。胶片的黑白性格来自光谱响应，要在饱和度归零前插一个 `colorMatrix` 做通道加权，否则 Tri-X 和 HP5 这类名字名不副实。
- **预设条是串行渲染的**（`Native/Sources/XpixApp/PhotoExport.swift:743`），每个预设一次 420px 预览。数量翻倍即等待翻倍，扩到两位数之前要改成并发或懒加载。

扩充时的约束：

- **旧 key 不能消失。** 用户容器里的 `export.toml` 存着 `preset = "..."`，`FilmSimulation.named` 找不到就抛错、导出面板的选中项丢失。同时这 5 个 key 被硬编码在 `Tests/XpixCoreTests/CoreTests.swift:216`、`scripts/integration.py:47,51`、`FilmSimulation.swift:37` 的错误信息、`README.md:54`、`Native/README.md:164` 和 `ExportSettings.swift:69` 写进用户文件的注释里——改动要一起过一遍。
- **按底座去重，不按胶片品牌铺开。** 一个富士底座（Classic Chrome / Eterna / Reala Ace / Velvia…）挑一个代表配方即可；按品牌列会撞车：Reala Ace 与现有 `NEG` 重复，Velvia 与 `VV`/`VV2` 重复，Classic Negative 与 Superia 本就同源。
- **数值必须重标定，不能照抄机内参数。** `docs/HANDOFF-SWIFT.md:205` 已写明这点：机内配方是 8-bit JPEG 管线上的数，换到 Core Image 的线性 float + RAW 输入会完全不同。现有 5 个的映射本身就不是公式（`VV2` 机内高光 -2 → CI 0.65，`NEG` 机内 -1.0 → CI 0.78，非单调），是手调的。每个新预设都要对着真实照片看过再定稿。
- **名字避开商标。** 现有 5 个用的是富士机内名称；直接叫 Kodak Portra / Kodachrome / CineStill / Ilford 是另一回事，考虑改成描述性名字。

来源：[Fuji X Weekly](https://fujixweekly.com/fujifilm-x-trans-v-recipes/)（现有预设的出处，按 X-Trans 分代）、[每个底座的最佳配方](https://fujixweekly.com/2026/04/16/the-best-fujifilm-recipe-for-each-film-simulation/)、[film.recipes](https://film.recipes/)、[Shuttergroove](https://www.shuttergroove.com/fujifilm-recipes/)。

## 5. 实现顺序

| 顺序 | 功能 | 状态 |
| --- | --- | --- |
| 1 | 全库 / 递归作用域（缺口 A） | ✅ 已实现 |
| 2 | XMP 边车单向导出（缺口 C） | ✅ 已实现 |
| 3 | 查看器：单张全屏 + 2–4 张对比、同步缩放 | ✅ 已实现 |
| 4 | 本机智能分类（Vision，9 类） | ✅ 已实现 |
| 5 | 导出：LUT + 水印 + 文件名模板（4.3） | ✅ 已实现 |
| 6 | 曝光检测与筛选（4.1） | 待做 |
| 7 | 手工关键词 UI（4.2） | 待做 |
| 8 | 真实规模性能测量（§7 TODO） | 待做，缺素材 |
| 9 | 扩充胶片预设（4.4） | 待做，先修 `sharpness < 0` |

排序方向切换、Favorites 这类边角随手可加，不占路线图位置。

## 6. 技术约束

- SwiftUI + AppKit、ImageIO、Vision、系统 SQLite、Swift Concurrency、安全范围书签、`NSFileCoordinator`。
- 状态管理用 Observation（`@Observable`），不用 `ObservableObject`。
- 元数据写回只走显式的 XMP 模块，不在浏览路径上偷偷写文件。
- App 只从 `Native/XpixNative.xcodeproj` 构建；SwiftPM 产物无 bundle 且记录 `sdk 14.0`，会被 macOS 按 26 之前的兼容外观渲染。

## 7. 性能目标

10k 可靠、100k 为目标；启动可交互 < 500 ms；滚动 60 FPS；缓存命中 JPEG < 100 ms、RAW < 300 ms；普通浏览常驻内存 < 1 GiB。

**达标声明必须附带硬件、数据集规模、冷 / 热缓存状态与测量方法**，否则不算数。

> **TODO：尚无任何测量。** 开发机上没有大型图库，整个开发过程面对的都是几十张照片，所以下列架构赌注全部未经证伪：
>
> - RAW 只读内嵌预览——某些机型没有内嵌预览会直接报错，那不是「慢」，是该机型完全不可用。
> - 512 px 缩略图 + 2 GB 磁盘缓存 LRU——10k 张 RAW 的首扫耗时、缓存满后的滚动稳定性。
> - 查看器每张 4096 px——对比 4 张即 4 次大图解码，内存峰值未知。
> - 无 FSEvents——外部改动需手动重扫，真实工作流下的容忍度未知。
>
> 需要一个几千张的真实目录才能测。仓库已有 `XPIX_RAW_DIR` 约定可复用。测出的问题会**改变后续功能的优先级**（例如首扫过慢会推翻 4.1 曝光检测「扫描时顺带计算」的设计）。

## 8. 参考

- [Bridge 工作区与面板](https://helpx.adobe.com/bridge/desktop/workspaces-and-panels/overview-of-the-workspace.html)
- [Collections](https://helpx.adobe.com/bridge/desktop/organize-and-find-files/organize-files-and-folders/use-collections.html)
- [Keywords](https://helpx.adobe.com/bridge/desktop/organize-and-find-files/tag-and-find-files/use-keywords.html)
- [Stacks](https://helpx.adobe.com/bridge/desktop/organize-and-find-files/organize-files-and-folders/stack-files.html)
- [元数据与 XMP](https://helpx.adobe.com/sk/bridge/using/metadata-adobe-bridge.html)
