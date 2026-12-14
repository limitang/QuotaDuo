# Data handling / 数据与权限

Quota Duo runs on your Mac. There is no Quota Duo analytics backend. The app communicates with selected providers or reads the results reported by their clients.

- Codex reads local login information from CODEX_HOME or ~/.codex/auth.json to request usage and reset credit information from chatgpt.com. The app uses the account's access token for these requests.
- Gemini reads the local Antigravity service configuration and sends quota requests to the running service on loopback. Claude Code can invoke Quota Duo as a status-line command when you choose to connect. Connecting writes to the CLI settings. Back up custom settings before connecting.
- Grok Bot uses a browser sign-in through Cursor and stores its own credentials in the macOS Keychain. Usage requests go to Cursor services.
- Muse can read the desktop usage interface with Accessibility permission or use the usage window. Muse Code runs the selected local executable. Only select a program you trust.
- Quota snapshots are stored under ~/Library/Application Support/Quota Duo OSS/Quota Snapshots. Preferences and pending recovery reminders use the app's local defaults. A pending reminder keeps its service in the refresh list until cancelled or delivered, even when removed from the card.
- To disconnect, cancel reminders and deselect the service. For CLI integrations, remove only the Quota Duo status-line entry or restore the previous settings. To clear locally stored Grok Bot credentials, look for io.github.limitang.quota-duo.bot in Keychain Access.

请勿在公开反馈中提交登录文件、系统钥匙串内容、完整的服务响应、真实账户标识或未遮挡的私人截图。测试用例请使用虚构数据。
