# Pixora 0.3.0 发布清单

[用户更新说明](../README.md#030-更新说明) · [开发指南](../Native/README.md) · [后续规划](ROADMAP.md)

**2026-12-16 · 构建 3 · 本地候选版**。本次计划发布 Pixora.app。`xpix` CLI 维持 0.1.0，独立构建。安装包尚未使用 Developer ID 签名或提交 Apple 公证，也未上传或创建发布标签。

## 发布范围

- 网格和胶片条突出显示当前照片，支持方向键连续选择、预览后恢复焦点和滚动位置。
- 支持跨页增删手动关键词，并与自动分类合并筛选。提供按需曝光分析、取消续跑和筛选。
- 索引升级到版本 4，保留照片身份与标记。旧资料库首次打开时升级，备份恢复支持索引版本 2–4。
- 层级关键词、时间线、文件系统自动监听与 XMP 导入留待后续版本。

## 本地验证记录

本次在 Apple 芯片 Mac 上验证，环境为 macOS 27.2、Xcode 27.0 和 XcodeGen 2.49.1。仓库根目录为下列命令的工作目录。

| 检查 | 本次结果 |
| --- | --- |
| `make test` | 76 项通过 |
| `make integration` | 68 次 CLI 调用通过，包含 16 位 Display P3 PNG、Adobe RGB TIFF 和拒绝 16 位 JPEG |
| `make native-test` | 图库测试 78 项通过、1 项私有 RAW 测试跳过，工作流测试 38 项通过 |
| `make dmg` | Release 构建通过，Bundle ID 为 `com.xpix.native`，最低 macOS 14，架构为 arm64 和 x86_64 |
| 安装包检查 | SHA-256、磁盘映像校验、只读挂载和 App 签名验证通过。包内 App 与 Release 产物一致，包含指向 `/Applications` 的快捷方式 |
| 升级保护 | 已验证旧索引迁移、备份恢复、缺列备份拒绝、未来版本拒绝及升级失败时的事务回滚 |
| 交互抽查 | 用临时索引和 54 张生成的 PNG 检查明暗外观、六张多选、预览返回、方向键扩选和滚动，另在明暗外观下检查了新增快捷键的排版。筛出 9 张疑似欠曝照片，手动关键词命中 6 张 |

Release 签名保留 App Sandbox、用户所选文件读写与安全范围书签权限，未包含 `get-task-allow`。构建仍会提示 [ColorGrade.swift](../Sources/XpixCore/ColorGrade.swift) 使用了已弃用的 Core Image 内核初始化接口。

## 构建与核验

1. 在 [Native/project.yml](../Native/project.yml) 设置 `MARKETING_VERSION` 和 `CURRENT_PROJECT_VERSION`。修改版本或 App 源文件列表后，用 XcodeGen 同步 Xcode 工程，检查生成差异。
2. 依次运行以下检查。打包脚本默认重新构建，在临时目录签名和制盘，校验完成后才替换同版本的 DMG 和校验文件。

```sh
make test
make integration
make native-test
make dmg
(cd artifacts && shasum -a 256 -c Pixora-0.3.0.dmg.sha256)
hdiutil verify artifacts/Pixora-0.3.0.dmg
```

3. 只读挂载 DMG，确认包含 `Pixora.app` 和 `Applications` 链接。对挂载的 App 执行 `codesign --verify --deep --strict`，核对版本、构建号和权限。检查结束后推出映像。
4. 在干净测试账户中安装并首次启动。使用测试照片与旧版资料库副本，避免直接升级唯一的资料库。

## 对外发布前

- [ ] 在 macOS 14 和 Intel 真机完成启动、目录授权、扫描、挑片、编辑和导出验证。复测最小窗口、跨页键盘操作和 VoiceOver。
- [ ] 用旧版建立资料库并执行「文件 → 备份资料库…」。单独保存原片和 XMP。实际安装新版后检查评分、旗标、关键词、编辑、重启和备份恢复。旧版应用不能直接打开版本 4 索引，回退需要兼容的旧索引备份。
- [ ] 用授权的本地样张运行 `XPIX_RAW_DIR=/absolute/path/to/RAW make native-test` 和 `XPIX_RAW_DIR=/absolute/path/to/RAW make integration`。复查 [RAW 实测报告](SWIFT-RAW-VALIDATION.md) 中的 Sony ARW 边缘问题。未覆盖的机型、外接盘重连、NAS 中断及大图库性能应保留为已知限制。
- [ ] 复核待发布的源码与生成工程，确认不包含私有照片、凭据及 `artifacts/`。确认远端 CI 通过。
- [ ] 使用 Developer ID 对最终版本签名，完成公证并复验下载后的安装和启动。签名与公证会改变文件摘要，发布时应配对使用同一轮生成的两个文件。
- [ ] 核准版本和更新说明后，创建对应标签，将 DMG 与 `.dmg.sha256` 一同发布。更新首页的发布状态和下载入口。

### 正式签名与公证

默认 `make dmg` 使用本地 ad-hoc 签名。正式分发需要可用的 Developer ID Application 身份和已经保存在钥匙串中的 notarytool 配置。可用 `security find-identity -v -p codesigning` 检查本机身份。凭据保存在钥匙串中。

下列命令会将签名后的 DMG 提交给 Apple，仅在确认正式分发时执行。示例中的名称需替换为实际身份和钥匙串配置名。

```sh
XPIX_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" \
XPIX_NOTARY_PROFILE="pixora-notary" \
make dmg
```

脚本会等待公证结果、装订并验证票据、执行 Gatekeeper 检查，最后写入 SHA-256 文件。只设置签名身份会跳过公证。只设置公证配置会在构建前退出。`XPIX_SKIP_BUILD=1` 可复用已核对的本地构建，版本和架构检查无法识别同一版本下的过期源码，正式打包请保留默认重建流程。
