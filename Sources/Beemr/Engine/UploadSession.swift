import AppKit
import CryptoKit
import Foundation
import UserNotifications

/// Where files go: a root (My Drive or a shared drive) plus a folder in it.
struct Destination: Equatable, Sendable, Codable {
    var root: RemoteRoot
    var folder: RemoteItem?
    /// Breadcrumb names for display, e.g. ["My Drive", "Clients", "Acme"].
    var path: [String]
    /// nil for Google Drive, `Destination.dropbox` for a Dropbox folder.
    var service: String? = nil

    static let dropbox = "dropbox"
    var isDropbox: Bool { service == Self.dropbox }
    var folderID: String { folder?.id ?? root.id }
    var driveID: String? { root.isShared ? root.id : nil }
    var displayPath: String { path.joined(separator: " › ") }
}

/// What the duplicate check found for one file.
enum Match: Sendable, Equatable {
    case new
    /// Same name and size. `checksum` is true when the MD5 also matches.
    case duplicate(remote: RemoteItem, checksum: Bool)
    /// Same name, different contents. Uploaded as a second copy unless skipped.
    case conflict(remote: RemoteItem)
}

@MainActor @Observable
final class UploadItem: Identifiable {
    enum Status: Equatable {
        case queued, uploading, done, skipped, failed(String)
    }

    let file: LocalFile
    var match: Match = .new
    var include = true
    var status: Status = .queued
    var sent: Int64 = 0
    var lane: Int?
    var verified: Bool?
    var remoteURL: URL?

    nonisolated var id: String { file.id }

    init(file: LocalFile) { self.file = file }

    var isDuplicate: Bool { if case .duplicate = match { true } else { false } }
    var isConflict: Bool { if case .conflict = match { true } else { false } }
    var isLarge: Bool { file.size >= 256 * 1024 * 1024 }
}

@MainActor @Observable
final class UploadSession {
    enum Phase: Equatable {
        case idle
        case scanning(String, Double?)
        case review
        /// Checked and waiting for the job ahead of it to finish.
        case queued
        case uploading
        case paused(String?)
        case finished
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var items: [UploadItem] = []
    /// Upload odd file names with the symbols swapped for "-" (see FileNames).
    var fixNames = true
    /// Included files whose names may cause trouble on Dropbox or Windows.
    var oddNames: [UploadItem] { items.filter { $0.include && FileNames.problem($0.file.name) != nil } }
    private(set) var source: URL?
    private(set) var destination: Destination?
    private(set) var topFolderID: String?
    private(set) var skippedLocal = 0

    // Live stats
    private(set) var bytesPerSecond: Double = 0
    private(set) var parallel = 0
    private(set) var limit = 4
    private(set) var startedAt: Date?
    private(set) var finishedAt: Date?
    private(set) var networkNote: String?
    private(set) var peakParallel = 0
    /// Seconds spent uploading, and the sum of every lane's busy seconds.
    /// The second is roughly how long one-file-at-a-time would have taken.
    private(set) var activeSeconds: Double = 0
    private(set) var laneSeconds: Double = 0

    let id = UUID()
    let createdAt = Date()
    /// Called once when the run ends (finished, or stopped after some files).
    var onEnd: ((UploadSession) -> Void)?
    /// When set, the job waits in the queue until this time.
    var startAt: Date?
    /// Set when Google's daily upload limit paused the job: it resumes by itself then.
    var resumeAt: Date?
    /// The Google account uploads count against, for the daily limit.
    var account: String?
    private var reportedEnd = false

    var options = ScanOptions()
    /// Put the upload inside a new folder named after the source folder.
    var wrapInFolder = true

    private var provider: CloudProvider
    private let throttle: ThrottleCounter
    private var tree: RemoteTree?
    private var runner: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var activity: NSObjectProtocol?
    private var controller = AdaptiveConcurrency()
    private var sampleBytes: Int64 = 0
    private var sampleTime = Date()
    private var windowBytes: Int64 = 0
    private var windowStart = Date()
    private var lastStart = Date.distantPast

    /// Picks the service before a check (Drive or Dropbox).
    func use(_ provider: CloudProvider) {
        self.provider = provider
    }

    var serviceName: String { provider.serviceName }
    /// Short name for labels: "Drive" or "Dropbox".
    var place: String { provider is DropboxProvider ? "Dropbox" : "Drive" }

    init(provider: CloudProvider, throttle: ThrottleCounter) {
        self.provider = provider
        self.throttle = throttle
        NetworkWatch.shared.observe { [weak self] in
            Task { @MainActor in self?.networkChanged() }
        }
    }

    // MARK: Derived numbers

    /// Totals the screens read, recomputed about once a second instead of on
    /// every redraw. Walking thousands of items per frame was most of the CPU.
    struct Live {
        var total: Int64 = 0
        var sent: Int64 = 0
        var done = 0
        var included = 0
        var active: [UploadItem] = []
        var failed: [UploadItem] = []
        var recent: [UploadItem] = []
    }
    private(set) var live = Live()

    func refreshLive() {
        var l = Live()
        var recent: [UploadItem] = []
        for item in items where item.include {
            l.included += 1
            l.total += item.file.size
            l.sent += min(item.sent, item.file.size)
            switch item.status {
            case .done: l.done += 1; recent.append(item)
            case .uploading: l.active.append(item)
            case .failed: l.failed.append(item)
            default: break
            }
        }
        l.recent = Array(recent.suffix(8).reversed())
        live = l
    }

    var included: [UploadItem] { items.filter(\.include) }
    var totalBytes: Int64 { live.total }
    var sentBytes: Int64 { live.sent }
    var duplicates: [UploadItem] { items.filter(\.isDuplicate) }
    var conflicts: [UploadItem] { items.filter(\.isConflict) }
    var doneCount: Int { live.done }
    var failed: [UploadItem] { live.failed }
    var active: [UploadItem] { live.active }
    var progress: Double { totalBytes == 0 ? 0 : Double(sentBytes) / Double(totalBytes) }
    var eta: Double {
        let rate = honestRate(done: sentBytes, since: startedAt, recent: bytesPerSecond)
        guard rate > 1 else { return .infinity }
        return Double(totalBytes - sentBytes) / rate
    }

    var title: String { source?.lastPathComponent ?? "New upload" }
    var skippedBytes: Int64 { items.filter { !$0.include }.reduce(0) { $0 + $1.file.size } }
    var skippedCount: Int { items.filter { !$0.include }.count }
    var isActive: Bool {
        switch phase {
        case .uploading, .paused: true
        default: false
        }
    }
    var uploadedBytes: Int64 { items.filter { $0.status == .done }.reduce(0) { $0 + $1.file.size } }

    func count(_ kind: FileKind) -> Int { items.filter { $0.file.kind == kind }.count }
    func folderURL() -> URL? { (topFolderID ?? destination?.folderID).flatMap(provider.folderURL(id:)) }

    // MARK: Step 1: scan and check for duplicates

    func prepare(source: URL, destination: Destination) {
        self.source = source
        self.destination = destination
        items = []
        phase = .scanning("Reading your folder", nil)
        runner?.cancel()
        runner = Task {
            do {
                let accessing = source.startAccessingSecurityScopedResource()
                defer { if accessing { source.stopAccessingSecurityScopedResource() } }
                let opts = options
                let scan = try await Task.detached { try LocalScanner.scan(source, options: opts) }.value
                skippedLocal = scan.skipped
                items = scan.files.map(UploadItem.init(file:))
                refreshLive()
                try Task.checkCancellation()

                // Find the top folder. If it doesn't exist yet it is created
                // only when the first file uploads, so cancelling leaves no trace.
                var topID: String? = destination.folderID
                var topName: String?
                if wrapInFolder {
                    phase = .scanning("Looking in \(destination.path.last ?? provider.serviceName)", nil)
                    let name = source.lastPathComponent
                    let siblings = try await provider.children(of: destination.folderID, driveID: destination.driveID)
                    topID = siblings.first(where: { $0.isFolder && $0.name == name })?.id
                    topName = name
                }
                topFolderID = topID
                let tree = RemoteTree(provider: provider, topFolderID: topID, topName: topName,
                                      baseFolderID: destination.folderID, driveID: destination.driveID)
                self.tree = tree

                let dirs = Set(items.map(\.file.relativeDir))
                try await tree.discover(dirs: dirs) { done, total in
                    Task { @MainActor in
                        guard case .scanning = self.phase else { return }
                        self.phase = .scanning("Checking \(self.provider.serviceName) for files you already uploaded", Double(done) / Double(max(total, 1)))
                    }
                }
                try await matchDuplicates(tree: tree)
                phase = .review
            } catch is CancellationError {
                phase = .idle
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    /// Name + size finds candidates; MD5 confirms them. Only candidates are
    /// hashed, so a fresh upload of 150 GB doesn't read the SSD twice.
    private func matchDuplicates(tree: RemoteTree) async throws {
        var toHash: [(UploadItem, RemoteItem)] = []
        for item in items {
            let siblings = await tree.existing(in: item.file.relativeDir)
            let name = fixNames ? FileNames.clean(item.file.name) : item.file.name
            guard let remote = siblings.first(where: { !$0.isFolder && $0.name == name }) else { continue }
            if remote.size == item.file.size {
                if remote.md5 != nil { toHash.append((item, remote)) } else { item.match = .duplicate(remote: remote, checksum: false) }
            } else {
                item.match = .conflict(remote: remote)
            }
        }
        var done = 0
        let total = toHash.count
        let urls = toHash.map(\.0.file.url)
        let provider = self.provider
        try await withThrowingTaskGroup(of: (Int, String?).self) { group in
            var next = 0
            while next < min(4, urls.count) {
                let i = next, url = urls[i]
                group.addTask { (i, try? provider.contentHash(of: url)) }
                next += 1
            }
            while let result = try await group.next() {
                let (item, remote) = toHash[result.0]
                item.match = result.1 == remote.md5 ? .duplicate(remote: remote, checksum: true) : .conflict(remote: remote)
                done += 1
                phase = .scanning("Confirming \(total) possible duplicates", Double(done) / Double(max(total, 1)))
                if next < urls.count {
                    let i = next, url = urls[i]
                    group.addTask { (i, try? provider.contentHash(of: url)) }
                    next += 1
                }
            }
        }
        // Default: skip exact duplicates, upload everything else.
        for item in items where item.isDuplicate { item.include = false; item.status = .skipped }
        refreshLive()
    }

    nonisolated private static func md5(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var md5 = Insecure.MD5()
        while let data = try handle.read(upToCount: 8 * 1024 * 1024), !data.isEmpty { md5.update(data: data) }
        return md5.finalize().hex
    }

    func setDuplicates(skip: Bool) {
        for item in items where item.isDuplicate {
            item.include = !skip
            item.status = skip ? .skipped : .queued
        }
        refreshLive()
    }

    func setConflicts(skip: Bool) {
        for item in items where item.isConflict {
            item.include = !skip
            item.status = skip ? .skipped : .queued
        }
        refreshLive()
    }

    // MARK: Step 2: upload

    func start() {
        guard let tree, let destination else { return }
        resumeAt = nil
        if startedAt == nil { startedAt = Date() }
        finishedAt = nil
        phase = .uploading
        for item in items where item.include {
            if case .failed = item.status { item.status = .queued }
        }
        holdSleep(true)
        startTicker()
        let destKey = destination.folderID + "/" + (wrapInFolder ? (source?.lastPathComponent ?? "") : "")
        runner = Task(priority: .userInitiated) {
            if let source { _ = source.startAccessingSecurityScopedResource() }
            await run(tree: tree, destKey: destKey)
        }
    }

    /// Marks a checked job as waiting its turn.
    func enqueue() {
        if phase == .review { phase = .queued }
    }

    func pause() {
        guard phase == .uploading else { return }
        phase = .paused(nil)
        runner?.cancel()
    }

    func resume() {
        resumeAt = nil
        if case .paused = phase { start() }
    }

    func cancel() {
        runner?.cancel()
        ticker?.cancel()
        holdSleep(false)
        if doneCount > 0 { reportEnd() }
        reset()
    }

    private func reportEnd() {
        guard !reportedEnd else { return }
        reportedEnd = true
        if finishedAt == nil { finishedAt = Date() }
        onEnd?(self)
    }

    func reset() {
        runner?.cancel()
        items = []
        live = Live()
        phase = .idle
        startedAt = nil
        finishedAt = nil
        topFolderID = nil
        tree = nil
        bytesPerSecond = 0
        activeSeconds = 0
        laneSeconds = 0
        peakParallel = 0
        reportedEnd = false
    }

    private func run(tree: RemoteTree, destKey: String) async {
        var queue = items.filter { $0.include && $0.status == .queued }
        // Photos and short clips keep connections busy while the long panel
        // videos stream in big chunks on their own lanes.
        var big = queue.filter(\.isLarge).sorted { $0.file.size > $1.file.size }
        var small = queue.filter { !$0.isLarge }
        queue = []
        var freeLanes = Array(0..<12)
        var runningBig = 0
        var running = 0
        var fatal: ProviderError?

        enum Event { case finished(lane: Int, wasBig: Bool, fatal: ProviderError?), tick }

        await withTaskGroup(of: Event.self) { group in
            group.addTask { try? await Task.sleep(for: .seconds(2)); return .tick }
            while !Task.isCancelled {
                limit = controller.limit
                while running < limit, fatal == nil, !freeLanes.isEmpty, !(big.isEmpty && small.isEmpty) {
                    // Pace new files to about 3 per second; Drive throttles faster file creation.
                    let wait = 0.33 - Date().timeIntervalSince(lastStart)
                    if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                    if Task.isCancelled { break }
                    let takeBig = !big.isEmpty && (runningBig < max(1, limit / 2) || small.isEmpty)
                    let item = takeBig ? big.removeFirst() : small.removeFirst()
                    let lane = freeLanes.removeFirst()
                    running += 1
                    if takeBig { runningBig += 1 }
                    lastStart = Date()
                    parallel = running
                    peakParallel = max(peakParallel, running)
                    let chunk = AdaptiveConcurrency.chunkSize(throughput: bytesPerSecond, lanes: limit)
                    let file = item.file
                    let name = fixNames ? FileNames.clean(file.name) : file.name
                    group.addTask { [provider] in
                        let err = await Self.uploadOne(item: item, file: file, name: name, lane: lane, chunk: chunk, tree: tree, destKey: destKey, provider: provider)
                        return .finished(lane: lane, wasBig: takeBig, fatal: err)
                    }
                }
                if running == 0 && (big.isEmpty && small.isEmpty || fatal != nil) { break }
                guard let event = await group.next() else { break }
                switch event {
                case .tick:
                    if !Task.isCancelled { group.addTask { try? await Task.sleep(for: .seconds(2)); return .tick } }
                case .finished(let lane, let wasBig, let err):
                    running -= 1
                    if wasBig { runningBig -= 1 }
                    freeLanes.append(lane)
                    parallel = running
                    if let err, fatal == nil { fatal = err }
                }
            }
            group.cancelAll()
        }
        parallel = 0
        if topFolderID == nil { topFolderID = await tree.topID }
        refreshLive()

        for item in items where item.status == .uploading { item.status = .queued }
        if case .dailyLimitReached = fatal {
            let at = DailyQuota.shared.retryTime(account: account)
            resumeAt = at
            phase = .paused("Google's daily upload limit (750 GB a day) was reached. Beemr carries on by itself around \(at.formatted(date: .omitted, time: .shortened)). Leave the Mac on.")
            holdSleep(false)
        } else if let fatal {
            phase = .paused(fatal.localizedDescription)
            holdSleep(false)
        } else if case .paused = phase {
            holdSleep(false)
        } else if !Task.isCancelled {
            finish()
        }
    }

    /// Uploads one file. Returns an error only when the whole run must stop.
    nonisolated private static func uploadOne(
        item: UploadItem, file: LocalFile, name: String, lane: Int, chunk: Int, tree: RemoteTree, destKey: String, provider: CloudProvider
    ) async -> ProviderError? {
        let key = ResumeStore.key(destination: destKey, file: file)
        await MainActor.run { item.status = .uploading; item.sent = 0; item.lane = lane }
        do {
            let parent = try await tree.folderID(for: file.relativeDir)
            let token = await ResumeStore.shared.token(for: key)
            let result = try await provider.upload(
                file: file.url, size: file.size, name: name, parentID: parent,
                resumeToken: token, chunkSize: chunk, lane: lane,
                onResumeToken: { t in Task { await ResumeStore.shared.save(t, for: key) } },
                onProgress: { sent in Task { @MainActor in if item.status == .uploading { item.sent = sent } } })
            await ResumeStore.shared.remove(key)
            let countsForQuota = provider is GoogleDriveProvider
            await MainActor.run {
                if countsForQuota { DailyQuota.shared.record(file.size, account: AppModel.shared.auth.account?.email) }
                item.sent = file.size
                item.verified = result.verified
                item.remoteURL = result.item.webURL
                if result.verified == false {
                    item.status = .failed("Checksum didn't match. Retry to upload it again.")
                } else {
                    item.status = .done
                }
            }
            return nil
        } catch is CancellationError {
            return nil
        } catch let error as URLError where error.code == .cancelled {
            return nil
        } catch let error as ProviderError where error.isFatalForRun {
            await MainActor.run { item.status = .queued }
            return error
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            await MainActor.run { item.status = .failed("Can't read the file. Is the drive still connected?") }
            return nil
        } catch {
            await MainActor.run { item.status = .failed(error.localizedDescription) }
            return nil
        }
    }

    func retryFailed() {
        refreshLive()
        for item in failed { item.status = .queued; item.sent = 0 }
        start()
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
        content.title = failed.isEmpty ? "Upload finished" : "Upload finished with \(failed.count) problems"
        content.body = "\(doneCount) files, \(Fmt.bytes(totalBytes)) to \(destination?.path.last ?? "Drive")"
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    // MARK: Speed, adaptive parallelism, sleep and network

    private func startTicker() {
        ticker?.cancel()
        sampleBytes = sentBytes
        sampleTime = Date()
        windowBytes = sentBytes
        windowStart = Date()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.tick()
            }
        }
    }

    private func tick() {
        guard phase == .uploading else { return }
        refreshLive()
        let now = Date()
        let sent = sentBytes
        let dt = now.timeIntervalSince(sampleTime)
        if dt > 0, dt < 5 {
            activeSeconds += dt
            laneSeconds += dt * Double(parallel)
        }
        if dt > 0 {
            let instant = max(0, Double(sent - sampleBytes) / dt)
            // Smooth so the number doesn't jump around.
            bytesPerSecond = bytesPerSecond == 0 ? instant : bytesPerSecond * 0.85 + instant * 0.15
        }
        sampleBytes = sent
        sampleTime = now

        let window = now.timeIntervalSince(windowStart)
        if window >= 15 {
            let throughput = Double(sent - windowBytes) / window
            controller.maxLimit = NetworkWatch.shared.isExpensive || NetworkWatch.shared.isConstrained ? 4 : 10
            controller.evaluate(throughput: throughput, throttleEvents: throttle.drain())
            limit = controller.limit
            windowBytes = sent
            windowStart = now
        }
    }

    private func networkChanged() {
        let net = NetworkWatch.shared
        if !net.isOnline {
            networkNote = "Waiting for internet. Uploads continue on their own when you're back online."
        } else if net.isExpensive || net.isConstrained {
            networkNote = "You're on a hotspot or Low Data Mode, so Beemr uses fewer parallel uploads."
        } else {
            networkNote = nil
        }
    }

    private func holdSleep(_ hold: Bool) {
        if hold, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled],
                reason: "Uploading files")
        } else if !hold, let a = activity {
            ProcessInfo.processInfo.endActivity(a)
            activity = nil
        }
    }
}
