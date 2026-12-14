import Darwin
import Foundation

enum AntigravityQuota {
    enum Failure: Error { case desktopUnavailable, quotaUnavailable }
    private static var cacheURL: URL {
        StatusLineSource.antigravity.cacheURL.deletingLastPathComponent()
            .appendingPathComponent("antigravity-desktop.json")
    }

    private struct Hub: Decodable {
        let pid: Int32
        let httpPort: Int
        let csrfToken: String
    }

    private struct QuotaResponse: Decodable {
        struct Summary: Decodable {
            struct Group: Decodable {
                struct Bucket: Decodable {
                    let bucketId: String
                    let remainingFraction: Double?
                    let resetTime: String?
                }
                let buckets: [Bucket]
            }
            let groups: [Group]
        }
        let response: Summary
    }

    static func fetch(application: URL = URL(fileURLWithPath:"/Applications/Antigravity.app")) async throws -> StatusLineQuota {
        let service = application.appendingPathComponent("Contents/Resources/bin/language_server")
            .resolvingSymlinksInPath().path
        let directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity/daemon",isDirectory:true)
        let keys: Set<URLResourceKey> = [.contentModificationDateKey,.isRegularFileKey,.fileSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:Array(keys))) ?? []
        let candidates = files.compactMap { file -> (Hub,Date)? in
            guard file.lastPathComponent.hasPrefix("hub_"), file.pathExtension == "json",
                  let attributes = try? file.resourceValues(forKeys:keys), attributes.isRegularFile == true,
                  let size = attributes.fileSize, size < 32_768,
                  let data = try? Data(contentsOf:file), let hub = try? JSONDecoder().decode(Hub.self,from:data),
                  (1...65_535).contains(hub.httpPort), !hub.csrfToken.isEmpty, isDesktopService(hub.pid,path:service) else { return nil }
            return (hub,attributes.contentModificationDate ?? .distantPast)
        }.sorted { $0.1 > $1.1 }
        guard !candidates.isEmpty else { throw Failure.desktopUnavailable }

        // The app's session header is only sent to the existing loopback service, with redirects disabled.
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 8
        config.connectionProxyDictionary = ["HTTPEnable":0,"HTTPSEnable":0,"SOCKSEnable":0]
        config.httpShouldSetCookies = false
        let session = URLSession(configuration:config,delegate:LoopbackOnly(),delegateQueue:nil)
        defer { session.finishTasksAndInvalidate() }

        for (hub, _) in candidates.prefix(2) {
            guard isDesktopService(hub.pid,path:service),
                  let url = URL(string:"http://127.0.0.1:\(hub.httpPort)/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary") else { continue }
            var request = URLRequest(url:url)
            request.httpMethod = "POST"
            request.httpBody = Data("{}".utf8)
            request.setValue("application/json",forHTTPHeaderField:"Content-Type")
            request.setValue("1",forHTTPHeaderField:"Connect-Protocol-Version")
            request.setValue(hub.csrfToken,forHTTPHeaderField:"x-codeium-csrf-token")
            guard let (data,response) = try? await session.data(for:request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let reading = parse(data) else { continue }
            return reading
        }
        throw Failure.quotaUnavailable
    }

    static func parse(_ data: Data, now: Date = Date()) -> StatusLineQuota? {
        guard let summary = try? JSONDecoder().decode(QuotaResponse.self,from:data) else { return nil }
        let buckets = summary.response.groups.flatMap(\.buckets)
        let iso = ISO8601DateFormatter()
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        func read(_ id: String) -> StatusLineQuota.Window? {
            guard let bucket = buckets.first(where: { $0.bucketId == id }),
                  let fraction = bucket.remainingFraction, fraction.isFinite, (0...1).contains(fraction) else { return nil }
            let reset = bucket.resetTime.flatMap { iso.date(from:$0) ?? precise.date(from:$0) }
            return StatusLineQuota.Window(remaining:fraction * 100,reset:reset)
        }
        let short = read("gemini-5h")
        let week = read("gemini-weekly")
        guard short != nil || week != nil else { return nil }
        return StatusLineQuota(short:short,week:week,updated:now)
    }

    static func cached() -> StatusLineQuota? {
        guard let data = try? Data(contentsOf:cacheURL) else { return nil }
        return try? JSONDecoder().decode(StatusLineQuota.self,from:data)
    }

    static func save(_ reading: StatusLineQuota) throws {
        try FileManager.default.createDirectory(at:cacheURL.deletingLastPathComponent(),
                                                withIntermediateDirectories:true,
                                                attributes:[.posixPermissions:0o700])
        try JSONEncoder().encode(reading).write(to:cacheURL,options:.atomic)
    }

    private static func isDesktopService(_ pid: Int32, path expectedPath: String) -> Bool {
        guard pid > 0 else { return false }
        var path = [CChar](repeating:0,count:4096)
        guard proc_pidpath(pid,&path,UInt32(path.count)) > 0 else { return false }
        return String(cString:path) == expectedPath
    }

    private final class LoopbackOnly: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
