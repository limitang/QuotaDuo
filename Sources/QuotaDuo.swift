import AppKit
import SwiftUI
import UserNotifications

struct CodexReading {
    var short: Double?
    var week: Double?
    var shortReset: Date?
    var weekReset: Date?
    var credits: Int?
    var creditExpirations: [Date] = []
    var updated = Date()
}
enum ReadError: Error { case login, response, http(Int) }
enum CodexReader {
    static func fetch() async throws -> CodexReading {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let dir = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".codex")
        let raw = try Data(contentsOf: dir.appendingPathComponent("auth.json"))
        guard let root = try JSONSerialization.jsonObject(with: raw) as? [String:Any] else { throw ReadError.login }
        let tokens = root["tokens"] as? [String:Any] ?? root
        guard let token = tokens["access_token"] as? String else { throw ReadError.login }
        var account = tokens["account_id"] as? String
        if account == nil {
            let parts = token.split(separator: ".")
            if parts.count > 1 {
                var b = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
                b += String(repeating: "=", count: (4-b.count%4)%4)
                if let data = Data(base64Encoded: b), let jwt = try? JSONSerialization.jsonObject(with: data) as? [String:Any] {
                    account = (jwt["https://api.openai.com/auth"] as? [String:Any])?["chatgpt_account_id"] as? String ?? jwt["chatgpt_account_id"] as? String
                }
            }
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12; config.timeoutIntervalForResource = 18
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        func get(_ path: String) async throws -> [String:Any] {
            var req = URLRequest(url: URL(string: "https://chatgpt.com/backend-api/wham/" + path)!)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            req.setValue(account, forHTTPHeaderField: "ChatGPT-Account-Id")
            req.setValue("Codex Desktop", forHTTPHeaderField: "originator")
            req.setValue("CODEX", forHTTPHeaderField: "OAI-Product-Sku")
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw ReadError.http((response as? HTTPURLResponse)?.statusCode ?? 0) }
            guard data.count <= 1_048_576, let json = try JSONSerialization.jsonObject(with: data) as? [String:Any] else { throw ReadError.response }
            return json
        }
        let usage = try await get("usage")
        let limit = usage["rate_limit"] as? [String:Any] ?? usage["rateLimit"] as? [String:Any] ?? usage
        var windows: [[String:Any]] = []
        for key in ["primary_window","secondary_window","primaryWindow","secondaryWindow"] {
            if let w = limit[key] as? [String:Any] { windows.append(w) }
        }
        func window(_ duration: Int) -> [String:Any]? {
            windows.first { ($0["limit_window_seconds"] as? NSNumber)?.intValue == duration }
                ?? (duration == 18000 ? limit["primary_window"] : limit["secondary_window"]) as? [String:Any]
        }
        func remaining(_ w: [String:Any]?) -> Double? {
            guard let w else { return nil }
            let n = (w["used_percent"] as? NSNumber).map { 100-$0.doubleValue } ?? (w["remaining_percent"] as? NSNumber)?.doubleValue
            guard let n, n.isFinite else { return nil }; return min(100,max(0,n))
        }
        func reset(_ w: [String:Any]?) -> Date? {
            guard let seconds = w?["reset_at"] as? NSNumber else { return nil }; return Date(timeIntervalSince1970: seconds.doubleValue)
        }
        let short = window(18000), week = window(604800)
        guard remaining(short) != nil || remaining(week) != nil else { throw ReadError.response }
        let credits = try? await get("rate-limit-reset-credits")
        let fallback = usage["rate_limit_reset_credits"] as? [String:Any]
        func expirationDates(_ value: Any) -> [Date] {
            if let items = value as? [Any] { return items.flatMap { expirationDates($0) } }
            guard let item = value as? [String:Any] else { return [] }
            if let status = item["status"] as? String, ["used", "redeemed", "expired", "consumed"].contains(status.lowercased()) { return [] }
            var result: [Date] = []
            for key in ["expires_at", "expiresAt", "expiration_time", "expirationTime", "expires"] {
                if let n = item[key] as? NSNumber { result.append(Date(timeIntervalSince1970:n.doubleValue)); break }
                if let s = item[key] as? String {
                    let parser = ISO8601DateFormatter()
                    let date = parser.date(from:s)
                    parser.formatOptions.insert(.withFractionalSeconds)
                    if let d = date ?? parser.date(from:s) { result.append(d); break }
                }
            }
            for key in ["credits", "reset_credits", "resetCredits", "available", "items", "grants"] {
                if let nested = item[key] { result += expirationDates(nested) }
            }
            return result.filter { $0 > Date() }
        }
        return CodexReading(short: remaining(short), week: remaining(week), shortReset: reset(short), weekReset: reset(week), credits: (credits?["available_count"] as? NSNumber)?.intValue ?? (credits?["availableCount"] as? NSNumber)?.intValue ?? (fallback?["available_count"] as? NSNumber)?.intValue, creditExpirations: expirationDates(credits ?? fallback ?? [:]).sorted())
    }
}

enum DuoSource: String, CaseIterable, Identifiable {
    case codex, grok, claude, antigravity, museWeb, museCode
    var id: Self { self }
    var name: String {
        switch self {
        case .codex: return "Codex"
        case .grok: return "Grok Bot"
        case .claude, .antigravity: return StatusLineSource(rawValue:rawValue)!.name
        case .museWeb: return "Muse"
        case .museCode: return "Muse Code"
        }
    }
    var abbreviation: String {
        switch self {
        case .codex: return "C"
        case .grok: return "G"
        case .claude: return "CL"
        case .antigravity: return "GE"
        case .museWeb: return "MU"
        case .museCode: return "MC"
        }
    }
    var sectionHeight: CGFloat { self == .codex || self == .antigravity ? 126 : 109 }
}

@MainActor final class DuoModel: ObservableObject {
    private let defaults: UserDefaults
    @Published private(set) var sources: [DuoSource]
    @Published private(set) var recoveryReminders: [String:QuotaRecoveryReminder] = [:]
    @Published var codex: CodexReading?
    @Published var grok: BotUsageSnapshot?
    @Published private(set) var statusLineQuotas: [StatusLineSource:StatusLineQuota] = [:]
    @Published private(set) var antigravityStatus = "等待 Antigravity 桌面版同步"
    @Published private var antigravityDesktopQuota = AntigravityQuota.cached()
    private var checkingAntigravity = false
    @Published private(set) var museWeb = MuseWebQuota.load()
    @Published private(set) var museCode: StatusLineQuota?
    @Published private(set) var museCodeMessage = "等待 Muse Code 额度"
    var readMuseWeb: (() async -> StatusLineQuota?)?
    private var museCodeRequestInFlight = false
    @Published private(set) var codexProblem: String?
    @Published private(set) var grokProblem: String?
    var codexFailed: Bool { codexProblem != nil }
    var grokFailed: Bool { grokProblem != nil }
    @Published var busy = false
    @Published var previewShowsCredits = false
    @Published var compact = false
    @Published var keepExpanded = true
    @Published var pinned = UserDefaults.standard.object(forKey: "pinned") as? Bool ?? true
    private var needsRefreshAfterLogin = false
    var next = Date.distantPast
    var footerOffset: CGFloat {
        58 + sources.reduce(CGFloat.zero) { $0 + $1.sectionHeight } + (sources.count == 2 ? 19 : 0)
    }
    var expandedHeight: CGFloat { footerOffset + 18 }
    var hasFailure: Bool { sources.contains(where: failed) }
    var hasAllReadings: Bool {
        sources.allSatisfy { source in
            source == .codex || source == .grok ? updated(source) != nil : remaining(source) != nil
        }
    }
    var syncSummary: String {
        if busy { return "正在同步…" }
        if hasFailure { return "同步异常 · 将自动重试" }
        if !hasAllReadings { return "等待同步" }
        if sources.contains(where: { $0 != .codex && $0 != .grok }) { return "显示最近额度" }
        return sources.count == 2 ? "● 两项数据已同步" : "● 数据已同步"
    }
    var trayTitle: String {
        sources.map { "\($0.abbreviation) \(duoPercent(remaining($0)))%" }.joined(separator:" · ")
    }
    var syncTimes: String {
        sources.map { "\($0.abbreviation) \(duoDate(updated($0),format:"HH:mm"))" }.joined(separator:" · ")
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey:"quotaRecoveryReminders"),
           let saved = try? JSONDecoder().decode([String:QuotaRecoveryReminder].self,from:data) {
            recoveryReminders = saved
        }
        let saved = (defaults.stringArray(forKey:"visibleQuotaSources") ?? []).compactMap(DuoSource.init(rawValue:))
        if let first = saved.first {
            sources = [first] + Array(saved.filter { $0 != first }.prefix(1))
        } else {
            sources = [.codex,.grok]
        }
    }

    var reminderSources: [DuoSource] {
        sources + DuoSource.allCases.filter { !sources.contains($0) && recoveryReminders[$0.rawValue] != nil }
    }

    private func reminderReading(_ source: DuoSource, window: ReminderQuotaWindow) -> (remaining:Double, updated:Date)? {
        let now = Date()
        guard !failed(source), let updated = updated(source) else { return nil }
        let remaining: Double?
        switch source {
        case .codex:
            let (value, reset) = window == .fiveHour ? (codex?.short,codex?.shortReset) : (codex?.week,codex?.weekReset)
            remaining = (reset ?? .distantFuture) > now ? value : nil
        case .grok:
            remaining = window == .weekly && (grok?.periodEnd ?? .distantFuture) > now ? self.remaining(source) : nil
        case .claude, .antigravity, .museWeb, .museCode:
            let quota = snapshot(source)
            remaining = (window == .fiveHour ? quota?.short(at:now) : quota?.week(at:now))?.remaining
        }
        guard let remaining, remaining.isFinite, (0...100).contains(remaining) else { return nil }
        return (remaining,updated)
    }

    private func reminderWindow(_ source: DuoSource) -> ReminderQuotaWindow {
        // Follow the window the card is currently showing.
        if source == .grok { return .weekly }
        if source == .codex || snapshot(source)?.short() != nil { return .fiveHour }
        return .weekly
    }

    func canSetReminder(_ source: DuoSource) -> Bool {
        recoveryReminders[source.rawValue] != nil || reminderReading(source,window:reminderWindow(source)) != nil
    }

    func toggleRecoveryReminder(_ source: DuoSource) async {
        let key = source.rawValue
        let center = UNUserNotificationCenter.current()
        if let previous = recoveryReminders.removeValue(forKey:key) {
            center.removePendingNotificationRequests(withIdentifiers:[previous.id.uuidString])
            saveRecoveryReminders()
            return
        }
        let window = reminderWindow(source)
        guard reminderReading(source,window:window) != nil else { return }
        guard (try? await center.requestAuthorization(options:[.alert,.sound])) == true else {
            let alert = NSAlert()
            alert.messageText = "Quota Duo 通知未开启"
            alert.informativeText = "在「系统设置 → 通知 → Quota Duo」允许通知后，再开启额度恢复提醒。"
            alert.runModal()
            return
        }
        guard recoveryReminders[key] == nil, let reading = reminderReading(source,window:window) else { return }
        recoveryReminders[key] = QuotaRecoveryReminder(id:UUID(),window:window,lastReportedAt:Date(),lowestRemaining:reading.remaining)
        saveRecoveryReminders()
    }

    private func saveRecoveryReminders() {
        if let data = try? JSONEncoder().encode(recoveryReminders) {
            defaults.set(data,forKey:"quotaRecoveryReminders")
        }
    }

    private func checkRecoveryReminders() async {
        for source in DuoSource.allCases {
            let key = source.rawValue
            guard var reminder = recoveryReminders[key],
                  let reading = reminderReading(source,window:reminder.window) else { continue }
            switch reminder.observe(remaining:reading.remaining,reportedAt:reading.updated) {
            case .ignored:
                continue
            case .observed(let remaining):
                reminder.lowestRemaining = remaining
                reminder.lastReportedAt = reading.updated
                recoveryReminders[key] = reminder
                saveRecoveryReminders()
            case .recovered(let remaining):
                // Keep the reminder armed if delivery failed, and retry at the next refresh.
                guard (try? await reminder.notify(sourceName:source.name,remaining:remaining)) == true,
                      recoveryReminders[key]?.id == reminder.id else { continue }
                recoveryReminders.removeValue(forKey:key)
                saveRecoveryReminders()
            }
        }
    }

    func setSources(_ first: DuoSource, _ second: DuoSource?) {
        let newSources = [first] + [second].compactMap { $0 == first ? nil : $0 }
        guard newSources != sources else { return }
        sources = newSources
        defaults.set(sources.map(\.rawValue),forKey:"visibleQuotaSources")
    }

    func remaining(_ source: DuoSource) -> Double? {
        switch source {
        case .codex: return codex?.short
        case .grok: return grok.map { 100 - $0.usedPercent }
        case .claude, .antigravity, .museWeb, .museCode:
            let reading = snapshot(source)
            return reading?.short(at:Date())?.remaining ?? reading?.week(at:Date())?.remaining
        }
    }
    func updated(_ source: DuoSource) -> Date? {
        switch source {
        case .codex: return codex?.updated
        case .grok: return grok?.fetchedAt
        case .claude, .antigravity, .museWeb, .museCode: return snapshot(source)?.updated
        }
    }
    func syncStatus(_ source: DuoSource) -> String {
        switch source {
        case .codex:
            return codexProblem ?? (codex == nil ? "等待首次同步" : "已同步")
        case .grok:
            return grokProblem ?? (grok == nil ? "等待首次同步" : "已同步")
        case .antigravity:
            return antigravityStatus
        case .claude:
            if !StatusLineSource.claude.isConnected { return "请在下方连接，再使用一次 Claude Code" }
            if remaining(source) != nil { return "已收到 Claude Code 回报" }
            return "等待回报，请在 Claude Code 中运行一次会话"
        case .museWeb:
            return remaining(source) == nil ? "请打开用量窗口读取额度" : "显示最近一次读取的额度"
        case .museCode:
            return museCodeMessage
        }
    }
    func lastSuccessfulSync(_ source: DuoSource) -> Date? {
        source == .museWeb ? museWeb?.updated : updated(source)
    }
    func failed(_ source: DuoSource) -> Bool {
        switch source {
        case .codex: return codexFailed
        case .grok: return grokFailed
        case .claude, .antigravity, .museWeb, .museCode: return false
        }
    }
    func snapshot(_ source: DuoSource) -> StatusLineQuota? {
        switch source {
        case .claude: return statusLineQuotas[.claude]
        case .antigravity:
            return [antigravityDesktopQuota,statusLineQuotas[.antigravity]].compactMap { $0 }
                .max { $0.updated < $1.updated }
        case .museCode: return museCode
        case .museWeb:
            guard let museWeb, Date().timeIntervalSince(museWeb.updated) < 7 * 24 * 60 * 60 else { return nil }
            return museWeb
        case .codex, .grok: return nil
        }
    }
    func setMuseWeb(_ reading: StatusLineQuota) { museWeb = reading }

    func updateMuseCode() async {
        guard !museCodeRequestInFlight else { return }
        let savedPath = defaults.string(forKey:"museCodeExecutable")
        let chosen = savedPath.flatMap {
            FileManager.default.isExecutableFile(atPath:$0) ? URL(fileURLWithPath:$0) : nil
        }
        guard let executable = chosen ?? MuseCodeQuota.executable else {
            museCodeMessage = "请安装 Muse Code，或在设置中选取程序"
            return
        }
        museCodeRequestInFlight = true
        defer { museCodeRequestInFlight = false }
        do {
            museCode = try await MuseCodeQuota.fetch(executable:executable)
            museCodeMessage = "已读取 Muse Code 额度"
        } catch {
            museCodeMessage = "暂无额度，请检查 Muse Code 登录或版本"
        }
    }

    func chooseMuseCode(_ url: URL) {
        defaults.set(url.path,forKey:"museCodeExecutable")
    }

    func refresh() {
        let requestedSources = Set(reminderSources)
        var latest: [StatusLineSource:StatusLineQuota] = [:]
        for source in requestedSources {
            if let statusLine = StatusLineSource(rawValue:source.rawValue) { latest[statusLine] = statusLine.read() }
        }
        if latest != statusLineQuotas { statusLineQuotas = latest }
        guard !busy else { return }; busy = true
        Task {
            await withTaskGroup(of: Void.self) { group in
                if requestedSources.contains(.codex) { group.addTask { await self.updateCodex() } }
                if requestedSources.contains(.grok) { group.addTask { await self.updateGrok() } }
                if requestedSources.contains(.museCode) { group.addTask { await self.updateMuseCode() } }
                if requestedSources.contains(.museWeb) { group.addTask { await self.updateMuseWeb() } }
                if requestedSources.contains(.antigravity) { group.addTask { await self.updateAntigravity() } }
            }
            await checkRecoveryReminders()
            next = Date().addingTimeInterval(hasFailure ? 120 : 60)
            busy = false
            let refreshAfterLogin = needsRefreshAfterLogin && sources.contains(.grok)
            needsRefreshAfterLogin = false
            if refreshAfterLogin || !Set(reminderSources).isSubset(of: requestedSources) { refresh() }
        }
    }
    func updateAntigravity() async {
        guard !checkingAntigravity else { return }
        checkingAntigravity = true
        defer { checkingAntigravity = false }
        let bundleID = "com.google.antigravity"
        let running = NSRunningApplication.runningApplications(withBundleIdentifier:bundleID)
        guard let app = running.first?.bundleURL else {
            antigravityStatus = NSWorkspace.shared.urlForApplication(withBundleIdentifier:bundleID) == nil
                ? "请安装 Antigravity 桌面版"
                : "请打开 Antigravity 桌面版以恢复同步"
            return
        }
        do {
            let reading = try await AntigravityQuota.fetch(application:app)
            antigravityDesktopQuota = reading
            try? AntigravityQuota.save(reading)
            antigravityStatus = "已从 Antigravity 桌面版同步"
        } catch AntigravityQuota.Failure.desktopUnavailable {
            antigravityStatus = NSRunningApplication.runningApplications(withBundleIdentifier:bundleID).isEmpty
                ? "请打开 Antigravity 桌面版以恢复同步"
                : "等待 Antigravity 启动完成，稍后会自动重试"
        } catch {
            antigravityStatus = "暂未返回额度，请确认 Antigravity 已登录"
        }
    }
    private func updateMuseWeb() async {
        guard let reading = await readMuseWeb?() else { return }
        try? MuseWebQuota.save(reading)
        setMuseWeb(reading)
    }
    func updateCodex() async {
        do {
            codex = try await CodexReader.fetch()
            codexProblem = nil
        } catch {
            codexProblem = Self.syncProblem(error, source:.codex)
        }
    }
    func updateGrok() async {
        do {
            let token = try await BotAuthStore.loadOwnValidAccessToken()
            let value = try await BotUsageFetcher.fetch(accessToken: token)
            guard value.usedPercent.isFinite, (0...100).contains(value.usedPercent) else { throw ReadError.response }
            grok = value
            grokProblem = nil
        } catch {
            grokProblem = Self.syncProblem(error, source:.grok)
        }
    }
    nonisolated static func syncProblem(_ error: Error, source: DuoSource) -> String {
        switch error {
        case ReadError.login, ReadError.http(401), BotUsageFetcherError.unauthorized,
            BotAuthStoreError.noAccessToken, BotAuthStoreError.noActiveAccount:
            return "请重新登录 \(source.name)，然后立即刷新"
        case let error as CocoaError where error.code == .fileReadNoSuchFile:
            return "未找到登录信息，请先登录 \(source.name)"
        case BotAuthStoreError.keychainUnavailable:
            return "无法读取钥匙串，请解锁后重试"
        case BotAuthStoreError.refreshFailed:
            return "登录续期暂时失败，请检查网络或重新登录 Grok Bot"
        case ReadError.http(403), BotUsageFetcherError.httpStatus(403, _):
            return "服务拒绝访问，请检查账号或订阅权限"
        case ReadError.http(429), BotUsageFetcherError.httpStatus(429, _):
            return "查询过于频繁，稍后会自动重试"
        case is URLError, BotUsageFetcherError.timedOut, BotUsageFetcherError.transport:
            return "连接失败，请检查网络"
        case ReadError.response, BotUsageFetcherError.badPayload:
            return "服务返回的额度无法读取，稍后会自动重试"
        default:
            return "同步失败，稍后会自动重试"
        }
    }
    func botLogin() {
        Task {
            do {
                let pending = try BotAuthStore.beginBrowserLogin()
                NSWorkspace.shared.open(pending.loginURL)
                NSLog("QuotaDuo bot login page opened")
                try await BotAuthStore.completeBrowserLogin(pending)
                NSLog("QuotaDuo bot login success")
                if sources.contains(.grok) {
                    if busy { needsRefreshAfterLogin = true } else { refresh() }
                }
            } catch {
                grokProblem = Self.syncProblem(error, source:.grok)
            }
        }
    }
}

func duoDate(_ date: Date?, format: String = "MM/dd HH:mm") -> String {
    guard let date else { return "待同步" }; let f = DateFormatter(); f.dateFormat = format; return f.string(from: date)
}
func duoPercent(_ n: Double?) -> String { n.map { String(format:"%.0f",$0) } ?? "—" }
func duoCountdown(_ date: Date?) -> String {
    guard let date else { return "重置时间待同步" }
    let m = max(0,Int(date.timeIntervalSinceNow / 60))
    if m >= 1440 { return "\(m/1440) 天 \(m%1440/60) 小时后重置" }
    return "\(m/60) 小时 \(m%60) 分后重置"
}
enum DuoQuotaLevel {
    case unknown, normal, attention, low, critical
    static func classify(_ value: Double?) -> Self {
        guard let value, value.isFinite else { return .unknown }
        if value < 10 { return .critical }
        if value < 20 { return .low }
        if value <= 50 { return .attention }
        return .normal
    }
    var color: Color {
        switch self {
        case .unknown: return .gray
        case .normal: return Color(red:0.28,green:0.53,blue:0.84)
        case .attention: return Color(red:0.76,green:0.53,blue:0.12)
        case .low: return Color(red:0.92,green:0.40,blue:0.13)
        case .critical: return Color(red:0.82,green:0.20,blue:0.23)
        }
    }
}
struct DuoMainNumber: View {
    let value: Double?
    var body: some View {
        HStack(alignment:.firstTextBaseline,spacing:3) {
            Text(duoPercent(value))
                .font(.system(size:48,weight:.medium,design:.rounded))
                .monospacedDigit()
                .tracking(-2)
            Text("%").font(.system(size:18,weight:.semibold))
        }
        .fixedSize()
        .frame(height:58)
        .foregroundColor(DuoQuotaLevel.classify(value) == .critical ? DuoQuotaLevel.critical.color : Color(red:0.09,green:0.14,blue:0.19))
    }
}
struct DuoCard: View {
    @ObservedObject var model: DuoModel
    @State private var showCredits = false
    @State private var refreshFeedback = false
    var toggleSize: () -> Void
    var activateCompact: () -> Void
    var togglePin: () -> Void
    var hide: () -> Void
    var openSettings: () -> Void = {}
    var hover: (Bool) -> Void
    var isMenuPreview = false
    private var isCompact: Bool { model.compact && !isMenuPreview }
    private var isShowingPreviewCredits: Bool { isMenuPreview && model.previewShowsCredits }
    private var cardBackground: LinearGradient {
        LinearGradient(colors:[Color(red:0.85,green:0.91,blue:0.95),Color(red:0.91,green:0.95,blue:0.92)],
                       startPoint:.topLeading,endPoint:.bottomTrailing)
    }
    let blue = Color(red:0.28,green:0.53,blue:0.84)
    func track(_ n: Double?) -> some View {
        GeometryReader { geo in
            Capsule().fill(Color.black.opacity(0.06)).overlay(alignment:.leading) {
                Capsule().fill(DuoQuotaLevel.classify(n).color).frame(width: geo.size.width * min(100,max(0,n ?? 0))/100)
            }
        }.frame(height:4)
    }
    func action(_ icon: String, help: String, active: Bool, perform: @escaping () -> Void) -> some View {
        Button(action: perform) { Image(systemName:icon).font(.system(size:12,weight:.bold)).frame(width:25,height:25).foregroundColor(.white).background(active ? blue : .gray.opacity(0.5)).clipShape(Circle()) }.buttonStyle(.plain).help(help)
    }
    private var creditsDetails: some View {
        VStack(alignment:.leading,spacing:12) {
            Text(model.codex?.credits.map { "当前可用：\($0) 次" } ?? "当前可用次数暂时未知")
            if model.codexFailed { Text("当前为上次成功同步的数据").foregroundColor(.orange) }
            let dates = model.codex?.creditExpirations ?? []
            if dates.isEmpty {
                Text(model.codex?.credits == 0 ? "当前没有可用的重置机会。" : "接口未返回具体到期时间。")
            } else {
                ForEach(Array(dates.enumerated()),id: \.offset) { index, date in
                    Text("第 \(index+1) 次 · \(duoDate(date,format:"yyyy/MM/dd HH:mm")) 到期")
                }
            }
            Divider()
            Text("仅查看信息，不会消耗重置机会。\n如需使用，请在 Codex 中操作。").font(.caption)
            Text("同步于 \(duoDate(model.codex?.updated,format:"MM/dd HH:mm:ss"))").font(.caption2)
        }.font(.system(size:12)).foregroundColor(.black)
    }
    private var creditsButton: some View {
        Button {
            if isMenuPreview { model.previewShowsCredits = true }
            else { showCredits.toggle() }
        } label: {
            Text(model.codex?.credits.map { "\($0) 次重置机会" } ?? "重置次数未知")
                .foregroundColor(blue)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help("查看重置机会及到期时间")
        .popover(isPresented:isMenuPreview ? $model.previewShowsCredits : $showCredits,arrowEdge:.bottom) {
            VStack(alignment:.leading,spacing:12) {
                Text("Codex 重置机会").font(.headline)
                creditsDetails
            }.padding(18).frame(minWidth:260).preferredColorScheme(.light)
        }
    }
    private func quotaSection(_ source: DuoSource) -> some View {
        ZStack(alignment:.topLeading) {
            switch source {
            case .codex:
                HStack { Text("CODEX").font(.system(size:12,weight:.bold)).tracking(1.8); Spacer(); Text(model.codexFailed ? "同步失败 · 旧数据" : "5 小时剩余").foregroundColor(model.codexFailed ? .orange : .black) }.font(.system(size:11)).frame(width:260,height:14)
                HStack(alignment:.center,spacing:6) {
                    DuoMainNumber(value:model.codex?.short).layoutPriority(1)
                    Spacer(minLength:0)
                    VStack(alignment:.trailing,spacing:6) {
                        HStack(alignment:.firstTextBaseline,spacing:5) { Text("本周").font(.system(size:12)).foregroundColor(.black); Text("\(duoPercent(model.codex?.week))%").font(.system(size:22,weight:.semibold)) }
                        Text("5h 重置 · \(duoDate(model.codex?.shortReset,format:"HH:mm"))").font(.system(size:12,weight:.medium)).foregroundColor(.black).fixedSize()
                    }.padding(.top,12)
                }.frame(width:260,height:62).offset(y:16)
                track(model.codex?.short).frame(width:260).offset(y:81)
                HStack {
                    Text(duoCountdown(model.codex?.shortReset)).font(.system(size:10)).foregroundColor(.black)
                    Spacer(minLength:3)
                    creditsButton
                }.font(.system(size:10)).frame(width:260,height:13).offset(y:93)
                Text("本周重置：\(duoDate(model.codex?.weekReset))").font(.system(size:11)).foregroundColor(.black).offset(y:111)
            case .grok:
                HStack { Text("GROK BOT").font(.system(size:12,weight:.bold)).tracking(1.8); Spacer(); Text(model.grokFailed ? "同步失败 · 旧数据" : "本周剩余").foregroundColor(model.grokFailed ? .orange : .black) }.font(.system(size:11)).frame(width:260,height:14)
                DuoMainNumber(value:model.remaining(.grok)).frame(width:260,height:58,alignment:.leading).offset(y:18)
                track(model.remaining(.grok)).frame(width:260).offset(y:81)
                HStack { Text(duoCountdown(model.grok?.periodEnd)); Spacer(); Text(duoDate(model.grok?.periodEnd)) }.font(.system(size:10)).foregroundColor(.black).frame(width:260,height:13).offset(y:95)
            case .antigravity:
                geminiSection
            case .claude, .museWeb, .museCode:
                snapshotSection(source)
            }
        }.frame(width:260,height:source.sectionHeight,alignment:.topLeading)
    }

    private var geminiSection: some View {
        let snapshot = model.snapshot(.antigravity)
        let now = Date()
        let short = snapshot?.short(at:now)
        let week = snapshot?.week(at:now)
        let main = short ?? week
        return ZStack(alignment:.topLeading) {
            HStack {
                Text(StatusLineSource.antigravity.displayName).font(.system(size:12,weight:.bold)).tracking(1.3)
                Spacer(minLength:4)
                Text(short != nil ? "5 小时剩余" : week != nil ? "本周剩余" : "等待额度")
                    .font(.system(size:11))
            }.frame(width:260,height:14)
            HStack(alignment:.center,spacing:6) {
                DuoMainNumber(value:main?.remaining).layoutPriority(1)
                Spacer(minLength:0)
                VStack(alignment:.trailing,spacing:6) {
                    if short != nil, let week {
                        HStack(alignment:.firstTextBaseline,spacing:5) {
                            Text("本周").font(.system(size:12)).foregroundColor(.black)
                            Text("\(duoPercent(week.remaining))%").font(.system(size:22,weight:.semibold))
                        }
                    }
                    if snapshot?.short != nil {
                        Text("5h 重置 · \(duoDate(short?.reset,format:"HH:mm"))")
                            .font(.system(size:12,weight:.medium)).foregroundColor(.black).fixedSize()
                            .help("Antigravity 返回有效的重置时间后自动更新")
                    }
                }.padding(.top,12)
            }.frame(width:260,height:62).offset(y:16)
            track(main?.remaining).frame(width:260).offset(y:81)
            Group {
                if let short {
                    Text(duoCountdown(short.reset))
                } else if week == nil {
                    Text(model.antigravityStatus)
                }
            }.font(.system(size:10)).foregroundColor(.black).frame(width:260,height:13,alignment:.leading).offset(y:93)
            if let week {
                Text("本周重置：\(duoDate(week.reset))")
                    .font(.system(size:11)).foregroundColor(.black).offset(y:111)
            }
        }
    }

    private func snapshotSection(_ source: DuoSource) -> some View {
        let statusLine = StatusLineSource(rawValue:source.rawValue)
        let snapshot = model.snapshot(source)
        let short = snapshot?.short(at:Date())
        let week = snapshot?.week(at:Date())
        let main = short ?? week
        return ZStack(alignment:.topLeading) {
            HStack {
                Text(statusLine?.displayName ?? source.name.uppercased()).font(.system(size:12,weight:.bold)).tracking(1.3)
                Spacer()
                Text(short != nil ? "5 小时剩余" : week != nil ? "本周剩余" : "等待额度").font(.system(size:11))
            }.frame(width:260,height:14)
            HStack {
                DuoMainNumber(value:main?.remaining)
                Spacer(minLength:0)
                if short != nil, let week {
                    VStack(alignment:.trailing,spacing:3) {
                        Text("本周 \(duoPercent(week.remaining))%").font(.system(size:15,weight:.semibold))
                        if let reset = week.reset {
                            Text("周重置 · \(duoDate(reset))").font(.system(size:10))
                        }
                    }
                }
            }.frame(width:260,height:58).offset(y:18)
            track(main?.remaining).frame(width:260).offset(y:81)
            HStack {
                if let main {
                    Text(main.reset.map { "重置 · " + duoDate($0) } ??
                        main.resetLabel.map { "重置 · " + $0 } ?? "重置时间待同步")
                        .lineLimit(1)
                    Spacer(minLength:4)
                    Text("上次回报 \(duoDate(snapshot?.updated,format:"HH:mm"))")
                } else {
                    Text(source == .museCode ? model.museCodeMessage :
                        snapshot != nil ? "额度已过期，等待工具更新" :
                        statusLine?.isConnected == true ? "等待工具首次回报额度" : "在 Quota Duo 设置中连接")
                }
            }.font(.system(size:10)).foregroundColor(.black).frame(width:260,height:13,alignment:.leading).offset(y:95)
        }
    }

    var body: some View {
        Group {
            if isCompact {
                Button(action: activateCompact) {
                    VStack(spacing:3) {
                        Text("DUO").font(.system(size:10,weight:.bold))
                        ForEach(model.sources) { source in
                            Text("\(source.abbreviation) \(duoPercent(model.remaining(source)))%")
                        }
                    }.font(.system(size:11,weight:.semibold)).frame(width:72,height:72)
                }.buttonStyle(.plain).help("立即刷新并保持展开")
            } else {
                ZStack(alignment:.topLeading) {
                    HStack(spacing:7) {
                        Text("Quota Duo").font(.system(size:14,weight:.bold)).tracking(1.5)
                        Spacer(minLength:0)
                        Group {
                            if model.busy || refreshFeedback {
                                ProgressView().controlSize(.mini).scaleEffect(0.7)
                            } else {
                                Circle().fill(model.hasFailure ? Color.orange : model.hasAllReadings ? .green : .gray).frame(width:6,height:6)
                            }
                        }.frame(width:10,height:10)
                        if !isMenuPreview {
                            action(model.keepExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",help:model.keepExpanded ? "取消常态展开" : "保持常态展开",active:model.keepExpanded,perform:toggleSize)
                            action("pin.fill",help:model.pinned ? "取消置顶" : "置顶显示",active:model.pinned,perform:togglePin)
                        }
                    }.frame(width:260,height:25).offset(x:23,y:19)
                    ForEach(model.sources) { source in
                        quotaSection(source)
                            .offset(x:23,y:source == model.sources[0] ? 51 : 70 + model.sources[0].sectionHeight)
                    }
                    if model.sources.count == 2 {
                        Rectangle().fill(Color.black.opacity(0.1)).frame(width:260,height:0.6)
                            .offset(x:23,y:58 + model.sources[0].sectionHeight)
                    }
                    HStack {
                        Text(model.syncSummary)
                        Spacer(minLength:0)
                        Text(model.syncTimes)
                    }.font(.system(size:8)).foregroundColor(.black).frame(width:260,height:10)
                        .offset(x:23,y:model.footerOffset).help("显示各工具最后一次成功同步的时间")
                }.frame(width:306,height:model.expandedHeight,alignment:.topLeading)
            }
        }
        .foregroundColor(Color(red:0.09,green:0.14,blue:0.19))
        .background(cardBackground)
        .clipShape(RoundedRectangle(cornerRadius:isCompact ? 16 : 32))
        .contentShape(RoundedRectangle(cornerRadius:isCompact ? 16 : 32))
        .onHover(perform: hover)
        .onTapGesture {
            // Hover may expand the compact card before the mouse click lands.
            if !isCompact && !isShowingPreviewCredits {
                if isMenuPreview || model.keepExpanded { model.refresh() } else { activateCompact() }
                refreshFeedback = true
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds:700_000_000)
                    refreshFeedback = false
                }
            }
        }
        .contextMenu {
            if !isMenuPreview {
                Button("立即刷新") { model.refresh() }
                Menu("额度恢复提醒") {
                    ForEach(model.reminderSources) { source in
                        let armed = model.recoveryReminders[source.rawValue] != nil
                        Button("\(armed ? "取消提醒" : "恢复后提醒我") · \(source.name)") {
                            Task { await model.toggleRecoveryReminder(source) }
                        }.disabled(!model.canSetReminder(source))
                    }
                }
                Button("设置…") { openSettings() }
                Button("隐藏") { hide() }
                Button("退出 Quota Duo") { NSApp.terminate(nil) }
            }
        }
    }
}

final class DuoPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}
final class MenuPreviewHostingView: NSHostingView<DuoCard> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
struct DuoSettings: View {
    @ObservedObject var model: DuoModel
    @State private var connectionMessage = ""
    var selectSources: (DuoSource, DuoSource?) -> Void
    var openMuseWeb: () -> Void

    var body: some View {
        let first = model.sources[0]
        let second = model.sources.dropFirst().first
        VStack(alignment:.leading,spacing:12) {
            Form {
                Picker("显示位置 1", selection: Binding(
                    get: { first },
                    set: { selectSources($0, $0 == second ? first : second) }
                )) {
                    ForEach(DuoSource.allCases) { Text($0.name).tag($0) }
                }
                Picker("显示位置 2", selection: Binding<DuoSource?>(
                    get: { second },
                    set: { selectSources(first, $0) }
                )) {
                    Text("不显示").tag(nil as DuoSource?)
                    ForEach(DuoSource.allCases.filter { $0 != first }) { Text($0.name).tag(Optional($0)) }
                }
            }
            Divider()
            HStack {
                Text("同步状态").font(.headline)
                Spacer()
                Button(model.busy ? "正在刷新…" : "立即刷新") { model.refresh() }
                    .disabled(model.busy)
            }
            ForEach(model.sources) { source in
                VStack(alignment:.leading,spacing:4) {
                    HStack {
                        Text(source.name).fontWeight(.medium)
                        Spacer()
                        if let updated = model.lastSuccessfulSync(source) {
                            Text("上次成功 \(duoDate(updated,format:"MM/dd HH:mm:ss"))")
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("暂无成功记录").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    HStack {
                        Text(model.syncStatus(source)).font(.caption)
                            .foregroundStyle(model.failed(source) ? Color.orange : Color.secondary)
                            .fixedSize(horizontal:false,vertical:true)
                        if source == .grok {
                            Spacer()
                            Button("登录 Grok Bot") { model.botLogin() }
                        }
                    }
                }
            }
            Divider()
            Text("连接额度来源").font(.headline)
            ForEach(StatusLineSource.allCases) { source in
                HStack {
                    Text(source.name)
                    Spacer()
                    Link("帮助",destination:source.documentation)
                        .accessibilityLabel("\(source.name) 接入帮助")
                    if source == .antigravity {
                        Button("检查同步") {
                            Task {
                                await model.updateAntigravity()
                                connectionMessage = model.antigravityStatus
                            }
                        }
                    } else {
                        Button(source.isConnected ? "重新连接" : "连接") {
                            connect(source)
                        }.accessibilityLabel("连接 \(source.name)")
                    }
                }
            }
            HStack {
                Text("Muse（桌面／网页）")
                Spacer()
                Link("帮助",destination:MuseWebQuota.help).accessibilityLabel("Muse 网页版用量帮助")
                Button("打开用量窗口",action:openMuseWeb)
            }
            HStack {
                Text("Muse Code")
                Spacer()
                Link("帮助",destination:URL(string:"https://dev.meta.ai/docs/muse-code/subscriptions")!)
                    .accessibilityLabel("Muse Code 用量帮助")
                Button("选取程序…",action:chooseMuseCode)
                Button("检查连接") {
                    Task {
                        await model.updateMuseCode()
                        connectionMessage = model.museCodeMessage
                    }
                }.accessibilityLabel("检查 Muse Code 连接")
            }
            Text(connectionMessage.isEmpty ?
                "Muse 可在用量窗口读取桌面版或网页版。Muse Code 登录后可自动读取额度。"
                : connectionMessage)
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth:.infinity,minHeight:38,alignment:.topLeading)
        }.padding(22).frame(width:410)
    }

    private func chooseMuseCode() {
        let panel = NSOpenPanel()
        panel.title = "选取 Muse Code 命令行程序"
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            guard FileManager.default.isExecutableFile(atPath:url.path) else {
                connectionMessage = "请选择已安装的 Muse Code 可执行文件。"
                return
            }
            model.chooseMuseCode(url)
            Task {
                await model.updateMuseCode()
                connectionMessage = model.museCodeMessage
            }
        }
    }

    private func connect(_ source: StatusLineSource) {
        do {
            guard let executable = Bundle.main.executableURL else { throw CocoaError(.fileNoSuchFile) }
            try source.connect(executable:executable)
            connectionMessage = "已配置 \(source.name)。在该工具产生新额度后，点击卡片可立即读取。"
            model.refresh()
        } catch {
            connectionMessage = error is StatusLineSource.ConnectionError ? error.localizedDescription :
                "无法写入 \(source.name) 的设置，请检查配置文件权限和格式。"
        }
    }
}

@MainActor final class DuoDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, UNUserNotificationCenterDelegate {
    let model = DuoModel()
    var panel: NSPanel!
    var tray: NSStatusItem!
    var timer: Timer?
    private var menuHoverTimer: Timer?
    private var menuPreview: NSPanel?
    private var settingsWindow: NSWindow?
    private var museWebWindow: MuseWebWindow?
    private var trayMenuIsOpen = false
    var collapseTask: Task<Void, Never>?
    var mouseInside = false
    var outsideClicked = false
    var globalClickMonitor: Any?
    var localClickMonitor: Any?
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        UNUserNotificationCenter.current().delegate = self
        panel = DuoPanel(contentRect:NSRect(x:0,y:0,width:306,height:330),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.title = "Quota Duo"; panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
        panel.level = model.pinned ? .floating : .normal; panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]; panel.isReleasedWhenClosed = false
        panel.setFrameAutosaveName("QuotaDuoPosition")
        if !panel.setFrameUsingName("QuotaDuoPosition"), let screen = NSScreen.main { panel.setFrameOrigin(NSPoint(x:screen.visibleFrame.maxX-330,y:screen.visibleFrame.maxY-340)) }
        model.keepExpanded = !UserDefaults.standard.bool(forKey:"compact")
        model.compact = !model.keepExpanded
        resize()
        let card = NSHostingView(rootView:DuoCard(model:model,toggleSize:{ [weak self] in self?.toggleSize() },activateCompact:{ [weak self] in self?.activateCompact() },togglePin:{ [weak self] in self?.togglePin() },hide:{ [weak self] in self?.hide() },openSettings:{ [weak self] in self?.openSettings() },hover:{ [weak self] inside in self?.hover(inside) }))
        card.sizingOptions = []
        panel.contentView = card
        brighten()
        NotificationCenter.default.addObserver(self,selector:#selector(brighten),name:NSWindow.didBecomeKeyNotification,object:panel)
        if !UserDefaults.standard.bool(forKey:"hidden") { panel.orderFrontRegardless() }
        tray = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        updateTrayTitle()
        let menu = NSMenu()
        menu.addItem(withTitle:"显示 / 隐藏",action:#selector(toggleVisible),keyEquivalent:"")
        menu.addItem(withTitle:"立即刷新",action:#selector(refresh),keyEquivalent:"")
        menu.addItem(withTitle:"设置…",action:#selector(openSettings),keyEquivalent:",")
        menu.addItem(.separator())
        menu.addItem(withTitle:"退出 Quota Duo",action:#selector(quit),keyEquivalent:"q")
        for item in menu.items { item.target = self }
        menu.delegate = self
        tray.menu = menu
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(refresh),name:NSWorkspace.didWakeNotification,object:nil)
        if ProcessInfo.processInfo.arguments.contains("--verify-interaction") {
            Task { @MainActor in
                model.keepExpanded = false; model.compact = true
                hover(true)
                precondition(!model.compact && !model.keepExpanded && panel.alphaValue == 1)
                hover(false)
                try? await Task.sleep(nanoseconds: 600_000_000)
                precondition(model.compact && panel.alphaValue == 1)
                clickedElsewhere()
                precondition(model.compact && panel.alphaValue < 1)
                hover(true)
                model.keepExpanded = true
                hover(false)
                try? await Task.sleep(nanoseconds: 600_000_000)
                precondition(!model.compact && panel.alphaValue == 1)
                print("PASS: collapse stays opaque; outside click dims compact; hover restores; expanded stays opaque")
                NSApp.terminate(nil)
            }
            return
        }
        menuHoverTimer = Timer(timeInterval:0.10,repeats:true) { [weak self] _ in
            Task { @MainActor in self?.updateMenuPreview(pointer: NSEvent.mouseLocation) }
        }
        if let menuHoverTimer { RunLoop.main.add(menuHoverTimer, forMode:.common) }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.model.previewShowsCredits { self.model.previewShowsCredits = false }
                self.clickedElsewhere()
            }
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown]) { [weak self] event in
            if let self {
                if event.window === self.panel { self.brighten() }
                else if event.window !== self.menuPreview { self.clickedElsewhere() }
            }
            return event
        }
        model.refresh()
        if CommandLine.arguments.contains("--bot-login") { model.botLogin() }
        timer = Timer.scheduledTimer(withTimeInterval:1,repeats:true) { [weak self] _ in Task { @MainActor in
            guard let self else { return }; if Date() >= self.model.next { self.model.refresh() }
            self.updateTrayTitle()
        } }
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner,.list,.sound]
    }
    func updateTrayTitle() {
        tray.button?.title = model.trayTitle
        tray.button?.toolTip = model.hasFailure ? "Quota Duo · 同步异常，点击查看" : "Quota Duo"
    }
    @objc func openSettings() {
        hideMenuPreview()
        let window: NSWindow
        if let settingsWindow {
            window = settingsWindow
        } else {
            window = NSWindow(contentRect:NSRect(x:0,y:0,width:410,height:480),
                              styleMask:[.titled,.closable],backing:.buffered,defer:false)
            window.title = "Quota Duo 设置"
            window.isReleasedWhenClosed = false
            window.level = .floating
            window.contentView = NSHostingView(rootView:DuoSettings(model:model,selectSources:{ [weak self] first, second in
                self?.selectSources(first, second)
            },openMuseWeb:{ [weak self] in self?.openMuseWeb() }))
            window.center()
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps:true)
        window.makeKeyAndOrderFront(nil)
    }
    private func openMuseWeb() {
        if museWebWindow == nil {
            let controller = MuseWebWindow { [weak self] quota in
                self?.model.setMuseWeb(quota)
                self?.updateTrayTitle()
            }
            museWebWindow = controller
            model.readMuseWeb = { [weak controller] in await controller?.currentQuota() }
        }
        museWebWindow?.window?.level = .floating
        museWebWindow?.window?.makeKeyAndOrderFront(nil)
    }
    private func selectSources(_ first: DuoSource, _ second: DuoSource?) {
        let previous = model.sources
        model.setSources(first, second)
        guard model.sources != previous else { return }
        hideMenuPreview()
        resize()
        if let menuPreview {
            menuPreview.setContentSize(NSSize(width:306,height:model.expandedHeight))
        }
        updateTrayTitle()
        if !Set(model.sources).isSubset(of: Set(previous)) { model.refresh() }
    }
    private func updateMenuPreview(pointer: NSPoint) {
        guard !trayMenuIsOpen, let button = tray.button, let window = button.window,
              window.isVisible, !button.isHiddenOrHasHiddenAncestor, let screen = window.screen else {
            hideMenuPreview()
            return
        }
        let anchor = window.convertToScreen(button.convert(button.bounds, to:nil))
        // The native popover can extend outside the preview's frame.
        if model.previewShowsCredits, menuPreview?.isVisible == true { return }
        guard anchor.contains(pointer) else {
            if let preview = menuPreview, preview.isVisible {
                let frame = preview.frame
                // Keep the card open across the small gap below the menu item.
                let gap = NSRect(x:frame.minX,y:frame.maxY,width:frame.width,
                                 height:max(0, anchor.minY - frame.maxY))
                if frame.contains(pointer) || gap.contains(pointer) { return }
            }
            hideMenuPreview()
            return
        }

        let preview: NSPanel
        if let menuPreview {
            preview = menuPreview
        } else {
            // The peek window shares live data but has no saved frame or desktop actions.
            preview = DuoPanel(contentRect:NSRect(x:0,y:0,width:306,height:model.expandedHeight),
                              styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            preview.title = "Quota Duo 额度预览"
            preview.isOpaque = false
            preview.backgroundColor = .clear
            preview.hasShadow = true
            preview.level = .popUpMenu
            preview.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.transient,.ignoresCycle]
            let card = MenuPreviewHostingView(rootView:DuoCard(model:model,toggleSize:{},activateCompact:{},
                togglePin:{},hide:{},hover:{ _ in },isMenuPreview:true))
            card.sizingOptions = []
            preview.contentView = card
            menuPreview = preview
        }

        let bounds = screen.visibleFrame
        let x = max(bounds.minX, min(anchor.midX - preview.frame.width / 2, bounds.maxX - preview.frame.width))
        let y = max(bounds.minY, min(anchor.minY - preview.frame.height - 5, bounds.maxY - preview.frame.height))
        let origin = NSPoint(x:x,y:y)
        if preview.frame.origin != origin { preview.setFrameOrigin(origin) }
        if !preview.isVisible { preview.orderFrontRegardless() }
    }
    private func hideMenuPreview() {
        menuPreview?.orderOut(nil)
        if model.previewShowsCredits { model.previewShowsCredits = false }
    }
    func menuWillOpen(_ menu: NSMenu) {
        trayMenuIsOpen = true
        hideMenuPreview()
    }
    func menuDidClose(_ menu: NSMenu) { trayMenuIsOpen = false }
    func resize() {
        let height: CGFloat = model.compact ? 72 : model.expandedHeight
        let width: CGFloat = model.compact ? 72 : 306
        panel.setFrame(NSRect(x:panel.frame.minX,y:panel.frame.maxY-height,width:width,height:height),display:true)
        panel.alphaValue = model.compact && outsideClicked ? 0.68 : 1
    }
    func activateCompact() {
        collapseTask?.cancel()
        model.keepExpanded = true
        model.compact = false
        UserDefaults.standard.set(false,forKey:"compact")
        brighten()
        resize()
        model.refresh()
    }
    func toggleSize() {
        collapseTask?.cancel()
        outsideClicked = false
        model.keepExpanded.toggle()
        UserDefaults.standard.set(!model.keepExpanded,forKey:"compact")
        model.compact = !model.keepExpanded
        resize()
    }
    func hover(_ inside: Bool) {
        mouseInside = inside
        collapseTask?.cancel()
        if inside {
            brighten()
            if !model.keepExpanded && model.compact { model.compact = false; resize() }
        } else {
            if !model.keepExpanded {
                collapseTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    guard !Task.isCancelled, let self, !self.mouseInside, !self.model.keepExpanded else { return }
                    self.model.compact = true
                    self.resize()
                }
            }
        }
    }
    func clickedElsewhere() { outsideClicked = true; panel.alphaValue = model.compact ? 0.68 : 1 }
    @objc func brighten() { outsideClicked = false; panel.alphaValue = 1 }
    func applicationWillTerminate(_ notification: Notification) {
        menuHoverTimer?.invalidate()
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
    }
    func togglePin() { model.pinned.toggle(); panel.level = model.pinned ? .floating : .normal; UserDefaults.standard.set(model.pinned,forKey:"pinned") }
    func hide() { panel.orderOut(nil); UserDefaults.standard.set(true,forKey:"hidden") }
    @objc func toggleVisible() { if panel.isVisible { hide() } else { panel.orderFrontRegardless(); UserDefaults.standard.set(false,forKey:"hidden") } }
    @objc func refresh() { model.refresh() }
    @objc func quit() { NSApp.terminate(nil) }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool) -> Bool { panel.orderFrontRegardless(); UserDefaults.standard.set(false,forKey:"hidden"); return false }
}
@main struct DuoMain {
    @MainActor static func main() {
        let args = CommandLine.arguments
        if args.count == 3, args[1] == "--capture-quota", let source = StatusLineSource(rawValue:args[2]) {
            let data = FileHandle.standardInput.readDataToEndOfFile()
            source.capture(data)
            return
        }
        if CommandLine.arguments.contains("--verify-colors") {
            for (value,level) in [(0.0,DuoQuotaLevel.critical),(7,.critical),(9.99,.critical),(10,.low),(15,.low),(19.99,.low),(20,.attention),(35,.attention),(50,.attention),(50.01,.normal),(80,.normal),(100,.normal)] {
                precondition(DuoQuotaLevel.classify(value) == level)
            }
            precondition(DuoQuotaLevel.classify(nil) == .unknown)
            precondition(DuoQuotaLevel.classify(Double.nan) == .unknown)
            print("PASS: quota color levels including 10%, 20%, 50% boundaries and unknown data")
            return
        }
        let app = NSApplication.shared; let delegate = DuoDelegate(); app.delegate = delegate; withExtendedLifetime(delegate) { app.run() }
    }
}
