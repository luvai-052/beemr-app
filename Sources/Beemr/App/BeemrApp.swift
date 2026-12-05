import AppKit
import SwiftUI

@main
struct BeemrApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ViewState private var model = AppModel.shared

    var body: some Scene {
        Window("Beemr", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 960, minHeight: 620)
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Beemr") { AppDelegate.showAbout() }
            }
            CommandGroup(replacing: .newItem) {
                Button("New Upload…") {
                    model.selection = .newUpload
                    model.chooseSource()
                }
                .keyboardShortcut("o")
                .disabled(!model.canEditDraft)
                Button("Copy a Card to SSD…") {
                    if let url = OffloadView.pickFolder("Choose the card or folder to copy") { model.openOffload(url, activate: false) }
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .help) {
                Button("Take the Tour") { Tour.shared.start() }
                Button("How It Works") { model.selection = .guide }
            }
        }

        Settings {
            SettingsView().environment(model)
        }

        MenuBarExtra(isInserted: Binding(get: { model.hasActiveJob }, set: { _ in })) {
            MenuBarStatus().environment(model)
        } label: {
            Image(systemName: "arrow.up.circle")
            Text(model.menuBarLabel)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Built as a plain executable, so make sure it behaves like a regular app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        DispatchQueue.global(qos: .utility).async { CopyLog.purgeOld() }
    }

    /// Closing the window keeps uploads going; the menu bar item and Dock icon bring it back.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        MainActor.assumeIsolated { !AppModel.shared.hasActiveJob }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let busy = MainActor.assumeIsolated { AppModel.shared.hasActiveJob }
        guard busy else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Uploads are still running"
        alert.informativeText = "If you quit, they stop here and continue where they left off next time you upload the same folders."
        alert.addButton(withTitle: "Keep Uploading")
        alert.addButton(withTitle: "Quit")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    @MainActor static func showAbout() {
        let credits = NSMutableAttributedString(
            string: "Made by Luvai D., somewhere between a shoot and the edit, after one too many evenings watching a browser upload one file at a time.",
            attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
        credits.append(NSAttributedString(string: "\n\nMore apps: ", attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
        credits.append(NSAttributedString(string: "luvai.dev", attributes: [.font: NSFont.systemFont(ofSize: 11), .link: URL(string: "https://luvai.dev")!]))
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits, .applicationName: "Beemr"])
        NSApp.activate()
    }
}

enum SidebarItem: Hashable {
    case newUpload
    case job(UUID)
    case download
    case downloadJob(UUID)
    case offload(UUID)
    case cards
    case stats
    case guide
}

/// App-wide state: sign-in, the upload being set up, the queue and stats.
@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    let auth = AuthModel()
    let throttle = ThrottleCounter()
    let stats = StatsStore()
    private(set) var provider: GoogleDriveProvider?
    /// Only for uploads to a client's shared Dropbox folder. Off to the side.
    let dropboxAuth = DropboxAuthModel()
    private(set) var dropbox: DropboxProvider?

    /// The upload being set up on the New upload screen.
    private(set) var draft: UploadSession?
    /// Checked uploads, in order. One runs at a time with all its parallel lanes.
    private(set) var jobs: [UploadSession] = []
    /// The download being set up on the Download screen.
    private(set) var downloadDraft: DownloadSession?
    /// Started downloads. They run alongside uploads (the other direction of the line).
    private(set) var downloads: [DownloadSession] = []
    /// Camera cards plugged in this session, newest last.
    private(set) var offloads: [OffloadSession] = []
    /// The Cards screen: false copies a card (the default), true verifies a copy.
    var cardsVerify = false
    /// The copied folder picked in Verify a copy, and its verify run.
    var verifyFolder: URL?
    let verifier = HashListVerify()
    /// What's typed or pasted in the Drive link field.
    var downloadLinkText = ""
    var downloadDestination: URL? {
        didSet { UserDefaults.standard.set(downloadDestination?.path, forKey: Self.downloadDestinationKey) }
    }
    var selection: SidebarItem? = .newUpload

    var source: URL?
    var sourceSummary: LocalScanner.Result?
    var destination: Destination? {
        didSet { saveDestination() }
    }
    var showingPicker = false
    var showingDropbox = false
    /// The Dropbox folder link being set up, filled from a paste anywhere in Beemr.
    var dropboxLinkText = ""

    /// Opens the Dropbox folder sheet on the Upload screen with this link filled in.
    func openDropbox(link: String) {
        dropboxLinkText = link.trimmingCharacters(in: .whitespacesAndNewlines)
        selection = .newUpload
        showingDropbox = true
    }

    private static let destinationKey = "lastDestination"
    private static let downloadDestinationKey = "lastDownloadDestination"
    private var badgeTimer: Timer?

    private init() {
        if let tokens = auth.tokens {
            provider = GoogleDriveProvider(tokens: tokens, throttle: throttle)
            draft = makeSession()
            downloadDraft = makeDownloadSession()
        }
        if let path = UserDefaults.standard.string(forKey: Self.downloadDestinationKey),
           FileManager.default.fileExists(atPath: path) {
            downloadDestination = URL(fileURLWithPath: path, isDirectory: true)
        }
        if let data = UserDefaults.standard.data(forKey: Self.destinationKey) {
            destination = try? JSONDecoder().decode(Destination.self, from: data)
        }
        badgeTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            Task { @MainActor in
                AppModel.shared.updateDockBadge()
                AppModel.shared.tickSchedule()
            }
        }
        watchCards()
        if let t = dropboxAuth.tokens { dropbox = DropboxProvider(tokens: t, throttle: throttle) }
    }

    private func makeSession() -> UploadSession? {
        guard let provider else { return nil }
        let s = UploadSession(provider: provider, throttle: throttle)
        s.onEnd = { [weak self] finished in
            self?.stats.record(finished)
            self?.pump()
        }
        return s
    }

    private func makeDownloadSession(from source: (any DownloadSource)? = nil) -> DownloadSession? {
        guard let source = source ?? provider else { return nil }
        let s = DownloadSession(provider: source, throttle: throttle)
        s.onEnd = { [weak self] finished in self?.stats.record(finished) }
        return s
    }

    // MARK: Download

    var parsedDownloadLink: DownloadLink? { DownloadLink.parse(downloadLinkText) }

    /// A Dropbox link needs a Dropbox sign-in before it can be read.
    var downloadNeedsDropboxSignIn: Bool {
        parsedDownloadLink?.isDropbox == true && (dropbox == nil || dropboxAuth.account == nil)
    }

    var canEditDownload: Bool {
        guard let d = downloadDraft, auth.account != nil else { return false }
        switch d.phase {
        case .idle, .failed: return true
        default: return false
        }
    }

    var readyToCheckDownload: Bool {
        parsedDownloadLink != nil && !downloadNeedsDropboxSignIn && downloadDestination != nil && canEditDownload
    }

    func chooseDownloadDestination() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Download here"
        panel.message = "Choose where the folder goes, for example your editing SSD."
        if let downloadDestination { panel.directoryURL = downloadDestination }
        if panel.runModal() == .OK, let url = panel.url { downloadDestination = url }
    }

    func checkDownload() {
        guard let link = parsedDownloadLink, let dest = downloadDestination, downloadDraft != nil else { return }
        // The draft reads from the service the link belongs to.
        let wanted = link.isDropbox ? "Dropbox" : provider?.serviceName
        if downloadDraft?.serviceName != wanted {
            downloadDraft = makeDownloadSession(from: link.isDropbox ? dropbox : nil)
        }
        downloadDraft?.prepare(link: link, into: dest)
    }

    func cancelDownloadCheck() {
        downloadDraft?.cancel()
        downloadDraft = makeDownloadSession()
    }

    /// Starts the checked download and frees the Download screen for the next one.
    func startDownload() {
        guard let d = downloadDraft, d.phase == .review else { return }
        d.start()
        downloads.append(d)
        selection = .downloadJob(d.id)
        downloadDraft = makeDownloadSession()
        downloadLinkText = ""
    }

    func download(_ id: UUID) -> DownloadSession? { downloads.first { $0.id == id } }

    func remove(_ d: DownloadSession) {
        d.cancel()
        downloads.removeAll { $0.id == d.id }
        if selection == .downloadJob(d.id) { selection = .download }
    }

    func clearFinishedDownloads() {
        downloads.removeAll { $0.phase == .finished }
        if case .downloadJob(let id) = selection, !downloads.contains(where: { $0.id == id }) { selection = .download }
    }

    var runningDownload: DownloadSession? { downloads.first { $0.phase == .downloading } }

    // MARK: Draft

    var canEditDraft: Bool {
        guard let draft, auth.account != nil else { return false }
        switch draft.phase {
        case .idle, .failed: return true
        default: return false
        }
    }

    var readyToCheck: Bool { source != nil && destination != nil && canEditDraft }

    func chooseSource() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the folder to upload. Subfolders come along."
        if panel.runModal() == .OK, let url = panel.url { setSource(url) }
    }

    func setSource(_ url: URL) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return }
        source = url
        sourceSummary = nil
        let opts = draft?.options ?? ScanOptions()
        Task {
            let result = try? await Task.detached { try LocalScanner.scan(url, options: opts) }.value
            if self.source == url { self.sourceSummary = result }
        }
    }

    func rescanSource() { if let source { setSource(source) } }

    func check() {
        guard let source, let destination, let draft else { return }
        if destination.isDropbox {
            guard let dropbox, dropboxAuth.account != nil else {
                showingDropbox = true
                return
            }
            draft.use(dropbox)
        } else if let provider {
            draft.use(provider)
        }
        draft.prepare(source: source, destination: destination)
    }

    /// Back from review to the setup screen.
    func startOver() {
        draft?.cancel()
        if let source { setSource(source) }
    }

    // MARK: Queue

    var runningJob: UploadSession? { jobs.first { $0.isActive } }
    var hasActiveJob: Bool {
        jobs.contains { $0.isActive || $0.phase == .queued } || downloads.contains { $0.isActive }
            || offloads.contains { $0.isActive }
    }
    var queueIsBusy: Bool { runningJob != nil }

    /// Moves the checked draft into the queue and starts it if nothing else runs.
    func enqueueDraft(at startAt: Date? = nil) {
        guard let draft, draft.phase == .review else { return }
        draft.startAt = startAt
        draft.account = auth.account?.email
        draft.enqueue()
        jobs.append(draft)
        selection = .job(draft.id)
        self.draft = makeSession()
        source = nil
        sourceSummary = nil
        pump()
    }

    /// Starts the next queued job when the queue is free.
    func pump() {
        let now = Date()
        guard runningJob == nil,
              let next = jobs.first(where: { $0.phase == .queued && ($0.startAt.map { $0 <= now } ?? true) })
        else { return }
        next.startAt = nil
        next.start()
    }

    // MARK: Scheduled uploads

    private var scheduleActivity: NSObjectProtocol?

    /// Jobs waiting for their start time.
    var scheduledJobs: [UploadSession] { jobs.filter { $0.phase == .queued && $0.startAt != nil } }

    /// Runs every second: starts a scheduled job when its time comes, and keeps
    /// the Mac from idling to sleep while one is waiting.
    func tickSchedule() {
        // A job paused by Google's daily limit carries on by itself when room frees up.
        for job in jobs where job.resumeAt.map({ $0 <= Date() }) ?? false {
            job.resume()
        }
        let waiting = !scheduledJobs.isEmpty || jobs.contains { $0.resumeAt != nil }
        if waiting, scheduleActivity == nil {
            scheduleActivity = ProcessInfo.processInfo.beginActivity(
                options: [.idleSystemSleepDisabled], reason: "Waiting to start or resume an upload")
        } else if !waiting, let a = scheduleActivity {
            ProcessInfo.processInfo.endActivity(a)
            scheduleActivity = nil
        }
        if waiting, runningJob == nil,
           scheduledJobs.contains(where: { ($0.startAt ?? .distantFuture) <= Date() }) {
            pump()
        }
    }

    func startNow(_ job: UploadSession) {
        guard job.phase == .queued else { return }
        job.startAt = nil
        if let i = jobs.firstIndex(where: { $0.id == job.id }), let first = jobs.firstIndex(where: { $0.phase == .queued }), i > first {
            let j = jobs.remove(at: i)
            jobs.insert(j, at: first)
        }
        pump()
    }

    // MARK: Camera cards

    private var mountObserver: NSObjectProtocol?
    private var unmountObserver: NSObjectProtocol?

    private func watchCards() {
        let center = NSWorkspace.shared.notificationCenter
        mountObserver = center.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { note in
            guard let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            Task { @MainActor in AppModel.shared.cardMounted(url) }
        }
        unmountObserver = center.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { note in
            guard let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            Task { @MainActor in AppModel.shared.cardUnmounted(url) }
        }
        // Cards already in the reader when Beemr opens.
        let keys: [URLResourceKey] = [.volumeIsRemovableKey]
        for url in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        where url.path.hasPrefix("/Volumes/") && OffloadSession.isCameraCard(url) {
            if OffloadSettings.shared.offerOnInsert { openOffload(url, activate: false) }
        }
    }

    private func cardMounted(_ url: URL) {
        guard OffloadSettings.shared.offerOnInsert, OffloadSession.isCameraCard(url) else { return }
        openOffload(url, activate: true)
    }

    private func cardUnmounted(_ url: URL) {
        for o in offloads where o.card.standardizedFileURL.path == url.standardizedFileURL.path {
            o.removed = true
            if o.phase == .copying { o.stop() }
            if o.phase == .ready || o.phase == .scanning { remove(o) }
        }
    }

    /// Shows the copy screen for a card (or any folder picked from the menu).
    func openOffload(_ url: URL, activate: Bool) {
        let name = (try? url.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName) ?? url.lastPathComponent
        let id = OffloadSession.volumeID(of: url, name: name)
        // Same mount point AND the same card: a different card that also mounts
        // as /Volumes/Untitled must never pick up another card's copy.
        if let existing = offloads.first(where: { $0.card.standardizedFileURL.path == url.standardizedFileURL.path
                && $0.volumeID == id && (!$0.removed || !$0.allVerified) }) {
            // A card pulled out mid-copy and put back picks up where it was, so Retry works.
            existing.removed = false
            selection = .offload(existing.id)
        } else {
            let o = OffloadSession(card: url)
            offloads.append(o)
            selection = .offload(o.id)
        }
        if activate {
            NSApp.activate()
            NSApp.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
        }
    }

    func offload(_ id: UUID) -> OffloadSession? { offloads.first { $0.id == id } }

    func remove(_ o: OffloadSession) {
        o.stop()
        offloads.removeAll { $0.id == o.id }
        if selection == .offload(o.id) { selection = .newUpload }
    }

    func clearFinishedOffloads() {
        offloads.removeAll { $0.phase == .finished && $0.allVerified }
        if case .offload(let id) = selection, !offloads.contains(where: { $0.id == id }) { selection = .newUpload }
    }

    func position(of job: UploadSession) -> Int? {
        let waiting = jobs.filter { $0.phase == .queued }
        return waiting.firstIndex { $0.id == job.id }.map { $0 + 1 }
    }

    /// Stops a job (keeping partial uploads resumable) and removes it from the list.
    func remove(_ job: UploadSession) {
        job.cancel()
        jobs.removeAll { $0.id == job.id }
        if selection == .job(job.id) { selection = jobs.last.map { .job($0.id) } ?? .newUpload }
        pump()
    }

    func clearFinished() {
        jobs.removeAll { $0.phase == .finished }
        if case .job(let id) = selection, !jobs.contains(where: { $0.id == id }) { selection = .newUpload }
    }

    func moveUp(_ job: UploadSession) {
        guard let i = jobs.firstIndex(where: { $0.id == job.id }), i > 0, job.phase == .queued else { return }
        jobs.swapAt(i, i - 1)
    }

    func job(_ id: UUID) -> UploadSession? { jobs.first { $0.id == id } }

    // MARK: Dock and menu bar

    var menuBarLabel: String {
        if let job = runningJob { return "\(Int(job.progress * 100))%" }
        if let d = runningDownload { return "↓\(Int(d.progress * 100))%" }
        if let o = offloads.first(where: { $0.isActive }) { return "Card \(Int(o.progress * 100))%" }
        if !scheduledJobs.isEmpty { return "Scheduled" }
        return jobs.contains { $0.phase == .queued } ? "Queued" : ""
    }

    private func updateDockBadge() {
        let label: String? = runningJob.map { "\(Int($0.progress * 100))%" }
            ?? runningDownload.map { "↓\(Int($0.progress * 100))%" }
        if NSApp.dockTile.badgeLabel != label { NSApp.dockTile.badgeLabel = label }
    }

    func signOut() {
        jobs.forEach { $0.cancel() }
        jobs = []
        draft?.cancel()
        downloads.forEach { $0.cancel() }
        downloads = []
        downloadDraft?.cancel()
        Task { await DownloadResume.shared.removeAll() }
        auth.signOut()
    }

    private func saveDestination() {
        if let destination, let data = try? JSONEncoder().encode(destination) {
            UserDefaults.standard.set(data, forKey: Self.destinationKey)
        }
    }
}
