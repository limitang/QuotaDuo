# Quota Duo

在 Mac 菜单栏看 AI 额度，悬停查看还要多久重置。<br>
Track one or two AI quotas and reset times in the macOS menu bar. Chinese interface.

**[下载 Mac 预览版 0.1.0 · DMG](https://github.com/limitang/QuotaDuo/raw/main/downloads/Quota-Duo-0.1.0-arm64.dmg)**　·　[SHA-256](downloads/Quota-Duo-0.1.0-arm64.dmg.sha256)　·　[更新记录](CHANGELOG.md)　·　[数据与权限](PRIVACY.md)

仅适用于 Apple 芯片，最低 macOS 13。此预览版使用临时签名，未经 Apple 公证，系统可能阻止首次打开。也可以按下文从源码构建。

<p align="center">
  <img src="docs/duo.png" width="306" alt="Codex 和 Claude Code 的双项卡片，分别显示短周期和周额度">
</p>

| 想查看什么 | 怎么操作 |
| --- | --- |
| 还剩多少 | 看菜单栏中的服务简写和百分比。悬停查看详细卡片，移开即收起。 |
| 什么时候恢复 | 查看进度条下方的重置信息。Codex 的蓝色重置次数可以点开查看，不会消耗次数。 |
| 只看一项 | 在设置里把「显示位置 2」改成「不显示」，卡片会自动缩短。 |
| 额度恢复后再继续 | 右键点击桌面卡片，选择「额度恢复提醒」，允许通知并保持应用运行。 |

<details>
<summary>查看动图 · 双项、单项和收起状态</summary>

<img src="docs/modes.gif" width="360" alt="同一张卡片在双项、单项和收起状态之间切换">

</details>

图片由应用的 SwiftUI 界面使用示例数据渲染。各平台的百分比对应各自的额度周期，不能直接换算成相同的 token 数量。

## 安装与首次启动

打开 DMG，将 **Quota Duo** 拖到 **Applications**。如果已经有同名应用，请先保留原版本。启动后在菜单栏找到百分比，进入「设置…」选择服务。连接前请阅读[数据与权限](PRIVACY.md)，尤其是本机登录信息和命令行配置的使用方式。

**Apple Silicon only · macOS 13+ · ad hoc signed, not notarized.** macOS may block launch. Review the source and build locally if preferred.

## Build locally / 本地构建

Use macOS 13 or later, with Xcode or the Command Line Tools installed. Run these commands from the repository root.

```sh
bash test.sh
bash build.sh
open "build/Quota Duo.app"
```

The scripts only build inside this directory. For a signed local build, set SIGN_ID to your own code signing identity before building. This preview has been built locally on Apple Silicon. Public notarized binaries and Intel compatibility are unverified.

## First use / 第一次使用

Click the menu bar percentages and choose **设置…**. Pick a service in **显示位置 1** and a second service or **不显示** in **显示位置 2**. Check **同步状态** before relying on the displayed percentages.

| 来源 | 使用条件 |
| --- | --- |
| Codex | 本机已登录，且有可读取的本地登录文件。当前实验接入依赖服务端接口，服务变化可能导致读取失败。 |
| Gemini | 需要已登录且运行中的 Antigravity 桌面版。数据对应 Antigravity 提供的额度。 |
| Claude Code | 在设置里连接后使用一次 Claude Code。已有自定义状态栏时需保留原配置。 |
| Grok Bot | 在同步状态中选择浏览器登录。 |
| Muse | 打开用量窗口，按提示读取用量。 |
| Muse Code | 安装并登录对应命令行程序，必要时手动选取程序。 |

Right-click the floating card and choose **额度恢复提醒**. Select a source and allow notifications. Keep the app running. A new reading at least one percentage point above the lowest observed balance triggers a single notification for the selected window. The same menu cancels it. A notification is not proof of a full reset.

## Limitations and reporting

These integrations are experimental. Some require another app to be running or usage data to be reported by a command-line tool. Availability and reset windows vary by account. See [Privacy](PRIVACY.md) before connecting accounts.

For a bug report, include your macOS version, selected service, expected result and observed behavior. Remove names, authentication details, account identifiers and private screenshots. To contribute a parser fix, include a synthetic fixture and run both scripts above.

## Attribution

GrokUsage-derived code and resources retain their [MIT notice](LICENSE-GrokUsage). Quota Duo is an independent project.

## License

Quota Duo is available under the [MIT License](LICENSE). Retain the third-party copyright and permission notice in [LICENSE-GrokUsage](LICENSE-GrokUsage) when redistributing the corresponding files.
