# Pixora

Pixora 是一款 macOS 照片管理与编辑工具。添加已有的照片文件夹，即可浏览、挑片、调色和批量导出。照片留在原目录，评分、关键词与编辑记录保存在本机。

| 产品 | 系统要求 | 当前版本 | 入口 |
| --- | --- | --- | --- |
| Pixora 桌面应用 | macOS 14 或更高版本 | [0.3.0 RC 1（构建 3）](https://github.com/bytezr/xpix/releases/tag/v0.3.0-rc.1) | [安装与升级](#安装与升级) · [开发指南](Native/README.md) |
| xpix 命令行工具 | macOS 12 或更高版本 | 0.1.0 | [命令、配置与模板](docs/CLI.md) |

## 0.3.0 更新说明

本版集中改进多选挑片、曝光筛选和关键词管理。当前可下载首个预发行版，正式版尚未发布。

- **多选时更容易找到当前照片。** 网格和胶片条用边框标出所选照片，高亮文件名指示键盘当前项。用方向键移动，按住 Shift 扩选或缩选。选中超过四张时，预览仍会显示当前照片。关闭预览后可继续用键盘挑片。
- **跨页批量管理关键词。** 在「分类 → 手动关键词」输入名称并回车，为所选照片添加关键词。点减号可移除手动关键词。同名自动分类和手动关键词只计一次，重新分类会保留手动添加的内容。
- **按曝光情况筛选。** 在「筛选」中点「分析当前范围」，跨页分析符合其他筛选条件的可用原片。可取消后继续。读取失败的照片留在「未分析」，便于重试。
- **资料库升级到索引版本 4。** 保留照片标识、评分、旗标、色标和分类。备份恢复前检查索引版本和关键字段，升级步骤失败时回滚。

曝光提示依据最长边不超过 512 像素的原片预览。亮度为 255 或 0 的像素占比达到 2% 时，分别标为疑似过曝或欠曝，同一张照片可以同时命中。逆光、夜景和高调作品请结合画面判断，预览也无法确认 RAW 传感器是否溢出。

## 安装与升级

**已有资料库请先备份。** 在旧版 Pixora 中结束编辑并等待扫描完成，选择「文件 → 备份资料库…」。备份包含索引、编辑记录、导出设置和水印模板。**原片和 XMP 边车请另行备份。** 新版首次打开旧索引时会自动升级。只支持索引版本 3 的旧程序无法打开升级后的资料库，单独换回旧程序无法回退数据。

RC 1 的 DMG 包含支持 Apple 芯片和 Intel 的 Pixora.app。**预发行版使用 ad-hoc 签名，未经 Apple 公证，macOS 可能阻止启动。** 命令行工具需单独构建。

1. 将 [Pixora-0.3.0.dmg](https://github.com/bytezr/xpix/releases/download/v0.3.0-rc.1/Pixora-0.3.0.dmg) 和 [SHA-256 校验文件](https://github.com/bytezr/xpix/releases/download/v0.3.0-rc.1/Pixora-0.3.0.dmg.sha256) 下载到同一目录。若从源码运行 `make dmg`，请使用 `artifacts/` 中同一次构建生成的两个文件。
2. 在安装包所在目录运行 `shasum -a 256 -c Pixora-0.3.0.dmg.sha256`，确认输出 `OK`。
3. 退出正在运行的 Pixora，打开 DMG，将 Pixora 拖入「应用程序」。推出磁盘映像后，从「应用程序」启动。
4. 升级后抽查评分、关键词和编辑记录。需要恢复时，选择「文件 → 恢复资料库备份…」。支持索引版本 2、3、4 的备份，恢复后可能需要重新授权照片目录。

## 第一次挑片

1. **添加文件夹。** 点「添加文件夹」或将文件夹拖入窗口。扫描后可按文件名、相机、镜头、格式和拍摄日期查找照片。
2. **预览与标记。** 选中照片，按空格或回车预览，最多同时查看四张。用 `1–5` 评分，`0` 清除评分。`P` 保留、`X` 拒绝、`U` 清除旗标。按 `⌘/` 查看快捷键。
3. **批量选择。** `⌘A` 全选当前页，`⇧⌘A` 全选当前搜索与筛选范围。翻页保留选择。批量移动、删除或导出前，请核对其他页的选中数量。
4. **编辑与导出。** 双击进入编辑，调整曝光、色彩、曲线和局部蒙版，可对照修改前后的效果。按 `⇧⌘E` 套用文件名模板或文字水印，导出 JPEG、PNG、WebP 或 TIFF。PNG 和 TIFF 支持 16 位，可选 sRGB、Display P3 或 Adobe RGB。App 会避开已有文件。

### 文件与隐私

- 评分、分类和编辑不会改写照片。「导出标记为 XMP 边车…」会写出评分、色标和旗标，手动关键词仅保存在资料库中。
- 重命名、移动和移到废纸篓会操作原片，并处理同名 XMP。外部移动后可用「文件状态 → 丢失文件」查找，再用「定位丢失文件…」恢复关联。
- 导出文件可能保留 EXIF 和 GPS 信息。公开分享前请检查位置数据。
- RAW 浏览优先使用内嵌预览，完整解码受 macOS 和相机型号限制。当前未支持 RAF。其他限制详见 [格式与兼容性](Native/README.md#已知限制)。

## 从源码构建

在仓库根目录执行。App 使用带 macOS 26 或更新 SDK 的 Xcode，首次构建需联网解析 Swift 包。安装 XcodeGen 后，构建脚本会按 [Native/project.yml](Native/project.yml) 重新生成工程，未安装时使用仓库内的 Xcode 工程。

```sh
make native-run     # 构建并启动 Release App
make native-xcode   # 在 Xcode 中开发，选择 XpixNative scheme
make native-test    # 运行图库和工作流测试
make dmg            # 生成 DMG 及 SHA-256 校验文件
```

`Native/Package.swift` 用于库、测试与基准工具。运行 App 请使用上述 Xcode 工程入口。打包、签名、公证及发布前验收见 [发布清单](docs/RELEASE.md)。

### GitHub 自动发布

[Swift macOS 工作流](.github/workflows/swift.yml) 会在推送代码或创建 PR 时运行测试。手动选择 **Run workflow** 只生成可下载的测试包。将版本标签推到 GitHub 后，工作流会从本页对应版本的更新说明中提取条目，生成 [GitHub Release](https://github.com/bytezr/xpix/releases) 并附上 DMG 与 SHA-256 文件。

- `v0.3.0-rc.N` 发布预发行版，使用 ad-hoc 签名，未经 Apple 公证。每次使用新的候选序号。
- `v0.3.0` 发布正式版，需要先[配置签名与公证](docs/RELEASE.md#github-自动发布)。签名或公证失败会停止发布。

### xpix 命令行

CLI 可用 Swift 5.9+ 和 macOS SDK 单独构建。以下示例将 `photo.jpg` 套用 NEG 预设，缩放并添加相机信息水印。

```sh
make build
.build/release/xpix --help
.build/release/xpix process photo.jpg --lut NEG -w 1800 \
  --text '{{.Make}} {{.Model}} | ISO {{.ISO}}' -o result.jpg
make test
make integration
```

[CLI 完整参考](docs/CLI.md) · [示例配置](config.example.toml) · [产品路线](docs/ROADMAP.md) · [界面设计](Native/Design/DESIGN-SYSTEM.md) · [MIT 许可证](LICENSE)
