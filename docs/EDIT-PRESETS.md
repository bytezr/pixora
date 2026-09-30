# 编辑预设系统（含胶片模拟合并）设计

> 状态：设计稿，未实现。2026-09-30。
> 相关：`docs/ROADMAP.md` §4.4（扩充胶片预设）、`Sources/XpixCore/ColorGrade.swift`、`Sources/XpixCore/FilmSimulation.swift`。

## 1. 背景

编辑与胶片模拟现在是两套互不相通的系统：

| | 编辑 `ColorGrade` | 胶片模拟 `FilmSimulation` |
|---|---|---|
| 入口 | 编辑抽屉 | 导出抽屉、CLI `--lut` |
| 参数 | 20+ 滑块 + 5 条曲线 + HSL + 分级 + 几何 | 5 个写死的配方，16 个数 |
| 实现 | 逐像素部分烘焙成一个 3D LUT；半径随预览 `scale` 换算 | 一串独立 CIFilter，半径是固定像素 |

导出时先套编辑、再叠预设（`Native/Sources/XpixApp/PhotoExport.swift:80-83`），由此产生：

1. **重复处理**：编辑里加了颗粒/锐化/降噪，再选带颗粒的预设，两层颗粒、两次锐化。
2. **预览失真**：`FilmSimulation` 的 `clarity` 半径固定 18px、颗粒尺寸固定像素，在 420px 预设条和 1800px 大图上都比全尺寸导出重得多。
3. **编辑时看不到胶片效果**，也不能在胶片效果上继续调。
4. **没有用户预设**：调好的一组参数无法保存、复用、批量套用。

另外在调研中实测确认了两个现有问题：

- **负 `clarity` 是空操作。** `CIUnsharpMask` 忽略负 intensity（实测 -0.10 与 0 输出逐像素相同），所以 NN / NEG / NCG 的 `clarity` 从未生效。`ROADMAP.md` §4.4 所说"柔化只有 clarity 负值这一条路生效"不成立——实际上柔化没有任何一条路生效。
- `applyWhiteBalance` / `applyExposure` 不是死代码：CLI 对 RAW 把预设的色温和 EV 交给 RAW 解码器（`Sources/XpixCLI/Xpix.swift:82-89`）。

## 2. 目标与非目标

**目标**

- 预设是**编辑**的概念：在编辑抽屉里选、套用后滑块可见可改，保存用户自己的预设。
- 胶片模拟并入为**内置预设**，套用后与今天的观感在颜色上一致。
- 整条渲染只走 `ColorGrade` 一条管线；导出不再叠第二套处理。
- 旧 key（`NN NEG NCG VV VV2`）在 `export.toml`、CLI、测试里继续有效。

**非目标（本期）**

- CLI 改走 `ColorGrade`。CLI `--lut` 行为保持不变（见 §7）。
- 预设整体强度（在当前值与预设值间插值）。留给二期，§9。
- 导入外部 `.cube` / Lightroom XMP 预设。结构上留口子，不实现。
- 编辑结果持久化到数据库。编辑目前只存在会话内存（`LibraryModel.grades`），本设计不改变这一点。

## 3. 参照：Lightroom 的分层

Lightroom 把"风格"拆成两层，本设计照搬这个结构：

- **配置文件（Profile）**：一个颜色查找表，定颜色性格。选它**不改动任何滑块**，带 0–200 的数量。富士胶片模拟在 LR 里就是这一层。
- **预设（Preset）**：一组**部分**参数值，保存时勾选包含哪些组，套用时只覆盖这些组。可顺带引用一个配置文件。颗粒、清晰度、锐化这类空间效果永远是滑块，不进配置文件。

## 4. 概念模型

```
EditPreset
├── id / name / builtIn
├── groups: Set<Group>      // 这个预设管哪些组
├── values: ColorGrade      // 只有 groups 覆盖的字段有意义
└── look?  (key, amount)    // 可选：引用一个"底色"
```

- **底色（Look）**：只依赖像素自身颜色的变换，烘焙成 3D LUT，带 `lookAmount`（0–200，默认 100）。对应 LR 配置文件。本期只有内置的 5 个，全部由 `FilmSimulation` 配方生成。
- **预设（EditPreset）**：底色引用 + 一组部分滑块值。内置 5 个胶片预设 = 各自的底色 + 各自的滑块值；用户预设 = 从当前编辑保存。

### 4.1 参数组

按编辑抽屉现有分区划分，保存时逐组勾选（与 LR 的"新建预设"对话框一致）：

| 组 | 字段 | 默认勾选 |
|---|---|---|
| 底色 | `look`, `lookAmount` | ✔ |
| 白平衡 | `temperature`, `tint` | ✘（与照片相关） |
| 光线 | `exposure`, `contrast`, `highlights`, `shadows`, `whites`, `blacks` | ✔ |
| 颜色 | `vibrance`, `saturation` | ✔ |
| 曲线 | `curve`, `lumaCurve`, `red/green/blueCurve` | ✔ |
| HSL | `hsl` | ✔ |
| 颜色分级 | `grading` | ✔ |
| 效果 | `texture`, `clarity`, `dehaze`, `grain`, `grainSize` | ✔ |
| 细节 | `sharpness`, `noiseReduction`, `colorNoiseReduction` | ✘（与照片相关） |
| 几何 | `quarterTurns`, `mirrored`, `crop` | 不提供（预设不管几何） |

### 4.2 套用语义

- **只覆盖预设包含的组**，其余字段保持不动。
- **内置预设声明完整的组集合**（底色、白平衡、光线、颜色、效果、细节），不用的字段写中性值。这样在内置预设之间切换是干净的：从 NN 切到 VV，NN 的颗粒不会残留。
- 用户预设按保存时勾选的组覆盖；切换到只含"颜色"组的预设，不会清掉上一个预设的颗粒——与 LR 一致，UI 上靠"当前预设"指示和"复位"兜底。
- 套用是一次普通编辑，进撤销栈（如果编辑抽屉有撤销；没有则与拖滑块同级）。
- **当前预设指示**：`LibraryModel` 记录最近套用的预设 id 和套用后的 `ColorGrade` 快照；当前值与快照不同时，预设名旁显示"已修改"。这个状态不进 `ColorGrade`，不影响渲染。

## 5. 渲染管线

### 5.1 `ColorGrade` 新增字段

```swift
/// A look's key, nil for none. Resolved against `FilmLook.builtIn`.
public var look: String? = nil
/// 0...200; 100 is the look as designed, above it extrapolates.
public var lookAmount: Float = 100
```

- `CodingKeys` 加入 `look`、`lookAmount`。**同时补上目前缺失的 `grain`、`grainSize`、`quarterTurns`、`mirrored`、`crop`**——现在没有持久化所以没暴露，预设一旦用 JSON 存 `ColorGrade`，缺这几项就会丢颗粒。
- `validate()`：`lookAmount` 在 0...200；`look` 非 nil 时必须能解析。
- `isNeutral`：`look == nil || lookAmount == 0` 才算中性。
- `geometryOnly`（"修改前"）不带底色。

### 5.2 位置

```
几何 → 白平衡 → 曝光(+shoulder) → [底色 LUT] → [用户 LUT：色调/曲线/饱和度/HSL/分级] → 纹理/清晰度/去雾 → 降噪 → 锐化 → 颗粒
```

底色放在用户曝光之后、用户色调之前：

- 与 LR 一致——配置文件是基准，用户的色调、曲线、HSL 都作用在底色之上。
- 定义域不引入新的截断：底色 LUT 与用户 LUT 用同一套"输入减半、覆盖线性 0...2"的处理（`ColorGrade.headroom`），输出同样保留 0...2 的余量交给用户 LUT 做高光压缩。
- 两次 `CIColorCubeWithColorSpace` 查表，开销可忽略；不必合成一个 LUT（合成会把底色的变化带进 `CubeKey`，拖任何色调滑块都要重算底色）。

### 5.3 底色的内容

`FilmSimulation.apply` 拆成两段，CLI 与烘焙共用同一份代码：

- **逐像素段** `pointwise(_:)`：通道增益（`redShift`/`blueShift`）→ `highlightShadowAdjust`（radius 0）→ `saturation` → `vibrance + chrome` → `chromeBlue` → `ev`。
- **空间段** `spatial(_:)`：`clarity` → `sharpness` → `noise` → `grain`。

底色 = 逐像素段，**不含白平衡**（白平衡交给 `temperature` 滑块，见 §6）。
已实测 `highlightShadowAdjust` 在 `radius = 0` 时是纯逐像素：分界线旁 1px 的输出与均匀图逐位相同，可安全烘焙。

`ev` 留在底色里，而不是写进曝光滑块：`FilmSimulation` 的 EV 在色调之后，写进滑块就会挪到色调之前、观感改变。代价是这几个预设的 EV 不可单独调——用户的曝光滑块仍然在底色之前起作用，与 LR 的曝光先于配置文件查找表一致。

### 5.4 烘焙

新类型 `FilmLook`（`Sources/XpixCore/FilmLook.swift`）：

1. 生成 41³ 个格点，按 `ColorGrade` 用户 LUT 的同一套编码（sRGB 编码 × `headroom`）排成一张 41×1681 的 RGBAf 图。
2. 用 `Pipeline` 的线性上下文跑一遍 `FilmSimulation.pointwise`，读回。
3. 编码回 LUT 输入空间，得到基础数据。每个底色只烘焙一次，进程内静态缓存。
4. 数量：`out = id + amount/100 × (look − id)`，在 CPU 上对基础数据插值、钳到 [0,1]。按 `(key, amount)` 缓存最后一次（同 `CubeCache`），拖数量滑块不重新跑 Core Image。

`ColorCube` 已有的 `.cube` 读取将来可以作为第二种底色来源，接口留在 `FilmLook` 上即可。

## 6. 五个内置预设的迁移

逐像素部分由烘焙保证一致；其余字段按下表写进滑块。

| 字段 | 换算 | NN | NEG | NCG | VV | VV2 | 精度 |
|---|---|---|---|---|---|---|---|
| `temperature` | `t = −log2(K/6500) / 0.006` | 27.4 | 63.1 | 67.9 | 40.2 | 15.3 | 精确：同一滤镜、同一位置、同一 6500K 基准 |
| `noiseReduction` | `noise / 0.06 × 100` | 13.3 | 13.3 | 13.3 | 16.7 | 58.3 | 近似：内部 sharpness 0 vs 0.4 |
| `sharpness` | `s / 1.5 × 100` | 0 | 0 | 0 | 23.3 | 0 | 全尺寸时精确（半径都是 1.69px） |
| `clarity` | 见下 | 0 | 0 | 0 | 待标定 | 0 | — |
| `grain` / `grainSize` | 待标定 | 待标定 | 待标定 | 待标定 | 0 | 待标定 | 混合方式不同（overlay+亮度遮罩 vs 柔光） |

- **负 `clarity` 写 0。** 它今天是空操作（§1），照搬成 `ColorGrade.clarity` 的负值反而会让这三个预设第一次真的变柔。先保持观感不变；要不要"兑现原意"另开一条，需要对着照片看。
- **VV 的 `clarity 0.12`**：`FilmSimulation` 是固定 18px，`ColorGrade` 是长边的 1.2%。量纲不同，不是公式能换算的，按 24MP 样张目测标定。这恰好也修掉了 §1 的预览失真。
- **颗粒**必须目测标定，在 1:1 下对比新旧导出。
- 白平衡在 app 里是相对量：`FilmSimulation` 作用在已按拍摄白平衡渲染好的图上，6500→K 本来就是相对偏移，所以换算成相对的 `temperature` 语义上一致。RAW 与 JPEG 都成立。

## 7. CLI

本期不动行为：

- `--lut` 仍走 `FilmSimulation`（`pointwise` + `spatial`，结果与今天一致，由回归测试保证）。
- RAW 下把色温、EV 交给解码器的逻辑保留。
- `xpix lut` 列表不变。

之后可以加 `--preset <file.json>` 读取用户预设走 `ColorGrade`，与 app 共用格式；不在本期。

## 8. App 集成

### 8.1 编辑抽屉

- 顶部新增"预设"分区（对应 LR 基本面板顶部的配置文件位置），在曝光之上：
  - 预设条：内置 5 个 + 用户预设，每格是当前照片套用该预设后的缩略图。复用导出抽屉的预设条外观。
  - 底色数量滑块（有底色时显示）。
  - "当前预设 · 已修改"指示；菜单：存储为新预设 / 更新当前预设 / 删除 / 复位。
- 缩略图渲染：用编辑抽屉已有的小尺寸源图 + `ColorGrade.apply(scale:)`，**并发**渲染、可见才渲染。§4.4 里预设条串行渲染的问题在这里一并解决，否则用户预设一多就卡。

### 8.2 导出抽屉

- 预设选择保留（批量导出是核心用法），但语义改为**"对每张照片的编辑套用这个预设"**：`grade = preset.applied(to: edits[id] ?? ColorGrade())`，然后只走 `ColorGrade`。不再追加 `FilmSimulation` 操作——重复处理随之消失。
- "无"= 保持每张照片自己的编辑。
- 预览：现在编辑过的照片用的是编辑抽屉带过来的**已调色**帧（`PhotoExport.swift:169`），无法在其上重新套预设。需要改为带过来 `(未调色的小图, grade)`，预览时现场 `apply(scale:)`。
- `export.toml` 的 `preset = "..."` 沿用：值是预设 id，内置预设的 id 就是旧 key，所以旧文件无需迁移。用户预设被删除时，该值找不到 → 按"无"处理并在界面提示，而不是像现在一样抛错。
- `{{.preset}}` 文件名变量：内置预设输出旧 key，用户预设输出其名字。

### 8.3 存储

- `EditPreset` 与 `EditPresetStore` 放在 `XpixCore`，与 `ColorGrade` 同处。`PhotoLibrary` 不依赖 `XpixCore`，不能放在那里。
- 用户预设存为 `presets.json`，与 `watermarks.json` 同目录（`LibraryModel.exportConfigurationURL` 的父目录），写法照 `WatermarkTemplateStore`：原子写入、按名字去重。
- 文件格式：

```json
{
  "version": 1,
  "presets": [
    {
      "id": "8F3C…",
      "name": "阴天人像",
      "groups": ["look", "light", "color", "effects"],
      "values": { "look": "NN", "lookAmount": 80, "contrast": -10, "grain": 15 }
    }
  ]
}
```

- `values` 就是 `ColorGrade` 的 JSON，**只写 `groups` 覆盖的键**。`ColorGrade.init(from:)` 已经对每个键 `decodeIfPresent`，解码天然支持部分值；套用时按 `groups` 逐组拷贝字段即可。
- `id` 用 UUID，名字可改名不断引用；内置预设的 id 是旧 key，不写进文件。
- 带 `version`，以后字段增删有迁移入口。

## 9. 二期

- **预设整体强度**：在套用前快照与预设值之间逐字段插值（曲线、HSL 同样可插值）。需要记住套用前快照，与 §4.2 的"当前预设"状态放在一起。
- **扩充内置预设（ROADMAP §4.4）**：在新结构上做，三个前置问题随之改变：
  - `sharpness < 0` 不再需要：柔化交给 `ColorGrade.clarity` / `texture` 的负值，它们是生效的（`localContrast` 的负分支）。
  - 黑白的通道混合只是另一个逐像素函数，放进底色烘焙即可，不需要改管线。
  - 预设条性能在 §8.1 已解决。
- CLI `--preset <file.json>`。
- 外部 `.cube` 作为底色来源。

## 10. 验证

单元测试（`Tests/XpixCoreTests/`）：

- 烘焙一致性：随机 1000 个线性 0...2 的颜色，`FilmLook` 查表结果与 `FilmSimulation.pointwise` 直接渲染的差 < 1/255（编码后）。
- `lookAmount` 为 0 时是恒等，100 时等于底色。
- `FilmSimulation.apply` 拆分前后，CLI 输出逐像素一致（回归）。
- 预设套用只改 `groups` 内的字段；内置预设之间切换无残留。
- `ColorGrade` JSON 往返包含 `grain`、`grainSize`、几何、底色。
- 五个旧 key 可解析；未知 id 按"无"处理。

集成：`make integration` 不变（CLI 行为不变）。

目测（按 AGENTS.md 要求附前后对比图）：5 个预设 × JPEG / RAW × 420px / 1800px / 全尺寸，新旧导出并排，重点看颗粒、VV 的清晰度、带 EV 预设的高光。需要私有 RAW 时设 `XPIX_RAW_DIR`；没跑的要在 PR 里写明。

## 11. 实施顺序

| 步 | 内容 | 可独立合并 |
|---|---|---|
| 1 | `FilmSimulation` 拆 `pointwise` / `spatial`，CLI 回归测试 | ✔ |
| 2 | `ColorGrade` 补 `CodingKeys`；加 `look` / `lookAmount`；`FilmLook` 烘焙与缓存；测试 | ✔ |
| 3 | `EditPreset` / `EditPresetStore`、组定义、套用语义；5 个内置预设的数值（颗粒、VV 清晰度先占位） | ✔ |
| 4 | 编辑抽屉：预设分区、并发缩略图、存储/更新/删除 | — |
| 5 | 导出抽屉：改走 `ColorGrade`、预览带未调色源图、未知预设降级 | — |
| 6 | 颗粒与 VV 清晰度目测标定，定稿数值；更新 `README.md`、`Native/README.md`、`ROADMAP.md` §4.4 | — |

## 12. 待定问题

1. **负 `clarity` 是保持空操作还是兑现原意？** 默认保持（写 0），需要看图决定。
2. **导出抽屉选了预设、照片也有自己的编辑时**，预设覆盖其同名组——这是否符合预期，还是应该提供"仅对未编辑的照片套用"？
3. **白平衡组默认不勾选**，但内置胶片预设包含白平衡。用户基于内置预设"存储为新预设"时，白平衡组是否默认跟随来源预设勾选？
4. `ev` 放在底色里（§5.3）使这几个预设的 EV 不可单独调。若目测发现把 EV 挪进曝光滑块的差异可以接受，可以改为写滑块，换取可调。
