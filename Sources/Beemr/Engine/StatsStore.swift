import Foundation

/// One finished (or stopped) upload, kept for the stats dashboard.
struct RunRecord: Codable, Identifiable, Sendable {
    var id = UUID()
    let date: Date
    let name: String
    let destination: String
    let bytes: Int64
    let files: Int
    let skippedBytes: Int64
    let skippedFiles: Int
    /// Wall-clock seconds spent uploading (pauses excluded).
    let activeSeconds: Double
    /// Sum of every parallel lane's busy seconds: about how long the same
    /// bytes take one file at a time, which is how the Drive website uploads.
    let laneSeconds: Double
    let peakParallel: Int
    /// "down" for downloads; nil (older records) means upload.
    var direction: String? = nil

    var isDownload: Bool { direction == "down" }

    var averageSpeed: Double { activeSeconds > 0 ? Double(bytes) / activeSeconds : 0 }
    /// Bytes per second a single connection managed during this run.
    var perConnectionSpeed: Double { laneSeconds > 0 ? Double(bytes) / laneSeconds : 0 }
    /// Estimated time the Drive website would have needed, including the
    /// duplicates Beemr skipped (the website can't tell they're already there).
    var websiteSeconds: Double {
        let skipped = perConnectionSpeed > 0 ? Double(skippedBytes) / perConnectionSpeed : 0
        return max(laneSeconds, activeSeconds) + skipped
    }
    var savedSeconds: Double { max(0, websiteSeconds - activeSeconds) }
}

@MainActor @Observable
final class StatsStore {
    private(set) var runs: [RunRecord] = []
    private let url = AppConfig.supportDirectory.appendingPathComponent("stats.json")

    init() {
        if let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode([RunRecord].self, from: data) {
            runs = saved
        }
    }

    func record(_ s: UploadSession) {
        guard s.uploadedBytes > 0 || s.skippedCount > 0 else { return }
        runs.append(RunRecord(
            date: s.finishedAt ?? Date(),
            name: s.title,
            destination: s.destination?.displayPath ?? "Drive",
            bytes: s.uploadedBytes,
            files: s.doneCount,
            skippedBytes: s.skippedBytes,
            skippedFiles: s.skippedCount,
            activeSeconds: s.activeSeconds,
            laneSeconds: s.laneSeconds,
            peakParallel: s.peakParallel))
        save()
    }

    func record(_ s: DownloadSession) {
        guard s.downloadedBytes > 0 || s.doneCount > 0 else { return }
        runs.append(RunRecord(
            date: s.finishedAt ?? Date(),
            name: s.title,
            destination: s.targetFolder?.path ?? "",
            bytes: s.downloadedBytes,
            files: s.doneCount,
            skippedBytes: s.skippedBytes,
            skippedFiles: s.skippedCount,
            activeSeconds: s.activeSeconds,
            laneSeconds: s.laneSeconds,
            peakParallel: s.peakParallel,
            direction: "down"))
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(runs) { AppConfig.writePrivate(data, to: url) }
    }

    /// Upload runs only; the upload figures and chart use these.
    var uploads: [RunRecord] { runs.filter { !$0.isDownload } }
    var downloads: [RunRecord] { runs.filter(\.isDownload) }
    var downloadedBytes: Int64 { downloads.reduce(0) { $0 + $1.bytes } }
    var downloadedFiles: Int { downloads.reduce(0) { $0 + $1.files } }
    var downloadSavedSeconds: Double { downloads.reduce(0) { $0 + $1.savedSeconds } }
    var downloadAverageSpeed: Double {
        let secs = downloads.reduce(0) { $0 + $1.activeSeconds }
        return secs > 0 ? Double(downloadedBytes) / secs : 0
    }

    var totalBytes: Int64 { uploads.reduce(0) { $0 + $1.bytes } }
    var totalFiles: Int { uploads.reduce(0) { $0 + $1.files } }
    var skippedBytes: Int64 { uploads.reduce(0) { $0 + $1.skippedBytes } }
    var skippedFiles: Int { uploads.reduce(0) { $0 + $1.skippedFiles } }
    var activeSeconds: Double { uploads.reduce(0) { $0 + $1.activeSeconds } }
    var websiteSeconds: Double { uploads.reduce(0) { $0 + $1.websiteSeconds } }
    var savedSeconds: Double { uploads.reduce(0) { $0 + $1.savedSeconds } }
    var averageSpeed: Double { activeSeconds > 0 ? Double(totalBytes) / activeSeconds : 0 }
    var fastest: RunRecord? { uploads.filter { $0.bytes > 500_000_000 }.max { $0.averageSpeed < $1.averageSpeed } }
    var firstDate: Date? { runs.map(\.date).min() }

    /// Bytes uploaded per calendar day for the last `days` days, oldest first.
    func daily(days: Int = 30) -> [(day: Date, bytes: Int64)] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        var buckets: [Date: Int64] = [:]
        for r in uploads { buckets[cal.startOfDay(for: r.date), default: 0] += r.bytes }
        return (0..<days).reversed().compactMap { offset in
            guard let day = cal.date(byAdding: .day, value: -offset, to: today) else { return nil }
            return (day, buckets[day] ?? 0)
        }
    }
}
