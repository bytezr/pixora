# Xpix Liquid Glass 设计评估

2026-09-21。依据当前 Xpix 界面、SwiftUI/AppKit 实现、用户提供的 Freeform 截图及 Apple 官方设计资料。此次交付为 UI 评估与图标概念设计，未改动应用布局或替换正式 App Icon。

## 判断

现有界面符合原生 macOS 应用的基本结构，已由系统工具栏获得部分新外观，但整体仍是功能原型，没有形成统一的 Liquid Glass 视觉层级。不是“透明越多越符合”。Liquid Glass 用于导航和操作层；照片与 EXIF 的内容层应保持稳定、清晰，避免对色彩判断造成干扰。

Freeform 截图可参考的要点：顶部操作具有明确分组和留白；圆形独立按钮与胶囊组各司其职；侧栏从属于中央内容；卡片组织清楚。红框只是用户截图中的强调区域，不是设计元素。静态截图不能证明动态折射、滚动效果或无障碍表现。

## 具体评估

| 区域 | 当前情况 | 建议 |
|---|---|---|
| 窗口与侧栏 | NavigationSplitView、系统窗口与 Sidebar 已有原生基础 | 保留系统材质，不自绘玻璃窗框；选中状态减轻大面积高饱和蓝色 |
| 顶部工具栏 | 添加目录和重扫集中在右端，中央内容标题与工具栏关联较弱 | 导航/目录操作放前组，照片操作放后组，检查器开关靠右；系统负责分组背景与材质 |
| 搜索 | 已限制在中央列，解决跨检查器问题；目前是 quaternary 填充的普通圆角框 | 保留中央列边界和 Cmd+F，以系统原生搜索控件或可用的新系统材质统一外观，不能恢复跨栏搜索 |
| 筛选 | 一行四个小 Picker、标签紧密，偏工程工具面板 | 常驻筛选摘要和排序；详细评分/旗标/色标放展开面板，激活条件可直接移除；保留现有快捷键 |
| 缩略图 | 照片优先的中性背景正确；选中时整块蓝底偏强 | 以细 accent 描边和弱背景区分多选；统一图像区域、文件名和标记行，不给每张照片套玻璃 |
| 检查器 | 评分按钮、旗标、色标和长段 EXIF 挤在一起；多选仍展示首张详情 | 分成“所选项目”“照片标记”“拍摄信息”“文件”；多选不同值显示“多个值”，而不是默认首张；支持收起 |
| 状态栏 | 两行小字、计数与扫描状态并列，显得密集 | 常态只保留数量、选择数与缩略图大小；扫描期间显示紧凑进度，详细错误可展开 |

## 优先实施顺序

1. 工具栏分组与检查器开关；保持搜索在中央区域。
2. 筛选区、检查器的信息层级与多选混合值表达。
3. 选择态、留白、统一控件尺寸和底部状态行。
4. macOS 26 使用系统 Liquid Glass 控件/可用 API；旧系统保留原生回退。验证浅色、深色、Reduce Transparency、Increase Contrast、不同窗口宽度，以及滚动时文字可读性。

Freeform 是通用画板，本应用是高密度摄影工具：借鉴其控制层，不直接照搬巨大的彩色标题、宽松卡片间距或卡片比例。

## Icon 概念稿

文件：`xpix-liquid-glass-concept-v1.png`，1254×1254 PNG，带 alpha。用内置 image_gen 生成并精修一次，完整提示词见 `icon-prompts.json`。

构成：浅冰蓝圆角底板、两张错位的蓝色照片玻璃叠片、蓝色山形和小面积暖黄色太阳。叠片表达图片管理，照片符号表达摄影素材；用少量暖色建立视觉焦点。没有复制 Apple Photos 或 Freeform 标志。

状态：这是静态风格概念稿，不是正式原生 `.icon` 资源。生成图仍有少量外缘杂点和较厚高光，正式投产需要矢量重建/分层清理；不要把烘焙的高光与系统玻璃再叠加。未接入 App 的资源目录或替换 Dock 图标。

正式资源建议：独立底层、后照片、前照片与主体图形，导入 Icon Composer 调整层级、材质和系统光照；检查 16/32/64/128 px 识别度、浅色/深色/透明/着色外观。还要导出旧系统兼容资源。无需将本概念图的圆角和投影再重复作为系统遮罩处理。

## 官方参考

- [Adopting Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass)
- [Materials](https://developer.apple.com/design/human-interface-guidelines/materials)
- [App icons](https://developer.apple.com/design/human-interface-guidelines/app-icons)

## 用户选定版本

用户选择第一次生成的图标，源文件保存为 `xpix-liquid-glass-selected-original.png`。该文件对应原始生成结果 `exec-be78738f-0faf-4185-ab34-20dd764b53ad.png`，与之前保存的精修概念稿不同。已生成标准 macOS AppIcon asset catalog（16–1024 px），接入应用构建。当前使用静态图标，不声称实现分层动态 Liquid Glass。

## 当前应用图标

用户提供的 `XPix-iOS-Default-1024@1x.png` 已替换此前 AI 生成图标。原始文件完整保存为 `xpix-user-icon-1024.png`；AppIcon 使用该文件及其 16–512 px 缩放版本，保留透明通道，不修改原始设计。此前概念图保留作历史设计资料。
