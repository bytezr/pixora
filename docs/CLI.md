# xpix 命令行参考

[返回 Pixora 首页](../README.md) · [配置示例](../config.example.toml)

`xpix` 是独立的 macOS 12+ 图片处理工具，可从 RAW、JPEG 或 PNG 生成 JPEG、PNG、WebP 或 TIFF，支持胶片模拟、裁剪、缩放和 EXIF 模板水印。所有示例都在仓库根目录执行。

## 构建与运行

需要 Swift 5.9+ 和包含 macOS SDK 的 Xcode 或 Command Line Tools。首次构建联网下载 ArgumentParser、TOMLKit 和 libwebp-Xcode，解析版本见 [Package.resolved](../Package.resolved)。

```sh
swift build -c release
.build/release/xpix --help
.build/release/xpix adjust photo.RW2 -o photo.jpg
.build/release/xpix adjust photo.jpg -b 20 -t 10 -s 5
.build/release/xpix adjust photo.jpg --lut NN
.build/release/xpix process photo.RW2 --lut NEG -w 1800 \
  --text '{{.Make}} {{.Model}} | ISO {{.ISO}}' -o result.jpg
```

`--lut` 优先于其他调色参数。使用胶片配方时，亮度、对比度、饱和度、曝光与色温等参数不叠加，RAW 曝光和白平衡也采用配方。如果需要在配方之前调整曝光，可使用 `XpixCore` 组合自定义操作。

批量调整可以复用同一个 `CIContext`。

```sh
.build/release/xpix adjust *.RW2 --temperature 5200
```

多个输入不能共享 `-o`。单文件默认输出 `_adjusted`、`_cropped`、`_resized`、`_watermarked` 后缀。RAW 默认转为 `.jpg`。不允许用输出路径覆盖原始输入。

## RAW 兼容性

CLI 使用 `CIRAWFilter` 解码 RAW。相机和拍摄模式的支持范围取决于 macOS 版本。无法解码时会报错。

下列结论来自此前的本地样张测试。

- Panasonic DC-LX100M2 `.RW2` 的解码和方向处理正常，支持完整处理链。
- Sony ILCE-7M4 3504×2336 `.ARW` 可处理，但 Apple 解码会产生右边/底边异常。CPU/GPU、不同解码版本均复现。工具对此类尺寸给出提示，**没有自动裁边**。本样张画质验收未通过。
- Fujifilm RAF 尚未验证。

详见 [RAW 实测报告](SWIFT-RAW-VALIDATION.md)。现无与两份 RAW 同拍的独立机内 JPEG，不能宣称色彩与直出匹配。五个预设均为初版重新标定，仍需主观确认。

## 命令

所有命令都支持 `-c/--config`。生成图片的命令可用 `-o/--output` 指定输出路径。查看帮助用 `--help`，裁剪和缩放的 `-h` 表示高度。

| 命令 | 参数与行为 |
| --- | --- |
| `adjust image...` | 一次调整一张或多张图片，支持下表的调色参数。 |
| `crop image` | `-x/--x` 和 `-y/--y` 默认 0，`-w/--width` 和 `-h/--height` 必填。 |
| `resize image` | 指定 `-w/--width` 或 `-h/--height`。`-k/--keep-ratio` 默认开启，用 `--keep-ratio=false` 关闭。 |
| `watermark image` | 用 `-t/--text` 或 `--image` 添加水印。`-p/--position` 默认为 `bottom-center`，`--opacity` 默认为 0.5。 |
| `info image` | 显示文件信息、EXIF、GPS 和软件信息。 |
| `lut` | 列出 NN、NEG、NCG、VV 和 VV2 胶片预设。 |
| `config init/path/show` | 创建、定位或显示 TOML 配置。`init` 拒绝覆盖已有文件。 |
| `process image` | 一次解码和编码，依次调色、裁剪、缩放、添加水印。除调色参数外还支持 `--crop x,y,width,height`、`-w/-h`、`--text`、`--watermark-image`、`--position` 和 `--opacity`。默认后缀为 `_processed`。 |

### 调色参数

| 参数 | 取值 |
| --- | --- |
| `-b/--brightness`、`-t/--contrast`、`-s/--saturation`、`-e/--exposure` | -100…100 |
| `--sharpen`、`--dehaze` | 0…100 |
| `--gamma` | 0.1…3 |
| `--temperature` | 2000…10000 K |
| `--lut`、`--cube` | 内置胶片预设名或外部 3D LUT 文件路径 |

仅 RAW 输入支持 `--ev`（-10…10）、`--tint`（-150…150）、`--luminance-noise-reduction` / `--color-noise-reduction` / `--raw-sharpness` / `--raw-contrast`（0…1）、`--detail`（0…3）。不支持某选项的 RAW 会报错，JPEG/PNG 不接受这些选项。

普通 `--exposure` 保留 -100…100 的 CLI 范围，原生实现映射为 -4…4 EV。`--ev` 在无预设时额外叠加。RAW 未显式指定 `--temperature` 时保留相机白平衡。JPEG/PNG 默认 6500K 中性。默认亮度/对比/饱和/锐化/去雾为 0，gamma 为 1。

### 裁剪、缩放与水印

裁剪坐标从**左上角**计算，越界部分取交集，空区域报错。保持比例且同时指定宽高时，图片缩放到框内，小图保持原尺寸。只给一边则按比例缩放。关闭保持比例且宽高均给定时拉伸。

水印可放在 `top-left`、`top-center`、`top-right`、`bottom-left`、`bottom-center`、`bottom-right` 或 `center`。文字和图片水印均按 `margin` 整块向内缩进，居中的轴保持居中。图片水印最大宽度为原图的 1/5。`--opacity 0` 表示完全透明。

`offset_x` / `offset_y` 是在命名位置基础上的偏移，单位是画面宽高的比例，**向右、向下为正**（Pixora 的导出界面就是靠拖动水印写这两个值的）。超出画面会被夹回边界。`plate` 打开时在文字后面画一块圆角底板，`plate_padding` 相对字号，`plate_radius` 相对底板短边（1 即胶囊）。

## 配置

默认 `$XDG_CONFIG_HOME/xpix/config.toml`，未设置时 `~/.config/xpix/config.toml`。不自动改写既有文件。以下为默认配置。

```toml
[watermark]
font_size = 0.01
position = "bottom-center"
opacity = 0.7
color = "#FFFFFF"
margin = 160
font_name = "Helvetica"
offset_x = 0.0
offset_y = 0.0
plate = false
plate_color = "#000000"
plate_opacity = 0.35
plate_padding = 0.6
plate_radius = 1.0

[output]
quality = 95
format = "auto"
bit_depth = 8
color_space = "srgb"
```

字体使用 Core Text 系统字体和字体回退，支持中文与 Emoji。`watermark` 和 `process` 命令的 `--position` 与 `--opacity` 分别默认使用 `bottom-center` 和 `0.5`，这两个默认值优先于 TOML 配置。字号、颜色、边距、字体名从配置读取。

### 输出格式和色彩

| 配置项 | 可用值与行为 |
| --- | --- |
| `format` | `auto`、`jpg` / `jpeg`、`png`、`webp`、`tif` / `tiff`。指定格式后，`-o` 扩展名须与格式一致。 |
| `quality` | 1–100，影响 JPEG 和 WebP 编码质量。 |
| `bit_depth` | 默认 8。16 位输出只支持 PNG 和 TIFF。选择 `auto` 时也需要对应的输出扩展名。 |
| `color_space` | `srgb`、`display-p3` 或 `adobe-rgb`（Adobe RGB 1998）。 |

例如将上述 `[output]` 中的 `format` 改为 `"tiff"`、`bit_depth` 改为 `16`、`color_space` 改为 `"adobe-rgb"`，保存为 `print.toml` 后执行以下命令。

```sh
.build/release/xpix process photo.jpg -c print.toml -o print.tiff
```

处理阶段保留浮点数据。导出时按目标色彩空间编码，保留可移植的 EXIF、TIFF、GPS 和 IPTC 信息，更新尺寸与方向，移除失效的 MakerNote 偏移和原色彩配置。WebP 通过 libwebp 编码，将 EXIF 与 ICC 配置写入独立的 RIFF 块。**分享前请检查 GPS 信息。**

## 模板

```sh
.build/release/xpix watermark photo.jpg \
  --text '{{formatDateTime .DateTimeRaw "2006年01月02日"}} | {{upper .Make}} {{.Model}} | #{{nextId}}'
```

可用变量包括 Make、Model、LensModel、DateTime、DateTimeRaw、ISO、FNumber、ExposureTime、FocalLength、ExposureBias、Width、Height、Orientation、Latitude、Longitude、Software、FileName。

可用函数包括 formatDateTime、now、random、randomInt、nextId、currentId、upper、lower、trim、trimPrefix、trimSuffix、replace、contains、hasPrefix、hasSuffix。支持 `{{.Var}}`、`{{func arg}}`、引号/反引号字符串、括号嵌套、管道与空白裁剪。random/randomInt 保留旧版**包含上限**行为。日期使用 Go reference-time 布局的常用日期、时间、星期、时区标记。

模板不支持 `if`、`range`、`define` 和变量赋值等控制语法。未知表达式会报错。

ID 存储于 `$XDG_DATA_HOME/xpix/id.json` 或 `~/.local/share/xpix/id.json`，首次读取可从旧 XDG_CONFIG_HOME / `~/.config/xpix/id.json` 迁移，兼容纯数字格式。保留旧文件。独立文件锁保护多个进程，原子替换保证写入失败不消耗计数，损坏文件报错而不归零。

## 架构与扩展

- `XpixCLI` 使用 ArgumentParser 解析命令，调用核心操作。`XpixConfig` 负责 TOML 默认值、解析与验证。
- `XpixCore` 中的 `ImageDocument` 保留图像与元数据。`Pipeline` 管理解码和导出，`ImageOperation` 组合处理步骤。模板函数在 `Template.functions` 注册。
- `CIContext` 以 RGBAf、extendedLinearSRGB 工作，导出时调用 `createCGImage`。Core Text 仅生成局部水印位图。
- RAW 解码阶段处理白平衡和曝光，显式关闭 boost、shadow boost、local tone mapping 和 gamut mapping。系统仍可能应用基线曝光和传感器降噪。
- `CIColorCubeWithColorSpace` 支持 2–64 阶 3D `.cube` 数据及 `DOMAIN_MIN/MAX`。输入应为线性 sRGB LUT，相机 Log LUT 需要先转换。部分艺术滤镜在感知域处理，去雾通过对比度和饱和度近似实现。

## 验证与视觉回归

```sh
swift test
swift build -c release
python3 scripts/integration.py
XPIX_RAW_DIR=/path/to/RAW python3 scripts/integration.py
python3 scripts/visual-review.py /path/to/test_images --raw /path/to/RAW
```

集成测试自动生成图像，不依赖私有素材。macOS CI 运行构建、单元测试和集成测试。RAW 与视觉检查使用本地素材，不上传到 CI。视觉页生成于 `artifacts/swift-review/index.html`（大图不入 Git）。旧版 Go 参照的采集脚本随 Go 实现一并移除，需要时从 git 历史取回。

早期 CLI 移植的验收记录见 [交付检查表](SWIFT-DELIVERY.md)。

## License

MIT，见 [LICENSE](../LICENSE)。依赖各自许可证不变。
