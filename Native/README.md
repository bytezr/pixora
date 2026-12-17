# Pixora 原生应用开发指南

[安装与更新说明](../README.md) · [发布清单](../docs/RELEASE.md) · [设计系统](Design/DESIGN-SYSTEM.md) · [产品路线](../docs/ROADMAP.md)

桌面应用名为 **Pixora**，Xcode scheme 为 `XpixNative`，最低运行版本为 macOS 14。保持 Bundle ID `com.xpix.native` 不变，确保升级后沿用原沙盒容器、照片索引和目录授权。

## 构建与调试

在仓库根目录使用带 macOS 26 或更新 SDK 的 Xcode。首次构建需要联网获取 Swift 包依赖。

```sh
make native         # 构建 Release App
make native-run     # 构建后启动
make native-xcode   # 打开 Xcode 工程，选择 XpixNative scheme
make dmg            # 生成本地安装包和校验文件
```

- `Native/project.yml` 定义 App 版本、签名配置、源码目录和依赖。有 XcodeGen 时，构建脚本先重新生成 `Native/XpixNative.xcodeproj`。调整工程配置或增删 App 文件后，请同时更新并提交生成的工程。
- Release 产物在 `artifacts/native-build/Build/Products/Release/Pixora.app`。`make native` 使用通用 macOS 目标，打包前会检查版本、构建号、arm64 和 x86_64 架构。
- 在 Xcode 中运行 App 请使用 `make native-xcode`。`Native/Package.swift` 仅提供 `PhotoLibrary`、`PhotoWorkflow`、测试和无界面的 `pixora-benchmark`。独立 SwiftPM 可执行文件缺少 App 包，在 macOS 26 及以上可能采用旧版兼容外观。
- 图标源文件为 `Native/Resources/AppIcon.icon`。macOS 26 及以上由系统处理形状、留白和外观变体，Xcode 为旧版系统生成 `AppIcon.icns`。运行时请保留系统图标，避免在 Dock 和应用切换器中出现尺寸偏差。
- 为兼容 CI 使用的 Xcode 26.6，保留图标组内的 `refractivity` 参数，省略 `icon.json` 顶层的 `features` 数组。用新版 Icon Composer 保存后请检查这个字段，避免旧版 `actool` 编译图标时崩溃。

## 当前功能

### 目录与索引

- 单个 SwiftUI 主工作区（独立查看器与快捷键窗口不受影响）、系统目录选择器、多个目录、bookmark 恢复和重新授权、移除目录索引。
- 独立后台索引 actor，递归扫描、每 64 个发现项分批事务写入、进度、取消、手动重扫。文件身份、路径、大小、修改及创建时间均未变化时复用已有信息。“完整重读照片信息”可强制重读 metadata。失败详情最多保留 1000 项，支持逐文件重试。部分重试不改变其他照片的 missing 状态。
- SQLite WAL 索引、稳定 Asset UUID、卷 UUID + opaque filesystem resource identity。同卷改名、父目录改名与重新扫描保留用户标记。完整成功扫描才标记 missing。读取失败或取消不将旧记录批量标记 missing。

### 浏览、挑片和分类

- AppKit NSCollectionView 复用网格，300 张分页、右键菜单。翻页保留选择，⌘/Shift 点击可追加，普通点击替换完整选择。⌘A 全选当前页，⇧⌘A 全选当前搜索与筛选范围的照片。批量标记、移动、删除及导出使用完整选择集合，界面显示其他页的选择数量。
- 文件名搜索及相机、镜头文本条件（250 ms 防抖），图片格式与拍摄日期范围组合查询。评分、旗标、色标、曝光、分类或关键词、文件可用状态 AND 筛选。文件名、拍摄时间、修改时间、评分排序。日期包含起止日，使用 EXIF 本地拍摄日期，不推断时区。
- 网格和胶片条用边框显示全部选中项，键盘当前项的文件名另有高亮。方向键从当前项移动，Shift 加方向键扩展选择。空格或回车预览时优先显示当前照片，即使选中超过四张。关闭预览后，焦点回到当前页的网格或胶片条，照片已在可视区域时保留网格滚动位置。
- 在「筛选」中点「分析当前范围」，对符合其他条件的全部可用原片跨页分析，忽略曝光条件和当前选择。使用 512 px 原片预览的 Rec.709 亮度直方图。亮度 255 或 0 的像素各自占比达到 2% 时标为疑似过曝或欠曝，两个条件可同时命中。两端均低于阈值为正常。未分析与读取失败的照片单独归入「未分析」。结果只供挑片参考，无法判断创作意图或 RAW 传感器是否溢出。可取消并继续，重扫后文件身份、修改时间或大小改变会清除旧结果。
- 在「分类」的「手动关键词」中输入名称，回车或点加号批量添加到所选照片。分数显示所选照片中带有该手动关键词的数量，减号移除所选照片上对应的手动关键词。下方按名称统一筛选手动关键词和自动分类，同名只计一次。重新分类保留手动关键词，移除手动关键词保留同名自动分类。关键词仅存本地索引，随资料库备份恢复。
- 0–5 评分、P/X/U 旗标、5 个逻辑色标。信息栏批量修改。数据库保存，不写入照片。

### 元数据与预览

- EXIF 信息包括尺寸、拍摄时间、相机、镜头、ISO、光圈、快门、焦距、色彩空间。底层还读取方向、位深、GPS、创建/修改时间。
- 512 px 缩略图。最多 4096 px 预览，优先 RAW 内嵌 JPEG。JPEG 内嵌图过小时由 ImageIO 生成目标尺寸。读取保留 CGImage 的色彩空间，缓存验证覆盖 Display P3 和方向。
- 空格或回车预览，双击进入编辑、上一张/下一张（单张预览及画廊支持跨相邻页）、适合窗口、预览图 100%、双指缩放。预览内评分和 P/X/U。
- NSCache 320 MiB 成本预算。磁盘缓存 2 GiB 预算，启动和每 100 次写入清理较旧文件。缩略图按需解码、受限并发、当前照片优先、离屏请求取消。没有扫描期间全量解码 RAW。

### 文件操作和资料库备份

- Finder 显示、默认应用打开、重命名、移动、移到废纸篓（用户确认）。文件操作经 NSFileCoordinator 在后台执行，执行前核对源文件身份、大小与修改时间。应用内移动显式保留关联，失败时尝试回滚。批量移动拒绝所选照片的同名目标冲突，单项失败后继续处理其他照片，提供进度、取消和部分完成报告。索引由文件操作更新，不再为每次操作重扫全部根目录。
- 原片重命名、移动和移到废纸篓时同步处理同名 XMP（扩展名大小写均可识别），保留边车原始内容。目标同名照片或 XMP 冲突、多份同名 XMP、RAW/JPEG 共用边车及边车符号链接会拒绝操作。文件或索引更新失败时尝试回滚已完成的文件操作。文件系统和数据库分开提交，尚不保证进程崩溃或掉电后的恢复。删除记录从浏览中隐藏，保留原资产 ID、评分、旗标、色标、分类和编辑记录。同一个原文件从废纸篓放回已管理目录并重扫时恢复关联。同路径的新文件不会继承旧记录。需要连同 XMP 一起放回。跨卷身份变化需显式重关联。
- “文件”菜单提供资料库备份与恢复。备份包含 SQLite 索引（含保留的删除记录）、编辑 JSON、导出设置和水印模板，不含原始照片与缓存。备份校验 SHA-256，恢复前自动保存当前资料库，启动时处理未完成恢复。在浏览状态且没有扫描、文件操作或待保存修改时启用。可恢复版本 2、3 和 4 的索引，旧库自动升级到版本 4，照片目录可能需要重新授权。
- “文件状态 → 丢失文件”筛选与“定位丢失文件…”菜单提供手动重关联，保留旧资产 ID 与标记。内容变化后的旧编辑仍受保护。

### 编辑与导出

- 非破坏编辑支持曝光、色彩、曲线、几何、细节、颗粒、蒙版与 Vision 辅助选区。会话撤销/重做和独立 JSON 编辑记录。
- 分类筛选、标记 XMP 单向导出。胶片预设、文字水印、文件名模板与 JPEG/PNG/WebP/TIFF 导出。
- 左右并排与分割对比支持滚轮／捏合缩放、同步拖动平移。双击照片切换适应窗口与 100%，点按缩放百分比回到适应窗口。分割线可单独拖动，双击分割线回到中间。修改前后均按可见区域加载原像素细节。
- 适应窗口使用代理图，放大区域从完整源图渲染。浏览/查看器的 4096 px 预览仍是独立的代理图工作流。

## 架构与扩展点

```text
XpixApp — 单窗口工作区、SwiftUI/AppKit 视图与操作协调
  ├─ PhotoWorkflow — EditSession / EditRenderer / PhotoEditService / PhotoExportService
  │    ├─ PhotoLibrary — Asset、索引、文件访问与预览
  │    └─ XpixCore — 编辑配方、图像处理与编码
  └─ PhotoLibrary — PhotoRepository actor → SQLite
XpixCLI → XpixCore → XpixConfig
```

`PhotoLibrary` 独立于 SwiftUI 和图像导出管线。SQLite 访问集中在 `PhotoRepository` actor 中，同步事务内不挂起。`PhotoWorkflow` 负责编辑和导出，AppKit 仅用于 macOS 图像桥接。

### 索引升级与恢复

- `PRAGMA user_version` 记录索引版本。打开资料库时支持版本 0–4，恢复备份时支持版本 2–4。高于当前版本的索引会被拒绝。旧库按顺序在单个事务中补齐目录路径、废纸篓状态、曝光统计和分类来源，提交时才更新版本号。
- 版本 4 将 `assets.exposure` 存为可空的 JSON。`ExposureAnalysis` 先固定待分析的资产 ID，再分批读取原片预览和写入统计，避免结果集缩小时跳过照片。`asset_tags.source` 区分自动、手动和两种来源共有的关联，同一照片的同名标签只有一条记录。
- `LibraryBackup` 负责备份清单、文件摘要与恢复回滚。`PhotoRepository` 在复制索引前校验 SQLite 完整性、外键和各版本的关键列，打开旧库及恢复备份共用同一套迁移步骤。

### 操作、缓存和渲染

`PhotoCommandService.execute` 是批量标记、保存编辑、存储副本、图片导出与 XMP 标记导出的共同入口，接收强类型、不可变的 `PhotoCommand`，并提供稳定操作 ID。菜单、快捷键、网格和查看器通过 `LibraryModel` 使用这个入口。参数验证先于写入。`PhotoExportService.prepare` 在输出前固定照片、配置和已解析的编辑快照。执行期间重新验证源文件，后续 `carry` 或界面设置变化不影响已准备的任务。导出与 XMP 报告区分取消、部分完成和失败。资料库查询和按 ID 查看照片也通过此入口。查询返回实时标记。文件管理操作和 MCP 服务尚未接入，也不提供跨 SQLite 与文件系统的原子事务。

`EditHistory` 用显式 `beginInteraction` / `endInteraction` / `cancelInteraction` 管理连续编辑，滑杆、曲线和裁剪拖动各为一次撤销，独立操作不再按时间窗口合并。取消恢复配方和蒙版选择，保留此前的重做历史。离散键盘调整各自记为一步。

`PreviewCacheKey` 包含资产 ID、文件身份、源修改时间/大小、编辑配方版本、归一化尺寸、渲染器版本及输出色域策略。改名和评分不改变缓存键。改变渲染算法时须递增对应 renderer version。原片缓存按失效代次检查发布条件，后台任务只生成临时文件，actor 验证代次后才发布磁盘和内存缓存，清理或逐资产失效后的旧任务不会重新填充缓存。编辑预览使用同一键契约并保护异步恢复期间的失效。编辑预览磁盘缓存尚未实现。

`RenderPerformance` 记录源图加载、编辑预览、原像素区域、直方图和逐张导出的 wall-clock 耗时，并发安全且每阶段最多保留 120 个近期样本。`render.performance` 命令返回累计完成/取消/失败计数及近期成功样本的中位数、P95。这些值不代表屏幕呈现延迟或真实图库帧率。相同边界提供 Instruments signpost（subsystem `com.xpix.native`，category `Rendering`，名称 `Photo workflow`），不记录文件名或照片内容。可通过下述生成样张工具采集可复现的基础性能观测。当前尚未采集真实图库性能基线。

`LatestRenderScheduler` 在连续调参时保留一个执行中请求和一个最新待执行请求，使用同步提交避免每次拖动创建 Task。完成帧允许在同一照片调参过程中显示。界面仍验证源版本，停止调度后抑制迟到结果。输入与输出缓冲均限制为一项。

### 命令协议基础

`PhotoCommandProtocol` 将单条 JSON 对象适配到已有 `PhotoCommandService`，不创建独立资料库、进程或监听端口。默认只读，宿主显式设置 `allowsMutations: true` 后可执行标记和 XMP 写出。请求最多 1 MiB，未知字段、错误类型、越界数值和重复 ID 都会被拒绝。分页 limit 为 1–1000，标记 IDs 最多 1000 个。

```json
{"version":1,"id":"query-1","command":"catalog.query","params":{"minimumRating":3,"offset":0,"limit":100}}
```

`catalog.query` 的 `exposure` 可取 `all`（默认）、`overexposed`、`underexposed`、`normal`、`unanalyzed`。查询只读取已有分析结果。`tag` 匹配自动分类或手动关键词。

响应包含 `version`、关联 `id`、`ok` 和 `result` 或 `error`。`id` 仅用于关联响应，不提供幂等去重。`engine.commands` 返回命令清单、参数名称、必填字段及写入属性。`catalog.query`、`photo.inspect`、`render.performance` 支持只读查询，`photo.mark` 和 `photo.exportMarks` 支持显式开启的写操作。保存编辑、存储副本和图片导出仍仅提供强类型入口，清单以 `jsonSupported: false` 标识。

XMP 请求只接受索引中的照片 ID，由仓库解析真实路径和当前标记。错误码包括 `invalid_request`、`invalid_params`、`unknown_command`、`unsupported_command`、`read_only`、`cancelled` 和 `execution_failed`。这是一层可测试的协议适配器。终端传输、App 会话连接和 MCP 接入仍待实现。

`LibraryModel` 协调主窗口。浏览、编辑、导出通过互斥工作区状态切换，导出状态记录返回位置。主窗口使用 `Window`，避免多个窗口共享参数却各自持有撤销历史。未来支持多主窗口时，需先分离共享资料库服务和每个窗口的编辑会话。

### 编辑与文件安全契约

- 编辑缓存绑定资产 ID、文件身份、修改时间和大小。恢复与保存会验证实际文件，过期索引也不能绕过检查。改名保留编辑，源内容改变则保护旧编辑。该指纹不是完整内容哈希。
- 源变化、损坏或未来版本的编辑文档不会被新参数覆盖。受保护状态下的新修改仅留在会话，可显式导出副本。尚无重新绑定旧编辑的 UI。
- 编辑进入导出时传递不可变配方。导出预览和成品都从同一配方渲染。旧 UI 帧只在源版本与配方完全匹配时用于首帧显示。运行中的导出任务固定自己的配方。
- 浏览缩略图、查看器与普通批量导出遵循“显示与导出版本”选择。从编辑进入导出携带当前编辑。跨页导出在准备阶段重新解析完整选择集合的资产版本。
- App 导出及“存储副本”不覆盖已有文件。批量命名自动加编号，禁止文件名模板包含路径。最终提交使用原子独占重命名，另一个任务抢先创建目标时报告失败并保留对方文件。CLI 的既有替换输出行为保持兼容。
- 编辑预览采用线性半浮点代理，显示帧为 Display P3。导出支持 sRGB、Display P3 和 Adobe RGB (1998)。JPEG 和 WebP 为 8 位，PNG 和 TIFF 可选 8 位或 16 位。尚未实现软打样。
- 评分和分类在 SQLite，编辑记录在 `XpixNative/Edits`。XMP 单向写出，已有边车按 namespace URI 合并评分、色标和 Pixora 旗标，保留其他软件的调色、关键词、创建工具和历史。XML 的空白、引号或格式可能改变，不承诺字节相同。损坏、含 DTD、非 UTF-8、超过 2 MiB 或结构过深的边车保持原样并报告失败。同名照片共用边车时拒绝写入。默认跳过完全未标记的照片。底层显式 `includeUnmarked` 可清空已有边车的标记，不为未标记照片新建空边车。丢失源文件可显式重新定位，旧编辑仍按源版本校验。

## 已知限制

- RAW 浏览优先内嵌 JPEG，大尺寸请求可走系统 RAW 解码。无内嵌预览的 RAW 浏览回退仍有限制。编辑器另行读取完整源图，原像素细节不受 4096 px 代理上限影响。相机兼容性仍需逐机型验证。
- 可索引的扩展名包括 JPEG/PNG/WebP/HEIC/HEIF/TIFF、DNG/ARW/CR2/CR3/NEF/ORF/RW2。当前不索引富士 RAF。此前仅实测过索尼和松下各一份 RAW 样张，其余格式仍需相机兼容性验证。
- 300 张分页。支持跨页选择与范围全选，单张预览和画廊可导航到相邻页。尚无无限滚动、List 模式或滚动帧率保证。十万张全选的真实 UI 性能未验收。
- 重扫仍遍历目录并读取文件属性，但未变化的文件会跳过 metadata 解码。属性指纹不是内容哈希。可强制完整重读。尚无 FSEvents 自动监听。
- 多根重叠目录不允许。外部跨卷搬迁改变身份时，可显式定位已管理目录中的文件。已扫描的无标记、无分类、无编辑新记录可合并，有独立数据的目标拒绝合并。真实跨卷/掉电场景仍需验证。NAS / 部分文件提供者没有稳定卷与文件 ID 时会跳过文件，不降级成路径身份。
- 扫描含读取失败时保留原有 missing 状态，以保护标记。已提供逐文件诊断与手动重试，目录遍历失败及超过 1000 项的未列出错误需重新扫描。尚无持久化重试队列。
- 网格/预览完整键盘交互尚需更系统的 UI 回归。未验证外接磁盘重连、NAS 断线、崩溃恢复、100k 图片和 60 FPS。
- 默认应用打开已实现，“Open With”应用选择菜单未实现。
- 已有自动分类、非破坏编辑、Vision 选区与 XMP 写出。关键词层级和全局重命名、Timeline、Smart Collection、云与 iOS 尚未实现。Favorite 预留在数据模型，暂无 UI。

## 测试与性能基准

```sh
make native-test
XPIX_RAW_DIR=/absolute/path/to/RAW make native-test
```

`PhotoLibraryTests` 使用临时资料库和生成图片，覆盖身份与标记保留、跨页选择、关键词来源、曝光分析与取消续跑。`PhotoWorkflowTests` 覆盖版本迁移失败、备份恢复、输出冲突、源文件变化保护、编辑保存顺序、预览与导出一致性，以及超过 4096 px 的原像素细节。未设置 `XPIX_RAW_DIR` 时跳过私有 RAW 样张测试。完整发布验证见[发布清单](../docs/RELEASE.md)。

### 生成样张性能基准

```sh
make native-benchmark
# 可调整尺寸与次数，stdout 输出 JSON，编译日志在 stderr
swift run --package-path Native -c release pixora-benchmark --width 3000 --height 2000 --iterations 12
```

工具在临时目录生成 sRGB PNG，不访问用户图库，结束后删除样张与导出文件。报告包含尺寸、系统版本、CPU 数量、2560 px 代理限制及各阶段 median/P95。包含首帧，未固定 GPU 预热或磁盘缓存状态。顺序渲染的样本与随后 100 次快速提交的调度统计分别报告。后者检查最终请求确实完成，不设置机器相关耗时阈值。此工具用于发现渲染管线退化，不能代表 RAW 解码、真实图库滚动或屏幕呈现帧率。

库测试与生成图像测试不等于 GUI、辅助功能、私有 RAW 和大图库性能验收。不能根据模拟记录的数据库查询耗时推断真实图库滚动流畅度。

## 相关文档

- [产品路线与待办](../docs/ROADMAP.md) 记录功能优先级与验收目标。
- [历史实现记录](../docs/NATIVE-IMPLEMENTATION-HISTORY.md) 和 [2026-10-08 开发交接](../docs/HANDOFF-NATIVE-FOUNDATION.md) 用于追溯以往实现。
