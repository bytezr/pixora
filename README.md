> **原生 macOS 图片管理与编辑 App**：见 `Native/`，详见 [运行与能力边界](Native/README.md) 和 [产品路线](docs/ROADMAP.md)。iOS 延后。以下内容继续描述独立 CLI。

# xpix — Swift 原生版

仅支持 **macOS 12+**，使用 Swift Package Manager 构建。摄影后期 CLI：RAW/JPEG/PNG 输入、胶片模拟、裁剪、缩放、EXIF 模板水印和 JPEG/PNG/WebP 输出。Swift 源码在 `Sources/`；原 Go 实现已移除，只保留在 git 历史里。

## 构建与运行

需要 Xcode 或包含 macOS SDK 的 Command Line Tools、Swift 5.9+。首次构建需联网获取固定版本的 ArgumentParser 和 TOMLKit；具体解析版本记录于 `Package.resolved`。

```sh
swift build -c release
.build/release/xpix --help
.build/release/xpix adjust photo.RW2 -o photo.jpg
.build/release/xpix adjust photo.jpg -b 20 -t 10 -s 5
.build/release/xpix adjust photo.jpg --lut NN
.build/release/xpix process photo.RW2 --lut NEG -w 1800 \
  --text '{{.Make}} {{.Model}} | ISO {{.ISO}}' -o result.jpg
```

`--lut` 保留旧版优先/短路语义：选用胶片配方后，亮度、对比、饱和、曝光、色温等普通调色参数不叠加；RAW 曝光和白平衡也采用配方。若要在配方前精确调整曝光，请在 `XpixCore` 组合自定义操作；不要误以为 `--ev` 与预设会叠加。

可以同时调整多个文件，复用一个 CIContext，摊薄启动成本：

```sh
.build/release/xpix adjust *.RW2 --temperature 5200
```

多个输入不能共享 `-o`。单文件默认输出 `_adjusted`、`_cropped`、`_resized`、`_watermarked` 后缀；RAW 默认转为 `.jpg`。不允许用输出路径覆盖原始输入。

## RAW 支持与当前限制

使用 **CIRAWFilter 真正解码**，不以嵌入 JPEG 冒充 RAW。支持范围由当前 macOS 的相机和拍摄模式决定；macOS 12 是程序底线，不代表它支持所有相机。无法解码时明确报错。

已用本地样张验证：

- Panasonic DC-LX100M2 `.RW2`：解码和方向处理正常，支持完整处理链。
- Sony ILCE-7M4 本次 3504×2336 `.ARW`：可处理，但 Apple 解码会产生右边/底边异常。CPU/GPU、不同解码版本均复现。工具对此类尺寸给出提示，**没有自动裁边**；本样张画质验收未通过。
- Fujifilm：按本轮要求暂不验收，未宣称 RAF 已验证。

详见 [RAW 实测报告](docs/SWIFT-RAW-VALIDATION.md)。现无与两份 RAW 同拍的独立机内 JPEG，不能宣称色彩与直出匹配。五个预设均为初版重新标定，仍需主观确认。

## 命令

所有命令支持 `-c/--config`。帮助使用 `--help`，裁剪/缩放的 `-h` 保留给高度，修复旧 Go 版的帮助参数冲突。

| 命令 | 参数 |
|---|---|
| `adjust image...` | `-b/--brightness`、`-t/--contrast`、`-s/--saturation`、`-e/--exposure`：-100…100；`--sharpen`：0…100；`--gamma`：0.1…3；`--temperature`：2000…10000 K；`--dehaze`：0…100；`--lut`；`--cube`；`-o/--output` |
| `crop image` | `-x/--x`、`-y/--y`（默认 0）；`-w/--width`、`-h/--height` 必填；`-o` |
| `resize image` | `-w/--width`、`-h/--height`；`-k/--keep-ratio` 默认 true，支持 `--keep-ratio=false`；`-o` |
| `watermark image` | `-t/--text`、`--image`；`-p/--position` 默认 bottom-center；`--opacity` 默认 0.5；`-o` |
| `info image` | 文件信息、EXIF、GPS、软件 |
| `lut` | 稳定排序列出 NN / NEG / NCG / VV / VV2 |
| `config init/path/show` | 创建、定位、显示 TOML 配置；init 拒绝覆盖已有文件 |
| `process image` | adjust 的参数，另加 `--crop x,y,width,height`、`-w/-h`、`--text`、`--watermark-image`、`--position`、`--opacity`；一次解码和编码；默认 `_processed` 后缀 |

RAW 专用参数：`--ev`（-10…10）、`--tint`（-150…150）、`--luminance-noise-reduction` / `--color-noise-reduction` / `--raw-sharpness` / `--raw-contrast`（0…1）、`--detail`（0…3）。不支持某选项的 RAW 会报错，JPEG/PNG 不接受这些选项。

普通 `--exposure` 保留 -100…100 的 CLI 范围，原生实现映射为 -4…4 EV；`--ev` 在无预设时额外叠加。RAW 未显式指定 `--temperature` 时保留相机白平衡；JPEG/PNG 默认 6500K 中性。默认亮度/对比/饱和/锐化/去雾为 0，gamma 为 1。

裁剪坐标从**左上角**计算，越界部分取交集，空区域报错。保持比例且宽高均给定时 fit，不放大小图；只给一边则按比例缩放。关闭保持比例且宽高均给定时拉伸。

水印位置：top-left / top-center / top-right / bottom-left / bottom-center / bottom-right / center。贴边位置**整块缩进 margin 之内**，居中的轴仍居中，文字与图片水印用同一套定位——早先文字水印以中心对齐锚点，靠边的长文字会溢出画面，图片水印则固定用 20px 边距，两者对同一个设置有两种解释，现已统一为配置里的 `margin`。图片水印最大宽度仍为原图的 1/5。`--opacity 0` 表示真正透明，不再误用配置值。

`offset_x` / `offset_y` 是在命名位置基础上的偏移，单位是画面宽高的比例，**向右、向下为正**（Pixora 的导出界面就是靠拖动水印写这两个值的）；超出画面会被夹回边界。`plate` 打开时在文字后面画一块圆角底板：`plate_padding` 相对字号，`plate_radius` 相对底板短边（1 即胶囊）。

## 配置

默认 `$XDG_CONFIG_HOME/xpix/config.toml`，未设置时 `~/.config/xpix/config.toml`。不自动改写既有文件。默认值统一为：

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
```

字体使用 Core Text 系统字体名称及系统字体回退，支持中文和 Emoji，不依赖某个用户目录里的字体文件。水印 CLI 的 position/opacity 默认值为保持旧行为仍优先于配置；通过 XpixCore 可以传入配置值。字号、颜色、边距、字体名直接来自配置。

quality 为 1…100，实际参与 JPEG 与 WebP 编码。format 为 auto/jpeg/jpg/png/webp：自动命名时决定扩展名；显式 `-o` 的扩展名必须与指定格式一致，否则报错。输出统一为带 sRGB 色彩信息的 8-bit JPEG/PNG/WebP（WebP 由 libwebp 编码，EXIF 与 ICC 写入对应的 RIFF 块）；处理阶段保留浮点。输出保留便携 EXIF/TIFF/GPS/IPTC 信息，更新尺寸和方向，移除过期 maker-note 偏移和源色彩配置。GPS 不自动删除。

## 模板

```sh
.build/release/xpix watermark photo.jpg \
  --text '{{formatDateTime .DateTimeRaw "2006年01月02日"}} | {{upper .Make}} {{.Model}} | #{{nextId}}'
```

变量：Make、Model、LensModel、DateTime、DateTimeRaw、ISO、FNumber、ExposureTime、FocalLength、ExposureBias、Width、Height、Orientation、Latitude、Longitude、Software、FileName。

函数：formatDateTime、now、random、randomInt、nextId、currentId、upper、lower、trim、trimPrefix、trimSuffix、replace、contains、hasPrefix、hasSuffix。支持 `{{.Var}}`、`{{func arg}}`、引号/反引号字符串、括号嵌套、管道与空白裁剪。random/randomInt 保留旧版**包含上限**行为。日期使用 Go reference-time 布局的常用日期、时间、星期、时区标记。

这不是完整 Go text/template：if/range/define、变量赋值等控制语法和未实现的格式标记不作为兼容承诺。未知表达式报错，避免静默生成错误水印。

ID 存储于 `$XDG_DATA_HOME/xpix/id.json` 或 `~/.local/share/xpix/id.json`，首次读取可从旧 XDG_CONFIG_HOME / `~/.config/xpix/id.json` 迁移，兼容纯数字格式；保留旧文件。独立文件锁保护多个进程，原子替换保证写入失败不消耗计数，损坏文件报错而不归零。

## 原生架构与拓展

- `XpixConfig`：TOML 解析、默认值、验证。
- `XpixCore`：ImageDocument 保留图像与元数据；Pipeline 统一解码/导出；ImageOperation 协议组合处理步骤。没有跨平台后端抽象。
- `XpixCLI`：ArgumentParser 负责参数与命令，调用核心操作。
- CIContext 工作格式 RGBAf、extendedLinearSRGB，处理中不生成整图中间位图。只在最终导出调用 createCGImage，配合 ImageIO 保留元数据；Core Text 仅生成局部水印位图。
- RAW boost / shadow boost / local tone mapping / gamut mapping 显式关闭；白平衡/曝光在 RAW 解码阶段处理。Apple 默认的基线曝光与传感器降噪不等于全部已归零。
- 新工具实现 ImageOperation 即可接入；模板通过 `Template.functions` 注册函数；`.cube` 由 CIColorCubeWithColorSpace 执行，支持 2…64 阶 3D 数据和 DOMAIN_MIN/MAX，当前声明为**线性 sRGB LUT**，不是任意相机 log LUT 的自动色彩管理器。

滤镜自身可能在感知域做艺术处理，因此不宣称所有算子内部均为物理线性。去雾是对比/饱和近似，不是物理大气反演。五个胶片预设保留作者视觉意图，参数与旧版不数值等价；随机纹理颗粒替代旧版规则斜纹，原生降噪替代高斯模糊。

## 验证与视觉回归

```sh
swift test
swift build -c release
python3 scripts/integration.py
XPIX_RAW_DIR=/path/to/RAW python3 scripts/integration.py
python3 scripts/visual-review.py /path/to/test_images --raw /path/to/RAW
```

集成测试自动生成图像，不依赖私有素材；macOS CI 运行构建、单元测试和集成测试。RAW 与视觉检查使用本地素材，不上传到 CI。视觉页生成于 `artifacts/swift-review/index.html`（大图不入 Git）。旧版 Go 参照的采集脚本随 Go 实现一并移除，需要时从 git 历史取回。

具体通过项、限制与待主观验收项见 [交付检查表](docs/SWIFT-DELIVERY.md)。

## License

MIT，见 [LICENSE](LICENSE)。依赖各自许可证不变。
