import Foundation
import Observation

/// Google lets each account upload about 750 GB in any 24 hours. Beemr counts
/// what it uploaded per account, in 10-minute buckets, so it can say how much
/// is left and roughly when room frees up. Uploads made outside Beemr (the
/// website, Drive for desktop) count against the limit too but aren't seen here.
@MainActor @Observable
final class DailyQuota {
    static let shared = DailyQuota()
    static let limit: Int64 = 750 * 1_000_000_000
    private static let window: TimeInterval = 24 * 3600
    private static let bucket: TimeInterval = 600

    /// email → bucket start (seconds since 1970) → bytes
    private var usage: [String: [Int: Int64]] = [:]
    private let file = AppConfig.supportDirectory.appendingPathComponent("daily-usage.json")
    private var lastSave = Date.distantPast

    private init() {
        if let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode([String: [Int: Int64]].self, from: data) {
            usage = saved
        }
        prune()
    }

    func record(_ bytes: Int64, account: String?) {
        guard let account, bytes > 0 else { return }
        let key = Int(Date().timeIntervalSince1970 / Self.bucket) * Int(Self.bucket)
        usage[account, default: [:]][key, default: 0] += bytes
        if Date().timeIntervalSince(lastSave) > 10 { save() }
    }

    /// Bytes uploaded by Beemr to this account in the last 24 hours.
    func used(_ account: String?) -> Int64 {
        guard let account else { return 0 }
        let cutoff = Int(Date().timeIntervalSince1970 - Self.window)
        return usage[account]?.filter { $0.key >= cutoff }.values.reduce(0, +) ?? 0
    }

    func remaining(_ account: String?) -> Int64 { max(0, Self.limit - used(account)) }

    /// When enough room frees up for `bytes` more, as uploads drop out of the window.
    func roomFor(_ bytes: Int64, account: String?) -> Date? {
        guard let account, let buckets = usage[account] else { return nil }
        let cutoff = Int(Date().timeIntervalSince1970 - Self.window)
        var over = used(account) + bytes - Self.limit
        guard over > 0 else { return Date() }
        for (start, b) in buckets.filter({ $0.key >= cutoff }).sorted(by: { $0.key < $1.key }) {
            over -= b
            if over <= 0 { return Date(timeIntervalSince1970: TimeInterval(start) + Self.window + Self.bucket) }
        }
        return nil
    }

    /// When to try again after Google said the limit was reached. Google may
    /// count uploads Beemr didn't see, so never sooner than 30 minutes.
    func retryTime(account: String?) -> Date {
        let soonest = Date().addingTimeInterval(30 * 60)
        guard let free = roomFor(5_000_000_000, account: account) else { return Date().addingTimeInterval(3600) }
        return max(free, soonest)
    }

    func save() {
        prune()
        lastSave = Date()
        if let data = try? JSONEncoder().encode(usage) { AppConfig.writePrivate(data, to: file) }
    }

    private func prune() {
        let cutoff = Int(Date().timeIntervalSince1970 - Self.window)
        for (k, v) in usage {
            let kept = v.filter { $0.key >= cutoff }
            usage[k] = kept.isEmpty ? nil : kept
        }
    }
}
