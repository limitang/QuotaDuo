import Foundation

@main
struct QuotaTests {
    static func main() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let claude = Data(#"{"rate_limits":{"five_hour":{"used_percentage":28},"seven_day":{"used_percentage":55}}}"#.utf8)
        let reading = StatusLineSource.claude.parse(claude, now: now)
        precondition(reading?.short(at: now)?.remaining == 72)
        precondition(reading?.week(at: now)?.remaining == 45)

        let gemini = Data(#"{"response":{"groups":[{"buckets":[{"bucketId":"gemini-5h","remainingFraction":0.11,"resetTime":"2024-01-01T09:00:00Z"},{"bucketId":"gemini-weekly","remainingFraction":0.75,"resetTime":"2030-01-01T09:00:00.000Z"}]}]}}"#.utf8)
        let snapshot = AntigravityQuota.parse(gemini, now: now)
        precondition(snapshot?.short(at: now) == nil)
        precondition(snapshot?.week(at: now)?.remaining == 75)
        precondition(snapshot?.week(at: now)?.reset != nil)

        let invalid = Data(#"{"response":{"groups":[{"buckets":[{"bucketId":"gemini-5h","remainingFraction":1.4}]}]}}"#.utf8)
        precondition(AntigravityQuota.parse(invalid, now: now) == nil)
        print("PASS: Claude windows, Gemini expiry and weekly fallback, invalid readings")
    }
}
