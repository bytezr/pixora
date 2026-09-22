# Swift 原生路线：M0 状态

日期：2026-09-20。分支：`codex/swift-native`。

> 本文保存首次 M0 调查的历史记录。用户随后补充 Sony/Panasonic RAW，并明确暂不处理富士；当前进展见 [RAW 验证](SWIFT-RAW-VALIDATION.md) 和 [Swift 交付检查表](SWIFT-DELIVERY.md)。下文“尚无 RAW / 未开始产品代码”等描述仅适用于首次调查时点。

## 已验证

- 本机 Apple Swift 6.3.1，arm64；`scripts/raw-probe.swift` 已通过 `swiftc -O` 编译。
- 实际调用 `CIRAWFilter.supportedCameraModels`，完整结果在 `swift-supported-cameras.txt`，包含 X-T5、X-H2、X-H2S、X100VI 等。用户具体富士型号仍待确认。
- 通过 Apple SDK `CoreImage.framework/Headers/CIRAWFilter.h` 核实所有探针使用的强类型 RAW 属性和 macOS 12 可用性。官方入口：https://developer.apple.com/documentation/coreimage/cirawfilter 。
- 原始工作区 X1、X2、X4、X5、X6 的 ImageIO 元数据为 Sony ILCE-7M4，X3 为 Panasonic DC-LX100M2；不能作为富士 RAW 支持的证据。
- 原始工作区 docs 尚未跟踪；任务文档已复制到新 worktree，原始文件未改动。

## 待真实素材验证的硬门槛

尚无 RAF。解码画质、伪色、实际冷启动、同进程十次渲染耗时、关闭自动曲线后的实际成像均未验收。不可将“支持列表有型号”当作真实解码成功。

请提供富士机身型号，以及至少五组 RAF 和对应机内 JPEG（高对比、逆光、肤色、夜景、绿植）。按交接文档 M0 要求，在这项验收前不写产品代码；若真实机身或解码不支持，回报用户决定后续路线。

## 复现

```sh
xcrun swiftc -O scripts/raw-probe.swift -o /tmp/xpix-raw-probe
/tmp/xpix-raw-probe --cameras
/tmp/xpix-raw-probe --metadata /path/to/image.JPG
/usr/bin/time -p /tmp/xpix-raw-probe /path/to/photo.RAF /tmp/xpix-m0-cold 1
/usr/bin/time -p /tmp/xpix-raw-probe /path/to/photo.RAF /tmp/xpix-m0-warm 10
bash scripts/go-golden.sh /path/to/image.JPG /tmp/xpix-go-golden
```

探针每次创建新的 RAW filter，复用一个 RGBAf、extendedLinearSRGB CIContext，十次均真正写出 JPEG，分别记录 recipe 和渲染总时间。第 0 次包含冷解码影响，分别用 1 次和 10 次参数运行，外部 time 测量包含进程启动的完整 wall time。关闭 boost、shadow boost、受支持的 local tone map 和 gamut mapping；保留相机白平衡，打印 decoder、baselineExposure、shadowBias。关闭曲线不意味着已经实测证明 scene-referred 线性。

## M0 后实施方向

SwiftPM：CLI / XpixCore / XpixConfig 分层。原生 Core Image 惰性处理、ImageIO 元数据、Core Text 字体 shaping；不抽象跨平台后端。通过可组合处理步骤、预设注册、独立模板函数注册和输出策略保留拓展性，未来 .cube 支持可作为新处理步骤加入。原有命令、flag 和 LUT 短路行为保留，另设组合管线入口避免多次 JPEG 编码。

五个预设的 Go 参数仅作为视觉意图，线性管线下需重新标定，不能宣称数值等价；最终需用户看图验收。配置继续 TOML；quality/format 真正接入输出；坐标换算和模板兼容性用测试约束。

## 旧版执行发现

X1.JPG 的五个预设和 brightness 已实际出图，临时输出 `/private/tmp/xpix-go-golden-X1`。旧版 crop 执行时因 Cobra 帮助参数 `-h` 与 height 简写冲突直接 panic；这不是 Swift 回归。基线脚本为各处理命令保存独立日志，并继续采集其他命令；失败项不得当作视觉基线已完成。Swift CLI 必须为 crop/resize 保留 `-h` 高度，将帮助保留为 `--help`。

最终 X1 基线采集：NN / NEG / NCG / VV / VV2 / brightness / watermark 共 7 张 JPEG 成功，并生成 SHA256SUMS；info 与 lut 输出已保存。crop 和 resize 均因同一 `-h` 冲突失败，日志完整保留。探针参数校验和基线脚本 bash 语法检查通过。尚未提供 RAF 时 M0 保持未通过，未宣称产品迁移完成。

## 原生 API 核实补充

Apple SDK 的 `CIFilterBuiltins.h` 已核实以下强类型协议及参数：CIColorControls、CIColorMatrix、CIExposureAdjust、CIGammaAdjust、CITemperatureAndTint、CIToneCurve、CIVibrance、CIUnsharpMask、CISharpenLuminance、CINoiseReduction、CIRandomGenerator、CIBlendWithMask、CIHighlightShadowAdjust、CILanczosScaleTransform、CIColorCubeWithColorSpace。实现时统一导入 `CoreImage.CIFilterBuiltins`。

需要纠正一个容易过度承诺的表述：设置线性 workingColorSpace 不代表所有内建滤镜的内部算法都在线性光域运行。SDK 明确记载 CIToneCurve 在 working space 的 gamma 2 感知版本中应用曲线。该操作可作为有意的审美处理，但不能称为全算子物理线性；全程浮点与线性工作空间是另一回事。新属性如 CIToneCurve.extrapolate（macOS 16）和 CIColorCubeWithColorSpace.extrapolate（macOS 13）不能无保护地加入 macOS 12 基线。

官方依据：[RAW boostAmount](https://developer.apple.com/documentation/coreimage/cirawfilter/boostamount)、[linearSpaceFilter](https://developer.apple.com/documentation/coreimage/cirawfilter/linearspacefilter)、[强类型颜色调整滤镜](https://developer.apple.com/documentation/coreimage/color-adjustment-filters)。

## 完整基线采集方法

`go-golden.sh` 使用明确的 TOML 配置，不依赖用户配置；记录源 commit、输入 SHA256、每条命令的退出码及日志，并拒绝复用已有输出目录。命令失败仍继续采集，但脚本最终返回非零，防止将部分失败伪报为全部通过。`baseline-report.py artifacts/go-baseline` 从实际 results.tsv 生成本地索引页，不使用占位图片冒充 Swift 结果。

## 六张原图采集结果

六张原图基线：54 条命令成功，12 条失败（crop/resize 已确认 -h 冲突），42 张 JPEG 哈希核对通过。
本地可查看 `artifacts/go-baseline/index.html`。图片和日志保留在 worktree artifacts 目录，不纳入 Git。尚缺 RAF 和对应富士机内直出，M0 仍未通过，Swift 产品实现仍未启动。
