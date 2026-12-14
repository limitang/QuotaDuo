# Quota Duo

A macOS menu bar and floating card for comparing remaining AI subscriptions' quotas. Choose one or two sources, see reset times, and request a one-time notification when a quota recovers. The interface is in Simplified Chinese.

Quota Duo 是一款 macOS 菜单栏和桌面悬浮卡片工具。它展示一个或两个服务的剩余额度、可用的重置时间和最近同步状态。不同服务的百分比各自对应其提供的额度周期，不能直接换算为同样的 token 数量。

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
