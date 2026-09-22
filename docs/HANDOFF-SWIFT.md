# 任务书：用 Swift + Core Image 重写 xpix（macOS 专用路线）

> **接手方须知**：先完整阅读 `docs/PROJECT-STATUS.md`，那是现状与功能基线的唯一事实来源。本文只讲「用 Swift 怎么做」。
> 本路线与 `docs/HANDOFF-RUST.md` 是**互斥的两个候选方案**，不要试图合并。

---

## 1. 为什么是 Swift + Core Image

这条路线的赌注是：**把成像这件难事整个外包给 Apple**。

- `CIRAWFilter`（macOS 12+）直接吃 `.RAF`，用的是 Apple 自家的专业 RAW 解码器（「照片」App 同一套），**X-Trans 去马赛克质量不需要自己操心** —— 这恰好是 Rust 路线的最大风险点。
- 现状 `lut.go` 里 574 行手写的 10 个 pass，Core Image 几乎全有对应的内建 GPU 滤镜。**预计能压到 100 行左右**。
- Core Image 全程 float，工作空间可指定线性色彩空间，天然解决现状「8-bit 串行量化」的根本问题。
- GPU 执行，40MP 图整条链路亚秒级。

**代价**：永久锁定 Apple 平台（Core Image 在 Linux/Windows 不存在，无退路）；成像算法是黑盒，调不动底层；受 Apple 相机支持列表约束。

**选择 Swift 的条件**：这是作者自用的 macOS 工具，不打算分发给 Linux/Windows 用户，且认可「Apple 的成像质量 > 自己完全掌控」这个取舍。

---

## 2. 目标与非目标

### 目标
1. Swift 重写，功能与 `PROJECT-STATUS.md` §4 的 CLI 清单**逐条对齐**。
2. 支持 RAW 输入（**富士 `.RAF` 为第一优先级**），RAW → 处理 → 导出 JPG。
3. 全链路走 Core Image 的 float 线性工作空间。
4. 保留并升级 §6 的 5 个胶片模拟预设。
5. `swift build -c release` 产出可直接用的 CLI 二进制（arm64，或 universal）。

### 非目标
见 `PROJECT-STATUS.md` §8。另外补充：
- ✗ 不要做 SwiftUI / AppKit 界面，这是 CLI。
- ✗ 不要为了跨平台去抽象一层「可替换后端」。选了这条路就是接受锁定，抽象只会徒增复杂度。

---

## 3. 技术栈

| 用途 | 方案 | 备注 |
|---|---|---|
| 平台底线 | **macOS 12+** | `CIRAWFilter` 类接口的最低版本 |
| RAW 解码 | `CIRAWFilter` | CoreImage |
| 像素处理 | `CIFilter` 内建滤镜 + `CIContext` | 见 §5 映射表 |
| 自定义算子 | `CIColorKernel` / `CIKernel`（Metal Shading Language） | **SPM 下编译 CI kernel 有坑，见 §7** |
| 文字绘制 | Core Text（`CTLine` + `CGContext`） | 中文 / Emoji 由系统 shaping 负责，比 Go 侧更可靠 |
| EXIF | `CGImageSourceCopyPropertiesAtIndex` | `kCGImagePropertyExif/TIFF/GPSDictionary` |
| JPEG 输出 | `CIContext.writeJPEGRepresentation(of:to:colorSpace:options:)` | `kCGImageDestinationLossyCompressionQuality` —— **终于能接上现状里被忽略的 `config.output.quality`** |
| CLI | `swift-argument-parser` | Apple 官方，对标 cobra |
| TOML 配置 | `TOMLKit` 或 `TOMLDecoder`（SPM） | Swift 的 TOML 生态较弱，见 §7 |
| 构建 | Swift Package Manager | |

> **动手前必做**：本文列出的所有 `CIRAWFilter` 属性名与 `CIFilter` 名称，都要逐一对照 Apple 官方文档核实（`developer.apple.com/documentation/coreimage/cirawfilter`）。Core Image 的 API 在不同 macOS 版本间有新旧两套（`CIFilter(name:)` 字符串键 vs. 强类型 `CIFilter` 协议），**统一使用强类型接口**，不要用字符串键。

---

## 4. 架构设计

### 4.1 核心原则
**全程 `CIImage`，绝不中途落地成位图。**
`CIImage` 是惰性的配方（recipe），整条滤镜链在 `CIContext` 渲染时才一次性执行，Core Image 自己会做 kernel 融合与 tile 调度。中途调用 `createCGImage` 会强制求值并打断优化 —— 只在最终输出时调用一次。

### 4.2 CIContext 配置（关键）

```swift
let context = CIContext(options: [
    .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
    .workingFormat: CIFormat.RGBAh,   // half-float 够用且快；精度不足时改 .RGBAf
    .cacheIntermediates: false,        // CLI 一次性任务，不需要缓存
])
```

`workingColorSpace` 设为**线性** sRGB 是整个重构的技术核心 —— 这一行就解决了现状 §7 的问题 2（无线性工作空间）。输出时再由 `writeJPEGRepresentation(colorSpace:)` 转回 sRGB。

### 4.3 目录结构

```
Sources/
├── xpix/                 # main + ArgumentParser 命令定义（对标现有 cmd/）
├── XpixCore/             # 管线、滤镜链、胶片模拟预设（对标 internal/processor/）
│   ├── Pipeline.swift
│   ├── FilmSimulation.swift   ← ★ 核心资产
│   ├── Watermark.swift
│   ├── Metadata.swift
│   └── Kernels/          # .ci.metal 自定义 kernel（如果需要）
└── XpixConfig/           # TOML 配置
```

### 4.4 RAW 解码链

```swift
guard let raw = CIRAWFilter(imageURL: url) else { throw ... }
raw.exposure = ...                  // EV
raw.neutralTemperature = ...        // 开尔文
raw.neutralTint = ...
raw.boostAmount = 0                 // ★ 见下
raw.boostShadowAmount = 0
raw.localToneMapAmount = 0          // ★ 见下
raw.colorNoiseReductionAmount = ...
raw.luminanceNoiseReductionAmount = ...
raw.sharpnessAmount = ...
raw.detailAmount = ...
raw.contrastAmount = ...
let base: CIImage = raw.outputImage!
```

**★ 关键设计决策**：`boostAmount` / `boostShadowAmount` / `localToneMapAmount` 是 Apple 自己的「好看化」处理（默认 boost=1，即已经上了一条 Apple 的色调曲线）。
本项目要的是**自己掌控色调**，所以**这几个默认要归零**，拿到尽可能接近 scene-referred 的线性图，再叠自己的胶片模拟。
`raw.linearSpaceFilter` 可以塞一个自定义 `CIFilter`，它会在 RAW 管线的**线性阶段**执行 —— 这是插入自定义线性算子的正确位置，优先用它而不是在 `outputImage` 之后接。

---

## 5. ★ 胶片模拟滤镜映射表

把 `PROJECT-STATUS.md` §6 的 11 个 pass 映射到 Core Image。这是本路线最大的收益所在。

| 现状 Go 实现 | Core Image 方案 |
|---|---|
| `applyDynamicRange`（DR100/200/400 硬拐点压高光） | RAW 阶段用 `raw.boostAmount` 的反向控制 + `CIToneCurve` 自定义 5 点曲线；或直接在 RAW 曝光上做「欠曝拍摄 + 提阴影」来模拟富士 DR 的真实原理 |
| `applyTemperature`（Tanner Helland 乘性近似） | **`raw.neutralTemperature` / `raw.neutralTint`** —— 真正的 RAW 级白平衡，比现状正确一个数量级。非 RAW 输入时退回 `CITemperatureAndTint` |
| `applyWBShift`（R/B 偏移 ±9） | `CITemperatureAndTint` 的 tint 轴 + `CIColorMatrix` 微调 |
| `applyToneCurve`（高光 180 / 阴影 80 硬拐点） | `CIHighlightShadowAdjust`（`highlightAmount` / `shadowAmount` / `radius`），或 `CIToneCurve` 给完整 5 控制点曲线 |
| `AdjustSaturation` ×2 | `CIColorControls.saturation` + `CIVibrance`（Vibrance 更接近富士的"Color"参数，对已饱和色保护更好） |
| `applyClarity` | `CIUnsharpMask` 大 radius / 低 intensity（这正是 clarity 的本质：大半径低强度 USM） |
| `Sharpness` | `CISharpenLuminance`（只锐化亮度，不产生彩边）优于 `CIUnsharpMask` |
| `applyNoiseReduction`（高斯模糊冒充） | RAW 阶段的 `raw.luminanceNoiseReductionAmount` / `colorNoiseReductionAmount`；非 RAW 用 `CINoiseReduction` |
| `applyGrain`（`(x+y)%10` 斜纹，不是噪声） | `CIRandomGenerator` → `CIColorMatrix`（转单色 + 控强度）→ `CIAffineTransform`（缩放控制 `GrainSize`）→ `CICrop` → `CIAdditionCompositing`。**强度应随亮度调制**（暗部颗粒更明显），用 `CIBlendWithMask` 以亮度为 mask |
| `applyColorChrome` | `CIVibrance`；或自写 `CIColorKernel` 做「按饱和度加权的饱和度提升」 |
| `applyColorChromeBlue` | 自写 `CIColorKernel`，对蓝-青色相区间做选择性饱和度提升（比现状 `b>100` 的硬阈值好得多） |
| `ExposureComp` | `CIExposureAdjust.ev`（RAW 时优先用 `raw.exposure`，在解码阶段做，动态范围更好） |

### 额外能力（现状没有，值得加）
- **`CIColorCubeWithColorSpace`**：一次 GPU 采样应用完整 3D LUT。如果作者将来想直接用 `.cube` 文件（富士官方 LUT、第三方胶片 LUT），这是一行的事。可以把上面整条链**烘焙成 LUT** 缓存起来，后续图片直接一次采样，快得多。
- `CIPhotoEffect*` 系列可作为快速原型的参照。

---

## 6. 移植对照表（非胶片模拟部分）

| Go 现状 | Swift 做法 |
|---|---|
| `imaging.Open` | `CIImage(contentsOf:)`；RAW 走 `CIRAWFilter(imageURL:)` |
| `imaging.Save` | `context.writeJPEGRepresentation(of:to:colorSpace:options:)`，**接上 `config.output.quality`** |
| `imaging.Resize(Lanczos)` / `Fit` | `CILanczosScaleTransform`（`scale` + `aspectRatio`）。注意它在线性空间下工作，比现状正确 |
| `imaging.Crop` | `CIImage.cropped(to:)`，注意 CI 坐标系 **Y 轴向上**，与 Go/`image.Rect` 相反 —— 裁剪参数要换算，否则用户传的 `--y` 含义会翻转 |
| `gg.DrawStringAnchored` | Core Text：`CTLine` + `CGContext`，绘制成 `CGImage` 再转 `CIImage` 合成；或 `CITextImageGenerator`。**居中锚定逻辑（0.5, 0.5）要手动算 typographic bounds 复现** |
| 字体硬编码路径 | 改为 `CTFontCreateWithName` 按字体名查找，找不到再回退路径。macOS 上系统字体天然支持中文 + 彩色 Emoji |
| 图片水印 `imaging.Overlay` | `CISourceOverCompositing` + `CIColorMatrix` 控 alpha |
| `goexif` | `CGImageSourceCopyPropertiesAtIndex`。**RAF 的 EXIF 读取路径与 JPEG 不同**，需实测；`CIRAWFilter` 也提供 `properties` |
| `text/template` `{{.Make}}` | Swift 无等价模板引擎。**建议自写 ~150 行极简模板器**，保留 `{{.Var}}` / `{{func arg}}` 语法与全部 15 个变量 + 15 个函数。理由：作者的水印命令可能已写进脚本，破坏语法是用户可见 regression |
| `idManager`（`~/.config/xpix/id.json`） | 照搬逻辑，但**顺便修掉代码里的 TODO**：迁到 `~/.local/share/xpix/id.json`（或 `~/Library/Application Support/xpix/`），保留从旧路径迁移 |

---

## 7. 风险与退路

| 风险 | 等级 | 说明 / 退路 |
|---|---|---|
| **Apple 不支持作者的具体机身** | **P0** | `CIRAWFilter.supportedCameraModels` 是静态列表。新机身要等 macOS 更新。**M0 必须先验证**，不支持则本路线直接作废 |
| **CLI 冷启动开销** | **P0** | 有报告称 `CIRAWFilter.outputImage` 首次约 **3 秒**（内部走 CoreML），后续仅 ~3ms。CLI 每次调用都是新进程，意味着**每张图都吃这 3 秒**。M0 必须实测。若成立，退路：加批处理模式 `xpix adjust *.RAF`，一个进程处理多张摊薄成本 |
| 成像是黑盒，调不动 | P1 | 只能通过 `linearSpaceFilter` 和后置滤镜链间接影响。若某个观感死活调不出来，只能接受或改走 Rust 路线 |
| **SPM 编译 Metal CI kernel 有坑** | P1 | `.ci.metal` 需要 `-fcikernel` / `-cikernel` 特殊编译标志，SwiftPM 原生支持很弱（Xcode 项目里才顺畅）。退路：优先用内建 `CIFilter` 组合；实在要自定义，用 `CIColorKernel(source:)` 的 **CIKernel Language 字符串**形式（运行时编译，无需构建标志），代价是稍慢且已被 Apple 标记为过时 |
| Swift 的 TOML 生态弱 | P2 | `TOMLKit` 可用。实在不行，改用 JSON 配置并提供一次性迁移命令 —— 但这会破坏用户现有配置文件，**需作者同意** |
| CI 坐标系 Y 轴翻转 | P2 | 裁剪与水印定位全部要复核，写测试固定住 |
| 永久锁定 Apple | 已知取舍 | 无退路。这是选择本路线时就接受的 |

---

## 8. 里程碑与验收

### M0 — 可行性硬门槛（**不通过则本路线作废，立即回报作者**）
不写产品代码，只写一个 ~50 行的验证程序：
1. 打印 `CIRAWFilter.supportedCameraModels`，确认作者的富士机身在列。
2. 用 `CIRAWFilter` 解码作者的 `.RAF`，输出 JPG，与相机直出 JPEG 对比 —— 确认 X-Trans 去马赛克质量、无伪色。
3. **实测冷启动耗时**：单文件端到端 wall time，以及一个进程内连续处理 10 张的耗时曲线。
4. 确认 `boostAmount = 0` / `localToneMapAmount = 0` 时能拿到接近线性的图。

**验收**：一份包含上述 4 项实测数据的报告 + 样张。第 1、2 项任一不通过 → 停止，改走 Rust 路线。

### M1 — 管线骨架
`CIContext` 线性工作空间、`CIImage` 惰性链、JPEG/PNG 输入输出、`xpix adjust` 的 5 个基础参数。

**验收**：`xpix adjust in.jpg -b 20 -o out.jpg` 出图；与 Go 版做直方图对比，差异能用「线性空间」解释清楚。

### M2 — RAW 接入
`.RAF` 全参数映射（曝光、白平衡、降噪、锐化），新增相应 CLI flag。

**验收**：`xpix adjust photo.RAF -o out.jpg`，白平衡与曝光肉眼可接受。

### M3 — 胶片模拟重建
§5 映射表全部落地，5 个预设重新标定。

**验收**：**主观验收**，由作者逐张看图拍板。见 §9。

### M4 — 功能补齐 + 工程化
crop / resize / watermark / info / lut / config 对齐；`output.quality` 接上；测试 + CI（macOS runner）。

**验收**：`PROJECT-STATUS.md` §4 每条 flag 都有对应行为；§7 的 P2 清单逐条关闭或记录为「有意保留」。

---

## 9. ★ 给接手 Agent 的重要提醒

1. **不要机械照搬 LUT 的数值。** `PROJECT-STATUS.md` §6 的参数表是作者对着**8-bit sRGB 上的一堆近似算子**调出来的。换到 Core Image 的线性 float 空间 + RAW 输入后，同样的数字会产生完全不同的结果。把参数表当**意图说明**（"NN 要暖、高光要压、颗粒要粗"），重新标定，让作者看图定稿。**M3 开始前就讲清楚这点。**

2. **建立视觉回归基线。** 动手前，用**现有 Go 二进制**跑一遍全部 5 个预设 + 各命令，输出存为 golden 图。之后每次改动生成对比图。

3. **测试素材不在仓库里。** `.gitignore` 忽略了 `test_images/` 和所有 jpg/png。开工第一件事是向作者索取：至少 5 张 `.RAF`（高对比 / 逆光 / 肤色 / 夜景 / 绿植）+ 对应相机直出 JPEG。**相机直出 JPEG 是胶片模拟的参照真值。**

4. **不要被 Core Image 的「好看默认值」带跑。** `boostAmount`、`localToneMapAmount`、`isGamutMappingEnabled` 这些默认开启的选项会替你做审美决策。全部显式设置，不要依赖默认。

5. **先不要动 CLI 的用户可见契约。** flag 名、简写、默认值、输出后缀规则、模板语法，全部保持不变。

6. **CI 坐标系 Y 轴向上**，`crop` 的 `--y` 和水印的 `top-*` / `bottom-*` 全部要复核并写测试锁死，这是最容易静默出错的地方。

---

## 10. 交付物

- [ ] M0 可行性报告（机身支持列表 + 画质样张 + 冷启动实测）
- [ ] Swift Package 源码，`swift build -c release` 可用
- [ ] 全部命令与现有 CLI 契约对齐，`--help` 中文文案沿用
- [ ] 单元测试（坐标换算、模板渲染、配置解析）+ 集成测试（CLI 端到端）
- [ ] 视觉回归对比页（Go 旧版 vs Swift 新版 vs 相机直出）
- [ ] 更新后的 README（修掉 `PROJECT-STATUS.md` §7 中 README 与代码不同步的问题，并明确标注「仅支持 macOS 12+」）
- [ ] LICENSE 文件
- [ ] CI：macOS runner 构建 + 测试
