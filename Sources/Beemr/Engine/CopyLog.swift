import AppKit
import Foundation

/// A plain text log for each card copy, in ~/Library/Logs/Beemr/Card copies.
/// One line per event with the time: the plan, every file's result and
/// checksum, stops, retries, the summary and the eject. Kept 15 days.
final class CopyLog: @unchecked Sendable {
    static let keepDays = 15
    static var folder: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/Beemr/Card copies", isDirectory: true)
    }

    let url: URL
    private let lock = NSLock()
    private let time: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    init(cardName: String) {
        Self.purgeOld()
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HHmmss"
        let safe = cardName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        url = Self.folder.appendingPathComponent("\(f.string(from: Date())) \(safe).log")
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: nil)
    }

    func write(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        let text = line.split(separator: "\n", omittingEmptySubsequences: false)
            .map { "\(time.string(from: Date()))  \($0)" }.joined(separator: "\n") + "\n"
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        defer { try? h.close() }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: Data(text.utf8))
    }

    /// Deletes logs older than 15 days. Only ever touches .log files in the
    /// Beemr logs folder.
    static func purgeOld() {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-Double(keepDays) * 86_400)
        guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for u in items where u.pathExtension == "log" {
            let d = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
            if d < cutoff { try? fm.removeItem(at: u) }
        }
    }

    @MainActor static func openFolder() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }
}
