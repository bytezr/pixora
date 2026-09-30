# 畸变矫正的内核语言（待决定）

> 状态：**待决定**，暂不更换。记录于 2026-09-30。
> 相关：`Sources/XpixCore/ColorGrade.swift` 的 `undistorted(_:)` 与 `lensKernel`。

## 1. 问题

编辑面板「畸变矫正 → 扭曲度」需要按半径重新取样整张照片。Core Image 自带的滤镜里没有这种全图径向变形（`CIBumpDistortion`、`CIPinchDistortion` 只作用于局部，且边缘会留空），所以用了一个 `CIWarpKernel`。

它目前用 Core Image Kernel Language（CIKL）字符串写成，通过 `CIWarpKernel(source:)` 创建。这个接口从 macOS 10.14 起标为弃用，构建时会有一条警告：

```
'init(source:)' was deprecated in macOS 10.14: Core Image Kernel Language API deprecated.
```

现状：在本机（Darwin 27）上运行正常，`testDistortionCorrectionKeepsTheFrameFilledAndMovesTheMiddle` 覆盖了边角不透明和像素确实移动。若某个系统版本上内核创建失败，`lensKernel` 为 nil，`undistorted` 原样返回照片——矫正静默失效，但不会崩溃，也不会写出坏图。

## 2. 可选方案

| 方案 | 做法 | 代价 |
| --- | --- | --- |
| A. 保持现状 | 继续用 CIKL | 一条弃用警告；苹果将来移除 CIKL 时矫正会静默失效 |
| B. Metal 内核 | 改写为 `[[stitchable]]` Metal CI 内核，用 `CIKernel(functionName:fromMetalLibraryData:)` 加载 | SwiftPM 不会用 `-fcikernel` 编译 `.metal`：需要在构建脚本里预编译 `.metallib` 作为资源，CLI 与 App 两边都要打包 |
| C. 位移图 | CPU 生成低分辨率位移图，交给 `CIDisplacementDistortion` | 不需要自定义内核，但该滤镜的取值约定需要实测，精度取决于位移图分辨率 |

## 3. 建议

在 CI 或新系统上出现内核创建失败之前维持 A。需要消除警告或出现失效时，选 B：它和现在的数学完全一致，只是换了编译途径。届时补一条测试，断言 `lensKernel` 不为 nil，让失效从静默变成测试失败。
