# Napoleon 发布与 Apple 公证

Napoleon 的正式分发包使用以下固定身份：

- Team ID：`JQTFJ8P2T7`
- Developer ID：`Developer ID Application: Shenzhen Hiko Technology Co., Ltd. (JQTFJ8P2T7)`
- 公证钥匙串 profile：`Hiko-notray`
- Bundle ID：`com.napoleon.Napoleon`

`Hiko-notray` 保存 Hiko 开发团队的 App Store Connect API 凭据，不绑定具体 App 的 Bundle ID，因此同一团队的 App 可以复用。不要把 API Key、`.p8`、证书私钥或钥匙串内容放进仓库。

## 本地预览

打包需要 `create-dmg`（`brew install create-dmg`）和图形登录会话。首次运行时，允许打包工具通过 Finder 设置窗口布局。发布说明脚本使用 Python 3.9 或更高版本。

```bash
script/package_release.sh --preview
```

这个命令在 `build/installer.XXXXXX/` 下生成已签名的通用 DMG，不访问公证服务、不生成发布清单，也不改动 `build/dist`。挂载后检查图标、拖放箭头和应用程序文件夹。打开 Finder 的路径栏时，底部滚轮仍应完整可见。

DMG 底图与更新窗口插图由 `script/dmg_background.swift` 复用 App 图标图层生成。修改设计后，在项目根目录运行 `swift script/dmg_background.swift --update`，将更新后的 `UpdateViewer.imageset` 一起纳入版本管理。

## 发布

先更新 `project.yml` 中的 `CFBundleShortVersionString`。将 GitHub 发布说明按下方「官网」列出的语言标题写入 `release.md`，每条改动单独一行，以 `- ` 开头。然后运行

```bash
script/package_release.sh --notes release.md
```

脚本会依次执行通用 Release 构建、由内到外的 Developer ID 签名、Hardened Runtime/timestamp 验证、DMG 制作与签名、公证、staple、Gatekeeper 验证和 SHA-256 计算。它不会创建或上传 GitHub Release。

若 30 分钟后仍为 `In Progress`，脚本以状态码 2 退出并保留 Submission ID。不要重新提交同一 DMG，使用：

```bash
script/package_release.sh --resume <submission-id> --notes release.md
```

只有 profile 丢失、钥匙串被重置或更换 Mac 时，才重新执行 `notarytool store-credentials`。日常发版不需要 `.p8`。

脚本会在封装 DMG 前校验临时 App 及全部嵌套代码。最终上传前再确认：

```bash
xcrun stapler validate build/dist/Napoleon-<version>.dmg
spctl --assess --type open --context context:primary-signature --verbose=4 build/dist/Napoleon-<version>.dmg
shasum -a 256 build/dist/Napoleon-<version>.dmg
```

## 应用内更新

公证与 Gatekeeper 验证通过后，脚本用 SwiftPM 自带的 Sparkle 工具为最终 DMG 生成并验证签名后的 `build/dist/appcast.xml`，同时生成供旧版检查更新的 `build/dist/update.json`。使用 `--resume` 完成公证时也会生成这两个文件。

`--notes` 会把各语言的纯文本说明嵌入清单，随后重新签名并验证。继续公证时请传入同一个文件。省略该参数时，更新窗口只显示版本和操作按钮。

将同一构建的 DMG、`appcast.xml` 和 `update.json` 上传到同一个 GitHub Release 草稿，确认标签为 `v<version>`，再发布为最新正式版。Sparkle 从 GitHub 的 `releases/latest/download/appcast.xml` 读取更新，通过递增的 `CFBundleVersion` 比较版本。发布后检查该地址是否返回新清单。对 DMG 或 appcast 作任何改动后都需要重新签名。

Sparkle 私钥存在发布 Mac 的登录钥匙串，账户名为 `com.napoleon.Napoleon`。`project.yml` 仅包含公钥。钥匙串首次提示时，允许 Sparkle 的 `generate_appcast` 和 `sign_update` 使用该条目。换机发布时迁移现有私钥，再运行打包脚本。

旧版用户需先在「设置 → 关于」手动检查一次，或从 DMG 安装支持自动检查的版本。新版默认每天检查。点按菜单栏中的 Napoleon 可随时「检查更新」。图标旁的圆点表示有可用更新，点按「查看更新」可打开更新窗口。在「设置 → 关于」可改为自动下载并在退出时安装，也可以关闭自动检查。

回归测试用本机临时 HTTP 服务和一次性密钥校验后台检查与更新窗口。运行 `xcodebuild -project Napoleon.xcodeproj -scheme Napoleon -destination 'platform=macOS' test`、`bash Tests/Release/package_release_test.sh` 和 `python3 -B Tests/Release/test_appcast_notes.py`。

## 官网

上传上述三个文件并补齐五种语言的 Release Notes（`## 中文`、`## English`、`## 繁體中文`、`## Français`、`## 日本語`）后，按现有方式用 GitHub 网页或本地 `gh` 发布正式版。[Deploy website](https://github.com/ryekee/Napoleon/actions/workflows/website.yml) 会读取正式 Release，更新五种语言的更新日志、首页版本和下载地址，检查通过后部署到 Cloudflare。草稿、预发布和单独推送 tag 不触发部署。

修订已发布的说明后，可以在 Actions 手动重跑并勾选部署，无需重新发布 App。首次凭据配置和翻译规则见[官网维护说明](site/README.md#deploy)。
