# Xpix macOS 原生设计系统

版本：1.1 · 2026-09-22 · 适用范围：`Native/` 图片管理应用。

本文定义后续界面开发和评审的设计基线，尚不代表全部已实现。以当前 SwiftUI + AppKit 代码为现状依据；历史 `LIQUID-GLASS-REVIEW.md` 中关于搜索、检查器的位置建议不作为当前布局要求。

## 1. 设计方向与官方依据

**照片优先、操作紧凑、状态明确、遵循系统。** 用户应把注意力放在选片、比较和组织文件上；界面提供稳定的空间结构与准确反馈。

| Apple 官方建议 | Xpix 的设计决策 |
| --- | --- |
| 使用熟悉的 Mac 交互，支持个性化与窗口调整 [1] | 保留原生窗口、菜单栏、目录选择器和 Quick Look；支持侧栏及信息区显隐 |
| Liquid Glass 用于导航与控制层，避免用于内容层 [2] | 侧栏、系统工具栏与内容区的悬浮操作条使用玻璃与系统材质；照片本身不加玻璃、不加 tint |
| 工具栏按用途分组，避免拥挤，优先标准控件 [3] | 目录操作、上下文标题、视图操作形成明确区域；标记操作保留在内容区顶部 |
| 系统颜色适配明暗外观和增强对比度 [4] | 使用语义颜色；强调色跟随系统；色标只表达用户分类 |
| 文字需保持可读性，macOS 默认参考字号 13 pt、最低 10 pt [5] | 正文以 13 pt 为基准；高频文件名采用 12 pt，不把最低字号作为默认 |
| 支持键盘、可访问标签及不同感知方式 [6][7] | 所有动作有键盘或菜单入口；颜色、悬停和拖动不作为唯一信息或操作途径 |

下文尺寸、间距、动画时长及响应式策略均为 **Xpix 项目约定**，不是 Apple 强制标准。系统控件的固有尺寸与可访问性需求优先于这些数值。

## 2. 窗口与信息架构

沿用“侧栏 + 照片内容区”。侧栏自上而下分为导航、拍摄信息、直方图三个分区，每个分区可独立折叠；不重新引入常驻右侧检查器或重复的路径、搜索横栏。

```text
系统窗口工具栏：侧栏开关 / 添加目录 / 重扫 · 当前目录（窗口标题） · 视图切换（缩略图/画廊）
├─ 侧栏（.sidebar 材质，半透明）  ├─ 悬浮玻璃：标记栏（评分/旗标/色标·排序）
│  文件夹 / 搜索 / 筛选（TabView）│  内容区：缩略图网格 或 画廊（大图 + 胶片条）
│  ▸ 拍摄信息（可折叠 216 pt）    │  底为 .underWindowBackground 材质
│  ▸ 直方图（可折叠 124 pt）      │
└─ 显示全部 / 上一级 / 清除 ─────┴─ 状态栏（固定·不透明·24 pt）
```

- 只有标记栏是 Liquid Glass 悬浮条，覆盖在内容之上；网格按 `ChromeMetrics.top` 设置 `contentInsets`，照片从玻璃下方滚过。
- 状态栏不悬浮：固定在内容区下方，`windowBackgroundColor` 不透明底，24 pt 单行高。内容停在它上方，不从它下面滚过。左侧是目录/照片数量，中间是**预留信息位**（`statusReserved`，将来放选中大小、磁盘、索引时间），右侧是分页与缩略图大小。预留位常驻占位，后续加字段不会挤动两侧。
- 内容区有两种视图，切换器在工具栏右上（参考 Finder 的分段视图按钮，仅图标）：
  - **缩略图**：子目录卡片 + 当前目录照片的网格。
  - **画廊**：当前照片大图 + 下方 128 pt 胶片条（横向 `NSCollectionViewFlowLayout`，与网格同一套 cell）。大图走 `ThumbnailService(pixels:4096)`，与预览弹窗共用缓存。子目录不在画廊里显示，目录导航仍走侧栏。
  - 两种视图共享 assets、选择、标记与分页；切换视图不清除任何状态。
- 拍摄信息与直方图是侧栏的两个分区，高度固定（216 / 124 pt），内容在区内滚动；折叠后完全不占空间。分区不随选择数量改变高度，避免目录树跳动。分区顺序固定，暂不支持拖动调节。
- 分区之间不画分隔线，标题行本身就是分界；折叠入口只有标题行（加菜单里的 ⌥⌘I），工具栏不再重复放开关。照片数量只在底部状态栏出现一次，工具栏中央不重复。
- 侧栏分区用 `safeAreaInset` 而非 macOS 26 的 `safeAreaBar`：bar 外观会在自己的边缘画一条系统细线，那也是分隔线。
- 拍摄信息只显示文件名，不显示完整路径（路径挂在文件名的 tooltip 上）；操作菜单用 `fixedSize()` 保证自身宽度，不与文件名重叠。
- 直方图展示单张选中照片：`灰度`（Rec. 709 亮度）与 `RGB`（三通道叠加）两种模式，切换器是分区内的 mini 分段控件，菜单里也有入口。多选或未选时面板说明原因，不显示任何曲线。
- 直方图统计自网格已缓存的 512 px 预览（`HistogramService` 复用 `ThumbnailService`），不额外解码、不额外占磁盘；这也是 RAW 唯一可行的路径（本应用从不解 RAW 全图像素）。统计前统一绘入 sRGB 位图，所以曲线读的是屏幕显示空间，广色域超出部分按显示截断。
- 曲线纵向按“去掉 0/255 两端后的最高柱”归一，超出部分截平；大面积纯黑或死白因此不会把整条曲线压平。三通道用常规混合（红/绿/蓝各 30% 填充 + 90% 描边），不用 screen/additive——浅色底上会糊成一团。
- Canvas 画出来的图形对 VoiceOver 不可见，因此直方图另附文字描述：暗部/中间调/亮部占比，以及超过 0.5% 时的暗部与高光溢出。
- 当前窗口默认 `1400 × 900 pt`、最小 `1050 × 650 pt`，作为第一阶段验证尺寸；后续缩小最小窗口需先解决工具栏溢出。
- 侧栏保留 `220 / 280 / 380 pt` 的最小、理想、最大宽度，支持拖动及显隐。系统侧栏的行高与图标尺寸不强行固定。[8]
- 侧栏模式切换用系统 `TabView`（macOS 15+ 的 `Tab`，之前用 `tabItem`），**只显示文字**。这是实测后的取舍，不是疏漏：
  - macOS 的 SwiftUI 标签条不画 `Tab` 的 symbol，`.automatic`、`.grouped`、`.tabBarOnly` 三种样式逐一试过，无一例外；纯图标的 `Tab`（label 里只放 `Image`）则整段空白。
  - 分段 `Picker` 只认 `Image` 或 `Text`，给 `Label` 只出文字。
  - 想要「图标 + 文字 + 满宽」只能用 `NSSegmentedControl`（每段可同时 `setImage`/`setLabel`，`segmentDistribution = .fillEqually`），代价是自己承接一个 AppKit 控件；实现见 git 历史。
  结论：保留系统 `TabView` 与纯文字标签条。`Tab` 调用里仍写着 systemImage，供辅助功能与 macOS 14 的 `.tabItem` 路径使用。
- 文件夹、搜索、筛选、分类是同一侧栏的四个模式，切换**不清除**当前目录、选择、筛选条件和已选分类。列表的 selection 绑定必须忽略写入的 nil：`List` 在自己消失时会把 nil 写回绑定，直接绑到模型会导致每次切标签页就重置（目录树与分类页都踩过）。
- 侧栏的筛选与开关类控件统一为「固定 36 pt 标签列 + 右对齐系统 `Picker`」一种行型：标签左对齐，控件靠 `Spacer` 推到行尾、`fixedSize()` 保持自身固有宽度，右边缘与区块右侧齐平、不留间隙。`NSPopUpButton` 的宽度按最长选项文本决定且无法撑开，因此这里对齐的是右边缘而非宽度。这里**不能用 `Picker`**：它背后是 `NSPopUpButton`，按自身最长选项文本取固有宽度，再在给定 frame 里居中，于是四个控件四个宽度、各自居中；改用 `Menu` + `.menuStyle(.button)`（`NavigatorPicker`），按钮会填满给它的 frame。自绘的 chevron 配 `menuIndicator(.hidden)`，选中项在菜单里仍有对勾。
- 搜索与筛选默认仅作用于当前目录照片；明确显示搜索范围。子目录保持可导航，不因照片评分筛选而消失。
- 文件系统目录树允许深层展开，这是针对真实目录结构的产品取舍；按需加载，避免一次展开所有层级。Apple 通常建议侧栏层级浅而清楚。[8]
- 宽度不足时，先收起次要文字与拍摄字段，再将低频动作放入菜单。评分、选择反馈、取消扫描始终可用；不压缩文字至不可读。

### 状态管理

- 模型用 **Observation**（`@Observable`），不用 `ObservableObject` / `@Published` / `@ObservedObject`——后者是上一代 API，且会在任何一个属性变化时让所有观察它的 body 失效。
- 视图默认直接持有模型（`var model: LibraryModel`）；只有需要交出 `Binding` 的视图用 `@Bindable`。
- 不被任何视图读取的内部状态标 `@ObservationIgnored`，避免无意义的追踪开销。
- `ScanStatus` 仍是独立对象：Observation 按属性追踪读取，但失效粒度仍是**读到它的那个 body**，扫描进度一秒几百次，必须由一个只读它的小视图承接。

### 导出抽屉

- 从右侧滑入，**只覆盖内容列，不覆盖侧栏**：侧栏是改变「将导出哪些照片」的地方，必须一直可达。照片区**连同其上的标记栏**一起向左平移整列宽度、完全挤出界面（宽度由内容列自身测得）——标记栏属于照片，且它的位置正是抽屉自己的栏要到达的地方。**内容列整块滑出，抽屉整块滑入**：操作条、标记栏、照片网格、状态栏是同一个块一起离场，抽屉是另一个块到场，中间没有任何淡入淡出。代价是内容侧的按钮（重扫 / 视图切换 / 导出）**必须离开窗口工具栏**——工具栏是窗口部件，永远不会跟着内容滑动——改为浮在照片之上的玻璃操作条，与标记栏同一材质、同一套 `ChromeMetrics`，因此 `ChromeMetrics.top` 现在是两条栏的高度。窗口工具栏只剩侧栏的「添加文件夹」，它属于始终在场的侧栏。
- 抽屉的形状与被替换的列一致：顶部一条玻璃操作条（返回在左上角、导出在右），下面是工作区，**没有状态栏**——状态栏是用来数照片的，抽屉里没有它没说过的东西。
- 不用居中弹窗：导出是一个要反复比较和调整的**工作面**，弹窗的尺寸和层级都不适合。
- 顶部有明确的「返回」按钮，不让退出只依赖 Esc。
- 布局复用主窗口的结构与令牌：内容区（`ContentCanvas`）+ 右侧设置栏（`.regularMaterial`，300 pt）+ 底部固定不透明状态栏（`StatusCanvas`）。选中预设用强调色描边，与查看器的焦点同一种表达。
- 进出用同一条 `.smooth(0.25)` 动画；导出进行中不可关闭，Esc 关闭。

### 查看器（沉浸式）

- 单张全屏与多张对比是同一个功能，张数决定布局；入口（双击 / 空格 / 右键 / 菜单）只有一套。
- 无边框全屏窗口 + 隐藏菜单栏与 Dock；不用 sheet（无法全屏），不用系统全屏（切 Space、有动画，逐张翻看太慢）。窗口失去键盘焦点即退出。
- **查看器里不放悬浮条**。固定位置的玻璃条挡住的正是要判断的画面，照片铺满屏幕时尤其如此；文件名与标记放在照片下方，操作走键盘与右键菜单。主窗口的悬浮玻璃条是另一回事——那里照片在网格里，条压在空白处。
- 标记只作用于焦点照片；焦点用强调色描边表示，不用背景色（背景色会改变照片的观感）。

## 3. 基础设计变量

### 颜色与材质

| 语义 | SwiftUI / AppKit 映射 | 使用规则 |
| --- | --- | --- |
| 主内容背景 | `NSVisualEffectView.Material.underWindowBackground` · `.behindWindow` | 内容区半透明底，随系统外观变化；需要不透明底判色时改为 `.contentBackground` |
| 侧栏背景 | `NSVisualEffectView.Material.sidebar` · `.behindWindow` | 侧栏半透明；`List`/`Form` 需 `.scrollContentBackground(.hidden)` 让材质透出 |
| 悬浮操作条 | macOS 26+ `glassEffect(.regular,in:)`；macOS 14/15 `.regularMaterial` | 标记栏、信息区、状态栏、预览控制条；统一经 `glassBar(_:)` 与 `GlassGroup` |
| 控件与信息背景 | 悬浮玻璃自身 | 标记栏、状态栏以玻璃与间距分层，不再叠加不透明填充或分隔线 |
| 主要文字 | `.primary` / `labelColor` | 文件名、值、重要状态 |
| 次要文字 | `.secondary` / `secondaryLabelColor` | 字段名、辅助说明；不能用于掩盖错误 |
| 分隔线 | `Divider` / `separatorColor` | **默认不用。** 分组靠间距、层次与标题表达：组内 4 pt、组间 14 pt。仅系统菜单沿用系统分隔线；确有必要时用系统 `Divider`，不自绘线条也不堆叠边框 |
| 强调色 | `.accentColor` / `controlAccentColor` | 交互和选择，跟随用户系统设置 |
| 非活动选择 | `unemphasizedSelectedContentBackgroundColor` | 窗口失焦或网格不活动时仍可辨认选择 |
| 色标 | 系统红、黄、绿、蓝、紫 | 固定分类含义，配合名称及选中标记 |
| 错误 / 警告 | 系统红 / 橙 + 图标和文字 | 与照片的红色色标通过形状和位置区分 |

不缓存只适用于某个外观的 `CGColor`；AppKit 图层应在外观变化时重新解析颜色。照片保留原有色彩信息，不施加 UI tint、透明度或装饰性色彩滤镜。

macOS 26+ 的系统控件采用其原生 Liquid Glass 表现；自定义玻璃 API 必须有可用性判断，macOS 14/15 由 `glassBar(_:)` 回退到 `.regularMaterial`。`NSVisualEffectView.Material.sidebar` 不等同于自定义 Liquid Glass，两者分别承担窗口底与控制层。相邻玻璃元素共享 `GlassGroup`（macOS 26+ 为 `GlassEffectContainer`），不逐个独立叠加玻璃。[2][9]

### 字体、间距与形状

| 变量 | 项目基准 | 适用位置 |
| --- | --- | --- |
| `text.body` | 系统字体 13 pt，regular | 普通正文、元数据值 |
| `text.section` | 系统字体 13 pt，semibold | 分组标题 |
| `text.filename` | 系统字体 12 pt，regular | 照片文件名；中间截断，保留扩展名 |
| `text.caption` | 系统字体 11 pt，regular | 状态、字段名、辅助信息 |
| `text.numeric` | 相应字号 + 等宽数字 | 数量、进度、页码；避免数字变化引起抖动 |
| `space` | 4、8、12、16、24 pt | 图标与文字、同组、容器、跨组、区块间距 |
| `grid.gap` | 8 pt | 单元格间距与 section inset 均为 8 pt |
| `grid.tileWidth` | 默认 150 pt，可调 130–240 pt | 保留当前网格密度与缩放范围 |
| `radius.tile` | 5 pt | 单元格外框；不裁切照片原有边角 |
| `selection.border` | 2 pt | 自定义照片单元格选择轮廓 |
| `bar.marking` | 最小 34 pt | 内容操作栏，可随控件和文字增高 |
| `hitTarget.compact` | 自定义按钮至少 24 × 24 pt | 色点和图标可更小，点击区域不可只等于图形 |

标准按钮、菜单、输入框、工具栏圆角及高度交给系统。优先语义字体或系统控件字体 API；不要求 macOS 采用 iOS 的 Dynamic Type 行为。提供更大文字布局时同步增加容器高度。

## 4. 组件与交互契约

### 工具栏与导航

- 添加目录、重扫放在前部；标题反映当前目录；末端放信息区显隐等视图动作。每个动作仅保留一个主要入口，菜单可提供等效入口。
- 使用 SF Symbols，默认单色；图标按钮必须有准确的帮助文本和可访问名称。系统工具栏已提供容器时，不额外使用圆圈图标模拟按钮边框。[3]
- 侧栏使用原生选择高亮与 disclosure 控件。目录未授权、离线、扫描中分别展示可解释状态，不以空列表冒充失败。

### 照片网格

- 按原比例完整容纳照片，避免为了整齐裁掉内容；单元格外框稳定，评分和色标变化不触发布局跳动。
- 改标记不得重建 cell：`reloadItems` 会清掉已加载的缩略图并重新异步取图，照片会可见地闪一下。因此每个 item 维护「身份 / 内容 / 标记」三个指纹，只有内容变化才 reload，标记变化直接写进在屏的 cell。
- 普通态无卡片阴影；hover 仅提供轻微反馈。选中态使用强调色轮廓及弱背景，背景只画在图像之后，不改变照片颜色。
- **卡片的 chrome 全部集中在下方**：照片 → 标记行 → 文件名，照片按**底对齐**贴住标记行。照片与自己标记之间的距离因此对任何长宽比都相同，所有因比例产生的空白都收在照片上方一处。标记压在照片上时竖版照片无处可放，标记放在照片上方时上下各有一条随比例变化的空隙——两者都是没有把 chrome 归到一侧造成的。
- 标记在缩略图上只出现一次：照片与文件名之间一条标记行，符号统一 **7 pt**，不随缩略图尺寸变化：标记是概览信息，跟着缩略图放大就会和照片抢视觉重量。带高 = 符号 + 8 = 15 pt（7 pt 符号的实际图像框是 9 pt，上下各余 3 pt），内缩 = `clamp(宽 × 0.05, 4, 7)`，网格与胶片条的标记行都是 15 pt，不再额外占用顶部内缩——小格子放不下网格尺寸的五星加旗标，而 `NSStackView` 不裁剪，挤压只会让图标互相叠上去。这条带是**为标记预留的空间，不是压在照片上的浮层**——照片区域相应缩短 32 pt，和底部 28 pt 文件名带同一个道理。竖版照片会填满卡片，浮层式标记只能落在图像上，深墨与浅光在亮天空上都会消失，**旗标居左、色标居中、星标居右**，三段按各自宽度定位，未设置的标记不占位。三者放不下时按优先级取舍：星标永不让位（唯一表达数量的标记），色标先隐藏，旗标其次。放不下的标记**整个隐藏**，不压缩进一个装不下它的框——`NSStackView` 不裁剪子视图，压缩等于让图标重叠。标记用与标记栏**完全相同的 SF Symbols**（`flag.fill` / `xmark` / `star.fill` / `circle.fill` / `exclamationmark.triangle.fill`），统一 11 pt、medium。不要用 Unicode 字形（`⚑ ✕ ★ ●`）：它们由字体回退链决定实际字体，彼此之间和与标记栏的图标都不匹配，同字号下 `⚑` 墨迹只有 6×7 px 而 `★` 有 10×10 px，必须逐个实测字号才能勉强对齐——换成 SF Symbols 后一个字号即可。
- 标记带默认**透明底**，不画任何背景色：旗标与星标用 `labelColor`（与文件名同一种墨色），外加一层浅色微光（`textBackgroundColor` 90%、模糊 3 pt）保证压在深色照片上时仍可读。曾用白色字形，在浅色卡片底上只看得见自身阴影的边缘，星标读成空心且像画了一半；也曾用 `windowBackgroundColor` 做底，选中态的强调色背景一叠加就成了一块突兀的浅色补丁。
- 星标一律白色；只有色标用自己的颜色（一个圆点）。整条按色标着色会让星标读成另一种颜色标记。
- 缩略图上不放 hover 编辑控件：标记只读，修改走键盘、标记栏与右键菜单。
- 分别表达选中、键盘当前项和非活动窗口状态；不能用“鼠标离开后失去高亮”代替取消选择。[10]
- 单击选择，Cmd 点击增减，Shift 连选；双击或 Space 打开照片预览。文件夹的打开行为明确区分，不参与照片评分。
- 悬停快捷操作必须同时可从标记栏、菜单和键盘访问；键盘聚焦时也应可发现。保留可获取的完整文件名。
- 当前分页为 300 张；跨页选择尚未实现，界面应写“全选当前页”，不暗示已选中整个目录。

### 评分、旗标和色标

- 多选时明确显示“已选 N 张”；动作作用于完整选择集合。
- 混合值显示“多个值”或系统 mixed 状态；不得把首张照片的标记当作所有照片的共同值。
- 色标同时提供名称与勾选状态；未标记使用明确的“无色标”。分类色点不承担错误提示职责。
- 不改变选择的标记操作保持焦点；异步写入失败保留选择并给出可重试的错误。

### 预览与信息区

- 保留 Quick Look 系统预览路径；应用自有预览明确标注来源及缩放含义。内嵌 JPEG 的“预览 100%”不得写成“原图 100%”。
- 预览支持 Esc 关闭及返回原选择、滚动位置；切换照片保持工具位置稳定，避免旧异步结果覆盖新照片。
- 底部信息按“文件 / 图像 / 拍摄”组织；路径可复制，缺失字段显示“—”，多选不同值显示“多个值”。
- 信息区固定 82 pt，不随有无选择改变高度；显隐由 ⌥⌘I 或工具栏按钮控制。

### 空状态、进度与错误

| 场景 | 内容与动作 |
| --- | --- |
| 尚未添加目录 | “添加文件夹以开始浏览” + “添加文件夹…” |
| 当前目录没有照片 | “此文件夹没有可显示的照片”；子目录仍可打开 |
| 搜索或筛选无结果 | 说明当前范围 + “清除搜索”或“清除筛选” |
| 目录失去访问权限 | 显示目录名 + “重新授权…” |
| 扫描进行中 | 显示真实计数或不定进度 + “取消”；不知道总量时不伪造百分比 |
| 部分文件读取失败 | 保留可用照片，显示失败数量并提供详情入口 |
| 文件操作失败 | 指明受影响文件、失败原因和可采取的动作 |

移除目录索引与移动照片到废纸篓使用不同文案；涉及文件的确认显示对象及数量。Alert 用于需即时处理的错误，持续扫描状态留在状态区。文案使用用户语言，如“无法读取照片”，不暴露 SQL、actor 或解码器内部实现。

## 5. 键盘、辅助功能与动效

| 操作 | 设计约定 |
| --- | --- |
| 评分 / 清除评分 | 保留 Cmd+1…5 / Cmd+0 |
| 保留 / 拒绝 / 清除旗标 | 网格或预览中的 P / X / U；文本输入时不截获 |
| 当前页全选 | 网格获得焦点时 Cmd+A；文本框保留文本全选行为 |
| 搜索 | Cmd+F 打开侧栏搜索模式并聚焦输入框 |
| 预览 | Space 打开，Esc 关闭；前后切换应与文本编辑快捷键隔离 |
| 筛选 | 保留 Cmd+Option+1…5 与 Cmd+Option+A |

菜单栏集中声明全局命令；不要通过全局按键监听抢占文本输入或系统快捷键。[7]

- VoiceOver 应读出文件名、选择状态、评分、旗标和色标；目录切换控件读出当前模式。辅助按钮不能全部叫“按钮”。
- 使用 Full Keyboard Access 验证侧栏、模式切换、网格、标记栏、预览和弹窗。焦点必须可见且关闭弹窗后可恢复。
- 项目验收目标：正文对比度至少 4.5:1；必要的自定义状态图形至少 3:1。明暗外观和增强对比度分别测量；不能仅凭颜色变量名称判断通过。[6]
- Reduce Transparency 时内容与文字保持清晰分层；Reduce Motion 时取消自定义弹簧、拖动透镜与缩放过渡。普通状态过渡建议 120–180 ms，导航切换不超过 220 ms；不为评分、扫描计数播放庆祝动效。

## 6. 工程落地与验收

建议在 `Native/Sources/XpixApp/DesignSystem/` 集中定义 `XpixSpacing`、`XpixTypography`、`XpixMetrics` 与语义颜色适配；只抽取重复规则，不重新封装整套系统按钮。该目录属于后续实现计划，本次仅交付规范。

状态更新：2026-09-22。`[x]` 表示已在源码落地，`[ ]` 表示仍是计划。

| 优先级 | 代码位置 | 项目 | 状态 |
| --- | --- | --- | --- |
| P0 | `PhotoGrid.swift` | 文件名 10 pt → 12 pt | `[x]` |
| P0 | `PhotoGrid.swift` | 非活动窗口选择态（`unemphasizedSelectedContentBackgroundColor`） | `[x]` |
| P0 | `PhotoGrid.swift` | 外观/强调色变化时重解析 `CGColor` | `[x]` |
| P0 | `PhotoGrid.swift` | 单元格 VoiceOver 描述（文件名 + 评分 + 旗标 + 色标） | `[x]` |
| P0 | `PhotoGrid.swift` | 键盘当前项与选中项分别表达 | `[ ]` |
| P0 | `XpixApp.swift` | 色标命中区 13 pt → 24 pt；「无色标」改为描边样式 | `[x]` |
| P0 | `XpixApp.swift` | 标记栏标明「当前页」选择范围 | `[x]` |
| P0 | `PhotoCommands.swift` | 补齐 Cmd+F（切到搜索模式并聚焦输入框） | `[x]` |
| P0 | `PreviewView.swift` | 多选时不把单张评分当作共同值 | `[x]` |
| P1 | `XpixApp.swift` | 侧栏模式改用系统 `TabView` 标签条（macOS 26+ 由系统渲染为玻璃），移除自绘分段控件 | `[x]` |
| P1 | `XpixApp.swift` | 侧栏保留 `.sidebar` 材质覆盖层（`VStack` 包裹会丢失自动材质） | `[x]` |
| P1 | `XpixApp.swift` | 侧栏改用 `List(selection:)` 原生选中，去除写死的 `Color.white` | `[x]` |
| P1 | `XpixApp.swift` | 拍摄信息移入侧栏分区（固定 216 pt，可折叠），底部悬浮信息条移除 | `[x]` |
| P1 | `XpixApp.swift`、`NavigatorChrome.swift` | 侧栏新增可折叠直方图分区（124 pt） | `[x]` |
| P1 | `HistogramService.swift`、`HistogramPanel.swift` | 实现直方图：灰度（Rec. 709）与 RGB 两种模式，统计自缓存预览 | `[x]` |
| P1 | `XpixApp.swift` | 删除 26 pt 信息区标题行，开关移入窗口工具栏 | `[x]` |
| P1 | `XpixApp.swift`、`PreviewView.swift` | 内容条改为 Liquid Glass 悬浮条，照片从玻璃下滚过 | `[x]` |
| P1 | `PhotoGrid.swift` | 网格背景改用窗口材质，`contentInsets` 与悬浮条高度对齐 | `[x]` |
| P1 | 窗口 | 内容滚动到统一工具栏下方（scroll edge effect） | `[ ]` |
| P1 | `XpixApp.swift` | 间距统一到 4 的倍数 | `[x]` |
| P1 | `LibraryModel.swift` | 扫描进度与 `LibraryModel` 解耦，网格刷新节流到 1 s | `[x]` |
| P1 | `PhotoGrid.swift` | 标记改用 `reloadItems` 差量更新，不再整表 `reloadData` | `[x]` |
| P1 | `PhotoCommands.swift` | 信息区显隐、缩略图缩放、翻页、返回上级的菜单与快捷键 | `[x]` |
| P1 | `XpixApp.swift` | 空状态提供「清除搜索 / 清除筛选 / 重新授权 / 添加文件夹」 | `[x]` |
| P1 | `PreviewView.swift` | 关闭预览后恢复网格焦点与滚动位置 | `[ ]` |
| P1 | UI 全局 | 最小窗口下工具栏与标记栏不溢出（需 GUI 验证） | `[ ]` |
| P2 | UI 全局 | 持久化侧栏宽度、信息区显隐和缩略图尺寸 | `[ ]` |
| P2 | UI 全局 | 扫描失败逐文件详情与工具栏定制 | `[ ]` |

交付每次界面变更前，至少检查：

1. macOS 14 的兼容路径及支持 Liquid Glass 系统的原生路径；记录实际测试系统和 SDK。
2. 浅色、深色、增强对比度、减少透明度、减少动态效果；不同系统强调色。
3. 默认窗口和最小窗口、侧栏展开与隐藏、长中文及英文文件名。
4. 未选择、单选、多选一致、多选混合、窗口失焦；空目录、无结果、扫描及错误状态。
5. 全键盘与 VoiceOver 完成“添加目录 → 选择 → 标记 → 预览 → 关闭”。
6. JPEG、透明 PNG、Display P3 与可用 RAW 样本；检查图像无 UI 染色、比例失真或错误清晰度声明。

视觉改动附默认/深色截图及验证记录；私有照片和生成截图放在被忽略的 `artifacts/`，不提交私有素材。库测试不能替代上述 UI 与辅助功能验证。

## 7. SwiftUI 技能补充约定

已通过用户指定的 `npx skills use` 命令完整读取以下三个技能，并将相关规则纳入本规范：

- [swiftui-design-principles](https://github.com/arjitj2/swiftui-design-principles)：克制装饰、统一间距与字体、语义颜色、简短文案、互斥选项使用单一状态。
- [swiftui-expert-skill](https://github.com/avdlee/swiftui-agent-skill)：按主题读取 macOS 窗口、视图、布局、工具栏、辅助功能和 Liquid Glass 支持文档；实现前查询相关 API 与兼容条件。
- [liquid-glass-design](https://github.com/affaan-m/ecc)：玻璃控件的分组、修饰符顺序、交互响应及状态过渡。

### 平台适配与取舍

技能是实施参考，Apple 官方文档及项目的 macOS 产品约束用于校验其适用性。iOS 示例中的 `UIColor`、`UIGlassEffect`、导航栏显示模式、WidgetKit 和触屏布局不直接移植。保留 `NavigationSplitView` 与现有必要的 AppKit 网格、Quick Look 桥接；不为满足示例而改成 `NavigationStack` 或全量重写。系统字体保持默认设计，仅数值使用等宽数字；不套用全局等宽字体、超大统计数字或 iOS 卡片圆角。

### 后续实现规则

1. 自定义间距使用 4 的倍数，常用 4/8/12/16/24；系统控件尺寸、照片比例与像素描边不属于间距变量。文字拥挤时调整布局，不通过 `minimumScaleFactor` 隐藏问题。
2. 可点击的 SwiftUI 动作使用 `Button`；装饰图标不重复朗读，相关内容合理分组，但不把独立按钮合并成不可操作的辅助功能元素。
3. 侧栏模式使用单一枚举状态；携带照片数据的预览使用 payload 驱动的展示状态。视图只接收自己需要的数据，扫描进度等高频变化尽量限定在对应子视图。
4. 窗口布局依据实际容器空间，显示比例从消费它的视图环境或 AppKit 视图取得；不依赖全局主屏幕尺寸。避免重复叠加安全区域，保留可调整的窗口布局。
5. 自定义玻璃先设字体、布局和 padding，再应用 `glassEffect`；多个相关玻璃元素共享 `GlassEffectContainer`，不嵌套堆积效果。容器 `spacing` 控制融合距离，与布局间距分别理解并验证。
6. `.interactive()` 仅用于真正可交互的控件；需要形变过渡时使用稳定标识与共享 namespace，并尊重 Reduce Motion。照片和元数据不因技能中的卡片示例而加玻璃。
7. macOS 新 API 同时核对构建 SDK 与运行时支持；`#available(macOS 26, *)` 无法让旧 SDK 识别不存在的类型。封装不能在未标记可用性的签名中暴露新类型。
8. 只在本次修改范围内处理 API 迁移；软弃用不构成额外重写理由。性能改进先提出可验证建议，不将未经测量的效果写成保证。

2026-09-22：上表中标记 `[x]` 的条目已迁移到源码，其余仍是计划。第 6 节验收清单的第 2–6 项属于人工 GUI 与辅助功能验证，本次未执行（本机 `screencapture` 被系统拒绝，无法截图取证），不得据此认为已通过。

## 8. Apple 官方参考

查阅日期：2026-09-22。HIG 是持续更新的指南，升级 SDK 时复核；不从历史截图推断新系统 API 行为。

1. [Designing for macOS](https://developer.apple.com/design/human-interface-guidelines/designing-for-macos)
2. [Materials](https://developer.apple.com/design/human-interface-guidelines/materials)
3. [Toolbars](https://developer.apple.com/design/human-interface-guidelines/toolbars)
4. [Color](https://developer.apple.com/design/human-interface-guidelines/color) / [Dark Mode](https://developer.apple.com/design/human-interface-guidelines/dark-mode)
5. [Typography](https://developer.apple.com/design/human-interface-guidelines/typography)
6. [Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility)
7. [Keyboards](https://developer.apple.com/design/human-interface-guidelines/keyboards)
8. [Sidebars](https://developer.apple.com/design/human-interface-guidelines/sidebars)
9. [Adopting Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass)
10. [Focus and selection](https://developer.apple.com/design/human-interface-guidelines/focus-and-selection)
