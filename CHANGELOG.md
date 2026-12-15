# Quota Duo · 更新记录

## 0.1.0 · 2026-12-15 · Apple Silicon 预览版

首次提供 [Mac 磁盘映像](https://github.com/limitang/QuotaDuo/raw/main/downloads/Quota-Duo-0.1.0-arm64.dmg)。应用来自[首批公开源码](https://github.com/limitang/QuotaDuo/commit/5e39894827de1e0a4ad2a1310b11d821a10dc455)，本次主要补齐分发文件、界面演示和文档。

- 在菜单栏或悬浮卡片中查看一项或两项服务的余额。可选 Codex、Claude Code、Gemini（Antigravity）、Grok Bot、Muse 和 Muse Code。
- 按来源显示可用的短周期和周额度、重置时间。Codex 提供重置机会时可点开查看详情。
- 可为选中的服务设置一次性额度恢复提醒，需保持应用运行。

**验证范围**　Apple 芯片 Mac 上已运行额度解析测试、颜色边界自检和挂载后的应用自检。仅临时签名，未经 Apple 公证。没有逐一验证全部服务的真实账号，也未验证 Intel 或所有 macOS 版本。

## 公开前的开发历程

以下根据本地开发备份和界面迭代记录整理。日期表示开发阶段，没有为早期工作补造版本号或 Git 提交。

| 时间 | 解决的问题 |
| --- | --- |
| 2026 年 11 月上旬 | 把两项额度放进同一张卡片，调整主数字、重置倒计时和进度条颜色。收起时保留小方卡。 |
| 11 月中下旬 | 菜单栏改用简写和百分比，支持悬停预览、点击刷新以及独立的重置机会弹窗。加入可选位置和单项布局，扩展 Claude Code 与 Muse 等来源。 |
| 12 月上旬 | 调整 Antigravity 读取和缓存，区分短周期与周额度，加入一次性恢复提醒。 |
| 12 月 14 日 | 公开 MIT 许可、源码、构建脚本、额度测试与隐私说明。 |

[返回使用说明](README.md)
