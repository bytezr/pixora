# Pixora — macOS 原生照片管理

（App 名为 **Pixora**；仓库、CLI 与 Swift target 仍叫 xpix / XpixNative。bundle id 保持 `com.xpix.native` 不变，改了会换掉沙盒容器，等于丢掉已建的索引和目录授权。）

界面开发与评审遵循 [macOS 原生设计系统](Design/DESIGN-SYSTEM.md)，其中定义了布局、视觉变量、组件行为、辅助功能及验收要求，并列出 Apple 官方设计依据。

2026-10-04：当前产品方向是直接管理已有目录的原生图片管理器。iOS 按用户最新决定延后；旧版 CLI 与图像处理管线保留。此目录是独立 Swift Package 与 macOS App，最低 macOS 14。

## 运行

在仓库根目录运行：

```sh
./scripts/build-native.sh
open artifacts/native-build/Build/Products/Release/Pixora.app
```

应用图标是 Icon Composer 文档 `Native/Resources/AppIcon.icon`，由 macOS 26 自行套用形状、网格留白、投影与明暗/着色变体；Xcode 会同时生成 `AppIcon.icns` 供旧系统回退。**不要**改回 `.appiconset` 位图，也不要在代码里给 `NSApplication.shared.applicationIconImage` 赋值——Icon Composer 的画布画的是图标本体（铺满是对的），老路径不会补那 ~19% 的网格留白，图标会在 Dock 和 ⌘-Tab 里明显偏大。

在 Xcode 里请打开 `Native/XpixNative.xcodeproj`（`make native-xcode` 会先用 XcodeGen 再生成再打开），选择 `XpixNative` scheme。

**不要在 Xcode 里打开 `Native/Package.swift` 运行 App。** 那个包提供 `PhotoLibrary`、`PhotoWorkflow` 库、测试与无界面 `pixora-benchmark` 工具，不包含 App 的可执行 target；SwiftPM 产物是裸二进制，没有 bundle、Info.plist、沙盒与图标，`LC_BUILD_VERSION` 里记录的是 `sdk 14.0`，macOS 26+ 因此只给它 26 之前的兼容外观——系统控件（TabView 标签条、分段 Picker、工具栏、侧栏）全是旧样式，而代码里 `#available(macOS 26.0, *)` 是运行时判断仍会走玻璃分支，于是呈现出新旧混搭，和真正发布的 UI 不一致。用 `vtool -show-build <binary>` 可以核对：Xcode 工程产物是 `sdk 27.0`。
本地构建使用 ad-hoc 签名、App Sandbox、用户选择文件读写权限与 app-scope bookmarks；对外发布需要开发者签名与公证。

## 打包 DMG

```sh
make dmg          # 或 ./scripts/package-dmg.sh
```

产物 `artifacts/Pixora-<版本>.dmg`，内含 `Pixora.app` 与 `/Applications` 软链接，版本号取自 `project.yml` 的 `MARKETING_VERSION`。

默认 ad-hoc 签名：别人下载后 Gatekeeper 会拦（"已损坏，无法打开"），只能让对方 `xattr -dr com.apple.quarantine /Applications/Pixora.app` 或右键"打开"。真正对外发布要 Apple Developer Program 的 Developer ID：

```sh
xcrun notarytool store-credentials xpix-notary \
  --apple-id you@example.com --team-id TEAMID --password <app-specific-password>

XPIX_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" \
XPIX_NOTARY_PROFILE=xpix-notary make dmg
```

脚本会用 hardened runtime + `Xpix.entitlements` 重签 App、签名 DMG、提交公证并 staple 票据。`XPIX_SKIP_BUILD=1` 可复用已有的 Release 产物。
Xcode 工程已提交到工作目录；安装了 XcodeGen 时构建脚本会从 `project.yml` 再生成。不要将旧 CLI 的 `swift run xpix` 与本 App 混淆。

## 已实现

- 单个 SwiftUI 主工作区（独立查看器与快捷键窗口不受影响）、系统目录选择器、多个目录、bookmark 恢复和重新授权、移除目录索引。
- 独立后台索引 actor，递归扫描、每 64 个发现项分批事务写入、进度、取消、手动重扫。文件身份、路径、大小、修改及创建时间均未变化时复用已有信息；“完整重读照片信息”可强制重读 metadata。失败详情最多保留 1000 项，支持逐文件重试；部分重试不改变其他照片的 missing 状态。
- SQLite WAL 索引、稳定 Asset UUID、卷 UUID + opaque filesystem resource identity。同卷改名、父目录改名与重新扫描保留用户标记；完整成功扫描才标记 missing。读取失败或取消不将旧记录批量标记 missing。
- AppKit NSCollectionView 复用网格，300 张分页、右键菜单。翻页保留选择，Cmd/Shift 点击可追加，普通点击替换完整选择；Cmd+A 全选当前页，⇧⌘A 全选当前搜索与筛选范围的照片。批量标记、移动、删除及导出使用完整选择集合，界面显示其他页的选择数量。
- 文件名搜索及相机、镜头文本条件（250 ms 防抖），图片格式与拍摄日期范围组合查询；评分、旗标、色标、分类和文件可用状态 AND 筛选；文件名、拍摄时间、修改时间、评分排序。日期包含起止日，使用 EXIF 本地拍摄日期，不推断时区。
- 0–5 评分、P/X/U 旗标、5 个逻辑色标；信息栏批量修改；数据库保存，不写入照片。
- EXIF 信息：尺寸、拍摄时间、相机、镜头、ISO、光圈、快门、焦距、色彩空间；底层还读取方向、位深、GPS、创建/修改时间。
- 512 px 缩略图；最多 4096 px 预览，优先 RAW 内嵌 JPEG；JPEG 内嵌图过小时由 ImageIO 生成目标尺寸。读取保留 CGImage 的色彩空间，缓存验证覆盖 Display P3 和方向。
- Space 预览（双击改为进入编辑）、上一张/下一张（单张预览及画廊支持跨相邻页）、适合窗口、预览图 100%、双指缩放；预览内评分和 P/X/U。
- NSCache 320 MiB 成本预算；磁盘缓存 2 GiB 预算，启动和每 100 次写入清理较旧文件。缩略图按需解码、受限并发、当前照片优先、离屏请求取消；没有扫描期间全量解码 RAW。
- Finder 显示、默认应用打开、重命名、移动、移到废纸篓（用户确认）。文件操作经 NSFileCoordinator 在后台执行，执行前核对源文件身份、大小与修改时间；应用内移动显式保留关联，失败时尝试回滚。批量移动拒绝所选照片的同名目标冲突，单项失败后继续处理其他照片，提供进度、取消和部分完成报告。索引由文件操作更新，不再为每次操作重扫全部根目录。
- 原片重命名、移动和移到废纸篓时同步处理同名 XMP（扩展名大小写均可识别），保留边车原始内容。目标同名照片或 XMP 冲突、多份同名 XMP、RAW/JPEG 共用边车及边车符号链接会拒绝操作；文件或索引更新失败时尝试回滚已完成的文件操作。该补偿流程不是跨文件系统与数据库的原子事务，尚不保证进程崩溃或掉电恢复。删除记录从浏览中隐藏，保留原资产 ID、评分、旗标、色标、分类和编辑记录。同一个原文件从废纸篓放回已管理目录并重扫时恢复关联；同路径的新文件不会继承旧记录。需要连同 XMP 一起放回；跨卷身份变化需显式重关联。
- “文件”菜单提供资料库备份与恢复：包含 SQLite 索引（含保留的删除记录）、编辑 JSON、导出设置和水印模板，不含原始照片与缓存。备份校验 SHA-256，恢复前自动保存当前资料库，启动时处理未完成恢复；在浏览状态且没有扫描、文件操作或待保存修改时启用。可恢复版本 2 索引并升级为版本 3，照片目录可能需要重新授权。
- “文件状态 → 丢失文件”筛选与“定位丢失文件…”菜单提供手动重关联，保留旧资产 ID 与标记；内容变化后的旧编辑仍受保护。
- 非破坏编辑：曝光、色彩、曲线、几何、细节、颗粒、蒙版与 Vision 辅助选区；会话撤销/重做和独立 JSON 编辑记录。
- 分类筛选、标记 XMP 单向导出；胶片预设、文字水印、文件名模板与 JPEG/PNG/WebP 导出。
- 编辑对比：左右并排与分割对比支持滚轮／捏合缩放、同步拖动平移；双击照片切换适应窗口与 100%，点按缩放百分比回到适应窗口。分割线可单独拖动，双击分割线回到中间。修改前后均按可见区域加载原像素细节。
- 原像素编辑细节：适应窗口使用代理图，放大区域从完整源图渲染。浏览/查看器的 4096 px 预览仍是独立的代理图工作流。

## 架构与拓展点

```text
XpixApp — 单窗口工作区、SwiftUI/AppKit 视图与操作协调
  ├─ PhotoWorkflow — EditSession / EditRenderer / PhotoEditService / PhotoExportService
  │    ├─ PhotoLibrary — Asset、索引、文件访问与预览
  │    └─ XpixCore — 编辑配方、图像处理与编码
  └─ PhotoLibrary — PhotoRepository actor → SQLite
XpixCLI → XpixCore → XpixConfig
```

`PhotoLibrary` 保持独立于 SwiftUI 与图像导出管线，SQL 只在 `PhotoRepository` 中。当前 schema 为版本 3，使用 `user_version`，拒绝更高版本并通过迁移保留用户数据。`PhotoWorkflow` 不依赖 SwiftUI，供 App 和 SwiftPM 工作流测试直接使用；其中 AppKit 仅承担 macOS 图像桥接。

`PhotoCommandService.execute` 是批量标记、保存编辑、存储副本、图片导出与 XMP 标记导出的共同入口，接收强类型、不可变的 `PhotoCommand`，并提供稳定操作 ID。菜单、快捷键、网格和查看器通过 `LibraryModel` 使用这个入口；参数验证先于写入。`PhotoExportService.prepare` 在输出前固定照片、配置和已解析的编辑快照；执行期间重新验证源文件，后续 `carry` 或界面设置变化不影响已准备的任务。导出与 XMP 报告区分取消、部分完成和失败。资料库查询和按 ID 查看照片也通过此入口；查询返回实时标记。文件管理操作和 MCP 服务尚未接入，也不提供跨 SQLite 与文件系统的原子事务。

`EditHistory` 用显式 `beginInteraction` / `endInteraction` / `cancelInteraction` 管理连续编辑：滑杆、曲线和裁剪拖动各为一次撤销，独立操作不再按时间窗口合并。取消恢复配方和蒙版选择，保留此前的重做历史。离散键盘调整各自记为一步。

`PreviewCacheKey` 包含资产 ID、文件身份、源修改时间/大小、编辑配方版本、归一化尺寸、渲染器版本及输出色域策略；改名和评分不改变缓存键。改变渲染算法时须递增对应 renderer version。原片缓存通过失效代次保护发布：后台任务只生成临时文件，actor 验证代次后才发布磁盘和内存缓存，清理或逐资产失效后的旧任务不会重新填充缓存。编辑预览使用同一键契约并保护异步恢复期间的失效；编辑预览磁盘缓存尚未实现。

`RenderPerformance` 记录源图加载、编辑预览、原像素区域、直方图和逐张导出的 wall-clock 耗时，并发安全且每阶段最多保留 120 个近期样本。`render.performance` 命令返回累计完成/取消/失败计数及近期成功样本的中位数、P95；这些值不代表屏幕呈现延迟或真实图库帧率。相同边界提供 Instruments signpost（subsystem `com.xpix.native`，category `Rendering`，名称 `Photo workflow`），不记录文件名或照片内容。可通过下述生成样张工具采集可复现的基础性能观测；当前尚未采集真实图库性能基线。

`LatestRenderScheduler` 在连续调参时保留一个执行中请求和一个最新待执行请求，使用同步提交避免每次拖动创建 Task。完成帧允许在同一照片调参过程中显示；界面仍验证源版本，停止调度后抑制迟到结果。输入与输出缓冲均限制为一项。

### 命令协议基础

`PhotoCommandProtocol` 将单条 JSON 对象适配到已有 `PhotoCommandService`，不创建独立资料库、进程或监听端口。默认只读，宿主显式设置 `allowsMutations: true` 后可执行标记和 XMP 写出。请求最多 1 MiB，未知字段、错误类型、越界数值和重复 ID 都会被拒绝；分页 limit 为 1–1000，标记 IDs 最多 1000 个。

```json
{"version":1,"id":"query-1","command":"catalog.query","params":{"minimumRating":3,"offset":0,"limit":100}}
```

响应包含 `version`、关联 `id`、`ok` 和 `result` 或 `error`。`id` 仅用于关联响应，不提供幂等去重。`engine.commands` 返回命令清单、参数名称、必填字段及写入属性；`catalog.query`、`photo.inspect`、`render.performance` 支持只读查询，`photo.mark` 和 `photo.exportMarks` 支持显式开启的写操作。保存编辑、存储副本和图片导出仍仅提供强类型入口，清单以 `jsonSupported: false` 标识。

XMP 请求只接受索引中的照片 ID，由仓库解析真实路径和当前标记。错误码包括 `invalid_request`、`invalid_params`、`unknown_command`、`unsupported_command`、`read_only`、`cancelled` 和 `execution_failed`。这是一层可测试的协议适配器；终端传输、App 会话连接和 MCP 接入仍待实现。

`LibraryModel` 协调主窗口；浏览、编辑、导出通过互斥工作区状态切换，导出状态记录返回位置。主窗口使用 `Window`，避免多个窗口共享参数却各自持有撤销历史。未来支持多主窗口时，需先分离共享资料库服务和每个窗口的编辑会话。

### 编辑与文件安全契约

- 编辑缓存绑定资产 ID、文件身份、修改时间和大小。恢复与保存会验证实际文件，过期索引也不能绕过检查；改名保留编辑，源内容改变则保护旧编辑。该指纹不是完整内容哈希。
- 源变化、损坏或未来版本的编辑文档不会被新参数覆盖；受保护状态下的新修改仅留在会话，可显式导出副本。尚无重新绑定旧编辑的 UI。
- 编辑进入导出时传递不可变配方。导出预览和成品都从同一配方渲染；旧 UI 帧只在源版本与配方完全匹配时用于首帧显示。运行中的导出任务固定自己的配方。
- 浏览缩略图、查看器与普通批量导出遵循“显示与导出版本”选择；从编辑进入导出携带当前编辑。跨页导出在准备阶段重新解析完整选择集合的资产版本。
- App 导出及“存储副本”不覆盖已有文件。批量命名自动加编号，禁止文件名模板包含路径；最终提交使用原子独占重命名，另一个任务抢先创建目标时报告失败并保留对方文件。CLI 的既有替换输出行为保持兼容。
- 编辑预览采用线性半浮点代理，显示帧为 Display P3；最终输出仍为带配置文件的 8-bit sRGB。高位深、可选输出色域与软打样尚未实现。
- 评分和分类在 SQLite，编辑记录在 `XpixNative/Edits`。XMP 单向写出，已有边车按 namespace URI 合并评分、色标和 Pixora 旗标，保留其他软件的调色、关键词、创建工具和历史。XML 的空白、引号或格式可能改变，不承诺字节相同。损坏、含 DTD、非 UTF-8、超过 2 MiB 或结构过深的边车保持原样并报告失败；同名照片共用边车时拒绝写入。默认跳过完全未标记的照片；底层显式 `includeUnmarked` 可清空已有边车的标记，不为未标记照片新建空边车。丢失源文件可显式重新定位，旧编辑仍按源版本校验。

## 当前边界（尚未完成 V0.1 / V0.2 全部验收）

- RAW 浏览优先内嵌 JPEG，大尺寸请求可走系统 RAW 解码；无内嵌预览的 RAW 浏览回退仍有限制。编辑器另行读取完整源图，原像素细节不再受 4096 px 代理上限影响；相机兼容性仍需逐机型验证。
- 当前扩展名：JPEG/PNG/WebP/HEIC/HEIF/TIFF、DNG/ARW/CR2/CR3/NEF/ORF/RW2。富士 RAF 按用户要求暂不处理。只有索尼和松下提供的两个 RAW 样本实测，其余格式仍需相机兼容性验证。
- 300 张分页；支持跨页选择与范围全选，单张预览和画廊可导航到相邻页。尚无无限滚动、List 模式或滚动帧率保证；十万张全选的真实 UI 性能未验收。
- 重扫仍遍历目录并读取文件属性，但未变化的文件会跳过 metadata 解码。属性指纹不是内容哈希；可强制完整重读。尚无 FSEvents 自动监听。
- 多根重叠目录不允许；外部跨卷搬迁改变身份时，可显式定位已管理目录中的文件。已扫描的无标记、无分类、无编辑新记录可合并，有独立数据的目标拒绝合并。真实跨卷/掉电场景仍需验证。NAS / 部分文件提供者没有稳定卷与文件 ID 时会跳过文件，不降级成路径身份。
- 扫描含读取失败时保留原有 missing 状态，以保护标记。已提供逐文件诊断与手动重试，目录遍历失败及超过 1000 项的未列出错误需重新扫描；尚无持久化重试队列。
- 网格/预览完整键盘交互尚需更系统的 UI 回归；未验证外接磁盘重连、NAS 断线、崩溃恢复、100k 图片和 60 FPS。
- 默认应用打开已实现，“Open With”应用选择菜单未实现。
- 已有自动分类、非破坏编辑、Vision 选区与 XMP 写出；自由标签管理、Timeline、Smart Collection、云与 iOS 尚未实现。Favorite 预留在数据模型，暂无 UI。

## 验证

```sh
swift test --package-path Native
XPIX_RAW_DIR=/absolute/path/to/RAW swift test --package-path Native
```

测试覆盖照片库、图像核心和 PhotoWorkflow 三层。工作流回归包括：已有文件与全部输入保护、并发独占输出、路径模板拒绝、源变化后的编辑保护、乱序保存、改名后恢复、预览与成品一致、导出期间配方变化隔离，以及超过 4096 px 的原像素细节。未设置 `XPIX_RAW_DIR` 时私有素材测试明确跳过。

```sh
swift test
swift test --package-path Native
make integration
./scripts/build-native.sh
```

生成样张性能基准：

```sh
make native-benchmark
# 可调整尺寸与次数，stdout 输出 JSON，编译日志在 stderr
swift run --package-path Native -c release pixora-benchmark --width 3000 --height 2000 --iterations 12
```

工具在临时目录生成 sRGB PNG，不访问用户图库，结束后删除样张与导出文件。报告包含尺寸、系统版本、CPU 数量、2560 px 代理限制及各阶段 median/P95；包含首帧，未固定 GPU 预热或磁盘缓存状态。顺序渲染的样本与随后 100 次快速提交的调度统计分别报告；后者检查最终请求确实完成，不设置机器相关耗时阈值。此工具用于发现渲染管线退化，不能代表 RAW 解码、真实图库滚动或屏幕呈现帧率。

库测试与生成图像测试不等于 GUI、辅助功能、私有 RAW 和大图库性能验收。不能根据模拟记录的数据库查询耗时推断真实图库滚动流畅度。

## 后续能力

1. 完善 FSEvents、外接盘状态与持久重试队列；补充自动备份、跨设备恢复及文件操作掉电恢复。
2. 扩大 RAW 相机矩阵，补充高位深/色域输出与软打样；为 RAW 解码建立实测资源预算。
3. 完善 UI 自动化、跨页工作流的全键盘与辅助功能验收，以及真图库性能基线。
4. XMP 字段导入与双向冲突处理、自由标签、Timeline、Smart Collection；多主窗口与 iOS 延后。

过往界面迭代与参数实现细节已移至 [历史实现记录](../docs/NATIVE-IMPLEMENTATION-HISTORY.md)，不作为当前行为规范。

2026-10-08 底层建设的实现范围、验证数据与接手事项见 [Handoff](../docs/HANDOFF-NATIVE-FOUNDATION.md)。

2026-10-09 图片管理增强：原生测试 107 项，1 项私有 RAW 测试因未设置 `XPIX_RAW_DIR` 跳过；Release App 构建通过。新回归覆盖删除恢复与替换文件隔离、旧 schema 迁移、备份完整性与中断回滚、显式重关联冲突保护、跨页选择解析、组合查询、增量信息复用、失败文件重试、批量冲突/取消/部分失败。已检查基础菜单和侧栏布局；完整明暗外观、最小窗口、VoiceOver、真实跨卷/NAS 和十万张图库尚未验收。
