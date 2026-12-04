import AppKit
import CryptoKit
import Foundation
import Observation
import UserNotifications

/// Where card copies go. Remembered between cards.
@MainActor @Observable
final class OffloadSettings {
    static let shared = OffloadSettings()

    var videosFolder: URL? { didSet { save(videosFolder, "offload.videos") } }
    var photosFolder: URL? { didSet { save(photosFolder, "offload.photos") } }
    /// Optional second copy of everything, for example on a backup drive.
    var backupFolder: URL? { didSet { save(backupFolder, "offload.backup") } }
    var backupOn: Bool { didSet { UserDefaults.standard.set(backupOn, forKey: "offload.backupOn") } }
    /// Show the copy screen as soon as a camera card is plugged in.
    var offerOnInsert: Bool { didSet { UserDefaults.standard.set(offerOnInsert, forKey: "offload.offer") } }
    var skipProxies: Bool { didSet { UserDefaults.standard.set(skipProxies, forKey: "offload.skipProxies") } }

    private init() {
        videosFolder = Self.load("offload.videos")
        photosFolder = Self.load("offload.photos")
        backupFolder = Self.load("offload.backup")
        backupOn = UserDefaults.standard.bool(forKey: "offload.backupOn")
        offerOnInsert = UserDefaults.standard.object(forKey: "offload.offer") as? Bool ?? true
        // Off by default: on a card, copy everything unless told otherwise.
        skipProxies = UserDefaults.standard.object(forKey: "offload.skipProxies") as? Bool ?? false
    }

    private static func load(_ key: String) -> URL? {
        guard let path = UserDefaults.standard.string(forKey: key) else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private func save(_ url: URL?, _ key: String) {
        UserDefaults.standard.set(url?.path, forKey: key)
    }
}

/// Copies a camera card (all of it, or the folders, days or clips you pick) to the
/// SSD. The safeguards, in order:
/// 1. A manifest of every selected file is fixed before the copy starts.
/// 2. Each file is read once from the card while its MD5 is computed, written to a
///    temporary name, then read back from the SSD and hashed again. Only a match
///    gets the real name.
/// 3. A file already at the destination counts only if its MD5 matches the card.
///    A different file with the same name is never overwritten; the card's copy
///    is saved next to it with a suffix.
/// 4. At the end every manifest line is Verified or Failed. The numbers must add
///    up, failures are shown loudly, and Retry runs only the failed files.
/// 5. A report listing every file, its checksum and where it went is saved next
///    to the copy. Nothing on the card is ever changed or deleted.
@MainActor @Observable
final class OffloadSession: Identifiable {
    enum Phase: Equatable {
        case scanning
        case ready
        case copying
        case finished
        case stopped
        case failed(String)
    }

    enum Status: Equatable {
        case pending
        case verified
        case alreadyThere
        case failed(String)

        var isOK: Bool { self == .verified || self == .alreadyThere }
        var isFailed: Bool { if case .failed = self { true } else { false } }
    }

    struct Entry: Identifiable {
        let file: LocalFile
        var status: Status = .pending
        var md5: String?
        var targets: [URL] = []
        var note: String?
        var id: String { file.relativePath }
    }

    let id = UUID()
    let card: URL
    let cardName: String
    let insertedAt = Date()

    private(set) var phase: Phase = .scanning
    /// Everything on the card Beemr can copy (system clutter and, if you chose,
    /// camera proxies left out and counted in `leftOutOnCard`).
    private(set) var files: [LocalFile] = []
    private(set) var leftOutOnCard = 0
    /// Relative paths the user unticked.
    var excluded: Set<String> = []

    /// The manifest: fixed when a copy starts.
    private(set) var entries: [Entry] = []
    private(set) var copiedBytes: Int64 = 0
    private(set) var manifestBytes: Int64 = 0
    private(set) var bytesPerSecond: Double = 0
    private(set) var current: [String] = []
    private(set) var ejected = false
    private(set) var startedAt: Date?
    private(set) var finishedAt: Date?
    private(set) var reportURLs: [URL] = []
    private(set) var usedBackup = false

    /// Set when the card was pulled out before the copy finished.
    var removed = false
    /// An earlier verified copy of this same card, if Beemr made one.
    private(set) var previousCopy: CardHistory.Match?

    /// Identifies the card itself. Formatting gives it a new ID.
    var volumeID: String {
        (try? card.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString) ?? "name:" + cardName
    }

    /// The whole card is copied and every file checked, including the backup
    /// copy when backup is on. Only then is it safe to format.
    var safeToFormat: Bool { phase == .finished && allVerified && !isPartial }
    var onEnd: ((OffloadSession) -> Void)?

    private var runner: Task<Void, Never>?
    private var activity: NSObjectProtocol?
    private var counters: [String: ByteCounter] = [:]
    private var settledBytes: Int64 = 0

    init(card: URL) {
        self.card = card
        let name = (try? card.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName) ?? card.lastPathComponent
        self.cardName = name
        scan()
    }

    // MARK: What's on the card, and what's picked

    var selected: [LocalFile] { files.filter { !excluded.contains($0.relativePath) } }
    var selectedBytes: Int64 { selected.reduce(0) { $0 + $1.size } }
    var isPartial: Bool { !excluded.isEmpty }
    var title: String { cardName }
    var isActive: Bool { phase == .copying }
    var progress: Double { manifestBytes > 0 ? Double(copiedBytes) / Double(manifestBytes) : 0 }

    var verifiedCount: Int { entries.filter { $0.status.isOK }.count }
    var alreadyThereCount: Int { entries.filter { $0.status == .alreadyThere }.count }
    var failedEntries: [Entry] { entries.filter { $0.status.isFailed } }
    var pendingCount: Int { entries.filter { $0.status == .pending }.count }
    /// True only when every file in the manifest is verified.
    var allVerified: Bool { !entries.isEmpty && verifiedCount == entries.count }

    /// "2026-12-04 SONY A7IV", the folder made inside each destination.
    var subfolderName: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let safe = cardName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return "\(f.string(from: insertedAt)) \(safe)"
    }

    func scan() {
        phase = .scanning
        let card = card
        var options = ScanOptions()
        options.skipCameraProxies = OffloadSettings.shared.skipProxies
        Task {
            let result = await Task.detached { try? LocalScanner.scan(card, options: options) }.value
            guard let result else {
                phase = .failed("Couldn't read the card. Check it's still plugged in.")
                return
            }
            files = result.files
            leftOutOnCard = result.skipped
            excluded = excluded.filter { p in result.files.contains { $0.relativePath == p } }
            previousCopy = CardHistory.shared.match(volume: volumeID, files: result.files)
            phase = .ready
        }
    }

    func setIncluded(_ paths: [String], _ on: Bool) {
        if on { excluded.subtract(paths) } else { excluded.formUnion(paths) }
    }

    // MARK: Before copying

    private func freeSpace(at url: URL) -> Int64? {
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return v?.volumeAvailableCapacityForImportantUsage
    }

    private func primaryFolder(for f: LocalFile) -> URL? {
        let s = OffloadSettings.shared
        return f.kind == .photo ? s.photosFolder : s.videosFolder
    }

    struct SpaceNeed: Identifiable {
        let drive: String
        let need: Int64
        let free: Int64?
        var id: String { drive }
        var fits: Bool { (free ?? 0) >= need }
    }

    /// Space needed on each destination drive for the current selection
    /// (videos, photos and backup added up per drive), next to what's free.
    var spaceNeeds: [SpaceNeed] {
        let s = OffloadSettings.shared
        let pick = selected
        var need: [String: (URL, Int64)] = [:]
        func add(_ folder: URL, _ bytes: Int64) {
            let vol = (try? folder.resourceValues(forKeys: [.volumeURLKey]).volume)?.path ?? folder.path
            need[vol] = (folder, (need[vol]?.1 ?? 0) + bytes)
        }
        for f in pick { if let d = primaryFolder(for: f) { add(d, f.size) } }
        if s.backupOn, let b = s.backupFolder { add(b, pick.reduce(0) { $0 + $1.size }) }
        return need.map { vol, pair in
            let (folder, bytes) = pair
            let exists = FileManager.default.fileExists(atPath: folder.path)
            let name = (try? folder.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName) ?? URL(fileURLWithPath: vol).lastPathComponent
            return SpaceNeed(drive: name, need: bytes, free: exists ? freeSpace(at: folder) : nil)
        }
        .sorted { $0.drive < $1.drive }
    }

    /// The problem stopping a copy, in words, or nil when it can start.
    var blocker: String? {
        let s = OffloadSettings.shared
        let pick = selected
        if pick.isEmpty { return files.isEmpty ? "Nothing to copy on this card." : "Nothing is selected." }
        if pick.contains(where: { $0.kind != .photo }) && s.videosFolder == nil { return "Choose where videos go." }
        if pick.contains(where: { $0.kind == .photo }) && s.photosFolder == nil { return "Choose where photos go." }
        if s.backupOn && s.backupFolder == nil { return "Choose the backup folder, or turn backup off." }
        for n in spaceNeeds {
            if n.free == nil { return "\(n.drive) isn't available. Is the drive plugged in?" }
            if !n.fits { return "Not enough space on \(n.drive): needs \(Fmt.bytes(n.need)), \(Fmt.bytes(n.free ?? 0)) free." }
        }
        if let b = s.backupFolder, s.backupOn,
           [s.videosFolder, s.photosFolder].contains(where: { $0?.standardizedFileURL == b.standardizedFileURL }) {
            return "The backup folder must be different from the main folders."
        }
        return nil
    }

    // MARK: Copy

    /// Starts a copy of the current selection, or retries only the failed files.
    func start(retryFailed: Bool = false) {
        guard phase == .ready || phase == .stopped || phase == .finished else { return }
        let s = OffloadSettings.shared
        let sub = subfolderName

        if retryFailed || (phase == .stopped && !entries.isEmpty) {
            for i in entries.indices where !entries[i].status.isOK {
                entries[i].status = .pending
                entries[i].note = nil
            }
        } else {
            guard blocker == nil else { return }
            usedBackup = s.backupOn && s.backupFolder != nil
            // Keep the card's own folder layout under one dated folder: no name
            // clashes, and camera folder structures (Sony M4ROOT, Canon CLIPS) stay intact.
            entries = selected.map { f in
                var targets: [URL] = []
                if let base = primaryFolder(for: f) {
                    targets.append(base.appendingPathComponent(sub, isDirectory: true).appendingPathComponent(f.relativePath))
                }
                if usedBackup, let b = s.backupFolder {
                    targets.append(b.appendingPathComponent(sub, isDirectory: true).appendingPathComponent(f.relativePath))
                }
                return Entry(file: f, targets: targets)
            }
        }

        let todo = entries.indices.filter { entries[$0].status == .pending }
        manifestBytes = entries.reduce(0) { $0 + $1.file.size }
        settledBytes = entries.filter { $0.status.isOK }.reduce(0) { $0 + $1.file.size }
        copiedBytes = settledBytes
        phase = .copying
        startedAt = startedAt ?? Date()
        finishedAt = nil
        hold(true)
        runner = Task { [weak self] in await self?.run(todo) }
    }

    private func run(_ todo: [Int]) async {
        var queue = todo[...]
        let lanes = 2
        await withTaskGroup(of: (Int, CopyOutcome).self) { group in
            @MainActor func launch() {
                guard let i = queue.popFirst() else { return }
                let entry = entries[i]
                current.append(entry.file.name)
                let progress = ByteCounter()
                counters[entry.id] = progress
                group.addTask {
                    let r = await Task.detached(priority: .userInitiated) {
                        OffloadSession.copyVerified(entry.file.url, to: entry.targets, size: entry.file.size,
                                                    modified: entry.file.modified) { n in progress.add(n) }
                    }.value
                    return (i, r)
                }
            }
            for _ in 0..<lanes { launch() }
            let ticker = Task { @MainActor [weak self] in
                var window: [(Date, Int64)] = [(Date(), 0)]
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(500))
                    guard let self else { return }
                    let total = self.settledBytes + self.counters.values.reduce(0) { $0 + $1.value }
                    self.copiedBytes = total
                    window.append((Date(), total))
                    if window.count > 10 { window.removeFirst() }
                    if let first = window.first, let last = window.last, last.0 > first.0 {
                        self.bytesPerSecond = Double(last.1 - first.1) / last.0.timeIntervalSince(first.0)
                    }
                }
            }
            for await (i, outcome) in group {
                let entry = entries[i]
                counters[entry.id] = nil
                current.removeAll { $0 == entry.file.name }
                settledBytes += entry.file.size
                copiedBytes = settledBytes
                entries[i].md5 = outcome.md5
                entries[i].note = outcome.note
                if let finalTargets = outcome.targets { entries[i].targets = finalTargets }
                switch outcome.result {
                case .copied: entries[i].status = .verified
                case .alreadyThere: entries[i].status = .alreadyThere
                case .failed(let reason): entries[i].status = .failed(reason)
                }
                if Task.isCancelled { continue }
                launch()
            }
            ticker.cancel()
        }
        counters = [:]
        bytesPerSecond = 0
        current = []
        hold(false)
        finishedAt = Date()
        phase = Task.isCancelled ? .stopped : .finished
        writeReports()
        if phase == .finished && allVerified {
            CardHistory.shared.add(volume: volumeID, cardName: cardName, keys: entries.map { CardHistory.key($0.file) })
        }
        if phase == .finished { announce() }
        onEnd?(self)
    }

    func stop() { runner?.cancel() }

    /// After a copy, go back to picking so more of the same card can be copied.
    /// Files already copied are recognised by checksum and not copied twice.
    func pickMore() {
        guard phase != .copying, phase != .scanning else { return }
        entries = []
        copiedBytes = 0
        manifestBytes = 0
        settledBytes = 0
        startedAt = nil
        finishedAt = nil
        phase = .ready
    }

    private func announce() {
        let failed = failedEntries.count
        NSSound(named: failed == 0 ? "Glass" : "Basso")?.play()
        let content = UNMutableNotificationContent()
        if failed == 0 && safeToFormat {
            content.title = "\(cardName) is safe to format"
            content.body = "All \(entries.count) files match the card\(usedBackup ? ", on both drives" : "")."
        } else if failed == 0 {
            content.title = "Selected files copied and verified"
            content.body = "\(entries.count) files from \(cardName) match the card. The rest of the card isn't copied."
        } else {
            content.title = "\(failed) files NOT copied from \(cardName)"
            content.body = "Don't format this card. Open Beemr and press Retry failed files."
        }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
        if failed > 0 { NSApp.requestUserAttention(.criticalRequest) }
    }

    func eject() {
        do {
            try NSWorkspace.shared.unmountAndEjectDevice(at: card)
            ejected = true
        } catch {
            ejectError = "Couldn't eject: \(error.localizedDescription). Close anything using the card and try again."
        }
    }
    var ejectError: String?

    func showInFinder() {
        let s = OffloadSettings.shared
        var urls = [s.videosFolder, s.photosFolder].compactMap { $0?.appendingPathComponent(subfolderName, isDirectory: true) }
        if usedBackup, let b = s.backupFolder { urls.append(b.appendingPathComponent(subfolderName, isDirectory: true)) }
        let existing = Array(Set(urls.filter { FileManager.default.fileExists(atPath: $0.path) }))
        if !existing.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(existing) }
    }

    func openReport() {
        if let r = reportURLs.first { NSWorkspace.shared.open(r) }
    }

    private func hold(_ on: Bool) {
        if on, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Copying a card")
        } else if !on, let a = activity {
            ProcessInfo.processInfo.endActivity(a)
            activity = nil
        }
    }

    // MARK: Report

    /// Writes "Beemr copy report.txt" into each dated folder and keeps a copy in
    /// Application Support. Every manifest line is listed with its result.
    private func writeReports() {
        let df = ISO8601DateFormatter()
        var lines: [String] = []
        let failed = failedEntries.count
        lines.append("BEEMR CARD COPY REPORT")
        lines.append("Card: \(cardName)  (\(card.path))")
        lines.append("Started: \(startedAt.map { df.string(from: $0) } ?? "-")   Finished: \(finishedAt.map { df.string(from: $0) } ?? "-")")
        lines.append("Selection: \(isPartial ? "part of the card (\(entries.count) of \(files.count) files)" : "whole card (\(entries.count) files)")")
        lines.append("Left out by settings: \(leftOutOnCard) system\(OffloadSettings.shared.skipProxies ? " and camera proxy" : "") files")
        lines.append("Backup copy: \(usedBackup ? "yes" : "no")")
        lines.append("")
        lines.append("RESULT: \(failed == 0 && pendingCount == 0 ? "ALL \(entries.count) FILES VERIFIED" : "\(failed) FAILED, \(pendingCount) NOT STARTED. DO NOT FORMAT THIS CARD")")
        lines.append(safeToFormat ? "SAFE TO FORMAT: the whole card is copied and verified." : "NOT SAFE TO FORMAT: \(isPartial ? "only part of the card was copied" : "not every file is verified").")
        lines.append("Verified (copied now): \(entries.count - alreadyThereCount - failed - pendingCount)")
        lines.append("Verified (already on the SSD, checksum matched): \(alreadyThereCount)")
        lines.append("Failed: \(failed)")
        lines.append("Not started (copy stopped): \(pendingCount)")
        lines.append("Total in manifest: \(entries.count), \(Fmt.bytes(manifestBytes))")
        lines.append("")
        lines.append("status\tmd5\tbytes\tcard path\tcopied to\tnote")
        for e in entries {
            let status: String
            switch e.status {
            case .verified: status = "VERIFIED"
            case .alreadyThere: status = "ALREADY THERE"
            case .pending: status = "NOT STARTED"
            case .failed(let r): status = "FAILED: \(r)"
            }
            lines.append([status, e.md5 ?? "", "\(e.file.size)", e.file.relativePath,
                          e.targets.map(\.path).joined(separator: " | "), e.note ?? ""].joined(separator: "\t"))
        }
        let text = lines.joined(separator: "\n") + "\n"
        let stamp = DateFormatter()
        stamp.dateFormat = "HHmmss"
        let name = "Beemr copy report \(stamp.string(from: finishedAt ?? Date())).txt"

        var folders = Set<URL>()
        for e in entries { for t in e.targets {
            // The dated folder is the first path component under each base.
            var u = t
            while u.lastPathComponent != subfolderName && u.pathComponents.count > 1 { u.deleteLastPathComponent() }
            if u.lastPathComponent == subfolderName { folders.insert(u) }
        } }
        let archive = AppConfig.supportDirectory.appendingPathComponent("Reports", isDirectory: true)
        folders.insert(archive)
        var written: [URL] = []
        for folder in folders.sorted(by: { $0.path < $1.path }) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(folder == archive ? "\(subfolderName) \(name)" : name)
            if (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil { written.append(url) }
        }
        reportURLs = written.filter { $0.deletingLastPathComponent() != archive } + written.filter { $0.deletingLastPathComponent() == archive }
    }

    // MARK: One file

    enum CopyResult: Sendable { case copied, alreadyThere, failed(String) }

    struct CopyOutcome: Sendable {
        var result: CopyResult
        var md5: String?
        var note: String?
        /// Set when a target had to change (a different file was already there).
        var targets: [URL]?
    }

    /// Reads the card file once, hashing it and writing it to every target that
    /// needs it under a temporary name, then reads each copy back and compares.
    nonisolated static func copyVerified(_ src: URL, to targets: [URL], size: Int64, modified: Date,
                                         onBytes: @Sendable (Int64) -> Void) -> CopyOutcome {
        let fm = FileManager.default
        guard !targets.isEmpty else { return CopyOutcome(result: .failed("No destination chosen")) }
        var finalTargets = targets
        var notes: [String] = []

        // Targets that already hold a file of the same size: check them by checksum.
        var existing: [Int] = []
        for (i, t) in targets.enumerated() {
            if let attrs = try? fm.attributesOfItem(atPath: t.path) {
                if (attrs[.size] as? NSNumber)?.int64Value == size { existing.append(i) }
                else { finalTargets[i] = freeName(t); notes.append("A different file named \(t.lastPathComponent) was already there; saved as \(finalTargets[i].lastPathComponent)") }
            }
        }
        var writeTo = finalTargets.indices.filter { !existing.contains($0) }

        do {
            let sourceHash: String
            var parts: [Int: (URL, FileHandle)] = [:]
            defer { for (_, (_, h)) in parts { try? h.close() } }
            for i in writeTo {
                let t = finalTargets[i]
                try fm.createDirectory(at: t.deletingLastPathComponent(), withIntermediateDirectories: true)
                let part = t.appendingPathExtension("beemr-part")
                try? fm.removeItem(at: part)
                guard fm.createFile(atPath: part.path, contents: nil) else { return CopyOutcome(result: .failed("Couldn't write to \(t.deletingLastPathComponent().lastPathComponent)")) }
                parts[i] = (part, try FileHandle(forWritingTo: part))
            }
            let reader = try FileHandle(forReadingFrom: src)
            defer { try? reader.close() }
            var md5 = Insecure.MD5()
            var read: Int64 = 0
            while true {
                if Task.isCancelled {
                    for (_, (p, _)) in parts { try? fm.removeItem(at: p) }
                    return CopyOutcome(result: .failed("Stopped before this file finished"))
                }
                guard let chunk = try reader.read(upToCount: 8 * 1024 * 1024), !chunk.isEmpty else { break }
                md5.update(data: chunk)
                for (_, (_, h)) in parts { try h.write(contentsOf: chunk) }
                read += Int64(chunk.count)
                onBytes(Int64(chunk.count))
            }
            guard read == size else {
                for (_, (p, _)) in parts { try? fm.removeItem(at: p) }
                return CopyOutcome(result: .failed("Read \(read) of \(size) bytes from the card"))
            }
            sourceHash = md5.finalize().hex

            // Same-size files already there: a match counts, a mismatch is kept and the card's copy saved beside it.
            var redo: [Int] = []
            for i in existing {
                if hash(finalTargets[i]) != sourceHash {
                    let t = finalTargets[i]
                    finalTargets[i] = freeName(t)
                    notes.append("A different file named \(t.lastPathComponent) was already there; saved as \(finalTargets[i].lastPathComponent)")
                    redo.append(i)
                }
            }
            if !redo.isEmpty {
                // Rare: copy again just for these, then verify like the rest.
                let again = copyVerified(src, to: redo.map { finalTargets[$0] }, size: size, modified: modified) { _ in }
                guard case .copied = again.result else {
                    return CopyOutcome(result: again.result, md5: sourceHash, note: notes.joined(separator: "; "), targets: finalTargets)
                }
            }

            for (i, (part, handle)) in parts {
                try handle.synchronize()
                try handle.close()
                guard hash(part) == sourceHash else {
                    try? fm.removeItem(at: part)
                    return CopyOutcome(result: .failed("Copy on \(finalTargets[i].deletingLastPathComponent().lastPathComponent) didn't match the card"),
                                       md5: sourceHash, note: notes.isEmpty ? nil : notes.joined(separator: "; "), targets: finalTargets)
                }
                try fm.moveItem(at: part, to: finalTargets[i])
                try? fm.setAttributes([.modificationDate: modified], ofItemAtPath: finalTargets[i].path)
            }
            parts = [:]
            writeTo = []
            let note = notes.isEmpty ? nil : notes.joined(separator: "; ")
            let result: CopyResult = (existing.count == targets.count && redoIsEmpty(redo)) ? .alreadyThere : .copied
            return CopyOutcome(result: result, md5: sourceHash, note: note, targets: finalTargets)
        } catch {
            for t in finalTargets { try? fm.removeItem(at: t.appendingPathExtension("beemr-part")) }
            return CopyOutcome(result: .failed(error.localizedDescription), note: notes.isEmpty ? nil : notes.joined(separator: "; "))
        }
    }

    nonisolated private static func redoIsEmpty(_ r: [Int]) -> Bool { r.isEmpty }

    nonisolated private static func hash(_ url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var md5 = Insecure.MD5()
        while let chunk = try? h.read(upToCount: 8 * 1024 * 1024), !chunk.isEmpty { md5.update(data: chunk) }
        return md5.finalize().hex
    }

    /// "A001.MP4" → "A001 (card copy 2).MP4", the first name not taken.
    nonisolated private static func freeName(_ url: URL) -> URL {
        let dir = url.deletingLastPathComponent()
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var n = 2
        while true {
            let candidate = dir.appendingPathComponent("\(stem) (card copy \(n))" + (ext.isEmpty ? "" : ".\(ext)"))
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }

    /// True for a volume that looks like a camera card.
    nonisolated static func isCameraCard(_ volume: URL) -> Bool {
        let fm = FileManager.default
        let markers = ["DCIM", "PRIVATE/M4ROOT", "PRIVATE/AVCHD", "CLIP", "XDROOT", "CONTENTS/CLIPS001"]
        return markers.contains { fm.fileExists(atPath: volume.appendingPathComponent($0).path) }
    }
}

/// Bytes copied so far by one file, read by the progress ticker.
final class ByteCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var total: Int64 = 0
    func add(_ n: Int64) { lock.lock(); total += n; lock.unlock() }
    var value: Int64 { lock.lock(); defer { lock.unlock() }; return total }
}

/// Cards Beemr has fully copied and verified before, so plugging the same card
/// in again can say so. A card is known by its volume ID, which changes when
/// it's formatted, and each file by its path on the card and size.
@MainActor
final class CardHistory {
    static let shared = CardHistory()

    struct Record: Codable {
        let volume: String
        let cardName: String
        let date: Date
        let keys: [String]
    }

    struct Match {
        let date: Date
        /// Files on the card now that were in an earlier verified copy.
        let covered: Int
        let total: Int
        var all: Bool { covered == total }
    }

    private var records: [Record] = []
    private let file = AppConfig.supportDirectory.appendingPathComponent("card-history.json")

    private init() {
        if let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode([Record].self, from: data) {
            records = saved
        }
    }

    nonisolated static func key(_ f: LocalFile) -> String { "\(f.relativePath)|\(f.size)" }

    func match(volume: String, files: [LocalFile]) -> Match? {
        let past = records.filter { $0.volume == volume }
        guard let latest = past.map(\.date).max(), !files.isEmpty else { return nil }
        let known = Set(past.flatMap(\.keys))
        let covered = files.filter { known.contains(Self.key($0)) }.count
        return covered == 0 ? nil : Match(date: latest, covered: covered, total: files.count)
    }

    func add(volume: String, cardName: String, keys: [String]) {
        records.append(Record(volume: volume, cardName: cardName, date: Date(), keys: keys))
        if records.count > 100 { records.removeFirst(records.count - 100) }
        if let data = try? JSONEncoder().encode(records) { AppConfig.writePrivate(data, to: file) }
    }
}
