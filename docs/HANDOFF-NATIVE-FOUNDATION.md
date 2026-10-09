# Pixora 原生底层建设 Handoff

更新日期：2026-10-08。范围：本轮 Lightcraft 调研之后的底层建设与 Release 编译交付。

本项目当前是 Swift CLI 与 macOS 原生 App。现有行为以 [根 README](../README.md)、[Native README](../Native/README.md) 和代码为准；`HANDOFF-SWIFT.md`、`HANDOFF-RUST.md`、`PROJECT-STATUS.md` 是早期迁移背景，不能作为当前开发任务书。用户已授权优先底层建设，随后要求编译一版、整理交接文档。

## 1. 接手时先确认

- 本次没有创建提交或 PR。记录时 HEAD 为 `47741eb`（`feat: add smart layer masks and undoable mask refinement`）；本轮实现位于未提交工作区。
- 工作开始前已有大量改动。本轮没有把这些改动全部归为自己的实现；后续需逐文件检查 diff，保留用户已有工作，避免整库回滚。
- `Native/Sources/PhotoWorkflow/`、`Native/Sources/WorkflowBenchmark/` 和部分测试、缓存/XMP 文件仍为 untracked。提交时须包含必要的新文件，不能只提交 tracked diff。
- `artifacts/` 被忽略；App 与性能 JSON 不进入版本控制。基准关键数据在本文保留，生成文件可用命令重建。`/private/tmp` 下日志和调研 checkout 只是本机会话产物。

交付 App：`artifacts/native-build/Build/Products/Release/Pixora.app`。用户要求的最新一次编译已返回 `BUILD SUCCEEDED`，未在这次编译请求后自动启动 App。

## 2. 从 Lightcraft 借鉴的方向

参考仓库：[storytold/lightcraft](https://github.com/storytold/lightcraft)。本轮采用其可借鉴的工程思路：统一操作入口、明确交互边界、版本化缓存与失效代次、合并自己拥有的 XMP 字段、建立可脚本化验证与性能观测。

落地保持现有 Swift/Core Image 架构。没有进行 Rust 重写，也没有引入 Lightcraft 作为运行依赖。完整 GUI 自动化、外部会话传输与 MCP 尚未交付。

## 3. 已完成的能力与入口

| 能力 | 主要代码 | 已落地行为 |
| --- | --- | --- |
| 显式撤销交互 | `Sources/XpixCore/EditHistory.swift`；`Native/Sources/XpixApp/EditDrawer.swift`、`CurveAdjustment.swift` | `beginInteraction` / `endInteraction` / `cancelInteraction`；连续拖动为一步，离散编辑各为一步；取消与无变化交互保留原重做历史 |
| 工作流命令入口 | `Native/Sources/PhotoWorkflow/PhotoCommands.swift` | 标记、保存编辑、副本、导出、XMP、查询、查看资产和性能共用强类型入口；参数验证先于写入 |
| 索引资产查询 | `Native/Sources/PhotoLibrary/Repository.swift` | `asset(id:)` 从索引解析照片并覆盖实时标记；批量标记发现不存在的 ID 时整批回滚 |
| 缓存键与发布保护 | `Native/Sources/PhotoLibrary/PreviewCacheKey.swift`、`ThumbnailService.swift`；`PhotoWorkflow/AssetPreviewService.swift` | 缓存键包括身份、源版本、配方、尺寸、渲染器版本和色域；后台暂存，失效代次验证后发布 |
| XMP 合并 | `Native/Sources/PhotoLibrary/XMPMarkMerge.swift`、`MarkExport.swift` | 按 namespace URI 合并 Rating、Label、PixoraFlag，保留其他软件字段；边车原子写入，冲突和不安全输入报告失败 |
| 固定导出请求 | `Native/Sources/PhotoWorkflow/PhotoExportService.swift` | `prepare` 固定资产、配置和编辑快照；执行重新验证源；后续 UI 或 `carry` 变化不改变任务；区分取消、部分完成和失败 |
| 性能观测 | `Native/Sources/PhotoWorkflow/RenderPerformance.swift`、`EditingServices.swift` | 源加载、预览、细节、直方图、逐张导出的耗时及 Instruments signpost；有界样本和累计计数 |
| 请求合并调度 | `Native/Sources/PhotoWorkflow/LatestRenderScheduler.swift` | 一个执行中请求、一个最新待执行请求；输入/输出均单项缓冲；停止后抑制迟到结果；已接入编辑器 |
| JSON 协议基础 | `Native/Sources/PhotoWorkflow/PhotoCommandDescriptor.swift`、`PhotoCommandProtocol.swift` | 命令清单、版本化请求/响应、严格参数校验、默认只读；依托已有服务和资料库 |
| 无界面基准 | `Native/Sources/WorkflowBenchmark/main.swift`；`Native/Package.swift`、`Makefile` | 自动生成样张，顺序渲染及快速提交测试，输出 JSON；不访问用户照片 |

`PhotoWorkflow` 不依赖 SwiftUI，AppKit 仅用于 macOS 图像桥接。SQL 保留在 `PhotoRepository`，服务 actor 保持各自隔离。`LibraryModel` 将界面查询和已接入的写操作路由到命令服务；文件管理尚未全部迁入。

## 4. 接手时必须保持的契约

### 编辑、缓存与渲染

- 源版本包括文件身份、修改时间和大小，不是完整内容哈希。源变化或编辑文档不兼容时保护既有编辑，不覆盖损坏/未来版本文档。
- 异步渲染结果仍需验证当前源版本。相同照片连续调参允许展示已经完成的中间帧；调度器并不取消每个执行中渲染，也不承诺每次输入都有一帧。
- 改名、评分不应改变图像缓存键；改变渲染算法时递增 renderer version。清理/失效后旧任务不得重新发布缓存。
- 编辑预览磁盘缓存尚未实现。浏览缩略图仍为原片，浏览、编辑与导出尚未统一为同一种资产版本选择。
- 编辑代理采用线性半浮点，显示帧为 Display P3；最终导出仍为带配置文件的 8-bit sRGB。高位深输出、可选色域和软打样尚未实现。

### 导出与 XMP

- App 导出和存储副本不覆盖已有文件；输出提交采用原子独占重命名，保护竞争任务创建的文件。CLI 原有输出兼容行为不要随意更改。
- 固定导出任务不能在执行过程中重新读取 UI 配方或可变的 `carry` 映射。
- XMP 单向写出，不等同于双向同步。保留外部字段的语义，XML 空白、引号和格式不保证字节一致。
- 拒绝含 DTD/ENTITY、非 UTF-8、超过 2 MiB、结构过深或损坏的边车；同名照片共享边车时拒绝写入。被拒绝的既有文件保留原样。
- 默认跳过完全未标记照片；显式 `includeUnmarked` 可清除既有边车中的自有标记，但不新建空边车。
- SQLite 与文件系统之间没有统一原子事务。取消可能留下已完成的部分输出，调用方必须读取报告。

## 5. JSON 协议交接

当前入口是 `PhotoCommandProtocol.handle(Data) async -> Data`，接收单条 JSON 对象。它不是可直接连接的 CLI、socket 或 MCP server；宿主必须提供已有 `PhotoCommandService`。

```json
{"version":1,"id":"query-1","command":"catalog.query","params":{"minimumRating":3,"offset":0,"limit":100}}
```

| 命令 | JSON 支持 | 修改状态 |
| --- | --- | --- |
| `engine.commands` | 是 | 否 |
| `catalog.query` | 是 | 否 |
| `photo.inspect` | 是 | 否 |
| `render.performance` | 是 | 否 |
| `photo.mark` | 是 | 是 |
| `photo.exportMarks` | 是 | 是 |
| `develop.save`、`photo.saveCopy`、`photo.export` | 目前仅强类型入口，清单可发现 | 是 |

默认 `allowsMutations: false`；宿主显式启用后才能写入。请求最多 1 MiB；拒绝未知字段、错误类型、越界值、重复 ID。分页 limit 为 1–1000，ID 数组为 1–1000 个不重复非空 ID；评分 0–5、旗标 -1/0/1、色标 0–5。JSON 查询默认 scope 为 `library`、sort 为 `filename`，offset 为 0、limit 为 300。

响应包含 `version`、关联 `id`、`ok` 和 `result` 或 `error`。`id` 只是关联标识，没有幂等去重。主要错误码：`invalid_request`、`invalid_params`、`unknown_command`、`unsupported_command`、`read_only`、`cancelled`、`execution_failed`。

XMP 请求由索引 ID 解析实际路径与实时标记，不接受调用者伪造 `Asset` 或路径。后续接传输层时应复用这些验证规则，不另建一套操作逻辑；当前命令清单提供参数名称与必填项，尚不是包含完整类型/范围的 JSON Schema。

## 6. 已运行的验证

以下为本轮实际结果，不代表全部产品验收完成。

| 验证 | 结果 |
| --- | --- |
| `swift test` | 76 项，0 失败 |
| `swift test --package-path Native` | PhotoLibrary 52 项 + PhotoWorkflow 25 项，共 77 项，0 失败，1 项私有 RAW 测试跳过 |
| `./scripts/build-native.sh` | Release App 构建成功；用户要求编译后再次执行，成功 |
| Release `pixora-benchmark` | 1280×853 冒烟及 3000×2000 基准运行成功，最新请求完成 |
| `git diff --check` | 通过 |

关键回归包含显式撤销边界、批量标记回滚、缓存失效、外部 XMP 字段保留、异常 XML 拒绝、固定导出配方、取消后部分完成、协议参数拒绝、实时标记查询，以及调度停止后的迟到帧抑制。主要测试入口：`Tests/XpixCoreTests/EditHistoryTests.swift`、`Native/Tests/PhotoLibraryTests/XMPMarkMergeTests.swift`、`Native/Tests/PhotoWorkflowTests/WorkflowTests.swift` 和 `RenderSchedulerTests.swift`。

没有把本轮结果算作真实图库 GUI、辅助功能、外接盘/NAS、崩溃恢复、大图库或全部相机 RAW 验收。私有 RAW 未提供；`make integration` 没有在最后这批改动后重新运行。

### 最新生成样张基准

结果文件：`artifacts/benchmarks/workflow-2026-10-08.json`（gitignored）。尺寸 3000×2000，12 次顺序预览，代理上限 2560 px；系统报告 `Version 27.0 (Build 26A428)`、10 个活动 CPU。在编译完成后独立复测，包含首帧，没有固定 GPU 预热或磁盘缓存状态。

| 阶段 | 成功样本数 | 中位数 ms | P95 ms |
| --- | ---: | ---: | ---: |
| 源加载 | 1 | 70.09 | 70.09 |
| 编辑预览 | 12 | 22.49 | 44.18 |
| 原像素区域 | 1 | 2.04 | 2.04 |
| 直方图 | 12 | 12.48 | 14.04 |
| 单张导出 | 1 | 42.27 | 42.27 |

随后快速提交 100 次调参请求：实际渲染 2 次，替换待执行请求 98 次，最终请求完成。调度测试不计入上表的顺序样本。阶段存在包含关系，不应简单相加；单样本阶段不能用于判断尾延迟。此结果不是屏幕帧率或 RAW 性能结论，也没有跨机器耗时门槛。

## 7. 重建与运行

从仓库根目录执行：

```sh
swift test
swift test --package-path Native
./scripts/build-native.sh
open artifacts/native-build/Build/Products/Release/Pixora.app
make native-benchmark
```

保存基准：

```sh
mkdir -p artifacts/benchmarks
swift run --package-path Native -c release pixora-benchmark --width 3000 --height 2000 --iterations 12 > artifacts/benchmarks/workflow.json
```

SwiftPM benchmark 是无界面工具。App 必须使用正式 Xcode 工程或 `make native-run`；从 Xcode 开发用 `make native-xcode`，不要打开 `Native/Package.swift` 运行 App，避免 bundle 缺失和系统兼容外观。

## 8. 建议下一步顺序

1. 先人工验收这版 App：连续拖动后撤销/重做、取消交互、快速切换照片时帧/直方图归属、编辑后导出、既有 XMP 字段保留、取消导出后的报告。补齐可重复 GUI 场景与真实图库性能采样。
2. 完善扫描基础：逐文件错误、重试与增量扫描；文件身份重新关联、外接盘状态。评估现有备份实现的恢复验收，不另起重复服务。
3. 若继续自动化入口，先明确 App 会话和传输生命周期，再连接 JSON 适配器；补足协议类型/范围描述、并发请求、取消和重连测试。幂等与鉴权能力需明确设计后才能宣称支持。
4. 统一浏览、编辑、导出的资产版本选择；补充跨页选择与大图库验证，再考虑编辑预览磁盘缓存。
5. 扩大 RAW 相机矩阵，随后推进高位深/色域和软打样。富士 RAF 当前按已有用户要求暂不处理；多主窗口、云与 iOS 延后。

下一位接手者应先读本文件与 Native README、检查工作区 diff，再沿上述未验收项推进；不要把已有命令适配器误报为外部服务已上线，也不要用生成样张耗时替代产品流畅度验收。
