import AppKit
import ApplicationServices
import Foundation
import WebKit

enum MuseCodeQuota {
    enum Failure: Error { case unavailable, timedOut }

    static var executable: URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let commonPaths = [
            home.appendingPathComponent(".local/bin").path,
            home.appendingPathComponent(".muse/bin").path,
            "/opt/homebrew/bin", "/usr/local/bin"
        ]
        let path = ProcessInfo.processInfo.environment["PATH"]?.split(separator:":").map(String.init) ?? []
        return (commonPaths + path.filter { $0.hasPrefix("/") }).lazy.map {
            URL(fileURLWithPath:$0,isDirectory:true).appendingPathComponent("muse")
        }.first { FileManager.default.isExecutableFile(atPath:$0.path) }
    }

    static func fetch(executable: URL) async throws -> StatusLineQuota {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos:.utility).async {
                continuation.resume(with:Result { try readUsage(executable:executable) })
            }
        }
    }

    private static func readUsage(executable: URL) throws -> StatusLineQuota {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("quota-duo-muse-" + UUID().uuidString)
        try fm.createDirectory(at:scratch,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:scratch) }
        let output = scratch.appendingPathComponent("usage.json")
        try Data().write(to:output)
        let writer = try FileHandle(forWritingTo:output)
        defer { try? writer.close() }

        let process = Process()
        let finished = DispatchSemaphore(value:0)
        process.executableURL = executable
        process.arguments = ["usage","--json"]
        process.currentDirectoryURL = fm.homeDirectoryForCurrentUser
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = writer
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        if finished.wait(timeout:.now() + 12) == .timedOut {
            if process.isRunning { process.terminate() }
            if finished.wait(timeout:.now() + 1) == .timedOut, process.isRunning {
                kill(process.processIdentifier,SIGKILL)
            }
            throw Failure.timedOut
        }
        guard process.terminationStatus == 0,
              let size = try? output.resourceValues(forKeys:[.fileSizeKey]).fileSize, size < 256_000,
              let quota = parse(try Data(contentsOf:output)) else { throw Failure.unavailable }
        return quota
    }

    static func parse(_ data: Data, now: Date = Date()) -> StatusLineQuota? {
        guard let root = (try? JSONSerialization.jsonObject(with:data)) as? [String:Any],
              let allowance = root["allowance"] as? [String:Any],
              let asOf = (allowance["asOfMs"] ?? allowance["as_of_ms"]) as? Double,
              asOf.isFinite, asOf > 0 else { return nil }
        func window(_ key: String) -> StatusLineQuota.Window? {
            guard let block = allowance[key] as? [String:Any],
                  let used = (block["usedPercent"] ?? block["used_percent"]) as? Double,
                  used.isFinite, used >= 0 else { return nil }
            let resetMs = (block["resetsAtMs"] ?? block["resets_at_ms"]) as? Double
            let reset = resetMs.flatMap { $0.isFinite && $0 > 0 ? Date(timeIntervalSince1970:$0 / 1000) : nil }
            return StatusLineQuota.Window(remaining:max(0,100-used),reset:reset)
        }
        let short = window("window")
        let week = window("weekly")
        guard short != nil || week != nil else { return nil }
        return StatusLineQuota(short:short,week:week,updated:min(now,Date(timeIntervalSince1970:asOf / 1000)))
    }
}

enum MuseWebQuota {
    static let homepage = URL(string:"https://muse.ai/")!
    static let help = URL(string:"https://www.meta.com/help/subscriptions/28153473374286914/")!
    private static let cacheURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Quota Duo OSS/Quota Snapshots/muse-web.json")

    static func load() -> StatusLineQuota? {
        guard let data = try? Data(contentsOf:cacheURL) else { return nil }
        return try? JSONDecoder().decode(StatusLineQuota.self,from:data)
    }

    static func save(_ quota: StatusLineQuota) throws {
        try FileManager.default.createDirectory(at:cacheURL.deletingLastPathComponent(),
                                                withIntermediateDirectories:true,
                                                attributes:[.posixPermissions:0o700])
        try JSONEncoder().encode(quota).write(to:cacheURL,options:.atomic)
    }

    static func parse(_ payload: [String:Any], now: Date = Date()) -> StatusLineQuota? {
        guard let used = payload["used"] as? Double, used.isFinite, (0...100).contains(used) else { return nil }
        let label = (payload["resetLabel"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(80)) }
        let date = (payload["resetISO"] as? String).flatMap { ISO8601DateFormatter().date(from:$0) }
        let week = StatusLineQuota.Window(remaining:100-used,reset:date,resetLabel:label)
        return StatusLineQuota(short:nil,week:week,updated:now)
    }

    static func parseCopiedUsage(_ text: String) -> StatusLineQuota? {
        let text = String(text.prefix(2_000))
        func captures(_ pattern: String) -> [[String]] {
            let expression = try! NSRegularExpression(pattern:pattern,options:.caseInsensitive)
            return expression.matches(in:text,range:NSRange(text.startIndex...,in:text)).map { match in
                (1..<match.numberOfRanges).compactMap { index in Range(match.range(at:index),in:text).map { String(text[$0]) } }
            }
        }
        guard !captures(#"\bweekly\b[^\r\n]{0,50}|(?:每[週周]|本[週周]|[週周])(?:使用量|用量|額度|额度|限額|限额)"#).isEmpty else { return nil }
        let percentages = captures(#"(\d{1,3}(?:[.,]\d+)?)\s*[%％]\s*(?:used|已使用|已用)|(?:used|已使用|已用)\s*[:：]?\s*(\d{1,3}(?:[.,]\d+)?)\s*[%％]"#)
        guard percentages.count == 1, let value = percentages.first?.first,
              let used = Double(value.replacingOccurrences(of:",",with:".")) else { return nil }
        let resetLabel = captures(#"(?:resets?\s*(?:(?:on|at)\s+)?|重[置設](?:时间|時間)?|刷新(?:时间|時間)?)\s*[:：]?\s*([^\r\n]{1,80})"#).first?.first ?? ""
        return parse(["used":used,"resetLabel":resetLabel])
    }

    // Inspect only the signed-in site's settings dialog. Page text and credentials stay in WebKit.
    static let extractUsage = #"""
    (() => {
      if (location.protocol !== 'https:' || !['muse.ai','www.muse.ai'].includes(location.hostname)) return null;
      const visible = node => node.getClientRects().length && getComputedStyle(node).visibility === 'visible';
      const scopes = [...document.querySelectorAll('[role="dialog"], dialog[open]')].filter(visible);
      if (/^\/settings(?:\/|$)/i.test(location.pathname)) {
        scopes.push(...[...document.querySelectorAll('main')].filter(visible));
      }
      const weeklyPattern = /(?:weekly\s+(?:usage|limit|allowance|quota)|(?:weekly|week)\s+resets?|(?:每[週周]|本[週周]|[週周])(?:使用量|用量|額度|额度|限額|限额))/i;
      const usedPattern = /(\d{1,3}(?:[.,]\d+)?)\s*[%％]\s*(?:used|已使用|已用)|(?:used|已使用|已用)\s*[:：]?\s*(\d{1,3}(?:[.,]\d+)?)\s*[%％]/i;
      for (const scope of scopes) {
        const nodes = scope.querySelectorAll('p,span,div,section,[role="group"]');
        for (const node of nodes) {
          if (!visible(node)) continue;
          const small = node.innerText?.trim() || '';
          if (!small || small.length > 180 || !weeklyPattern.test(small)) continue;
          for (let box = node, depth = 0; box && scope.contains(box) && depth < 4; box = box.parentElement, depth++) {
            const text = box.innerText?.trim() || '';
            if (text.length > 330) break;
            const matches = [...text.matchAll(new RegExp(usedPattern.source, 'gi'))];
            if (matches.length !== 1) continue;
            const used = Number((matches[0][1] || matches[0][2]).replace(',', '.'));
            if (!Number.isFinite(used) || used < 0 || used > 100) continue;
            const resetLine = small.split(/\n/).find(line => /resets?|重[置設]|刷新/i.test(line)) ||
              text.split(/\n/).find(line => /resets?|重[置設]|刷新/i.test(line));
            const label = (resetLine || '').replace(/^.*?(?:resets?\s*(?:on|at)?|重[置設](?:时间|時間)?|刷新(?:时间|時間)?)\s*[:：]?\s*/i, '');
            return { used, resetISO: box.querySelector('time[datetime]')?.dateTime || '', resetLabel:label.slice(0,80) };
          }
        }
      }
      return null;
    })()
    """#
}

@MainActor enum MuseDesktopQuota {
    enum Failure: LocalizedError {
        case permission, appClosed, usageUnavailable
        var errorDescription: String? {
            switch self {
            case .permission: return "请在系统设置 → 隐私与安全性 → 辅助功能中允许 Quota Duo，然后再次点击读取。"
            case .appClosed: return "请先打开 Muse 桌面版。"
            case .usageUnavailable: return "请在 Muse 里打开「设置 → 通用」，让「使用情况」保持显示，再点读取。"
            }
        }
    }

    static func read() throws -> StatusLineQuota {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String:true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options) else { throw Failure.permission }
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier:"com.meta.endo").first else {
            throw Failure.appClosed
        }
        let application = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(application,0.4)
        let settingsNames: Set<String> = ["设置","設定","Settings"]
        let quotaHeadings: Set<String> = ["使用情况","使用情況","用量","Usage"]
        var queue = children(application,kAXWindowsAttribute)
        var index = 0
        while index < queue.count && index < 120 {
            let node = queue[index]
            index += 1
            let role = string(node,kAXRoleAttribute)
            let title = string(node,kAXTitleAttribute)
            let description = string(node,kAXDescriptionAttribute)
            guard role != kAXStaticTextRole, role != kAXButtonRole, role != "AXLink",
                  !["聊天消息","聊天訊息","Chat messages"].contains(description) else { continue }
            let nested = children(node,kAXChildrenAttribute)
            if [kAXGroupRole,"AXDialog"].contains(role), settingsNames.contains(title) || settingsNames.contains(description) {
                let labels = usageLabels(nested)
                if labels.contains(where:quotaHeadings.contains),
                   let reading = MuseWebQuota.parseCopiedUsage(labels.joined(separator:"\n")) {
                    return reading
                }
            }
            queue.append(contentsOf:nested)
        }
        throw Failure.usageUnavailable
    }

    private static func usageLabels(_ nodes: [AXUIElement], depth: Int = 0) -> [String] {
        guard depth < 4 else { return [] }
        return nodes.flatMap { node -> [String] in
            switch string(node,kAXRoleAttribute) {
            case kAXStaticTextRole:
                let value = string(node,kAXValueAttribute)
                return value.isEmpty ? [string(node,kAXTitleAttribute)] : [value]
            case kAXGroupRole, "AXHeading":
                return usageLabels(children(node,kAXChildrenAttribute),depth:depth+1)
            default: return []
            }
        }
    }

    private static func string(_ node: AXUIElement, _ attribute: String) -> String {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node,attribute as CFString,&value) == .success else { return "" }
        return value as? String ?? ""
    }

    private static func children(_ node: AXUIElement, _ attribute: String) -> [AXUIElement] {
        var value: CFArray?
        guard AXUIElementCopyAttributeValues(node,attribute as CFString,0,90,&value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }
}

@MainActor final class MuseWebWindow: NSWindowController, WKNavigationDelegate, WKUIDelegate {
    private let browser = WKWebView()
    private let status = NSTextField(wrappingLabelWithString:"登录 Muse 后，打开左下角菜单 → 设置 → 用量，再点「读取用量」。")
    private let saveQuota: (StatusLineQuota) -> Void

    init(saveQuota: @escaping (StatusLineQuota) -> Void) {
        self.saveQuota = saveQuota
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:800,height:640),
                              styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
        super.init(window:window)
        window.title = "Muse 网页用量"
        window.minSize = NSSize(width:520,height:380)
        window.isReleasedWhenClosed = false
        let read = NSButton(title:"读取用量",target:self,action:#selector(readUsage))
        let home = NSButton(title:"重新加载",target:self,action:#selector(loadHomepage))
        let openBrowser = NSButton(title:"在浏览器打开",target:self,action:#selector(openInBrowser))
        let paste = NSButton(title:"粘贴用量",target:self,action:#selector(pasteUsage))
        status.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let desktop = NSButton(title:"读取桌面版",target:self,action:#selector(readDesktopUsage))
        let actions = NSStackView(views:[desktop,home,openBrowser,paste,read])
        actions.spacing = 8
        let toolbar = NSStackView(views:[status,actions])
        toolbar.orientation = .vertical
        toolbar.alignment = .leading
        toolbar.spacing = 10
        toolbar.edgeInsets = NSEdgeInsets(top:9,left:12,bottom:9,right:12)
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        browser.navigationDelegate = self
        browser.uiDelegate = self
        browser.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(toolbar)
        content.addSubview(browser)
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo:content.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo:content.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo:content.trailingAnchor),
            browser.topAnchor.constraint(equalTo:toolbar.bottomAnchor),
            browser.leadingAnchor.constraint(equalTo:content.leadingAnchor),
            browser.trailingAnchor.constraint(equalTo:content.trailingAnchor),
            browser.bottomAnchor.constraint(equalTo:content.bottomAnchor)
        ])
        window.contentView = content
        window.center()
        loadHomepage()
    }

    required init?(coder: NSCoder) { nil }

    @objc private func loadHomepage() {
        status.stringValue = "正在打开 Muse…"
        browser.load(URLRequest(url:MuseWebQuota.homepage))
    }

    @objc private func openInBrowser() {
        NSWorkspace.shared.open(MuseWebQuota.homepage)
        status.stringValue = "在浏览器打开 Muse 的「设置 → 用量」，复制周额度及已用百分比，再点「粘贴用量」。"
    }

    @objc private func pasteUsage() {
        guard let text = NSPasteboard.general.string(forType:.string),
              let quota = MuseWebQuota.parseCopiedUsage(text) else {
            status.stringValue = "请复制周额度和已用百分比，补充额度请单独留在网页查看。"
            return
        }
        store(quota)
    }

    @objc private func readDesktopUsage() {
        do { store(try MuseDesktopQuota.read()) }
        catch { status.stringValue = error.localizedDescription }
    }

    @objc private func readUsage() {
        Task {
            guard let quota = await currentQuota() else {
                status.stringValue = "暂未识别到周额度。请先打开 Muse「设置 → 用量」，或确认登录已完成。"
                return
            }
            store(quota)
        }
    }

    private func store(_ quota: StatusLineQuota) {
        do {
            try MuseWebQuota.save(quota)
            saveQuota(quota)
            status.stringValue = "已读取 Muse 周额度。"
        } catch {
            status.stringValue = "已读取周额度，暂时无法保存。"
        }
    }

    func currentQuota() async -> StatusLineQuota? {
        guard window?.isVisible == true else { return nil }
        guard let payload = (try? await browser.evaluateJavaScript(MuseWebQuota.extractUsage)) as? [String:Any] else { return nil }
        return MuseWebQuota.parse(payload)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url, Self.canOpen(url) {
            webView.load(navigationAction.request)
        }
        return nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.targetFrame?.isMainFrame != false, let url = action.request.url else { return .allow }
        return Self.canOpen(url) ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        status.stringValue = "登录后打开「设置 → 用量」，再点「读取用量」。"
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as? URLError)?.code != .cancelled {
            status.stringValue = "Muse 网页加载失败。可以重试，或在浏览器打开并粘贴用量。"
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        self.webView(webView,didFailProvisionalNavigation:navigation,withError:error)
    }

    private static func canOpen(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host?.lowercased() else { return false }
        return ["muse.ai","www.muse.ai","meta.com","www.meta.com","auth.meta.com",
                "accountscenter.meta.com","facebook.com","www.facebook.com",
                "instagram.com","www.instagram.com"].contains(host)
    }
}
