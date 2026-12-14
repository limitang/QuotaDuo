import Foundation

struct StatusLineQuota: Codable, Equatable {
    struct Window: Codable, Equatable {
        let remaining: Double
        let reset: Date?
        var resetLabel: String? = nil
    }

    let short: Window?
    let week: Window?
    let updated: Date

    func short(at now: Date = Date()) -> Window? {
        short.flatMap { ($0.reset ?? .distantFuture) > now ? $0 : nil }
    }

    func week(at now: Date = Date()) -> Window? {
        week.flatMap { ($0.reset ?? .distantFuture) > now ? $0 : nil }
    }
}

enum StatusLineSource: String, CaseIterable, Identifiable {
    case claude, antigravity
    var id: Self { self }
    var name: String { self == .claude ? "Claude Code" : "Gemini（Antigravity）" }
    var displayName: String { self == .claude ? "CLAUDE CODE" : "GEMINI · ANTIGRAVITY" }
    var documentation: URL {
        switch self {
        case .claude: return URL(string:"https://code.claude.com/docs/en/statusline")!
        case .antigravity: return URL(string:"https://antigravity.google/docs/cli/statusline/")!
        }
    }

    private var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    private var settingsURL: URL {
        switch self {
        case .claude:
            if let config = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], config.hasPrefix("/") {
                return URL(fileURLWithPath:config).appendingPathComponent("settings.json")
            }
            return home.appendingPathComponent(".claude/settings.json")
        case .antigravity:
            return home.appendingPathComponent(".gemini/antigravity-cli/settings.json")
        }
    }
    var cacheURL: URL {
        home.appendingPathComponent("Library/Application Support/Quota Duo OSS/Quota Snapshots")
            .appendingPathComponent(rawValue + ".json")
    }

    private var commandSuffix: String { " --capture-quota " + rawValue }
    var isConnected: Bool {
        guard let line = try? readSettings()["statusLine"] as? [String:Any],
              let command = line["command"] as? String else { return false }
        return command.hasSuffix(commandSuffix)
    }

    private func readSettings(_ url: URL? = nil) throws -> [String:Any] {
        let url = url ?? settingsURL
        let data: Data
        do { data = try Data(contentsOf:url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [:] }
        guard let settings = try JSONSerialization.jsonObject(with:data) as? [String:Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return settings
    }

    func connect(executable: URL, settingsOverride: URL? = nil) throws {
        let url = settingsOverride ?? settingsURL
        var settings = try readSettings(url)
        let quote = "'" + executable.path.replacingOccurrences(of:"'",with:"'\\''") + "'"
        let command = quote + commandSuffix
        if let existing = settings["statusLine"] {
            guard let line = existing as? [String:Any], let previous = line["command"] as? String,
                  previous.hasSuffix(commandSuffix) else { throw ConnectionError.existingStatusLine }
            if previous == command { return }
        }
        var line: [String:Any] = ["type":"command","command":command]
        if self == .antigravity { line["stack_with_default"] = true }
        settings["statusLine"] = line
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        let data = try JSONSerialization.data(withJSONObject:settings,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes])
        try (data + Data([10])).write(to:url,options:.atomic)
    }

    enum ConnectionError: LocalizedError {
        case existingStatusLine
        var errorDescription: String? { "检测到自定义状态栏，已保留原配置。可通过帮助查看接入方式。" }
    }

    func read() -> StatusLineQuota? {
        guard let data = try? Data(contentsOf:cacheURL) else { return nil }
        return try? JSONDecoder().decode(StatusLineQuota.self,from:data)
    }

    func capture(_ data: Data) {
        guard let snapshot = parse(data) else { return }
        do {
            try FileManager.default.createDirectory(at:cacheURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories:true,
                                                    attributes:[.posixPermissions:0o700])
            try JSONEncoder().encode(snapshot).write(to:cacheURL,options:.atomic)
        } catch {
            FileHandle.standardError.write(Data("Quota Duo: could not save quota snapshot.\n".utf8))
        }
    }

    func parse(_ data: Data, now: Date = Date()) -> StatusLineQuota? {
        guard let root = (try? JSONSerialization.jsonObject(with:data)) as? [String:Any] else { return nil }
        let short: StatusLineQuota.Window?
        let week: StatusLineQuota.Window?
        switch self {
        case .claude:
            guard let windows = root["rate_limits"] as? [String:[String:Any]] else { return nil }
            short = claudeWindow(windows["five_hour"])
            week = claudeWindow(windows["seven_day"])
        case .antigravity:
            guard let windows = root["quota"] as? [String:[String:Any]] else { return nil }
            let weekly = ["gemini-weekly", "gemini-pro-weekly", "gemini-flash-weekly"]
            let session = ["gemini-5h", "gemini-5-hour", "gemini-five-hour", "gemini-session",
                           "gemini-pro-5h", "gemini-flash-5h"]
            short = antigravityWindow(session, windows:windows, now:now)
            week = antigravityWindow(weekly, windows:windows, now:now)
        }
        guard short != nil || week != nil else { return nil }
        return StatusLineQuota(short:short,week:week,updated:now)
    }

    private func claudeWindow(_ values: [String:Any]?) -> StatusLineQuota.Window? {
        guard let used = values?["used_percentage"] as? Double, used.isFinite, (0...100).contains(used) else { return nil }
        let reset = (values?["resets_at"] as? Double).map { Date(timeIntervalSince1970:$0) }
        return StatusLineQuota.Window(remaining:100-used,reset:reset)
    }

    private func antigravityWindow(_ ids: [String], windows: [String:[String:Any]], now: Date) -> StatusLineQuota.Window? {
        let iso = ISO8601DateFormatter()
        return ids.compactMap { id -> StatusLineQuota.Window? in
            guard let values = windows[id], values["disabled"] as? Bool != true,
                  let fraction = values["remaining_fraction"] as? Double,
                  fraction.isFinite, (0...1).contains(fraction) else { return nil }
            let reset = (values["reset_time"] as? String).flatMap(iso.date(from:)) ??
                (values["reset_in_seconds"] as? Double).map { now.addingTimeInterval($0) }
            return StatusLineQuota.Window(remaining:fraction*100,reset:reset)
        }.min { $0.remaining < $1.remaining }
    }
}
