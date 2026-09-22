# Pixora — macOS 原生照片管理

（App 名为 **Pixora**；仓库、CLI 与 Swift target 仍叫 xpix / XpixNative。bundle id 保持 `com.xpix.native` 不变，改了会换掉沙盒容器，等于丢掉已建的索引和目录授权。）

界面开发与评审遵循 [macOS 原生设计系统](Design/DESIGN-SYSTEM.md)，其中定义了布局、视觉变量、组件行为、辅助功能及验收要求，并列出 Apple 官方设计依据。

2026-09-21：当前产品方向是直接管理已有目录的原生图片管理器。iOS 按用户最新决定延后；旧版 CLI 与图像处理管线保留。此目录是独立 Swift Package 与 macOS App，最低 macOS 14。

## 运行

在仓库根目录运行：

```sh
./scripts/build-native.sh
open artifacts/native-build/Build/Products/Release/Pixora.app
```

应用图标是 Icon Composer 文档 `Native/Resources/AppIcon.icon`，由 macOS 26 自行套用形状、网格留白、投影与明暗/着色变体；Xcode 会同时生成 `AppIcon.icns` 供旧系统回退。**不要**改回 `.appiconset` 位图，也不要在代码里给 `NSApplication.shared.applicationIconImage` 赋值——Icon Composer 的画布画的是图标本体（铺满是对的），老路径不会补那 ~19% 的网格留白，图标会在 Dock 和 ⌘-Tab 里明显偏大。

在 Xcode 里请打开 `Native/XpixNative.xcodeproj`（`make native-xcode` 会先用 XcodeGen 再生成再打开），选择 `XpixNative` scheme。

**不要在 Xcode 里打开 `Native/Package.swift` 运行 App。** 那个包只提供 `PhotoLibrary` 库与测试，已不再包含 App 的可执行 target；SwiftPM 产物是裸二进制，没有 bundle、Info.plist、沙盒与图标，`LC_BUILD_VERSION` 里记录的是 `sdk 14.0`，macOS 26+ 因此只给它 26 之前的兼容外观——系统控件（TabView 标签条、分段 Picker、工具栏、侧栏）全是旧样式，而代码里 `#available(macOS 26.0, *)` 是运行时判断仍会走玻璃分支，于是呈现出新旧混搭，和真正发布的 UI 不一致。用 `vtool -show-build <binary>` 可以核对：Xcode 工程产物是 `sdk 27.0`。
本地构建使用 ad-hoc 签名、App Sandbox、用户选择文件读写权限与 app-scope bookmarks；对外发布需要开发者签名与公证。Xcode 工程已提交到工作目录；安装了 XcodeGen 时构建脚本会从 `project.yml` 再生成。不要将旧 CLI 的 `swift run xpix` 与本 App 混淆。

## 已实现

- SwiftUI 三栏窗口、系统目录选择器、多个目录、bookmark 恢复和重新授权、移除目录索引。
- 独立后台索引 actor，递归扫描、每 64 条事务写入、进度、取消、手动重扫。
- SQLite WAL 索引、稳定 Asset UUID、卷 UUID + opaque filesystem resource identity。同卷改名、父目录改名与重新扫描保留用户标记；完整成功扫描才标记 missing。读取失败或取消不将旧记录批量标记 missing。
- AppKit NSCollectionView 复用网格，300 张分页，Cmd/Shift 多选、当前页全选、右键菜单。
- 文件名搜索；评分、旗标、色标 AND 筛选；文件名、拍摄时间、修改时间、评分排序。
- 0–5 评分、P/X/U 旗标、5 个逻辑色标；信息栏批量修改；数据库保存，不写入照片。
- EXIF 信息：尺寸、拍摄时间、相机、镜头、ISO、光圈、快门、焦距、色彩空间；底层还读取方向、位深、GPS、创建/修改时间。
- 512 px 缩略图；最多 4096 px 预览，优先 RAW 内嵌 JPEG；JPEG 内嵌图过小时由 ImageIO 生成目标尺寸。读取保留 CGImage 的色彩空间，缓存验证覆盖 Display P3 和方向。
- Space/双击预览、上一张/下一张、适合窗口、预览图 100%、双指缩放；预览内评分和 P/X/U。
- NSCache 192 MiB 成本预算；磁盘缓存 2 GiB 预算，启动和每 100 次写入清理较旧文件。缩略图按需解码、单 actor 串行执行、离屏请求取消；没有扫描期间全量解码 RAW。
- Finder 显示、默认应用打开、重命名、移动、移到废纸篓（用户确认）。文件操作经 NSFileCoordinator 在后台执行；移动到已管理目录后显式更新身份，保留标记；失败时尝试回滚。

## 架构与拓展点

```
NSOpenPanel → FolderAccess / security-scoped bookmark
                           ↓
PhotoIndexer → ImageIO metadata → PhotoRepository actor → SQLite
                                           ↓
                                      LibraryModel
                                           ↓
SwiftUI shell + NSCollectionView + NSScrollView
                     ↓
PhotoPreviewProvider → ThumbnailService → NSCache / disk
```

`PhotoLibrary` 不依赖 SwiftUI，不依赖旧 CLI 的导出管线；`PhotoPreviewProvider` 是后续其他 RAW 解码器的接口。UI 不直接写 SQL。初版使用系统 SQLite C API 的小型封装，避免引入新的依赖解析；PRD 推荐的 GRDB 可在仓储边界内替换。schema 使用 user_version，拒绝未知更高版本，未来变更必须加入迁移。

一个本地资料库包含多个 roots；当前窗口共享这份索引。评分、旗标、色标相互独立，captureTime 属于 metadata。Tag/AssetTag 表已预留 parent_id，尚无标签 UI。原有 XpixCore 保留供未来显式编辑/导出模块使用，浏览不经过其 sRGB 导出或调色操作。

## 当前边界（尚未完成 V0.1 / V0.2 全部验收）

- RAW 预览来自相机内嵌 JPEG，不等于全分辨率 RAW。索尼样本 1616×1080，松下样本 1440×1920；“预览 100%”仅指该预览。全分辨率解码、原图 100%、更高分辨率 RAW fallback 仍待实现。
- 当前扩展名：JPEG/PNG/HEIC/HEIF/TIFF、DNG/ARW/CR2/CR3/NEF/ORF/RW2。富士 RAF 按用户要求暂不处理。只有索尼和松下提供的两个 RAW 样本实测，其余格式仍需相机兼容性验证。
- 300 张分页；批量选择与预览导航限当前页。没有无限滚动、跨页全选、List 模式和滚动帧率保证。
- 重扫更新已有记录，但仍逐文件读取 metadata；尚无 FSEvents、metadata 增量跳过或搜索防抖。
- 多根重叠目录不允许；外部跨卷搬迁会改变身份，尚无 Locate File。应用内移动支持显式保留关联，但真实跨卷/掉电场景尚未验证。NAS / 部分文件提供者没有稳定卷与文件 ID 时会跳过文件并显示失败计数，不降级成路径身份。
- 扫描包含读取失败时保留原有 missing 状态，以保护标记；目前只显示失败数量，逐文件诊断、重试队列待补齐。
- 网格/预览完整键盘交互尚需更系统的 UI 回归；未验证外接磁盘重连、NAS 断线、崩溃恢复、100k 图片和 60 FPS。
- 默认应用打开已实现，“Open With”应用选择菜单未实现。
- Tag/Timeline/Smart Collection/XMP、编辑、AI、云与 iOS 均不在本原型中。Favorite 预留在数据模型，暂无 UI。

## 验证

```sh
swift test --package-path Native
XPIX_RAW_DIR=/absolute/path/to/RAW swift test --package-path Native
```

6 项测试：文件改名/标记持久化/missing恢复/不修改图片；父目录改名/协调式文件移动；1,000 个真实图片文件扫描后取消重扫；10,000 条模拟记录事务写入与分页；方向和 Display P3 缓存；两个真实 RAW 内嵌预览。未设置 `XPIX_RAW_DIR` 时私有素材测试会明确跳过。

本机 2026-09-21 测试全部通过；10k 模拟记录写入约 0.30 s，两页查询合计约 0.008 s。两个 RAW 的缩略图 + 预览总耗时约 0.06 s / 0.04 s（缓存与系统环境会影响结果，非性能承诺）。索尼内嵌预览目视未见旧 CLI 完整 RAW 解码的绿边。GUI 已验证启动、系统目录选择、11 张测试图片递归索引与显示；不会将此当作完整 UI 自动化验收。

## 下一阶段顺序

1. 完善单文件扫描错误、真正增量扫描、文件身份重关联与外接盘状态；沙盒重启恢复回归。
2. 预览原图 100% 与清晰度分级；提供可解释的 RAW 不支持状态；扩大相机矩阵。
3. 完成分页/跨页选择设计与键盘工作流、UI 自动化和 10k 真图库性能基线。
4. 达到 V0.2 标准后再做 Tag、Timeline；之后 Smart Collection/XMP；最后考虑非破坏编辑与 iOS。

## 选片快捷键（2026-09-21 更新）

- Cmd+1…5：给全部所选图片设置星级；Cmd+0 清除星级。菜单栏“照片标记”也可操作。
- 网格保留直接 0…5、P/X/U；预览评分使用 Cmd+0…5，P/X/U 保留。
- Cmd 点击增减选择、Shift 连选、Cmd+A 全选当前页；评分/旗标/色标均支持批量写入。
- 多选后打开其中一张预览保留所选集合，底栏显示批量标记数量；上一张/下一张会改为单张选择。
- Cmd+Option+1…5 筛选该星级及以上；Cmd+Option+A 清除评分/旗标/色标筛选（保留目录和搜索）。参考 [Adobe Bridge 官方快捷键](https://helpx.adobe.com/bridge/desktop/get-started/keyboard-shortcuts.html)。
- Cmd+F 聚焦中央照片区域顶部的文件名搜索，不再使用跨越检查器的窗口工具栏搜索框。
- 多选评分或色标不一致时不高亮其中某张的值，避免把第一张的标记误认为所有照片的状态。

## 目录浏览布局（2026-09-21 更新）

- 移除右侧检查器；顶部统一评分/旗标/色标批量操作，底部显示照片信息。多选属性不同显示“多个值”。
- 左侧以可展开目录树展示授权位置，子目录按展开层级读取。首页展示根目录卡片，双击文件夹或按 Return/Space 进入，顶部按钮返回上一级。
- 内容区默认只查询当前目录的直接图片，子目录作为文件夹卡片展示，包括空目录；标记筛选不会隐藏可导航的文件夹。搜索与筛选有三档**作用域**——当前文件夹 / 包含子文件夹 / 整个资料库——在「搜索」「筛选」两个导航页和「浏览」菜单里都能切，默认是当前文件夹，不会隐式搜索后代目录。子树作用域是对索引列 `parent_path` 的前缀区间查询（`dir/` 到 `dir0`），不递归遍历文件系统，也不会误抓 `dir-extra` 这类同前缀的兄弟目录；整个资料库作用域会同时忽略目录与 root 限制，未选目录时也能用。
- 后台索引仍递归，避免每次进入子目录都重新建立索引。SQLite schema v2 增加 parent_path 和目录查询索引，迁移保留旧 UUID、评分、旗标和色标。
- 网格默认宽度 150 pt，单元格间距 5–6 pt，保留原图比例；缩略图大小可调。选中态为细描边和浅色背景。
- 每张照片只有**一个标记区**，在照片与文件名之间：**旗标居左、色标居中、星标居右**，三段各自定位，互不影响。照片底对齐贴住这一行，空白统一留在照片上方，横版与竖版的间距因此一致。标记带是为标记预留的空间（照片区域相应缩短），不压在照片上，因此可以完全透明、不画底色也不加阴影：旗标与星标用 `labelColor` 深色墨，外加浅色微光保证压在深色照片上也可读；只有色标用自己的颜色。缩略图上的 hover 编辑操作已移除，标记通过键盘（0–5、P/X/U）、标记栏与右键菜单完成。文件名不再因为 hover 而消失。标记不会让网格重新排版。对已选中的图片操作作用于全部所选照片；对未选中的图片操作只作用于当前图片。
- 目录卡片不参与照片标记。图片分页保持 300 张，子目录单独显示在网格前方。隐藏目录、软件包和符号链接目录不纳入可展开树，避免循环或跳出授权位置。

## 顶部布局精简

按最新标注移除内容区目录标题、路径、返回按钮与搜索框整行，以及左下角重复的添加文件夹按钮。添加文件夹/重新扫描合并为左侧导航工具栏组；内容区直接从标记栏开始。目录通过左侧目录树切换。此前的搜索输入框和 Cmd+F 入口不再显示。

## 标记导出

「照片标记 → 导出标记为 XMP 边车…」把评分、旗标、色标写成与原文件同名的 `.xmp`，放在原文件旁边，**不修改原文件**。有选中就导出选中项，没有就导出当前作用域与筛选匹配的全部照片（不止当前页）。未标记的照片跳过，不产生空边车。

映射遵循 Adobe 约定以便 Lightroom / Camera Raw / Bridge 识别：`xmp:Rating` 0–5，拒绝写 `-1`（Lightroom 的写法），`xmp:Label` 用英文色名。保留旗标没有通行字段，放在 `pixora:` 自有命名空间里，不会被误读成评分。导出是单向的，索引始终是标记的唯一事实来源。Lightroom 只对 RAW 读取边车；JPEG 旁边的 `.xmp` 仍会写，但只有会找它的工具才看得到。

## Xcode 式功能区布局

采用统一紧凑的 macOS 原生窗口工具栏；添加/重扫保留在左侧，当前目录使用原生窗口标题，右上角是 Finder 式的视图切换（缩略图 / 画廊）；照片数量与扫描进度只在底部状态栏显示。状态栏固定在内容区下方、不透明、24 pt 单行，中间留有预留信息位。画廊模式是大图 + 128 pt 胶片条，与网格共享选择和标记。侧栏模式由系统 `TabView` 标签条承载；中央标记工具条 34 pt 高度；界面默认不用分隔线，分组一律靠间距（组内 4 pt、组间 14 pt）。拍摄信息从底部悬浮条移入侧栏，成为侧栏下方的可折叠分区，下面是同样可折叠的直方图分区（灰度 / RGB 两种模式，统计自缓存预览；折叠入口是分区标题行，另有 ⌥⌘I 与「显示」菜单项，分区之间不画分隔线）；目录树与照片网格继续保留。仅组织现有功能，不加入历史导航、调试区或其他空功能入口，也不恢复已移除的路径/搜索整行和左下添加按钮。
