# 任务书：用 Rust 重写 xpix（跨平台路线）

> **接手方须知**：先完整阅读 `docs/PROJECT-STATUS.md`，那是现状与功能基线的唯一事实来源。本文只讲「用 Rust 怎么做」。
> 本路线与 `docs/HANDOFF-SWIFT.md` 是**互斥的两个候选方案**，不要试图合并。

---

## 1. 为什么是 Rust

现状的 Go 实现有两个天花板，而且互相锁死：

- **Go 没有纯 Go 的 RAW 解码器。** 要支持 RAW 就必须 cgo 链 LibRaw，而 cgo 恰好废掉 Go 在本项目里唯一的优势（纯静态单二进制 + 一键交叉编译）。付出了 C 依赖的代价，却拿不到生态回报。
- **Go 没有高位深图像处理生态。** `imaging` 只有 8-bit `NRGBA`，接入 RAW 后 14-bit 数据在第一个 pass 就被砍掉，胶片模拟的每一步都在错误的数学空间里做。

Rust 两头都有现成答案：`rawler` 是**纯 Rust** RAW 解码器（含 X-Trans / CR3），`image` + `fast_image_resize` 原生支持 f32，`rayon` 给逐像素循环免费并行。

**选择 Rust 的条件**：希望跨平台分发（macOS / Linux / Windows）、希望完全掌控成像算法。如果只在 macOS 自用，请改看 Swift 路线。

---

## 2. 目标与非目标

### 目标
1. Rust 重写，功能与 `PROJECT-STATUS.md` §4 的 CLI 清单**逐条对齐**。
2. 支持 RAW 输入（**富士 `.RAF` X-Trans 为第一优先级**），RAW → 处理 → 导出 JPG。
3. 建立 **scene-referred 线性 f32 RGB** 工作空间的统一管线。
4. 保留并升级 §6 的 5 个胶片模拟预设。
5. 单静态二进制，可交叉编译到 macOS / Linux / Windows。

### 非目标
见 `PROJECT-STATUS.md` §8「明确的非目标」。另外补充：
- ✗ 不要引入 GPU（wgpu / CUDA）。CPU + rayon 对 40MP 完全够用，GPU 会毁掉单二进制分发。
- ✗ 不要一上来就做 GUI 或 web 预览。

---

## 3. 技术栈（已调研，版本为 2026-09 现状）

| 用途 | crate | 版本 | 许可证 | 备注 |
|---|---|---|---|---|
| CLI | `clap`（derive） | 4.x | MIT/Apache-2.0 | 对标 cobra |
| RAW 解码 | `rawler` | 0.8.0 | **LGPL-2.1** | 纯 Rust，300+ 机型，含 CR3 / X-Trans / JXL-DNG。API 未稳定，不遵循 SemVer，**锁死版本** |
| RAW 解码（备选） | `rawloader` | 0.37.2 | LGPL-2.1 | 更轻，仅 Bayer，**不支持 CR3**。富士 X-Trans 需确认 |
| 去马赛克 | `demosaic` | 最新 | 见仓库 | 声称支持 X-Trans 6×6。**质量待验证，见 §7 风险** |
| 图像 IO | `image` | 0.25.10 | MIT/Apache-2.0 | `Rgb32F` / `DynamicImage::ImageRgb32F` |
| 缩放 | `fast_image_resize` | 6.1.0 | MIT/Apache-2.0 | SIMD + rayon，支持 F32x3/F32x4 |
| 并行 | `rayon` | 1.x | MIT/Apache-2.0 | |
| 色彩科学 | `palette` | 0.7+ | MIT/Apache-2.0 | 色彩空间转换、色度适应 |
| ICC（可选） | `lcms2` | 6.2.0 | MIT | 绑定 C 库，非必须，能不用就不用 |
| 文字绘制 | `cosmic-text` + `tiny-skia` | 0.19 / 0.12 | MIT/Apache-2.0 | 对标 gg；`cosmic-text` 负责 shaping（中文/Emoji），`tiny-skia` 负责栅格化 |
| EXIF 读取 | `kamadak-exif` | 0.6.1 | BSD-2 | 纯 Rust |
| 配置 | `serde` + `toml` | — | MIT/Apache-2.0 | 保持 TOML 格式不变 |
| 模板 | `minijinja` | 2.x | Apache-2.0 | 见 §5 的语法兼容决策 |
| 错误处理 | `anyhow` + `thiserror` | — | MIT/Apache-2.0 | |

### ⚠️ 许可证决策（必须先向作者确认）
`rawler` 是 **LGPL-2.1**，而 xpix README 声明 MIT（仓库内无 LICENSE 文件）。
- 若 xpix 保持开源发布源码 → 静态链 LGPL 可行，但必须在 README/LICENSE 中声明，并满足 LGPL 的「可重新链接」要求。
- 若作者将来想闭源分发 → 改用 **LibRaw 的 CDDL-1.0 分支**（LibRaw 是 `LGPL-2.1 OR CDDL-1.0` 双许可，CDDL 允许静态链进闭源），代价是重新引入 C 依赖。
- **绝对避开**：`imagepipe`（LGPL-3.0）、`zenraw`（AGPL-3.0）。AGPL 对任何形态的分发都过于激进。

---

## 4. 架构设计

### 4.1 核心原则
**一张图在内存中只有一种表示：scene-referred 线性 f32 RGB（planar 或 interleaved 三通道）。**
解码后立刻进入这个空间，所有算子在此空间内操作，只在最后编码 JPEG 时才做 OETF（sRGB 传递函数）+ 量化到 8-bit。

### 4.2 建议的 crate 分层

```
xpix/
├── crates/
│   ├── xpix-core/        # 无 IO 的纯算子库：Image<f32> + ops
│   ├── xpix-decode/      # RAW / JPEG / PNG → Image<f32>；EXIF 提取
│   ├── xpix-encode/      # Image<f32> → JPEG / PNG / TIFF16
│   └── xpix-cli/         # clap 命令定义，对标现有 cmd/
└── Cargo.toml            # workspace
```

拆 crate 的理由：`xpix-core` 不依赖 `rawler`，因此**不被 LGPL 传染**，将来若要换解码后端只动 `xpix-decode`。

### 4.3 统一管线

```rust
// 取代现有「每个 processor 自己 open/save」的模式
pub struct Pipeline {
    ops: Vec<Box<dyn Op>>,
}

pub trait Op {
    fn name(&self) -> &str;
    fn apply(&self, img: &mut ImageF32, ctx: &Ctx) -> Result<()>;
}
```

关键要求：
- **逐像素算子必须融合**。现在 `ApplyLUT` 的第 1/2/3/4/5/9/10/11 步全是 per-pixel 无邻域依赖的，应合成**一趟 `rayon` 并行的行循环 + 单次写入**，而不是 10 次全图分配。只有 sharpen / blur / clarity / grain 这类有邻域或需要随机场的才单独成 pass。
- 目标：40MP RAF 全链路（解码 + 去马赛克 + 胶片模拟 + 缩放 + 水印 + JPEG 编码）在 M 系列 Mac 上 **< 3 秒**。

### 4.4 RAW 解码链

```
.RAF 文件
  → rawler::decode()            → CFA 原始数据 + 黑白电平 + 相机白平衡 + camera→XYZ 色彩矩阵
  → 归一化 (v - black) / (white - black)
  → 去马赛克 (X-Trans / Bayer)  → 线性 RGB（相机原生色彩空间）
  → 应用白平衡系数
  → camera → XYZ → 线性 sRGB / 线性 Rec.2020 矩阵变换
  → ImageF32（工作空间）
```

**不要用任何解码器自带的「develop / 一键出图」接口**（rawler 的便捷方法、zenraw 的 Develop 模式等）——那会替你做 gamma 和色调映射，正是我们要自己掌控的部分。始终取 **linear / scene-referred** 输出。

---

## 5. 移植对照表

| Go 现状 | Rust 做法 |
|---|---|
| `imaging.Open` | `xpix-decode::open()` 按扩展名分派：RAW → rawler；JPEG/PNG → `image` |
| `imaging.Save` | `xpix-encode::save()`，**必须接上目前被忽略的 `config.output.quality`** |
| `imaging.Resize(Lanczos)` / `Fit` | `fast_image_resize` Lanczos3，在**线性空间**下缩放（比现在正确） |
| `imaging.Crop` | 直接切片 |
| `imaging.AdjustBrightness/Contrast/Saturation/Gamma` | 自己实现，线性空间版本 |
| `imaging.Sharpen` / `Blur` | 自己实现 USM / 高斯（分离卷积 + rayon） |
| `applyTemperature`（Tanner Helland 乘性系数） | **重写**：用 Bradford 色度适应做正确的白点变换，不要沿用乘性近似 |
| `applyDynamicRange` / `applyToneCurve`（硬编码拐点 200/180/80） | **重写**：线性空间下的平滑 highlight rolloff（如 Reinhard / filmic shoulder），无断层 |
| `applyNoiseReduction`（高斯模糊冒充） | 要么实现真降噪（bilateral / NLM / 小波），要么**诚实地改名为 softening** |
| `applyGrain`（`(x+y)%10` 斜纹） | **重写**：用带种子的 PRNG 生成高斯噪声场，`GrainSize` 控制噪声场的空间频率（先在低分辨率生成再上采样），强度随亮度调制（暗部颗粒更明显） |
| `applyColorChrome` / `Blue` | 保留思路，改到线性空间 + 平滑权重曲线，去掉 `gray>50 && gray<200` 的硬阈值 |
| `gg.DrawStringAnchored` | `cosmic-text` 做 shaping（中文 + Emoji 必须验证）→ `tiny-skia` 绘制 |
| `goexif` | `kamadak-exif`；注意**从 RAF 读 EXIF**与从 JPEG 读路径不同，rawler 本身也返回元数据，优先用它 |
| `text/template` `{{.Make}}` | 见下 |

### 模板语法兼容决策（需作者拍板，但先给默认方案）
Go 的 `{{.Make}}` 与 `minijinja` 的 `{{ make }}` 不兼容。**默认方案：写一个 ~150 行的极简模板器**，保留 `{{.Var}}` 与 `{{func arg}}` 语法，把现有 15 个变量 + 15 个函数照搬。理由：作者的水印命令行可能已写在脚本/别名里，破坏语法是用户可见的 regression，而模板需求本身极简单，不值得引入 minijinja 再做语法迁移。
`nextId` / `currentId` 的持久化**顺便修掉 TODO**：迁到 `$XDG_DATA_HOME/xpix/id.json`，回退 `~/.local/share/xpix/id.json`，并保留从旧路径 `~/.config/xpix/id.json` 迁移的逻辑。

---

## 6. 里程碑与验收

### M0 — 风险验证 spike（**先做，不通过不准进 M1**）
不写产品代码，只写一次性验证程序：
1. `rawler` 能否解码作者的 `.RAF`，拿到 CFA + 白平衡 + 色彩矩阵。
2. 用 `demosaic` crate 跑 X-Trans 去马赛克，与 LibRaw 的 `xtrans_interpolate`（Markesteijn 3-pass，用 `brew install libraw` 后的 `dcraw_emu -q 3` 产出）**同图对比**。
3. 100% 放大截图对比：伪色、迷宫纹（maze artifact）、细节保留。

**验收**：产出一份对比报告 + 样张。若 `demosaic` 质量明显劣于 Markesteijn，走 §7 的退路，**并在进入 M1 前告知作者**。

### M1 — 管线骨架
`ImageF32` 类型、`Op` trait、rayon 行并行、JPEG/PNG 解码编码、`xpix adjust --brightness/--contrast/--saturation/--exposure/--gamma` 五个基础算子。

**验收**：`xpix adjust in.jpg -b 20 -o out.jpg` 与 Go 版输出做直方图对比，差异可解释（线性空间导致的差异是预期的，要能说清为什么）。

### M2 — RAW 接入
RAF 解码 → 去马赛克 → 白平衡 → 色彩矩阵 → 工作空间。新增 `--raw-*` 相关参数（曝光、高光恢复模式、去马赛克质量）。

**验收**：`xpix adjust photo.RAF -o out.jpg` 出图，与相机直出 JPEG 并排对比，白平衡与整体曝光在肉眼可接受范围内。

### M3 — 胶片模拟重建
5 个预设 + 重写的算子（tone curve / grain / color chrome / temperature）。

**验收**：这是**主观验收**，必须由作者逐张看图拍板。见 §8 的重要提醒。

### M4 — 功能补齐 + 工程化
crop / resize / watermark / info / lut / config 全部对齐；`config.output.quality` 接上；测试 + CI + 交叉编译。

**验收**：`PROJECT-STATUS.md` §4 的每一条 flag 都有对应行为；`PROJECT-STATUS.md` §7 的 P2 清单逐条关闭或明确记录为「有意保留」。

---

## 7. 风险与退路

| 风险 | 等级 | 退路 |
|---|---|---|
| **纯 Rust 的 X-Trans 去马赛克质量不达标** | **P0** | 在 `xpix-decode` 中 FFI 调 LibRaw（`libraw-sys` 或自写 bindgen），只用它的 `xtrans_interpolate`。其余管线仍是纯 Rust。代价：重新引入 C 依赖与交叉编译复杂度，但比出图有伪色强 |
| `rawler` API 不稳定（不遵循 SemVer） | P1 | `Cargo.lock` 锁死 + 在 `xpix-decode` 内用自己的 trait 包一层，升级时只改适配层 |
| LGPL 与 MIT 的许可证冲突 | P1 | 见 §3；先找作者确认分发意图 |
| `cosmic-text` 的 Emoji 彩色字形渲染 | P2 | 若彩色 Emoji 有问题，退回只保证 Unicode 文本；Emoji 支持降级为已知限制并记录 |
| 重写算子导致观感偏离作者预期 | **P1** | 见 §8 |

---

## 8. ★ 给接手 Agent 的重要提醒

1. **不要机械照搬 LUT 的数值。** `PROJECT-STATUS.md` §6 的那张参数表，是作者对着**8-bit sRGB 编码值上的一堆近似算子**调出来的。换到线性 f32 + RAW 输入后，同样的数字会产生完全不同（大概率更糟）的结果。正确做法是：把参数表当作**意图说明**（"NN 要暖一点、高光要压、颗粒要粗"），重新标定数值，然后让作者看图定稿。**在 M3 开始前就把这点讲清楚，不要等做完被质疑。**

2. **建立视觉回归基线。** 动手前，先用**现有 Go 二进制**对作者提供的样张跑一遍全部 5 个预设 + 各命令，把输出存为 golden 图。之后每次改动都生成对比图。没有基线的重写等于盲飞。

3. **测试素材不在仓库里。** `.gitignore` 忽略了 `test_images/` 和所有 jpg/png。开工第一件事是向作者索取：至少 5 张 `.RAF` 原始文件（覆盖高对比、逆光、肤色、夜景、绿植）+ 对应的相机直出 JPEG（作为胶片模拟的参照真值）。

4. **富士的 X-Trans 和相机直出 JPEG 是本项目的北极星。** 作者要的不是"某种好看的调色"，是"接近富士机内胶片模拟"。任何算子设计有疑问时，拿相机直出 JPEG 做参照。

5. **先不要动 CLI 的用户可见契约。** flag 名、简写、默认值、输出文件后缀规则、模板语法，全部保持不变。重构的价值在内部，用户不应该感知到除画质外的变化。

---

## 9. 交付物

- [ ] M0 的 X-Trans 去马赛克对比报告（含样张）
- [ ] Rust workspace 源码，`cargo build --release` 可用
- [ ] 全部命令与现有 CLI 契约对齐，`--help` 中文文案沿用
- [ ] 单元测试（算子数学正确性）+ 集成测试（CLI 端到端）
- [ ] 视觉回归对比页（Go 旧版 vs Rust 新版 vs 相机直出）
- [ ] 更新后的 README（修掉 §7 中 README 与代码不同步的问题）
- [ ] LICENSE 文件，明确 xpix 自身许可证与 `rawler` LGPL 的关系
- [ ] CI：macOS / Linux / Windows 三平台构建 + 测试
