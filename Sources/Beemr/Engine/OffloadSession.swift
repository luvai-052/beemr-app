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
    /// Copy camera media and its metadata only, leaving out card database files.
    var mediaOnly: Bool { didSet { UserDefaults.standard.set(mediaOnly, forKey: "offload.mediaOnly") } }

    private init() {
        videosFolder = Self.load("offload.videos")
        photosFolder = Self.load("offload.photos")
        backupFolder = Self.load("offload.backup")
        backupOn = UserDefaults.standard.bool(forKey: "offload.backupOn")
        offerOnInsert = UserDefaults.standard.object(forKey: "offload.offer") as? Bool ?? true
        // Off by default: on a card, copy everything unless told otherwise.
        skipProxies = UserDefaults.standard.object(forKey: "offload.skipProxies") as? Bool ?? false
        mediaOnly = UserDefaults.standard.object(forKey: "offload.mediaOnly") as? Bool ?? true
    }

    /// Follows a drive that macOS mounted under a numbered name ("T9 1").
    func followMovedDrives() {
        if let v = videosFolder, let r = DiskSpace.relocated(v) { videosFolder = r }
        if let p = photosFolder, let r = DiskSpace.relocated(p) { photosFolder = r }
        if let b = backupFolder, let r = DiskSpace.relocated(b) { backupFolder = r }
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
    /// Card database and thumbnail files left out by "Camera media only".
    private(set) var leftOutFiles: [LocalFile] = []
    /// Which left-out files are hidden on the card (never copied, but listed).
    private(set) var hiddenPaths = Set<String>()
    /// Metadata files that belong to a photo, so they go with the photos.
    private var photoSidecars = Set<String>()
    /// The text log for this card, made when the first copy starts.
    private(set) var log: CopyLog?
    /// Files skipped at the start because an earlier copy already verified them.
    private(set) var skippedEarlier = 0
    /// Relative paths the user unticked.
    var excluded: Set<String> = []
    /// Step 3 on the card screen: the settings were looked at and confirmed
    /// for this card. Asked again for every card, and after any change.
    var settingsConfirmed = false

    /// The manifest: fixed when a copy starts.
    private(set) var entries: [Entry] = []
    private(set) var copiedBytes: Int64 = 0
    private(set) var manifestBytes: Int64 = 0
    private(set) var bytesPerSecond: Double = 0
    private(set) var current: [String] = []
    private(set) var ejected = false
    private(set) var startedAt: Date?
    private(set) var finishedAt: Date?
    private(set) var usedBackup = false

    /// Set when the card was pulled out before the copy finished.
    var removed = false
    /// An earlier verified copy of this same card, if Beemr made one.
    private(set) var previousCopy: CardHistory.Match?

    /// Identifies the card itself. Formatting gives it a new ID.
    /// Fixed when the card is first opened: many cards share a name and mount
    /// point (/Volumes/Untitled), so this tells one card from another.
    let volumeID: String

    nonisolated static func volumeID(of card: URL, name: String) -> String {
        let r = try? card.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeURLKey])
        let base = r?.volumeUUIDString ?? "name:" + name
        // A folder (not a whole card) is told apart by its path too.
        if let vol = r?.volume, vol.standardizedFileURL.path != card.standardizedFileURL.path {
            return base + ":" + card.standardizedFileURL.path
        }
        return base
    }

    /// The whole card is copied and every file checked, including the backup
    /// copy when backup is on. Only then is it safe to format.
    var safeToFormat: Bool { phase == .finished && allVerified && !isPartial }
    var onEnd: ((OffloadSession) -> Void)?

    private var runner: Task<Void, Never>?
    private var activity: NSObjectProtocol?
    private var counters: [String: ByteCounter] = [:]
    private var settledBytes: Int64 = 0
    private var settledAtRunStart: Int64 = 0
    private var runStartedAt: Date?

    init(card: URL) {
        self.card = card
        let name = (try? card.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName) ?? card.lastPathComponent
        self.cardName = name
        self.volumeID = Self.volumeID(of: card, name: name)
        scan()
    }

    // MARK: What's on the card, and what's picked

    var selected: [LocalFile] { files.filter { !excluded.contains($0.relativePath) } }
    var selectedBytes: Int64 { selected.reduce(0) { $0 + $1.size } }
    var isPartial: Bool { !excluded.isEmpty }
    var title: String { cardName }
    var isActive: Bool { phase == .copying }
    var progress: Double { manifestBytes > 0 ? Double(copiedBytes) / Double(manifestBytes) : 0 }

    /// Time left, counting the check as well as the copy. Measured on files
    /// that are fully copied AND verified since this run started, so the
    /// read-back time is included; a file still copying counts half.
    var eta: Double {
        guard let start = runStartedAt, phase == .copying else { return .infinity }
        let inFlight = copiedBytes - settledBytes
        let done = Double(settledBytes - settledAtRunStart) + Double(inFlight) * 0.5
        let elapsed = Date().timeIntervalSince(start)
        guard elapsed > 20, done > 0 else { return .infinity }
        let left = Double(manifestBytes - settledBytes) - Double(inFlight) * 0.5
        return max(0, left) / (done / elapsed)
    }

    var verifiedCount: Int { entries.filter { $0.status.isOK }.count }
    var alreadyThereCount: Int { entries.filter { $0.status == .alreadyThere }.count }
    var failedEntries: [Entry] { entries.filter { $0.status.isFailed } }
    var pendingCount: Int { entries.filter { $0.status == .pending }.count }
    /// True only when every file in the manifest is verified.
    var allVerified: Bool { !entries.isEmpty && verifiedCount == entries.count }

    /// Where a card file lands inside the chosen folder. Camera wrapper
    /// folders are dropped so clips and photos sit straight in the folder:
    /// PRIVATE/M4ROOT/CLIP/C0001.MP4 -> C0001.MP4, DCIM/100MSDCF/DSC1.ARW ->
    /// DSC1.ARW, Sony proxies -> Proxies/. Structures editors need whole
    /// (RED .RDM, AVCHD, Canon/Panasonic CONTENTS) and any other folder keep
    /// their path.
    nonisolated static func landingPath(_ rel: String) -> String {
        let parts = rel.split(separator: "/").map(String.init)
        let up = parts.map { $0.uppercased() }
        if up.count == 4, up[0] == "PRIVATE", up[1] == "M4ROOT", up[2] == "CLIP" { return parts[3] }
        if up.count == 4, up[0] == "PRIVATE", up[1] == "M4ROOT", up[2] == "SUB" { return "Proxies/" + parts[3] }
        if up.count == 3, up[0] == "XDROOT", up[1] == "CLIP" { return parts[2] }
        if up.count == 3, up[0] == "DCIM" { return parts[2] }
        return rel
    }

    /// Can this be ejected? Only a removable card or drive, not a folder or the Mac's own disk.
    var canEject: Bool {
        let r = try? card.resourceValues(forKeys: [.volumeURLKey, .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsInternalKey])
        guard let vol = r?.volume, vol.standardizedFileURL.path == card.standardizedFileURL.path, vol.path != "/" else { return false }
        return r?.volumeIsEjectable == true || r?.volumeIsRemovable == true || r?.volumeIsInternal == false
    }

    func scan() {
        phase = .scanning
        OffloadSettings.shared.followMovedDrives()
        let card = card
        var options = ScanOptions()
        // One switch on cards: media only also leaves out proxies, and lists them.
        options.skipCameraProxies = false
        options.cameraMediaOnly = OffloadSettings.shared.mediaOnly
        options.openPackages = true
        options.listHiddenFiles = true
        Task {
            let result = await Task.detached { try? LocalScanner.scan(card, options: options) }.value
            guard let result else {
                phase = .failed("Couldn't read the card. Check it's still plugged in.")
                return
            }
            files = result.files
            leftOutOnCard = result.skipped
            leftOutFiles = (result.leftOut + result.hidden).sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
            hiddenPaths = Set(result.hidden.map(\.relativePath))
            var photoStems = Set<String>()
            for f in result.files where f.kind == .photo {
                photoStems.insert(f.relativeDir.lowercased() + "/" + f.url.deletingPathExtension().lastPathComponent.lowercased())
            }
            photoSidecars = Set(result.files.filter { f in
                f.kind == .other && CameraMedia.stems(f.url).contains { photoStems.contains(f.relativeDir.lowercased() + "/" + $0) }
            }.map(\.relativePath))
            excluded = excluded.filter { p in result.files.contains { $0.relativePath == p } }
            previousCopy = CardHistory.shared.match(volume: volumeID, files: result.files)
            phase = .ready
        }
    }

    func setIncluded(_ paths: [String], _ on: Bool) {
        if on { excluded.subtract(paths) } else { excluded.formUnion(paths) }
    }

    // MARK: Before copying

    private func isPhoto(_ f: LocalFile) -> Bool { f.kind == .photo || photoSidecars.contains(f.relativePath) }

    /// Videos and photos never mix: when both go to the same folder, or to
    /// the backup folder, they get a Videos and a Photos folder inside it.
    private func primaryFolder(for f: LocalFile) -> URL? {
        let s = OffloadSettings.shared
        guard let base = isPhoto(f) ? s.photosFolder : s.videosFolder else { return nil }
        if let v = s.videosFolder, let p = s.photosFolder, v.standardizedFileURL == p.standardizedFileURL {
            return base.appendingPathComponent(isPhoto(f) ? "Photos" : "Videos", isDirectory: true)
        }
        return base
    }

    private func backupFolder(for f: LocalFile) -> URL? {
        OffloadSettings.shared.backupFolder?.appendingPathComponent(isPhoto(f) ? "Photos" : "Videos", isDirectory: true)
    }

    struct SpaceNeed: Identifiable {
        let drive: String
        /// The drive's mount path, to match a destination folder to its line.
        var volume = ""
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
            let vol = DiskSpace.volume(of: folder)?.path ?? folder.path
            need[vol] = (folder, (need[vol]?.1 ?? 0) + bytes)
        }
        for f in pick { if let d = primaryFolder(for: f), !alreadyIn(d, f) { add(d, f.size) } }
        if s.backupOn { for f in pick { if let b = backupFolder(for: f), !alreadyIn(b, f) { add(b, f.size) } } }
        return need.map { vol, pair in
            let (folder, bytes) = pair
            let name = DiskSpace.volumeName(of: folder) ?? URL(fileURLWithPath: vol).lastPathComponent
            return SpaceNeed(drive: name, volume: vol, need: bytes, free: DiskSpace.free(at: folder))
        }
        .sorted { $0.drive < $1.drive }
    }

    /// The space line for the drive this folder is on.
    func spaceNeed(for folder: URL) -> SpaceNeed? {
        let vol = DiskSpace.volume(of: folder)?.path ?? folder.path
        return spaceNeeds.first { $0.volume == vol }
    }

    /// True when this card file is already in `base` with the same size, at
    /// the place it would land or as an earlier verified copy, so copying it
    /// won't use more space. Remembered for a few seconds: the space check
    /// runs on every redraw.
    private func alreadyIn(_ base: URL, _ f: LocalFile) -> Bool {
        if Date().timeIntervalSince(presentCheckedAt) > 5 { presentCache = [:]; presentCheckedAt = Date() }
        let key = base.path + "|" + f.relativePath
        if let known = presentCache[key] { return known }
        let target = base.appendingPathComponent(Self.landingPath(f.relativePath))
        let size = (try? FileManager.default.attributesOfItem(atPath: target.path))?[.size] as? NSNumber
        let yes = size?.int64Value == f.size
            || CardHistory.shared.earlierCopy(volume: volumeID, file: f, bases: [base]) != nil
        presentCache[key] = yes
        return yes
    }
    @ObservationIgnored private var presentCache: [String: Bool] = [:]
    @ObservationIgnored private var presentCheckedAt = Date.distantPast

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

        if retryFailed || (phase == .stopped && !entries.isEmpty) {
            for i in entries.indices where !entries[i].status.isOK {
                entries[i].status = .pending
                entries[i].note = nil
            }
            log?.write(retryFailed ? "RETRY: copying \(entries.filter { $0.status == .pending }.count) failed files again"
                                   : "CONTINUE: copying the \(entries.filter { $0.status == .pending }.count) files not done yet")
        } else {
            guard blocker == nil else { return }
            usedBackup = s.backupOn && s.backupFolder != nil
            // Files go straight into the chosen folders (camera wrapper folders
            // dropped). Two files from this card that would land on the same
            // name keep their card folder instead, so lanes never collide.
            var taken = Set<String>()
            entries = selected.map { f in
                var land = Self.landingPath(f.relativePath)
                if taken.contains(land.lowercased()) { land = f.relativePath }
                taken.insert(land.lowercased())
                var targets: [URL] = []
                if let base = primaryFolder(for: f) { targets.append(base.appendingPathComponent(land)) }
                if usedBackup, let b = backupFolder(for: f) { targets.append(b.appendingPathComponent(land)) }
                var bases = [primaryFolder(for: f)].compactMap { $0 }
                if usedBackup, let b = backupFolder(for: f) { bases.append(b) }
                // Copied before from this card (a stopped copy, or the card
                // plugged in again): point at that copy and check it again
                // against the card by checksum. A match is "already there"; a
                // copy that changed since is kept and the card's file saved beside it.
                if let earlier = CardHistory.shared.earlierCopy(volume: volumeID, file: f, bases: bases) {
                    let when = earlier.date.formatted(date: .abbreviated, time: .shortened)
                    return Entry(file: f, targets: earlier.targets,
                                 note: "Checked again against the card (first copied \(when))")
                }
                return Entry(file: f, targets: targets)
            }
            skippedEarlier = entries.filter { $0.note?.hasPrefix("Checked again") == true }.count
            writePlan()
        }

        let todo = entries.indices.filter { entries[$0].status == .pending }
        manifestBytes = entries.reduce(0) { $0 + $1.file.size }
        settledBytes = entries.filter { $0.status.isOK }.reduce(0) { $0 + $1.file.size }
        copiedBytes = settledBytes
        settledAtRunStart = settledBytes
        runStartedAt = Date()
        phase = .copying
        startedAt = startedAt ?? Date()
        finishedAt = nil
        hold(true)
        runner = Task { [weak self] in await self?.run(todo) }
    }

    private func run(_ todo: [Int]) async {
        await pass(todo)
        // Card readers hiccup: give failed files one more go on their own
        // before telling anyone, unless the card was pulled out.
        let failed = entries.indices.filter { entries[$0].status.isFailed }
        if !Task.isCancelled, !removed, !failed.isEmpty, FileManager.default.fileExists(atPath: card.path) {
            log?.write("AUTO RETRY: trying \(failed.count) failed files once more")
            for i in failed { entries[i].status = .pending; entries[i].note = nil }
            settledBytes -= failed.reduce(0) { $0 + entries[$1].file.size }
            await pass(failed)
        }
        counters = [:]
        bytesPerSecond = 0
        current = []
        hold(false)
        finishedAt = Date()
        phase = Task.isCancelled ? .stopped : .finished
        CardHistory.shared.saveFiles()
        writeSummary()
        writeReports()
        writeHashLists()
        if phase == .finished && allVerified {
            CardHistory.shared.add(volume: volumeID, cardName: cardName, keys: entries.map { CardHistory.key($0.file) })
        }
        if phase == .finished { announce() }
        onEnd?(self)
    }

    private func pass(_ todo: [Int]) async {
        var queue = todo[...]
        // Big clips one or two at a time keep the card reading in one stream;
        // small photos go three at a time.
        let lanes = entries.count > 0 && manifestBytes / Int64(max(entries.count, 1)) < 30_000_000 ? 3 : 2
        await withTaskGroup(of: (Int, CopyOutcome).self) { group in
            @MainActor func launch() {
                guard let i = queue.popFirst() else { return }
                let entry = entries[i]
                current.append(entry.file.name)
                let progress = ByteCounter()
                counters[entry.id] = progress
                group.addTask {
                    // A detached task doesn't hear Stop on its own: pass it on, so
                    // Stop ends the file in progress instead of waiting for it.
                    let job = Task.detached(priority: .userInitiated) {
                        OffloadSession.copyVerified(entry.file.url, to: entry.targets, size: entry.file.size,
                                                    modified: entry.file.modified) { n in progress.add(n) }
                    }
                    let r = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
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
                entries[i].note = outcome.note ?? entries[i].note
                if let finalTargets = outcome.targets { entries[i].targets = finalTargets }
                switch outcome.result {
                case .copied: entries[i].status = .verified
                case .alreadyThere: entries[i].status = .alreadyThere
                case .failed(let reason):
                    // Cut short by Stop: not a failure, just not done yet.
                    if Task.isCancelled { entries[i].status = .pending; entries[i].note = nil; settledBytes -= entry.file.size; copiedBytes = settledBytes }
                    else { entries[i].status = .failed(reason) }
                }
                if entries[i].status.isOK, let md5 = outcome.md5 {
                    CardHistory.shared.noteVerified(volume: volumeID, file: entry.file, md5: md5, targets: entries[i].targets)
                }
                log?.write(Self.logLine(entries[i]))
                if Task.isCancelled { continue }
                launch()
            }
            ticker.cancel()
        }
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
            content.title = "Copy successful: selected files verified"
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

    /// Ejects the card. macOS often says "busy" for a moment after a copy
    /// (Spotlight or Finder still looking at it), so it waits and tries again,
    /// then asks diskutil.
    func eject() {
        guard canEject, !ejecting else { return }
        ejecting = true
        ejectError = nil
        let card = card
        Task {
            let ok = await Task.detached { () -> Bool in
                for attempt in 0..<3 {
                    if (try? NSWorkspace.shared.unmountAndEjectDevice(at: card)) != nil { return true }
                    Thread.sleep(forTimeInterval: Double(attempt + 1))
                }
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
                p.arguments = ["eject", card.path]
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                guard (try? p.run()) != nil else { return false }
                p.waitUntilExit()
                return p.terminationStatus == 0
            }.value
            ejecting = false
            if ok {
                ejected = true
                log?.write("EJECTED: \(cardName)")
            } else {
                log?.write("EJECT FAILED")
                ejectError = "macOS says the card is still in use, maybe by Finder, Photos or another app. Close it and press Eject again. Your copy is safe either way."
            }
        }
    }
    var ejectError: String?
    private(set) var ejecting = false

    /// Shows the copied files themselves, selected, in Finder.
    func showInFinder() {
        let urls = entries.filter { $0.status.isOK }.compactMap(\.targets.first)
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(Array(urls.prefix(200))) }
    }

    private func hold(_ on: Bool) {
        if on, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Copying a card")
        } else if !on, let a = activity {
            ProcessInfo.processInfo.endActivity(a)
            activity = nil
        }
    }

    // MARK: Log

    private static func logLine(_ e: Entry) -> String {
        let status: String
        switch e.status {
        case .verified: status = "VERIFIED"
        case .alreadyThere: status = "ALREADY THERE"
        case .pending: status = "NOT STARTED"
        case .failed(let r): status = "FAILED (\(r))"
        }
        var line = "\(status)  md5 \(e.md5 ?? "-")  \(e.file.size) bytes  \(e.file.relativePath)"
        if !e.targets.isEmpty { line += "  ->  " + e.targets.map(\.path).joined(separator: " | ") }
        if let n = e.note { line += "  (\(n))" }
        return line
    }

    /// "Took 12 min 4 s, 48.3 GB at 66.7 MB/s" (copied now, not counting skips).
    private var speedLine: String {
        guard let a = startedAt, let b = finishedAt else { return "Time: -" }
        let secs = max(b.timeIntervalSince(a), 1)
        let moved = entries.filter { $0.status == .verified }.reduce(Int64(0)) { $0 + $1.file.size }
        let f = DateComponentsFormatter()
        f.allowedUnits = [.hour, .minute, .second]
        f.unitsStyle = .abbreviated
        return "Time: \(f.string(from: secs) ?? "\(Int(secs)) s"), \(Fmt.bytes(moved)) copied at \(Fmt.bytes(Int64(Double(moved) / secs)))/s"
    }

    private func writePlan() {
        let s = OffloadSettings.shared
        let log = CopyLog(cardName: cardName)
        self.log = log
        var lines = ["CARD COPY START: \(cardName)  (\(card.path), volume \(volumeID))"]
        lines.append("Copying \(entries.count) files, \(Fmt.bytes(entries.reduce(0) { $0 + $1.file.size }))\(isPartial ? ", part of the card (\(excluded.count) files unticked)" : "")")
        lines.append("Videos to: \(s.videosFolder?.path ?? "-")")
        lines.append("Photos to: \(s.photosFolder?.path ?? "-")")
        lines.append("Backup to: \(usedBackup ? s.backupFolder?.path ?? "-" : "off")")
        lines.append("Camera media only: \(s.mediaOnly ? "on" : "off")   System files left out: \(leftOutOnCard)")
        for n in spaceNeeds { lines.append("Space on \(n.drive): needs \(Fmt.bytes(n.need)), \(n.free.map(Fmt.bytes) ?? "unknown") free") }
        let mediaLeft = leftOutFiles.filter(CameraMedia.isMedia).count
        lines.append("Media check: \(files.filter(CameraMedia.isMedia).count + mediaLeft) video, photo and audio files on the card. \(entries.filter { CameraMedia.isMedia($0.file) }.count) in this copy, \(mediaLeft) left out (proxies and thumbnails), \(excluded.count) unticked by you")
        if !leftOutFiles.isEmpty {
            lines.append("LEFT OUT \(leftOutFiles.count) proxy, thumbnail, XML, card database and hidden files:")
            for f in leftOutFiles { lines.append("  left out  \(f.size) bytes  \(f.relativePath)\(hiddenPaths.contains(f.relativePath) ? "  (hidden file)" : "")") }
        }
        let earlier = entries.filter { $0.note?.hasPrefix("Checked again") == true }
        if !earlier.isEmpty {
            lines.append("RE-CHECKING \(earlier.count) files copied before from this card (each copy is read again and compared with the card by checksum):")
            lines += earlier.map { "  \($0.file.relativePath)  ->  " + $0.targets.map(\.path).joined(separator: " | ") }
        }
        log.write(lines.joined(separator: "\n"))
    }

    // MARK: Media Hash List

    /// Writes a Media Hash List (MHL 1.1, the format OffShoot, ShotPut and
    /// Silverstack read) into each folder it copied to: every verified file there,
    /// its size, date and MD5. "Verify a copy" uses it to re-check the copy
    /// any time later, without the card.
    private func writeHashLists() {
        let iso = ISO8601DateFormatter()
        var rootList: [URL] = []
        for e in entries {
            rootList += [primaryFolder(for: e.file), usedBackup ? backupFolder(for: e.file) : nil].compactMap { $0 }
        }
        let roots = Set(rootList.map(\.standardizedFileURL))
        var byRoot: [URL: [(String, Entry)]] = [:]
        for e in entries where e.status.isOK && e.md5 != nil {
            for t in e.targets {
                let path = t.standardizedFileURL.path
                guard let root = roots.filter({ path.hasPrefix($0.path + "/") }).max(by: { $0.path.count < $1.path.count }) else { continue }
                byRoot[root, default: []].append((String(path.dropFirst(root.path.count + 1)), e))
            }
        }
        let safe = cardName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        // One list per card per folder. Copying the same card into the same
        // folder again adds to it: entries for the same file are replaced by
        // the newer check, the rest are kept.
        let name = "Beemr \(safe).mhl"
        let hashDate = iso.string(from: finishedAt ?? Date())
        for (root, items) in byRoot {
            let url = root.appendingPathComponent(name)
            var merged: [String: MHLParser.Entry] = [:]
            for old in MHLParser.parse(url) { merged[old.file] = old }
            for (rel, e) in items {
                merged[rel] = MHLParser.Entry(file: rel, size: e.file.size, md5: e.md5 ?? "",
                                              modified: iso.string(from: e.file.modified), hashDate: hashDate)
            }
            var x = ["<?xml version=\"1.0\" encoding=\"UTF-8\"?>", "<hashlist version=\"1.1\">", "  <creatorinfo>",
                     "    <tool>Beemr \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")</tool>",
                     "    <startdate>\(iso.string(from: startedAt ?? Date()))</startdate>",
                     "    <finishdate>\(hashDate)</finishdate>",
                     "    <comment>Card: \(Self.xml(cardName))</comment>", "  </creatorinfo>"]
            for e in merged.values.sorted(by: { $0.file < $1.file }) {
                x += ["  <hash>", "    <file>\(Self.xml(e.file))</file>", "    <size>\(e.size)</size>"]
                if !e.modified.isEmpty { x.append("    <lastmodificationdate>\(e.modified)</lastmodificationdate>") }
                x += ["    <md5>\(e.md5)</md5>"]
                if !e.hashDate.isEmpty { x.append("    <hashdate>\(e.hashDate)</hashdate>") }
                x.append("  </hash>")
            }
            x.append("</hashlist>")
            if (try? (x.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)) != nil {
                log?.write("HASH LIST: \(url.path) (\(items.count) files from this copy, \(merged.count) in the list)")
            }
        }
    }

    nonisolated static func xml(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    private func writeSummary() {
        let failed = failedEntries.count
        var lines = [phase == .stopped ? "STOPPED by you" : "FINISHED"]
        lines.append("Verified: \(verifiedCount) of \(entries.count) (\(alreadyThereCount) already on the SSD)   Failed: \(failed)   Not started: \(pendingCount)")
        lines.append(speedLine)
        lines.append(safeToFormat ? "SAFE TO FORMAT" : "NOT SAFE TO FORMAT")
        log?.write(lines.joined(separator: "\n"))
    }

    // MARK: Report

    /// Writes the full report into the copy log (Copy history in Beemr), not onto the drive.
    private func writeReports() {
        let df = ISO8601DateFormatter()
        var lines: [String] = []
        let failed = failedEntries.count
        lines.append("BEEMR CARD COPY REPORT")
        lines.append("Card: \(cardName)  (\(card.path))")
        lines.append("Started: \(startedAt.map { df.string(from: $0) } ?? "-")   Finished: \(finishedAt.map { df.string(from: $0) } ?? "-")")
        lines.append("Selection: \(isPartial ? "part of the card (\(entries.count) of \(files.count) files)" : "whole card (\(entries.count) files)")")
        lines.append("Left out by settings: \(leftOutOnCard) system files")
        lines.append("Camera media only: \(OffloadSettings.shared.mediaOnly ? "on, \(leftOutFiles.count) proxy, thumbnail, XML and card database files left out (listed at the end)" : "off, whole card")")
        lines.append("Backup copy: \(usedBackup ? "yes" : "no")")
        lines.append(speedLine)
        if skippedEarlier > 0 { lines.append("Re-checked \(skippedEarlier) files copied before from this card against the card by checksum") }
        lines.append("")
        lines.append("RESULT: \(failed == 0 && pendingCount == 0 ? "ALL \(entries.count) FILES VERIFIED" : "\(failed) FAILED, \(pendingCount) NOT STARTED. DO NOT FORMAT THIS CARD")")
        if allVerified && isPartial { lines.append("COPY SUCCESSFUL: every selected file verified against the card.") }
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
        if !leftOutFiles.isEmpty {
            lines.append("")
            lines.append("LEFT OUT (proxy, thumbnail, XML, card database and hidden files, not media)")
            lines.append("bytes\tcard path")
            for f in leftOutFiles { lines.append("\(f.size)\t\(f.relativePath)\(hiddenPaths.contains(f.relativePath) ? "\t(hidden file)" : "")") }
        }
        // The report lives in Beemr's Copy history (the log), not on the SSD.
        log?.write("REPORT\n" + lines.joined(separator: "\n"))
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
        // A unique hidden temporary name per copy, so two cards copying into
        // the same folder at once can never write into each other's file.
        let tag = UUID().uuidString.prefix(8)
        func partURL(_ t: URL) -> URL {
            t.deletingLastPathComponent().appendingPathComponent(".\(t.lastPathComponent).\(tag).beemr-part")
        }
        // Every temporary file made, so an error cleans up exactly those even
        // if a target was renamed after its temporary file was created.
        var madeParts: [URL] = []

        do {
            let sourceHash: String
            var parts: [Int: (URL, FileHandle)] = [:]
            defer { for (_, (_, h)) in parts { try? h.close() } }
            for i in writeTo {
                let t = finalTargets[i]
                try fm.createDirectory(at: t.deletingLastPathComponent(), withIntermediateDirectories: true)
                let part = partURL(t)
                madeParts.append(part)
                guard fm.createFile(atPath: part.path, contents: nil) else { for p in madeParts { try? fm.removeItem(at: p) }; return CopyOutcome(result: .failed("Couldn't write to \(t.deletingLastPathComponent().lastPathComponent)")) }
                parts[i] = (part, try FileHandle(forWritingTo: part))
            }
            let reader = try FileHandle(forReadingFrom: src)
            defer { try? reader.close() }
            // Keep written data out of the memory cache so the read-back below
            // comes from the drive itself, not from RAM.
            for (_, (_, h)) in parts { _ = fcntl(h.fileDescriptor, F_NOCACHE, 1) }
            var md5 = Insecure.MD5()
            var read: Int64 = 0
            // Pipelined: the next chunk is read from the card while the last one
            // is written to every drive at the same time.
            let writers = parts.values.map { $0.1 }
            let pending = DispatchGroup()
            let writeError = ErrorBox()
            while true {
                if Task.isCancelled {
                    pending.wait()
                    for (_, (p, _)) in parts { try? fm.removeItem(at: p) }
                    return CopyOutcome(result: .failed("Stopped before this file finished"))
                }
                guard let chunk = try reader.read(upToCount: chunkSize), !chunk.isEmpty else { break }
                md5.update(data: chunk)
                pending.wait()
                if let e = writeError.error { throw e }
                for h in writers {
                    DispatchQueue.global(qos: .userInitiated).async(group: pending) {
                        do { try h.write(contentsOf: chunk) } catch { writeError.set(error) }
                    }
                }
                read += Int64(chunk.count)
                onBytes(Int64(chunk.count))
            }
            pending.wait()
            if let e = writeError.error { throw e }
            guard read == size else {
                for (_, (p, _)) in parts { try? fm.removeItem(at: p) }
                return CopyOutcome(result: .failed("Read \(read) of \(size) bytes from the card"))
            }
            sourceHash = md5.finalize().hex

            // Same-size files already there: a match counts, a mismatch is kept and the card's copy saved beside it.
            var redo: [Int] = []
            for i in existing {
                if Task.isCancelled {
                    for (_, (p, _)) in parts { try? fm.removeItem(at: p) }
                    return CopyOutcome(result: .failed("Stopped before this file finished"))
                }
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

            for (_, (_, handle)) in parts {
                try handle.synchronize()
                try handle.close()
            }
            // Read every copy back from its drive, all drives at once.
            let order = Array(parts.keys)
            let readBack = HashBox(count: order.count)
            DispatchQueue.concurrentPerform(iterations: order.count) { k in
                readBack.set(k, hash(parts[order[k]]!.0))
            }
            if Task.isCancelled {
                // Stopped during the check: not a mismatch, just unfinished.
                for (_, (p, _)) in parts { try? fm.removeItem(at: p) }
                return CopyOutcome(result: .failed("Stopped before this file finished"))
            }
            for (k, i) in order.enumerated() where readBack.get(k) != sourceHash {
                for (_, (p, _)) in parts { try? fm.removeItem(at: p) }
                return CopyOutcome(result: .failed("Copy on \(finalTargets[i].deletingLastPathComponent().lastPathComponent) didn't match the card"),
                                   md5: sourceHash, note: notes.isEmpty ? nil : notes.joined(separator: "; "), targets: finalTargets)
            }
            for (i, (part, _)) in parts {
                if fm.fileExists(atPath: finalTargets[i].path) {
                    // Something else saved a file with this name while we copied: keep both.
                    let t = finalTargets[i]
                    finalTargets[i] = freeName(t)
                    notes.append("A file named \(t.lastPathComponent) appeared while copying; saved as \(finalTargets[i].lastPathComponent)")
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
            for p in madeParts { try? fm.removeItem(at: p) }
            return CopyOutcome(result: .failed(error.localizedDescription), note: notes.isEmpty ? nil : notes.joined(separator: "; "))
        }
    }

    nonisolated private static func redoIsEmpty(_ r: [Int]) -> Bool { r.isEmpty }

    nonisolated static let chunkSize = 16 * 1024 * 1024

    /// MD5 of a file read from the drive itself (bypassing the memory cache),
    /// so a bad write can't hide behind a cached copy.
    nonisolated static func hash(_ url: URL, onBytes: ((Int64) -> Void)? = nil) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        _ = fcntl(h.fileDescriptor, F_NOCACHE, 1)
        var md5 = Insecure.MD5()
        while true {
            if Task.isCancelled { return nil }
            // read(upToCount:) returns nil at the end of the file; only a thrown error is a failure.
            let next: Data?
            do { next = try h.read(upToCount: chunkSize) } catch { return nil }
            guard let chunk = next, !chunk.isEmpty else { break }
            md5.update(data: chunk)
            onBytes?(Int64(chunk.count))
        }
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

/// The first error from parallel writes.
final class ErrorBox: @unchecked Sendable {
    private let lock = NSLock()
    private var first: Error?
    func set(_ e: Error) { lock.lock(); if first == nil { first = e }; lock.unlock() }
    var error: Error? { lock.lock(); defer { lock.unlock() }; return first }
}

/// Checksums from parallel read-backs.
final class HashBox: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String?]
    init(count: Int) { values = Array(repeating: nil, count: count) }
    func set(_ i: Int, _ v: String?) { lock.lock(); values[i] = v; lock.unlock() }
    func get(_ i: Int) -> String? { lock.lock(); defer { lock.unlock() }; return values[i] }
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

    /// One verified file: its checksum, the card file's date, and every copy.
    struct Copied: Codable {
        let md5: String
        let modified: Date
        let targets: [String]
        let date: Date
    }

    private var records: [Record] = []
    /// volume → file key → verified copy. Saved as each file is verified, so a
    /// copy stopped by a crash, a restart or a pulled card can pick up later.
    private var copied: [String: [String: Copied]] = [:]
    private let file = AppConfig.supportDirectory.appendingPathComponent("card-history.json")
    private let filesFile = AppConfig.supportDirectory.appendingPathComponent("card-files.json")
    private var lastSave = Date.distantPast

    private init() {
        if let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode([Record].self, from: data) {
            records = saved
        }
        if let data = try? Data(contentsOf: filesFile),
           let saved = try? JSONDecoder().decode([String: [String: Copied]].self, from: data) {
            copied = saved
        }
    }

    /// Remember a verified file. Saved every few seconds and at the end.
    func noteVerified(volume: String, file f: LocalFile, md5: String, targets: [URL]) {
        copied[volume, default: [:]][Self.key(f)] = Copied(md5: md5, modified: f.modified, targets: targets.map(\.path), date: Date())
        if Date().timeIntervalSince(lastSave) > 5 { saveFiles() }
    }

    func saveFiles() {
        lastSave = Date()
        // Keep the 200 most recent cards.
        if copied.count > 200 {
            let newest = copied.sorted { ($0.value.values.map(\.date).max() ?? .distantPast) > ($1.value.values.map(\.date).max() ?? .distantPast) }
            copied = Dictionary(uniqueKeysWithValues: newest.prefix(200).map { ($0.key, $0.value) })
        }
        if let data = try? JSONEncoder().encode(copied) { AppConfig.writePrivate(data, to: filesFile) }
    }

    /// An earlier verified copy of this exact card file that is still there:
    /// same card, path, size and date on the card, and each copy still on its
    /// drive with the same size and date. Only copies under `bases` count.
    func earlierCopy(volume: String, file f: LocalFile, bases: [URL]) -> (md5: String, targets: [URL], date: Date)? {
        guard let c = copied[volume]?[Self.key(f)], abs(c.modified.timeIntervalSince(f.modified)) < 2 else { return nil }
        let fm = FileManager.default
        var out: [URL] = []
        for base in bases {
            let prefix = base.standardizedFileURL.path + "/"
            guard let path = c.targets.first(where: { $0.hasPrefix(prefix) }),
                  let a = try? fm.attributesOfItem(atPath: path),
                  (a[.size] as? NSNumber)?.int64Value == f.size,
                  let m = a[.modificationDate] as? Date, abs(m.timeIntervalSince(f.modified)) < 2
            else { return nil }
            out.append(URL(fileURLWithPath: path))
        }
        return out.isEmpty ? nil : (c.md5, out, c.date)
    }

    nonisolated static func key(_ f: LocalFile) -> String { "\(f.relativePath)|\(f.size)" }

    func match(volume: String, files: [LocalFile]) -> Match? {
        let past = records.filter { $0.volume == volume }
        let perFile = copied[volume] ?? [:]
        guard let latest = (past.map(\.date) + perFile.values.map(\.date)).max(), !files.isEmpty else { return nil }
        let known = Set(past.flatMap(\.keys)).union(perFile.keys)
        let covered = files.filter { known.contains(Self.key($0)) }.count
        return covered == 0 ? nil : Match(date: latest, covered: covered, total: files.count)
    }

    /// A card's verified files whose copies are inside `folder`.
    struct CardCopies: Identifiable {
        let volume: String
        let cardName: String
        /// Path on the card, size, stored checksum, the copies inside the
        /// folder, and those copies' paths relative to the folder.
        let files: [(rel: String, size: Int64, md5: String, copies: [String], shown: [String])]
        var id: String { volume }
    }

    /// Every card with verified files copied somewhere inside `folder`.
    func copies(under folder: URL) -> [CardCopies] {
        // /tmp and /private/tmp (and similar links) name the same folder.
        let prefixes = Set([folder.path, folder.standardizedFileURL.path, folder.resolvingSymlinksInPath().path]
            .map { $0.hasSuffix("/") ? $0 : $0 + "/" })
        func inside(_ path: String) -> String? {
            for p in prefixes where path.hasPrefix(p) { return String(path.dropFirst(p.count)) }
            let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            for p in prefixes where real.hasPrefix(p) { return String(real.dropFirst(p.count)) }
            return nil
        }
        return copied.compactMap { volume, files -> CardCopies? in
            let found = files.compactMap { key, c -> (rel: String, size: Int64, md5: String, copies: [String], shown: [String])? in
                let t = c.targets.compactMap { t in inside(t).map { (t, $0) } }
                guard !t.isEmpty, let bar = key.lastIndex(of: "|") else { return nil }
                return (String(key[..<bar]), Int64(key[key.index(after: bar)...]) ?? 0, c.md5, t.map(\.0), t.map(\.1))
            }
            guard !found.isEmpty else { return nil }
            let name = records.last { $0.volume == volume }?.cardName ?? Self.fallbackName(volume)
            return CardCopies(volume: volume, cardName: name,
                              files: found.sorted { $0.rel.localizedStandardCompare($1.rel) == .orderedAscending })
        }
        .sorted { $0.cardName < $1.cardName }
    }

    private nonisolated static func fallbackName(_ volume: String) -> String {
        if volume.hasPrefix("name:") { return String(volume.dropFirst(5).split(separator: ":").first ?? "the card") }
        if let r = volume.range(of: ":/") { return URL(fileURLWithPath: String(volume[volume.index(after: r.lowerBound)...])).lastPathComponent }
        return "the card"
    }

    /// Where a card (or a copied folder of one) is mounted right now, if it is.
    nonisolated static func mounted(_ volume: String) -> URL? {
        let keys: [URLResourceKey] = [.volumeLocalizedNameKey]
        for v in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? [] {
            let name = (try? v.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName) ?? v.lastPathComponent
            let id = OffloadSession.volumeID(of: v, name: name)
            if id == volume { return v }
            // A folder that was copied as a "card": the ID carries its path.
            if volume.hasPrefix(id + ":") {
                let path = String(volume.dropFirst(id.count + 1))
                if FileManager.default.fileExists(atPath: path) { return URL(fileURLWithPath: path) }
            }
        }
        return nil
    }

    func add(volume: String, cardName: String, keys: [String]) {
        records.append(Record(volume: volume, cardName: cardName, date: Date(), keys: keys))
        if records.count > 100 { records.removeFirst(records.count - 100) }
        if let data = try? JSONEncoder().encode(records) { AppConfig.writePrivate(data, to: file) }
    }
}
