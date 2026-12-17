# Pixora 0.3.0 发布清单

[用户更新说明](../README.md#030-更新说明) · [开发指南](../Native/README.md) · [后续规划](ROADMAP.md)

**2026-12-17 · 构建 3 · [0.3.0 RC 1 预发行版](https://github.com/bytezr/xpix/releases/tag/v0.3.0-rc.1)**。本次发布 Pixora.app，使用 ad-hoc 签名，未经 Apple 公证。`xpix` CLI 维持 0.1.0，独立构建。

[RC 1 的测试、构建和打包](https://github.com/bytezr/xpix/actions/runs/49965231690/job/154009911240)均已通过。自动发布时查询标签的路径有误，已手动发布该次构建的 DMG 和校验文件，并复核公开下载。后续发布请使用包含标签查询修复的提交。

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

## 正式发布前

- [ ] 在 macOS 14 和 Intel 真机完成启动、目录授权、扫描、挑片、编辑和导出验证。复测最小窗口、跨页键盘操作和 VoiceOver。
- [ ] 用旧版建立资料库并执行「文件 → 备份资料库…」。单独保存原片和 XMP。实际安装新版后检查评分、旗标、关键词、编辑、重启和备份恢复。旧版应用不能直接打开版本 4 索引，回退需要兼容的旧索引备份。
- [ ] 用授权的本地样张运行 `XPIX_RAW_DIR=/absolute/path/to/RAW make native-test` 和 `XPIX_RAW_DIR=/absolute/path/to/RAW make integration`。复查 [RAW 实测报告](SWIFT-RAW-VALIDATION.md) 中的 Sony ARW 边缘问题。未覆盖的机型、外接盘重连、NAS 中断及大图库性能应保留为已知限制。
- [ ] 复核待发布的源码与生成工程，确认不包含私有照片、凭据及 `artifacts/`。确认远端 CI 通过。
- [ ] 使用 Developer ID 对最终版本签名，完成公证并复验下载后的安装和启动。签名与公证会改变文件摘要，发布时应配对使用同一轮生成的两个文件。
- [ ] 核准版本和更新说明后，创建对应标签，将 DMG 与 `.dmg.sha256` 一同发布。更新首页的发布状态和下载入口。

## GitHub 自动发布

[Swift macOS](../.github/workflows/swift.yml) 将构建和发布分成两个作业。macOS 作业负责测试、打包和计算摘要。仅发布作业拥有 `contents: write`，使用 GitHub 自带的 `GITHUB_TOKEN` 创建 Release，无需另配个人访问令牌。

| 触发方式 | 结果 |
| --- | --- |
| 分支推送或 Pull Request | 执行测试、构建和 DMG 校验 |
| [Actions → Swift macOS](https://github.com/bytezr/xpix/actions/workflows/swift.yml) → Run workflow | 生成 `pixora-macos` 测试包供下载，不创建标签或 Release |
| 推送 `v0.3.0-rc.2` 等新候选标签 | 使用 ad-hoc 签名，创建标有未公证提示的 Pre-release，不标为 Latest |
| 推送 `v0.3.0` | Developer ID 签名与 Apple 公证通过后创建正式 Release，缺少凭据时直接失败 |

### 一次性配置

1. 将工作流与配套脚本合入 GitHub 的 `main`。确认仓库已启用 Actions，并允许工作流为 Release 申请 `contents: write` 权限。
2. 在仓库规则中限制 `v*` 标签的创建、更新和删除权限，避免非发布人员触发发布。正式版使用的凭据只应交给可信的工作流。
3. 如需正式发布，在 [Settings → Secrets and variables → Actions](https://github.com/bytezr/xpix/settings/secrets/actions) 中创建以下 Repository secrets。预发行版和手动测试无需这些 Apple 凭据。

| 名称 | 值 |
| --- | --- |
| `MACOS_CERTIFICATE_BASE64` | 包含私钥的 Developer ID Application 证书 `.p12` 的 Base64 文本。可用 `base64 -i /path/to/DeveloperID.p12 \| pbcopy` 复制到剪贴板 |
| `MACOS_CERTIFICATE_PASSWORD` | 导出 `.p12` 时设置的密码 |
| `APPLE_ID` | 用于 Apple 公证的 Apple 账户邮箱 |
| `APPLE_TEAM_ID` | 与证书匹配的 Apple Developer 团队 ID |
| `APPLE_APP_PASSWORD` | 用于公证的 Apple 账户专用密码，请勿填写账户登录密码 |

[签名脚本](../scripts/sign-release.sh) 仅在正式版打包步骤读取凭据，为本次任务创建临时钥匙串，完成后删除。不要将证书、私钥或密码提交到仓库。

### 发布一个版本

先更新 `Native/project.yml` 的版本和构建号，同步生成的 Xcode 工程。在 [README](../README.md) 中使用 `## 0.3.0 更新说明` 这样的二级标题，每条更新用 `- ` 开头并写在独立一行。合入 `main` 后，确认目标提交已通过 CI。

以下以第二个候选版为例。标签必须指向已进入 `main` 的提交，版本号必须与 `MARKETING_VERSION` 一致。已发布的标签保留原指向。

```sh
git switch main
git pull --ff-only origin main
python3 scripts/release-notes.py v0.3.0-rc.2
git tag -a v0.3.0-rc.2 -m "Pixora 0.3.0 RC 2"
git push origin refs/tags/v0.3.0-rc.2
```

测试版验收完毕并确认签名配置后，可以对同一提交发布正式版。若源码已修改，应先发布并验证下一个候选标签。

```sh
git tag -a v0.3.0 -m "Pixora 0.3.0" 'v0.3.0-rc.2^{commit}'
git push origin refs/tags/v0.3.0
```

在 [Actions](https://github.com/bytezr/xpix/actions/workflows/swift.yml) 查看进度，在 [Releases](https://github.com/bytezr/xpix/releases) 核对说明和两个附件。发布作业会复核标签指向与文件摘要。已有同名 Release 时创建操作会失败，不会覆盖已有附件。若仅凭据配置错误，修正后可重跑原任务。签名和公证会改变摘要，测试版与正式版的校验文件不能互换。

工作流使用 [GitHub 标签过滤](https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-syntax#onpushbranchestagsbranches-ignoretags-ignore) 和 [gh release create](https://cli.github.com/manual/gh_release_create)。证书与公证配置可参考 [GitHub 的 macOS 签名指南](https://docs.github.com/en/actions/how-tos/deploy/deploy-to-third-party-platforms/sign-xcode-applications) 和 [Apple 公证指南](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)。

## 本机手动签名与公证

默认 `make dmg` 使用本地 ad-hoc 签名。正式分发需要可用的 Developer ID Application 身份和已经保存在钥匙串中的 notarytool 配置。可用 `security find-identity -v -p codesigning` 检查本机身份。凭据保存在钥匙串中。

下列命令会将签名后的 DMG 提交给 Apple，仅在确认正式分发时执行。示例中的名称需替换为实际身份和钥匙串配置名。

```sh
XPIX_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" \
XPIX_NOTARY_PROFILE="pixora-notary" \
make dmg
```

脚本会等待公证结果、装订并验证票据、执行 Gatekeeper 检查，最后写入 SHA-256 文件。只设置签名身份会跳过公证。只设置公证配置会在构建前退出。`XPIX_SKIP_BUILD=1` 可复用已核对的本地构建，版本和架构检查无法识别同一版本下的过期源码，正式打包请保留默认重建流程。
