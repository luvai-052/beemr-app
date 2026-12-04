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
            }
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
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits, .applicationName: "Beemr"])
        NSApp.activate()
    }
}

enum SidebarItem: Hashable {
    case newUpload
    case job(UUID)
    case stats
}

/// App-wide state: sign-in, the upload being set up, the queue and stats.
@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    let auth = AuthModel()
    let throttle = ThrottleCounter()
    let stats = StatsStore()
    private(set) var provider: GoogleDriveProvider?

    /// The upload being set up on the New upload screen.
    private(set) var draft: UploadSession?
    /// Checked uploads, in order. One runs at a time with all its parallel lanes.
    private(set) var jobs: [UploadSession] = []
    var selection: SidebarItem? = .newUpload

    var source: URL?
    var sourceSummary: LocalScanner.Result?
    var destination: Destination? {
        didSet { saveDestination() }
    }
    var showingPicker = false

    private static let destinationKey = "lastDestination"
    private var badgeTimer: Timer?

    private init() {
        if let tokens = auth.tokens {
            provider = GoogleDriveProvider(tokens: tokens, throttle: throttle)
            draft = makeSession()
        }
        if let data = UserDefaults.standard.data(forKey: Self.destinationKey) {
            destination = try? JSONDecoder().decode(Destination.self, from: data)
        }
        badgeTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            Task { @MainActor in AppModel.shared.updateDockBadge() }
        }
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
        draft.prepare(source: source, destination: destination)
    }

    /// Back from review to the setup screen.
    func startOver() {
        draft?.cancel()
        if let source { setSource(source) }
    }

    // MARK: Queue

    var runningJob: UploadSession? { jobs.first { $0.isActive } }
    var hasActiveJob: Bool { jobs.contains { $0.isActive || $0.phase == .queued } }
    var queueIsBusy: Bool { runningJob != nil }

    /// Moves the checked draft into the queue and starts it if nothing else runs.
    func enqueueDraft() {
        guard let draft, draft.phase == .review else { return }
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
        guard runningJob == nil, let next = jobs.first(where: { $0.phase == .queued }) else { return }
        next.start()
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
        guard let job = runningJob else {
            return jobs.contains { $0.phase == .queued } ? "Queued" : ""
        }
        return "\(Int(job.progress * 100))%"
    }

    private func updateDockBadge() {
        let label: String? = runningJob.map { "\(Int($0.progress * 100))%" }
        if NSApp.dockTile.badgeLabel != label { NSApp.dockTile.badgeLabel = label }
    }

    func signOut() {
        jobs.forEach { $0.cancel() }
        jobs = []
        draft?.cancel()
        auth.signOut()
    }

    private func saveDestination() {
        if let destination, let data = try? JSONEncoder().encode(destination) {
            UserDefaults.standard.set(data, forKey: Self.destinationKey)
        }
    }
}
