# 原生图片管理器产品路线

最新需求以 2026-09-21 的图片管理 PRD 为准；用户随后决定 iOS 延后。原先 `PROJECT-STATUS.md` / `HANDOFF-SWIFT.md` 中“CLI、无需 GUI、优先富士 RAW”是历史移植背景，不再约束原生 App 的产品范围。旧 CLI 仍独立保留。

产品原则：用户现有目录优先；不托管或复制原图；普通标记仅写本地索引；明确文件操作由用户发起。Asset 身份不依赖路径；缺失不自动删除；浏览优先于编辑。

| 阶段 | 目标 | 状态 |
|---|---|---|
| Architecture Prototype | 授权→扫描→SQLite→原生网格→JPEG/RAW 内嵌预览 | 可运行，本机测试通过；见 Native/README.md |
| V0.1 | 可靠的目录/身份/增量索引/EXIF/分级预览/文件操作 | 部分完成；原图100%、异常卷和完整 UI 验收待补 |
| V0.2 | Rating/Flag/Label/AND 筛选/排序/批量/键盘/重启持久化 | 基本路径已接通；完整规模和交互验收待补 |
| V0.3 | 独立 Tag、父子模型、Timeline、组合筛选 | 仅预留标签表 |
| V0.4 | Hierarchical Tag、Smart Collection、高级检索、XMP | 未开始 |
| V0.5 | 批量重命名/移动、去重、联系表、导出、工作区 | 未开始 |
| V1.0 | 100k、NAS/外接SSD、崩溃恢复、元数据完整性 | 长期目标，不是现阶段承诺 |
| V2 | Original + Adjustment Parameters 非破坏编辑 | 保留旧处理核心作为未来能力，尚未接入 App |
| iOS | 按系统差异设计 Files/图库入口与触屏工作流 | 用户决定延后 |

macOS 当前采用 SwiftUI + AppKit、ImageIO、系统 SQLite、Swift Concurrency、安全范围书签、NSFileCoordinator。未来元数据写回仅通过显式 XMP 模块；不得将日期视作 Tag，不得将 Rating/Flag/Label 混为一个分类字段。

性能目标保留：10k 可靠、100k 目标、启动可交互<500ms、60FPS、缓存JPEG<100ms/RAW<300ms、普通浏览<1GiB。达标前必须记录硬件、数据集、冷/热缓存和测量方法。
