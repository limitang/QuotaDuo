import Foundation
import UserNotifications

enum ReminderQuotaWindow: String, Codable {
    case fiveHour, weekly

    var label: String { self == .fiveHour ? "5 小时额度" : "周额度" }
}

struct QuotaRecoveryReminder: Codable, Equatable {
    let id: UUID
    let window: ReminderQuotaWindow
    var lastReportedAt: Date
    var lowestRemaining: Double

    enum Observation: Equatable {
        case ignored, observed(Double), recovered(Double)
    }

    func observe(remaining: Double, reportedAt: Date) -> Observation {
        guard reportedAt > lastReportedAt, remaining.isFinite, (0...100).contains(remaining) else {
            return .ignored
        }
        // Ignore sub-percentage fluctuations in the source's unrounded readings.
        if remaining - lowestRemaining >= 1 { return .recovered(remaining) }
        return .observed(min(remaining,lowestRemaining))
    }

    func notify(sourceName: String, remaining: Double) async throws -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return false }
        let content = UNMutableNotificationContent()
        content.title = "\(sourceName) 额度已恢复"
        content.body = "\(window.label)剩余 \(duoPercent(remaining))%。"
        content.sound = .default
        let request = UNNotificationRequest(identifier:id.uuidString,content:content,trigger:nil)
        try await center.add(request)
        return true
    }
}
