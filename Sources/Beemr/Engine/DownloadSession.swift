import AppKit
import CryptoKit
import Foundation
import UserNotifications

@MainActor @Observable
final class DownloadItem: Identifiable {
    enum Status: Equatable { case queued, downloading, done, skipped, failed(String) }

    let entry: RemoteEntry
    /// Where the finished file lands.
    let localURL: URL
    var include = true
    /// A file with the same name and size is already in the destination.
    var alreadyHere = false
    /// A file with the same name but a different size is there; it gets replaced.
    var differs = false
    var status: Status = .queued
    var received: Int64 = 0
    var verified: Bool?
    var lane: Int?

    nonisolated var id: String { entry.id + "|" + entry.relativePath }
    var size: Int64 { entry.size }
    var name: String { localURL.lastPathComponent }
    var kind: FileKind { entry.kind }

    init(entry: RemoteEntry, localURL: URL) {
        self.entry = entry
        self.localURL = localURL
    }
}

/// Downloads a Drive folder to a local folder, keeping its structure.
///
/// Speed notes (the same ideas rclone, IDM and Cyberduck use):
/// - Several files at once, each on its own connection, adapting the count
///   to the network like uploads do.
/// - Big files are split into 4 to 8 byte ranges fetched in parallel over
///   separate connections and written straight into place, so one long panel
///   video can use the whole line instead of one TCP connection's worth.
/// - Finished ranges are remembered, so a dropped connection, sleep or quit
///   only re-fetches the piece that was in flight.
/// - Files already there (same name and size) are skipped.
/// - Every file's MD5 is checked against Drive's before it gets its real name.
@MainActor @Observable
final class DownloadSession {
    enum Phase: Equatable {
        case idle
        case scanning(String, Double?)
        case review
        case downloading
        case paused(String?)
        case finished
        case failed(String)
    }

    struct Options: Equatable {
        var photos = true
        var videos = true
        var other = true
        /// Save Google Docs, Sheets and Slides as Word, Excel and PowerPoint.
        var exportDocs = true
        /// Check every file against Drive's MD5 after it lands.
        var verify = true

        func allows(_ kind: FileKind) -> Bool {
            switch kind {
            case .photo: photos
            case .video: videos
            case .other: other
            }
        }
    }

    private(set) var phase: Phase = .idle
    private(set) var items: [DownloadItem] = []
    private(set) var link: DownloadLink?
    private(set) var folderName = ""
    /// The local folder the user picked. Files go into a folder named after the Drive folder inside it.
    private(set) var destination: URL?
    private(set) var freeSpace: Int64?
    var options = Options() { didSet { if phase == .review { applyOptions() } } }

    private(set) var bytesPerSecond: Double = 0
    private(set) var parallel = 0
    private(set) var limit = 6
    private(set) var startedAt: Date?
    private(set) var finishedAt: Date?
    private(set) var networkNote: String?
    private(set) var peakParallel = 0
    private(set) var activeSeconds: Double = 0
    private(set) var laneSeconds: Double = 0

    let id = UUID()
    let createdAt = Date()
    var onEnd: ((DownloadSession) -> Void)?
    private var reportedEnd = false

    private let provider: any DownloadSource
    /// "Google Drive" or "Dropbox".
    var serviceName: String { provider.serviceName }
    private let throttle: ThrottleCounter
    private var runner: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var activity: NSObjectProtocol?
    private var controller = AdaptiveConcurrency(start: 6, max: 12)
    private var sampleBytes: Int64 = 0
    private var sampleTime = Date()
    private var windowBytes: Int64 = 0
    private var windowStart = Date()

    init(provider: any DownloadSource, throttle: ThrottleCounter) {
        self.provider = provider
        self.throttle = throttle
        NetworkWatch.shared.observe { [weak self] in
            Task { @MainActor in self?.networkChanged() }
        }
    }

    // MARK: Numbers the screens read, refreshed about once a second

    struct Live {
        var total: Int64 = 0
        var received: Int64 = 0
        var done = 0
        var included = 0
        var active: [DownloadItem] = []
        var failed: [DownloadItem] = []
        var recent: [DownloadItem] = []
    }
    private(set) var live = Live()

    func refreshLive() {
        var l = Live()
        var recent: [DownloadItem] = []
        for item in items where item.include {
            l.included += 1
            l.total += item.size
            l.received += min(item.received, item.size)
            switch item.status {
            case .done: l.done += 1; recent.append(item)
            case .downloading: l.active.append(item)
            case .failed: l.failed.append(item)
            default: break
            }
        }
        l.recent = Array(recent.suffix(8).reversed())
        live = l
    }

    var title: String { folderName.isEmpty ? "Download" : folderName }
    var totalBytes: Int64 { live.total }
    var receivedBytes: Int64 { live.received }
    var doneCount: Int { live.done }
    var failed: [DownloadItem] { live.failed }
    var progress: Double { totalBytes == 0 ? (doneCount > 0 ? 1 : 0) : Double(receivedBytes) / Double(totalBytes) }
    var eta: Double {
        guard bytesPerSecond > 1 else { return .infinity }
        return Double(totalBytes - receivedBytes) / bytesPerSecond
    }
    var isActive: Bool {
        switch phase {
        case .downloading, .paused: true
        default: false
        }
    }
    var alreadyHere: [DownloadItem] { items.filter(\.alreadyHere) }
    var differing: [DownloadItem] { items.filter { $0.differs && $0.include } }
    var docs: [DownloadItem] { items.filter { $0.entry.isGoogleDoc } }
    var downloadedBytes: Int64 { items.filter { $0.status == .done }.reduce(0) { $0 + $1.size } }
    var skippedBytes: Int64 { items.filter(\.alreadyHere).reduce(0) { $0 + $1.size } }
    var skippedCount: Int { alreadyHere.count }
    var notEnoughSpace: Bool {
        guard let freeSpace else { return false }
        return totalBytes - receivedBytes > freeSpace
    }
    /// The folder the files land in.
    var targetFolder: URL? {
        guard let destination else { return nil }
        return folderName.isEmpty ? destination : destination.appendingPathComponent(folderName, isDirectory: true)
    }
    func count(_ kind: FileKind) -> Int { items.filter { $0.kind == kind }.count }
    func bytes(_ kind: FileKind) -> Int64 { items.filter { $0.kind == kind }.reduce(0) { $0 + $1.size } }

    // MARK: Step 1: read the Drive folder and compare with what's here

    func prepare(link: DownloadLink, into destination: URL) {
        self.link = link
        self.destination = destination
        items = []
        phase = .scanning("Opening the \(provider.serviceName) link", nil)
        runner?.cancel()
        let provider = self.provider
        runner = Task {
            do {
                let meta = try await provider.open(link)
                var entries: [RemoteEntry]
                if meta.isFolder {
                    folderName = GoogleDriveProvider.safeName(meta.name)
                    phase = .scanning("Reading \(meta.name)", nil)
                    entries = try await provider.walk(link) { folders, files in
                        Task { @MainActor in
                            guard case .scanning = self.phase else { return }
                            self.phase = .scanning("Found \(files) files in \(folders) folders", nil)
                        }
                    }
                } else {
                    folderName = ""
                    entries = meta.entry.map { [$0] } ?? []
                }
                try Task.checkCancellation()
                phase = .scanning("Checking what's already on this Mac", nil)
                let root = folderName.isEmpty ? destination : destination.appendingPathComponent(folderName, isDirectory: true)
                let built = await Task.detached { Self.compare(entries, root: root) }.value
                items = built.map { b in
                    let item = DownloadItem(entry: b.entry, localURL: b.url)
                    item.alreadyHere = b.same
                    item.differs = b.differs
                    return item
                }
                freeSpace = Self.freeSpace(at: destination)
                applyOptions()
                phase = .review
            } catch is CancellationError {
                phase = .idle
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    private struct Built: Sendable { let entry: RemoteEntry; let url: URL; let same: Bool; let differs: Bool }

    nonisolated private static func compare(_ entries: [RemoteEntry], root: URL) -> [Built] {
        let fm = FileManager.default
        var used = Set<String>()
        return entries.map { e in
            var name = e.name
            if e.isGoogleDoc, let ext = e.export?.ext { name += "." + ext }
            var rel = e.relativeDir.isEmpty ? name : e.relativeDir + "/" + name
            // Drive allows two files with the same name in a folder; a Mac doesn't.
            if used.contains(rel.lowercased()) {
                let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
                var n = 2
                repeat {
                    let alt = ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)"
                    rel = e.relativeDir.isEmpty ? alt : e.relativeDir + "/" + alt
                    n += 1
                } while used.contains(rel.lowercased())
            }
            used.insert(rel.lowercased())
            let url = root.appendingPathComponent(rel)
            let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? nil
            let same = size != nil && !e.isGoogleDoc && size == e.size
            return Built(entry: e, url: url, same: same, differs: size != nil && !same && !e.isGoogleDoc)
        }
    }

    nonisolated private static func freeSpace(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let v = values?.volumeAvailableCapacityForImportantUsage, v > 0 { return v }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }

    /// Applies the kind filters and skip rules to every file.
    func applyOptions() {
        for item in items {
            let wanted: Bool
            if item.entry.isGoogleDoc {
                wanted = options.exportDocs && item.entry.export != nil
            } else {
                wanted = options.allows(item.kind) && !item.alreadyHere
            }
            item.include = wanted
            item.status = wanted ? .queued : .skipped
        }
        refreshLive()
    }

    func setAlreadyHere(download: Bool) {
        for item in items where item.alreadyHere && options.allows(item.kind) {
            item.include = download
            item.status = download ? .queued : .skipped
        }
        refreshLive()
    }

    // MARK: Step 2: download

    func start() {
        guard phase == .review || isPausedState || phase == .finished else { return }
        if startedAt == nil { startedAt = Date() }
        finishedAt = nil
        phase = .downloading
        for item in items where item.include {
            if case .failed = item.status { item.status = .queued }
        }
        holdSleep(true)
        startTicker()
        runner = Task(priority: .userInitiated) { await run() }
    }

    var isPausedState: Bool { if case .paused = phase { true } else { false } }

    func pause() {
        guard phase == .downloading else { return }
        phase = .paused(nil)
        runner?.cancel()
    }

    func resume() { if isPausedState { start() } }

    func retryFailed() {
        refreshLive()
        for item in failed { item.status = .queued }
        start()
    }

    func cancel() {
        runner?.cancel()
        ticker?.cancel()
        holdSleep(false)
        if doneCount > 0 { reportEnd() }
        phase = .idle
    }

    private func reportEnd() {
        guard !reportedEnd else { return }
        reportedEnd = true
        if finishedAt == nil { finishedAt = Date() }
        onEnd?(self)
    }

    /// One byte range of one file.
    private struct Piece: Sendable {
        let index: Int
        let range: ClosedRange<Int64>
    }

    private static let splitAt: Int64 = 64 * 1024 * 1024

    nonisolated private static func pieces(for size: Int64, split: Bool) -> [Piece] {
        guard split, size >= splitAt else { return size > 0 ? [Piece(index: 0, range: 0...(size - 1))] : [] }
        let count: Int64 = size >= 2 * 1024 * 1024 * 1024 ? 8 : 4
        let length = (size + count - 1) / count
        return (0..<count).map { i in
            let lo = i * length
            return Piece(index: Int(i), range: lo...min(size - 1, lo + length - 1))
        }
    }

    private struct Work {
        let item: DownloadItem
        let piece: Piece?
        @MainActor var big: Bool { piece.map { _ in item.size >= Self.bigSize } ?? false }
        static let bigSize: Int64 = 64 * 1024 * 1024
    }

    private func run() async {
        guard let target = targetFolder else { return }
        try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)

        // Lay out the work: whole small files, and pieces of big ones.
        var big: [Work] = [], small: [Work] = []
        var remaining: [String: Int] = [:]
        var handles: [String: Int32] = [:]
        // Pieces of each file on the wire. A file's descriptor is closed only
        // when none are, so a late write can never land in a reused descriptor.
        var inFlight: [String: Int] = [:]
        for item in items where item.include && item.status == .queued {
            item.received = 0
            if item.entry.isGoogleDoc || item.size == 0 {
                small.append(Work(item: item, piece: nil))
                remaining[item.id] = 1
                continue
            }
            let all = Self.pieces(for: item.size, split: provider.splitsBigFiles)
            let done = await DownloadResume.shared.done(for: item.entry, partURL: Self.partURL(item.localURL))
            let todo = all.filter { !done.contains($0.index) }
            item.received = all.filter { done.contains($0.index) }.reduce(0) { $0 + Int64($1.range.count) }
            if todo.isEmpty {
                small.append(Work(item: item, piece: nil)) // all pieces here; just verify and finish
                remaining[item.id] = 1
                continue
            }
            remaining[item.id] = todo.count
            for p in todo {
                let w = Work(item: item, piece: p)
                if item.size >= Work.bigSize { big.append(w) } else { small.append(w) }
            }
        }
        // Spread big files' pieces so several big files progress together.
        big.sort { ($0.piece?.index ?? 0, $0.item.size) < ($1.piece?.index ?? 0, $1.item.size) }
        refreshLive()

        var freeLanes = Array(0..<12)
        var running = 0, runningBig = 0
        let verify = options.verify
        let provider = self.provider

        enum Event { case piece(Work, lane: Int, error: Error?), finalized, tick }
        var finishing = 0

        await withTaskGroup(of: Event.self) { group in
            group.addTask { try? await Task.sleep(for: .seconds(2)); return .tick }
            while !Task.isCancelled {
                limit = controller.limit
                while running < limit, !freeLanes.isEmpty, !(big.isEmpty && small.isEmpty) {
                    if Task.isCancelled { break }
                    let takeBig = !big.isEmpty && (runningBig < max(2, limit / 2) || small.isEmpty)
                    let work = takeBig ? big.removeFirst() : small.removeFirst()
                    if case .failed = work.item.status { remaining[work.item.id] = 0; continue }
                    let lane = freeLanes.removeFirst()
                    running += 1
                    if takeBig { runningBig += 1 }
                    parallel = running
                    peakParallel = max(peakParallel, running)
                    work.item.status = .downloading
                    work.item.lane = lane
                    inFlight[work.item.id, default: 0] += 1

                    var fd: Int32 = -1
                    if let piece = work.piece {
                        if let open = handles[work.item.id] { fd = open } else {
                            fd = Self.openPart(for: work.item.localURL, size: work.item.size)
                            if fd >= 0 { handles[work.item.id] = fd }
                        }
                    }
                    let item = work.item, entry = item.entry, url = item.localURL, w = work
                    let descriptor = fd
                    group.addTask {
                        do {
                            if let piece = w.piece {
                                guard descriptor >= 0 else { throw CocoaError(.fileWriteNoPermission) }
                                try await provider.download(entry, range: piece.range, into: descriptor, lane: lane) { n in
                                    Task { @MainActor in item.received += n }
                                }
                                await DownloadResume.shared.markDone(piece.index, for: entry)
                            } else if entry.isGoogleDoc, let export = entry.export {
                                let data = try await provider.exportDoc(entry, mime: export.mime)
                                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                                try data.write(to: url, options: .atomic)
                            } else if entry.size == 0 {
                                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                                FileManager.default.createFile(atPath: url.path, contents: Data())
                            }
                            return .piece(w, lane: lane, error: nil)
                        } catch {
                            return .piece(w, lane: lane, error: error)
                        }
                    }
                }
                if running == 0 && finishing == 0 && big.isEmpty && small.isEmpty { break }
                guard let event = await group.next() else { break }
                switch event {
                case .tick:
                    if !Task.isCancelled { group.addTask { try? await Task.sleep(for: .seconds(2)); return .tick } }
                case .piece(let work, let lane, let error):
                    running -= 1
                    if work.big { runningBig -= 1 }
                    freeLanes.append(lane)
                    parallel = running
                    let item = work.item
                    let stillOut = (inFlight[item.id] ?? 1) - 1
                    inFlight[item.id] = stillOut
                    if let error {
                        if error is CancellationError || (error as? URLError)?.code == .cancelled { continue }
                        if item.status == .downloading { item.status = .failed(Self.describe(error)) }
                        // Drop the rest of this file's pieces.
                        big.removeAll { $0.item === item }
                        small.removeAll { $0.item === item }
                        if stillOut == 0, let fd = handles.removeValue(forKey: item.id) { close(fd) }
                        continue
                    }
                    if item.status != .downloading {
                        // The file already failed on another piece.
                        if stillOut == 0, let fd = handles.removeValue(forKey: item.id) { close(fd) }
                        continue
                    }
                    let left = (remaining[item.id] ?? 1) - 1
                    remaining[item.id] = left
                    if left == 0 {
                        if let fd = handles.removeValue(forKey: item.id) { close(fd) }
                        if work.piece == nil && item.entry.isGoogleDoc || item.size == 0 {
                            item.status = .done
                            item.received = item.size
                        } else {
                            // Verify and put in place off the main thread.
                            let entry = item.entry, url = item.localURL
                            finishing += 1
                            group.addTask {
                                let result = await Self.finalize(entry: entry, to: url, verify: verify)
                                await MainActor.run {
                                    switch result {
                                    case .success(let ok):
                                        item.verified = ok
                                        item.received = item.size
                                        item.status = ok == false ? .failed("Checksum didn't match the original. Retry to download it again.") : .done
                                    case .failure(let error):
                                        item.status = .failed(Self.describe(error))
                                    }
                                }
                                return .finalized
                            }
                        }
                    }
                case .finalized:
                    finishing -= 1
                }
            }
            group.cancelAll()
        }
        for fd in handles.values { close(fd) }
        parallel = 0
        refreshLive()
        for item in items where item.status == .downloading { item.status = .queued }
        if isPausedState {
            holdSleep(false)
        } else if !Task.isCancelled {
            finish()
        }
    }

    nonisolated private static func describe(_ error: Error) -> String {
        if let e = error as? LocalizedError, let d = e.errorDescription { return d }
        if (error as? CocoaError)?.code == .fileWriteOutOfSpace || (error as NSError).code == Int(ENOSPC) {
            return "The destination drive is full."
        }
        return error.localizedDescription
    }

    nonisolated static func partURL(_ url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".beemr-part")
    }

    nonisolated private static func openPart(for url: URL, size: Int64) -> Int32 {
        let part = partURL(url)
        try? FileManager.default.createDirectory(at: part.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(part.path, O_RDWR | O_CREAT, 0o644)
        guard fd >= 0 else { return -1 }
        var st = stat()
        if fstat(fd, &st) == 0, st.st_size != off_t(size) { ftruncate(fd, off_t(size)) }
        return fd
    }

    /// Checks the MD5, keeps Drive's modified date and gives the file its real name.
    nonisolated private static func finalize(entry: RemoteEntry, to url: URL, verify: Bool) async -> Result<Bool?, Error> {
        let part = partURL(url)
        do {
            var verified: Bool?
            if verify, let expected = entry.md5 ?? entry.dropboxHash {
                verified = try (entry.md5 != nil ? md5(of: part) : dropboxHash(of: part)) == expected
                if verified == false {
                    try? FileManager.default.removeItem(at: part)
                    await DownloadResume.shared.forget(entry)
                    return .success(false)
                }
            }
            if let date = entry.modified {
                try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: part.path)
            }
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: part)
            } else {
                try FileManager.default.moveItem(at: part, to: url)
            }
            await DownloadResume.shared.forget(entry)
            return .success(verified)
        } catch {
            return .failure(error)
        }
    }

    nonisolated private static func dropboxHash(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let hasher = DropboxContentHasher()
        while let data = try handle.read(upToCount: 8 * 1024 * 1024), !data.isEmpty { hasher.update(data) }
        return hasher.finalize()
    }

    nonisolated private static func md5(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var md5 = Insecure.MD5()
        while let data = try handle.read(upToCount: 8 * 1024 * 1024), !data.isEmpty { md5.update(data: data) }
        return md5.finalize().hex
    }

    private func finish() {
        phase = .finished
        finishedAt = Date()
        ticker?.cancel()
        holdSleep(false)
        bytesPerSecond = 0
        NSSound(named: "Glass")?.play()
        reportEnd()
        let content = UNMutableNotificationContent()
        content.title = failed.isEmpty ? "Download finished" : "Download finished with \(failed.count) problems"
        content.body = "\(doneCount) files, \(Fmt.bytes(downloadedBytes)) in \(targetFolder?.lastPathComponent ?? "your folder")"
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    // MARK: Speed, parallelism, sleep and network

    private func startTicker() {
        ticker?.cancel()
        refreshLive()
        sampleBytes = receivedBytes
        sampleTime = Date()
        windowBytes = receivedBytes
        windowStart = Date()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.tick()
            }
        }
    }

    private func tick() {
        guard phase == .downloading else { return }
        refreshLive()
        let now = Date()
        let got = receivedBytes
        let dt = now.timeIntervalSince(sampleTime)
        if dt > 0, dt < 5 {
            activeSeconds += dt
            laneSeconds += dt * Double(parallel)
        }
        if dt > 0 {
            let instant = max(0, Double(got - sampleBytes) / dt)
            bytesPerSecond = bytesPerSecond == 0 ? instant : bytesPerSecond * 0.85 + instant * 0.15
        }
        sampleBytes = got
        sampleTime = now
        let window = now.timeIntervalSince(windowStart)
        if window >= 15 {
            controller.maxLimit = NetworkWatch.shared.isExpensive || NetworkWatch.shared.isConstrained ? 4 : 12
            controller.evaluate(throughput: Double(got - windowBytes) / window, throttleEvents: throttle.drain())
            limit = controller.limit
            windowBytes = got
            windowStart = now
        }
    }

    private func networkChanged() {
        let net = NetworkWatch.shared
        if !net.isOnline {
            networkNote = "Waiting for internet. Downloads continue on their own when you're back online."
        } else if net.isExpensive || net.isConstrained {
            networkNote = "You're on a hotspot or Low Data Mode, so Beemr uses fewer parallel downloads."
        } else {
            networkNote = nil
        }
    }

    private func holdSleep(_ hold: Bool) {
        if hold, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled], reason: "Downloading files")
        } else if !hold, let a = activity {
            ProcessInfo.processInfo.endActivity(a)
            activity = nil
        }
    }
}

/// Remembers which pieces of each big file are already on disk, so a
/// download continues after a dropped connection, sleep or quitting.
actor DownloadResume {
    static let shared = DownloadResume()

    private struct Entry: Codable { var pieces: Set<Int>; var saved: Date }
    private var entries: [String: Entry] = [:]
    private let url = AppConfig.supportDirectory.appendingPathComponent("download-resume.json")

    init() {
        if let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode([String: Entry].self, from: data) {
            let cutoff = Date().addingTimeInterval(-14 * 24 * 3600)
            entries = saved.filter { $0.value.saved > cutoff }
        }
    }

    private static func key(_ e: RemoteEntry) -> String {
        "\(e.sharedLink.map { $0 + "|" } ?? "")\(e.id)|\(e.size)|\(e.md5 ?? e.dropboxHash ?? "")"
    }

    /// Pieces already written, but only if the partial file is still there.
    func done(for e: RemoteEntry, partURL: URL) -> Set<Int> {
        guard FileManager.default.fileExists(atPath: partURL.path) else {
            entries[Self.key(e)] = nil
            return []
        }
        return entries[Self.key(e)]?.pieces ?? []
    }

    func markDone(_ piece: Int, for e: RemoteEntry) {
        var entry = entries[Self.key(e)] ?? Entry(pieces: [], saved: Date())
        entry.pieces.insert(piece)
        entry.saved = Date()
        entries[Self.key(e)] = entry
        persist()
    }

    func forget(_ e: RemoteEntry) {
        entries[Self.key(e)] = nil
        persist()
    }

    func removeAll() {
        entries = [:]
        try? FileManager.default.removeItem(at: url)
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(entries) { AppConfig.writePrivate(data, to: url) }
    }
}
