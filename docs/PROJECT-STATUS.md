# xpix 项目现状（重构基线）

> 本文是 `HANDOFF-RUST.md` 与 `HANDOFF-SWIFT.md` 的共享背景资料。
> 快照时间：2026-09-20，对应 commit `20188fa`（main 分支，工作区干净）。

---

## 1. 项目定位

xpix 是一个面向摄影爱好者的**图像后期处理命令行工具**。作者是富士 X 系列用户，项目的核心价值是**用命令行复刻富士机内胶片模拟（Film Simulation）的观感**，并批量加带 EXIF 信息的水印。

当前形态：Go CLI，处理 JPEG/PNG 输入，输出 JPEG/PNG。

**重构要达成的新能力：支持直接读取相机 RAW 文件（重点是富士 `.RAF`），经处理后导出 JPG。**
不需要写回 RAW，不需要非破坏式 sidecar，不需要 GUI。

---

## 2. 当前技术栈

| 项 | 内容 |
|---|---|
| 语言 | Go 1.21（本机 toolchain go1.27.1 darwin/arm64） |
| CLI 框架 | `spf13/cobra` v1.8.0 |
| 图像处理 | `disintegration/imaging` v1.6.2 |
| 文字绘制 | `fogleman/gg` v1.3.0（内部用 freetype） |
| EXIF | `rwcarlsen/goexif` |
| 配置 | `BurntSushi/toml` v1.3.2 |
| 构建 | Makefile（`build` / `build-all` 交叉编译 linux-amd64 / darwin-amd64 / darwin-arm64 / windows-amd64） |
| 声明 License | README 写 MIT（仓库内无 LICENSE 文件） |
| 代码量 | 2284 行 Go（含注释与帮助文本） |

**目前无任何测试文件，无 CI。**

---

## 3. 代码结构

```
xpix/
├── main.go                     8 行   仅调用 cmd.Execute()
├── cmd/                              CLI 层（cobra），只做参数绑定
│   ├── root.go                41 行  根命令 + 全局 -c/--config
│   ├── adjust.go              86 行  调色命令 + addSuffix() 输出名工具函数
│   ├── crop.go                50 行
│   ├── resize.go              44 行
│   ├── watermark.go          100 行  大部分是 template 变量的帮助文本
│   ├── info.go                22 行
│   ├── lut.go                 31 行  列出预设
│   └── config.go              68 行  config init / path / show
└── internal/
    ├── config/config.go      142 行  TOML 加载，全局单例
    └── processor/                    实际图像处理
        ├── adjust.go         259 行  调色 + 色温 + 去雾
        ├── lut.go            574 行  ★ 胶片模拟核心资产
        ├── watermark.go      604 行  水印 + EXIF 提取 + 模板引擎 + 自增 ID
        ├── info.go           167 行  EXIF 打印
        ├── crop.go            38 行
        └── resize.go          50 行
```

**分层约定**：`cmd/*` 只负责 flag → Options struct，随后调用 `processor.Xxx(inputPath, outputPath, opts)`。
每个 processor 入口函数自己 `imaging.Open` → 处理 → `imaging.Save`，**没有统一的管线抽象**——这是重构要解决的首要结构问题。

---

## 4. 功能清单（需 1:1 保留）

### 全局
- `-c, --config <path>`：配置文件路径，默认 `$XDG_CONFIG_HOME/xpix/config.toml`，回退 `~/.config/xpix/config.toml`
- `--version`：当前为 `0.1.0`
- 输出路径未指定时，自动在文件名后加后缀：`_adjusted` / `_cropped` / `_resized` / `_watermarked`

### `xpix adjust [image]`
| flag | 简写 | 默认 | 范围 |
|---|---|---|---|
| `--brightness` | `-b` | 0 | -100..100 |
| `--contrast` | `-t` | 0 | -100..100 |
| `--saturation` | `-s` | 0 | -100..100 |
| `--exposure` | `-e` | 0 | -100..100 |
| `--sharpen` | | 0 | 0..100 |
| `--gamma` | | 1.0 | 0.1..3.0 |
| `--temperature` | | 6500 | 2000..10000 K |
| `--dehaze` | | 0 | 0..100 |
| `--lut` | | "" | 预设名 |
| `--output` | `-o` | "" | |

行为：**指定 `--lut` 时短路**，只走 `ApplyLUT()` 并直接返回，其余 flag 全部忽略。
否则顺序为：dehaze → temperature → exposure → brightness → contrast → saturation → gamma → sharpen。

### `xpix resize [image]`
`-w/--width`、`-h/--height`、`-k/--keep-ratio`（默认 true）、`-o`。
keep-ratio 且只给一边 → `imaging.Resize(Lanczos)`；两边都给 → `imaging.Fit`；keep-ratio=false → 强制拉伸。

### `xpix crop [image]`
`-x`、`-y`、`-w/--width`（必填）、`-h/--height`（必填）、`-o`。

### `xpix watermark [image]`
`-t/--text`、`--image`、`-p/--position`（默认 `bottom-center`）、`--opacity`（默认 0.5）、`-o`。
- 文字水印：字号 = 图宽 × `config.watermark.font_size`；`DrawStringAnchored(text, x, y, 0.5, 0.5)` 居中锚定；颜色取 config 的 hex + opacity。
- 位置枚举：`top-left` / `top-center` / `top-right` / `bottom-left` / `bottom-center` / `bottom-right` / `center`，文字水印用 `config.watermark.margin`，图片水印硬编码 margin=20。
- 图片水印：宽度超过原图 1/5 时按 Lanczos 缩放，逐像素乘 alpha，`imaging.Overlay` 合成。
- **字体路径硬编码**：`~/Library/Fonts/CaskaydiaMonoNerdFont-Regular.ttf`，加载失败则原图返回并打印警告。

#### 文字水印模板引擎（Go `text/template` 语法）
文本含 `{{` 时先提取 EXIF 再渲染。可用变量：
`.Make` `.Model` `.LensModel` `.DateTime` `.DateTimeRaw` `.ISO` `.FNumber` `.ExposureTime` `.FocalLength` `.ExposureBias` `.Width` `.Height` `.Orientation` `.Latitude` `.Longitude` `.Software` `.FileName`

自定义函数：
`formatDateTime(t, layout)` `now` `random(max)` `randomInt(min,max)` `nextId` `currentId`
`upper` `lower` `trim` `trimPrefix` `trimSuffix` `replace` `contains` `hasPrefix` `hasSuffix`

`nextId` / `currentId` 由 `idManager` 提供，持久化在 `~/.config/xpix/id.json`（`{"id": N}`，兼容纯数字旧格式），带 mutex，保存失败会回滚自增。
> 代码内已有 TODO：该状态应迁到 `XDG_DATA_HOME` / `~/.local/share/xpix/`，而非配置目录。

### `xpix info [image]`
打印文件信息（名/大小/mtime）+ EXIF（品牌、型号、镜头、拍摄时间带中文星期、ISO、光圈、快门、焦距、曝光补偿、尺寸、方向）+ GPS + 编辑软件。

### `xpix lut`
遍历 `PresetLUTs` map 打印（**顺序随机，未排序**）。

### `xpix config init | path | show`
写入/显示配置。

---

## 5. 配置文件（TOML）

```toml
[watermark]
font_size = 0.033   # 相对图宽的比例；代码内默认值是 0.01，与 config.example.toml 不一致
position  = "bottom-center"
opacity   = 0.7
color     = "#FFFFFF"
margin    = 200     # config.example.toml 写 20，README 写 200，代码默认 160 —— 三处不一致

[output]
quality = 95        # ★ 已定义但代码中从未被使用，imaging.Save 用的是默认质量
format  = "auto"    # ★ 同样从未被使用
```

---

## 6. ★ 核心资产：胶片模拟预设

`internal/processor/lut.go` 的 `PresetLUTs`。这是整个项目里**唯一不可机械替换的部分**——参数是作者按富士机内配方手工调出来的。

| key | 名称 | DR | 色温K | WB-R | WB-B | 高光 | 阴影 | Color | Sat | 锐度 | 清晰度 | 降噪 | 颗粒 | ColorChrome | CC-Blue | 曝光补偿 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `NN`  | Nostalgic Neg 怀旧负片 | DR400 | 5800 | -3 | -3 | +1.5 | +1.0 | 3.0 | 0 | -2.0 | -2.0 | -4.0 | Weak/Large | Weak | Weak | 0.0 |
| `NEG` | Reala Ace 富士负片 | DR400 | 5000 | 0 | -2 | -1.0 | -0.5 | 2.0 | 0 | -1.0 | -2.0 | -4.0 | Weak/Small | Strong | Off | +0.3 |
| `NCG` | NC Green 胶片绿 | DR200 | 4900 | -5 | -3 | -1.0 | 0 | 1.0 | 0 | -1.0 | -2.0 | -4.0 | Strong/Small | Strong | Off | +0.3 |
| `VV`  | Velvia 高饱和 | DR200 | 5500 | 0 | 0 | -0.5 | -0.5 | 4.0 | 20.0 | +2.0 | +1.0 | 0.0 | Off/Small | Strong | Off | 0.0 |
| `VV2` | Velvia 富士 | DR400 | 6100 | 0 | +2 | -2 | -2 | 4.0 | 20.0 | -2.0 | 0.0 | +4.0 | Weak/Small | Off | Strong | +0.5 |

枚举：`DR100|DR200|DR400`、`Off|Weak|Strong`、`Small|Large`。

### `ApplyLUT()` 当前执行顺序（10 个串行 pass）
1. `applyDynamicRange` — 高光压缩：>200 的值按 `200+(v-200)/(dr/100)` 压
2. `applyTemperature`（T≠0 且 ≠5500）— Tanner Helland 黑体近似，RGB 各乘系数
3. `applyWBShift` — R 乘 `1+shift*0.02`，B 同理
4. `applyToneCurve` — 高光拐点 180、阴影拐点 80，线性补偿
5. `imaging.AdjustSaturation(Color*10)` → `AdjustSaturation(Saturation)`
6. `applyClarity` — >0 走 `Sharpen(clarity*0.3)`，<0 走 Blur
7. `Sharpness` — >0 `Sharpen(s*0.5)`，<0 `Blur`
8. `applyNoiseReduction`（仅当 NR<0）— **用高斯模糊冒充降噪**
9. `applyGrain` — **伪颗粒：`noise = ((x+y)%10 - 5) * amount * 0.1`，是规则斜条纹，不是随机噪声**
10. `applyColorChrome` / `applyColorChromeBlue` — 中间调(50~200)饱和度提升 / B>100 时蓝通道乘系数
11. `ExposureComp` — `AdjustBrightness(ev*50)`

---

## 7. 已知问题与技术债（重构必须解决的）

### P0 — 架构性
1. **全程 8-bit**。`imaging` 内部一律转 `*image.NRGBA`（8bit）。`ApplyLUT` 串了 10 个 pass，**每个 pass 都量化一次并重新分配一整张全尺寸图**。40MP 图 = 10 次 160MB 分配 + 10 次舍入。接入 RAW 后 14-bit 数据在第一个 pass 就被砍成 8bit，**RAW 等于白接**。
2. **无线性工作空间**。所有运算直接作用在 sRGB 编码值上，色温、饱和度、模糊在数学上都是错的（正确做法应在线性光下做）。
3. **无管线抽象**。6 个 processor 各自 open/save，无法组合，不能 `adjust → watermark` 一次完成，每加一步就多一次 JPEG 解码编码。
4. **单线程逐像素 `img.At()/dst.Set()`**，接口调用开销大，无并行。

### P1 — 算法保真度
5. `applyGrain` 是 `(x+y)%10` 的**确定性斜纹**，不是胶片颗粒。
6. `applyNoiseReduction` 是高斯模糊，不是降噪。
7. `applyDynamicRange` / `applyToneCurve` 用硬编码拐点（200 / 180 / 80）做折线，8-bit 下会出断层。
8. `applyTemperature` 用黑体辐射色作为**乘性系数**，没有做白点归一化 —— 调色温会连带改变整体亮度。

### P2 — 工程
9. `disintegration/imaging` 最后 release 是 v1.6.2（2019），已无人维护，存在未修复 advisory **GHSA-q7pp-wcgr-pffx**。
10. `config.output.quality` / `format` 定义了但从未使用。
11. `margin` 默认值在代码（160）、`config.example.toml`（20）、README（200）三处不一致。
12. README 文档与代码不同步：README 示例用 `--lut FL` / `PROVIA` / `VELVIA`，但 `PresetLUTs` 里实际只有 `NN` `NEG` `NCG` `VV` `VV2`。
13. `xpix lut` 输出顺序随机（map 遍历未排序）。
14. 字体路径硬编码为 macOS 路径，且是特定字体名，跨平台直接失效。
15. 自增 ID 存在配置目录（代码内已标 TODO）。
16. **零测试、零 CI**。
17. `.gitignore` 忽略 `test_images/` 和 `*.jpg` / `*.png`，**仓库内没有任何测试素材**，接手方需要作者单独提供。

---

## 8. 重构目标

1. **支持 RAW 输入**（优先级：Fujifilm `.RAF` X-Trans ≫ 其他），RAW → 处理 → 导出 JPG。
2. **建立高位深线性管线**（f32 线性光），让胶片模拟的每一步在正确的数学空间里进行，消除 8-bit 断层。
3. **保留全部现有 CLI 行为**（命令、flag、输出命名规则、模板语法尽量兼容）。
4. **保留并升级 5 个胶片模拟预设**的观感。
5. 补上测试与视觉回归基线。

### 明确的非目标
- ✗ 写回 RAW / 生成 DNG
- ✗ 非破坏式 sidecar 工作流
- ✗ GUI / TUI
- ✗ 局部调整（蒙版、画笔）
- ✗ 批处理调度、watch 目录（可作为后续）

---

## 9. 环境信息

- macOS（Darwin 27.0.0），Apple Silicon（arm64）
- Go 1.27.1 已装；**libraw / dcraw / exiftool 均未安装**（`brew info libraw` → 0.22.2 可用）
- 素材：作者本地有富士 X 系列 JPEG（`test_images/X1..X6.JPG`，18-20MB/张），**RAF 样张需另行索取**
