# Sony / Panasonic RAW 实测（2026-09-20）

用户本轮将验收素材改为 Sony 和 Panasonic，富士暂不纳入验收。

| 样张 | 冷进程 wall | 十次进程 wall | 第 2–10 次渲染中位数 | 像素尺寸 |
|---|---:|---:|---:|---|
| sony | 1.83s | 3.03s | 0.232s | 3504 × 2336 |
| panasonic | 0.62s | 4.09s | 0.313s | 3552 × 4736（已转正） |

两组运行是独立进程顺序执行，不是并行性能测量。全尺寸 RGBAf / extendedLinearSRGB，关闭 RAW 自动 tone boost / gamut mapping，JPEG quality 95。实际首用“系统缓存全冷”无法保证，cold 表示新的 CLI 进程。

## 画质与限制

- Panasonic DC-LX100M2：RW2 正常解码，EXIF orientation=6 已由 CIRAWFilter 自动转正；预览未见明显伪色。无同拍直出 JPEG，不能声明色彩与机内一致。
- Sony ILCE-7M4：ARW 能解码但右边和下边存在绿色边缘。默认 Apple 自动色调、线性 GPU、线性 CPU、解码版本 7 和 8、关闭镜头校正均不能消除。在产品滤镜加入前的 M0 探针中已经复现。
- 3504×2336 与 Sony 的 S 尺寸一致，仅凭尺寸不能断言具体压缩模式。Sony 官方尺寸/类型说明：https://helpguide.sony.net/ilc/2110/v1/en/contents/TP1000659395.html
- 不通过偷偷裁掉边缘或替换嵌入 JPEG 来伪装 RAW 解码正常。当前已基于用户的 Swift 改造要求继续交付可审阅初版；这份 Sony 样张仍作为已知兼容性问题保留，不能记为画质验收通过。

## 证据

`artifacts/raw-m0/*-cold.log`、`*-warm.log` 为原始时序记录；各子目录有全尺寸渲染。`default.jpg`、`linear-cpu.jpg`、`decoder7.jpg`、`no-lens.jpg` 是 Sony 问题的对照。`scripts/raw-probe.swift` 可复现正常探针；`scripts/raw-diagnose.swift` 用于进一步版本/镜头对照。

## 浮点线性响应实测

`scripts/raw-linearity.swift` 对每份 RAW 分别设置 exposure=0/+1 EV，保持 boost=0、shadow boost=0、gamut mapping=false，以 RGBAf 在线性空间采样，统计非黑场、未饱和的中间调通道。

| 样张 | 有效通道样本 | +1 EV / 0 EV 中位数 | P10…P90 |
|---|---:|---:|---|
| DSC08165.ARW | 7938 | 2.0074418 | 2.0074415…2.0074420 |
| PLX_6831.RW2 | 7822 | 2.0074418 | 2.0074418…2.0074420 |

与理想 2 倍相差约 0.37%，支持在此条件下“接近线性响应”的结论，不能证明整个解码器所有步骤都物理线性。日志：`artifacts/raw-m0/linearity.log`。

十次耗时是同一文件重复十次渲染，每次新建 CIRAWFilter、复用 CIContext，只有两份真实 RAW；不是十份不同照片，也未冷清系统磁盘/驱动缓存。

## 当前产品链实测

- 两份 RAW 均已通过 `process --ev 0.3 --temperature 5200 -w 1024 --text ...` 的 CLI 出图与尺寸检查；这是功能测试，不抹去 Sony 的画质失败。
- Panasonic 另已实测同时传入曝光、tint、两类降噪、RAW 锐化、细节和对比参数，并加中文/Emoji 水印：`artifacts/swift-review/PLX_6831-watermark.jpg`，尺寸 1200×1600。
- RAW/JPEG 五个预设初版见 `artifacts/swift-review/index.html`；无对应机内 JPEG 的 RAW 列已明确标注，不冒充三方完整视觉验收。
