# Swift 初版交付检查表

更新：2026-09-21。工作树：`/Users/xiaohei/.codex/worktrees/xpix-swift/xpix`，分支 `codex/swift-native`。

本版已能构建运行，并完成本机工程验证；**不宣称所有原始验收项已结束**：Sony 样张仍有 Apple 解码边缘问题，五个预设仍待作者主观确认，富士按用户本轮指示不验收。原 main 工作区未被改写。

## 可直接使用

```sh
cd /Users/xiaohei/.codex/worktrees/xpix-swift/xpix
swift build -c release
.build/release/xpix process /Users/xiaohei/work/project/xpix/test_images/RAW/PLX_6831.RW2 \
  --lut NEG -w 1800 --text '{{.Make}} {{.Model}} | ISO {{.ISO}}' -o /tmp/xpix-panasonic.jpg
```

输出：arm64 Mach-O 二进制 `.build/release/xpix`；`vtool -show-build` 确認 deployment target 为 macOS 12.0。本机 Swift 6.3.1 构建通过；未在 macOS 12 真机运行，不把最低部署版本当作旧系统画质兼容性证明。

## 验收证据

| 要求 | 状态与证据 |
|---|---|
| 新建 worktree | 完成，`codex/swift-native`；原 Go 源码保留作回归参照 |
| M0 支持列表、RAW → JPEG、耗时、线性 | 两份 RAW 实测与完整日志，见 `SWIFT-RAW-VALIDATION.md`；Sony 画质有已知问题；富士移出本轮 |
| M1 浮点线性惰性管线 | `Pipeline.swift`：RGBAf + extendedLinearSRGB；处理中 CIImage，最终导出才 createCGImage；Core Text 只生成局部图层 |
| M1 基础调色与直方图 | 实际 X1 图 `-b 20` 已出图；64-bin 线性 RGB 直方图，见下文 |
| M2 RAW 参数 | exposure / temperature / tint / 两类降噪 / sharpness / detail / contrast 均走强类型 CIRAWFilter；Panasonic 全参数组合已出图 |
| M3 五个胶片预设 | NN/NEG/NCG/VV/VV2 均实现并渲染；使用原生高光/阴影、白平衡、颜色、局部对比、锐化、降噪、颗粒和选择性蓝色；参数为初版重标定，主观验收未完成 |
| M4 原有 CLI | adjust/crop/resize/watermark/info/lut/config 与原 flags/简写/命名后缀均覆盖；中文帮助；行为差异见下表 |
| 配置、元数据 | 真实 TOML，部分配置继承默认；输出质量/格式生效；ImageIO 元数据保留并修正方向/尺寸 |
| 模板与 ID | 17 个变量及全部列出的函数；表达式/括号/管道兼容，控制语法不支持且报错；XDG_DATA_HOME 迁移、flock、原子写入 |
| 拓展性 | XpixCore library + ImageOperation 组合；Template.functions 可注册；外部 3D .cube；新增 process 一次解码/编码 |
| 单元测试 | 13 项通过：坐标/位置/旋转、浮点 HDR 往返与操作顺序、五预设渲染、cube、TOML、模板、快门极值/中文星期、ID 迁移及并发、输出元数据 |
| CLI 集成 | 67 次真实进程调用通过（包括 2 份 RAW）；无私有素材时 65 次，自动生成测试图片；质量差异、格式、crop 错参、模板、并发 ID 都检查实际结果 |
| 视觉回归 | 6 JPEG × 5 presets + 2 RAW × 5 presets；另有原始/基础/亮度图，共 54 张 manifest 输出，SHA256 核对通过；旧 Go 42 张基线另存 |
| README / 配置示例 / LICENSE | 已更新，仅 macOS 12+、默认值统一、实际预设、用法、MIT 文件齐全 |
| CI | `.github/workflows/swift.yml` 已写入 macos-14 构建/测试/集成步骤；尚未推送，远端 Actions 未运行，不能称 CI 已绿 |

可复现日志保存在 `artifacts/verification/`。私有图像、生成大图和日志不加入 Git。

## 亮度直方图对比

`scripts/histogram.swift` 使用原生 CIAreaHistogram，在相同 extendedLinearSRGB 工作空间下输出 64 个桶，每通道归一化和接近 1。`artifacts/swift-review/histogram.json` 为完整数据。

| X1 场景 | 近似平均线性 R | G | B |
|---|---:|---:|---:|
| JPEG 输入（方向归一化） | 0.21785 | 0.21742 | 0.22035 |
| Go `-b 20` | 0.43230 | 0.43031 | 0.43529 |
| Swift `-b 20` | 0.41661 | 0.41643 | 0.41878 |

Swift 在线性光值上增加约 0.2，最终输出时裁切到 JPEG 的显示范围；Go 在 sRGB 编码值上增加约 0.2，换回线性空间后增量随原像素亮度变化。两者数学操作不同，所以不追求位图逐像素相等。数值还包含最终 JPEG 量化和 64 桶估计误差。该解释适用于 brightness，不把所有胶片色彩差异都归因于工作空间。

## 明确的兼容性选择

| 项 | 处理 |
|---|---|
| `--exposure` | 保留范围 -100…100，改为 -4…4 EV 的物理曝光；不再用亮度加法冒充曝光 |
| RAW 默认色温 | 保留拍摄白平衡；仅显式传入 --temperature 或预设时覆盖。JPEG/PNG 默认仍为 6500 中性 |
| `--lut` | 普通调色参数短路；RAW 曝光/色温由配方优先决定；外部 --cube 是额外扩展步骤 |
| `-h` | crop/resize/process 表示高度，帮助使用 --help；解决旧 Go 的直接 panic |
| 水印默认位置/透明度 | CLI 保留 bottom-center/0.5；旧配置的 position/opacity 不覆盖这两个 CLI 默认值，README 已说明 |
| `--opacity 0` | 表示真正透明，修复旧版误回退配置的问题 |
| 不存在的 LUT、空裁剪、非法数值 | 返回明确错误，不悄悄退化成另一种处理 |
| `config init` | 可写入 -c 指定路径；拒绝覆盖既有配置 |
| 输出编码 | 最终一次 createCGImage + ImageIO，以保留 EXIF。M0 探针直接使用 writeJPEGRepresentation；产品没有中途位图转换 |
| 输出文件 | JPEG/PNG 均为 sRGB 8-bit，内部运算为 Float32；拒绝覆盖输入；同目录临时文件原子替换输出 |
| Go template 全语法 | 常用变量/函数表达式兼容；if/range/define 等控制语法未实现；未声称完全替代 Go 标准模板引擎 |
| 原始大图 | 仍不提交私有素材；CI 使用生成图；本地视觉参照可以重建 |

## 技术债 §7 对照

- P0 1–4：已改为浮点惰性原生管线、统一解码/导出；不再在 Swift 产品路径使用 Go 逐像素 pass。
- P1 5–8：颗粒改为单色随机纹理并按亮度控制；原生降噪；连续高光/阴影算子；原生白平衡及归一化 WB shift。观感保真仍由对比图确认。
- P2 9：Swift 二进制不依赖 `disintegration/imaging`；旧 Go 依赖为黄金参照保留，不作为新版运行时。
- P2 10–15：quality/format 已接入，margin=160 与 font_size=0.01 三处统一，README 预设正确，lut 稳定排序，系统字体回退，ID 状态迁至数据目录。
- P2 16：补单元/集成测试与 macOS CI 配置；未运行的远端 CI 明确标注。
- P2 17：以程序生成图片作为仓库可复现测试素材，用户 RAW/JPEG 留在本机。

## 尚待确认

1. Sony 样张的右侧/底部绿边仍存在于 Apple 解码器输出。可用裁剪命令做用户明确选择的处理，但工具不会悄悄自动裁掉。要解决兼容性，需要其他拍摄模式样张、系统 RAW 更新或另选解码方案；本版没有混入 Rust/LibRaw 后端。
2. 作者逐张确认五个预设观感。现有视觉页清楚区分原 JPEG、Go、Swift；缺失同拍 RAW 机内 JPEG 的部分没有冒充真值。
3. 富士 RAW 按用户本轮指示暂不处理。

因此这是有测试证据的可用 Swift 初版，不是“全部原任务书验收完成”。
