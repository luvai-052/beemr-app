import SwiftUI

struct MainView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 240, ideal: 260, max: 300)
        } detail: {
            detail
                .transition(.opacity)
                .animation(Theme.ease, value: model.selection)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) { AccountMenu() }
        }
        .sheet(isPresented: $model.showingPicker) {
            if let provider = model.provider {
                DrivePickerSheet(provider: provider, initial: model.destination) { picked in
                    model.destination = picked
                }
            }
        }
    }

    @ViewBuilder private var detail: some View {
        switch model.selection {
        case .job(let id):
            if let job = model.job(id) { TransferView(session: job) } else { DraftView() }
        case .stats:
            StatsView()
        default:
            DraftView()
        }
    }
}

/// The New upload screen: setup, then the duplicate review.
private struct DraftView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let draft = model.draft {
            switch draft.phase {
            case .scanning(let message, let fraction):
                ScanningView(message: message, fraction: fraction) { model.startOver() }
            case .review:
                ReviewView(session: draft)
            default:
                ComposeView(session: draft)
            }
        }
    }
}

// MARK: Sidebar

private struct Sidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            List(selection: $model.selection) {
                Label("New upload", systemImage: "plus.circle")
                    .tag(SidebarItem.newUpload)

                if !model.jobs.isEmpty {
                    Section {
                        ForEach(model.jobs, id: \.id) { job in
                            JobRow(job: job)
                                .tag(SidebarItem.job(job.id))
                                .contextMenu {
                                    if job.phase == .queued {
                                        Button("Move up") { model.moveUp(job) }
                                    }
                                    Button(job.phase == .finished ? "Remove from list" : "Stop and remove", role: .destructive) {
                                        model.remove(job)
                                    }
                                }
                        }
                    } header: {
                        HStack {
                            Text("Queue")
                            Spacer()
                            if model.jobs.contains(where: { $0.phase == .finished }) {
                                Button("Clear done") { model.clearFinished() }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                Section {
                    Label("Stats", systemImage: "chart.bar")
                        .tag(SidebarItem.stats)
                }
            }
            .listStyle(.sidebar)

            CreditFooter()
                .padding(.horizontal, Theme.Space.l)
                .padding(.vertical, Theme.Space.m)
        }
        .safeAreaInset(edge: .top) {
            HStack { Wordmark(); Spacer() }
                .padding(.horizontal, Theme.Space.l)
                .padding(.bottom, Theme.Space.s)
        }
    }
}

private struct JobRow: View {
    @Environment(AppModel.self) private var model
    let job: UploadSession

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: Theme.Space.s) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                    .foregroundStyle(job.phase == .uploading ? Theme.accent : .secondary)
                    .frame(width: 16)
                Text(job.title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            if job.phase == .uploading || job.isPausedState {
                Track(fraction: job.progress, color: job.phase == .uploading ? Theme.accent : .secondary, height: 3)
                    .padding(.leading, 24)
            }
            Text(status)
                .font(.meta)
                .foregroundStyle(.tertiary)
                .padding(.leading, 24)
                .lineLimit(1)
        }
        .padding(.vertical, 4)
    }

    private var icon: String {
        switch job.phase {
        case .uploading: "arrow.up.circle.fill"
        case .paused: "pause.circle"
        case .queued: "clock"
        case .finished: job.failed.isEmpty ? "checkmark.circle" : "exclamationmark.circle"
        default: "circle"
        }
    }

    private var status: String {
        switch job.phase {
        case .uploading: "\(Int(job.progress * 100))% · \(Fmt.bytes(Int64(job.bytesPerSecond)))/s"
        case .paused: "Paused · \(Int(job.progress * 100))%"
        case .queued: "Queued \(model.position(of: job).map { "#\($0)" } ?? "") · \(Fmt.bytes(job.totalBytes))"
        case .finished: "\(job.doneCount) files · \(Fmt.bytes(job.uploadedBytes))"
        default: ""
        }
    }
}

extension UploadSession {
    var isPausedState: Bool { if case .paused = phase { true } else { false } }
}

// MARK: Credit

/// A quiet line at the foot of the sidebar, styled like the slate on a camera case.
private struct CreditFooter: View {
    @ViewState private var showing = false

    var body: some View {
        HStack {
            Button { showing.toggle() } label: {
                Text("v0.2 · rigged by Luvai D.")
                    .font(.meta)
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .help("Who made this?")
            .popover(isPresented: $showing, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    Text("Beemr").font(.system(size: 15, weight: .semibold))
                    Text("Built by Luvai D. after one too many evenings watching a browser upload one file at a time.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Slate · Take 2 · Made between shoots")
                        .font(.meta)
                        .foregroundStyle(.tertiary)
                }
                .padding(Theme.Space.l)
                .frame(width: 280)
            }
            Spacer()
        }
    }
}

// MARK: Account

private struct AccountMenu: View {
    @Environment(AppModel.self) private var model
    @ViewState private var showing = false

    var body: some View {
        // A plain button, not a Menu: a toolbar flattens a Menu's custom label into a
        // snapshot, which loses the round avatar crop and the email text.
        Button { showing.toggle() } label: {
            HStack(spacing: Theme.Space.s) {
                Avatar(account: model.auth.account)
                Text(model.auth.account?.email ?? "Account")
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.leading, 10)
            .padding(.trailing, 12)
            .frame(height: 28)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                HStack(spacing: Theme.Space.m) {
                    Avatar(account: model.auth.account, size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        if let name = model.auth.account?.name {
                            Text(name).font(.system(size: 13, weight: .semibold))
                        }
                        Text(model.auth.account?.email ?? "Not signed in")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                Divider()
                HStack {
                    Button("Switch account") {
                        showing = false
                        model.signOut()
                        model.auth.signIn()
                    }
                    Spacer()
                    Button("Sign out", role: .destructive) {
                        showing = false
                        model.signOut()
                    }
                }
                .controlSize(.small)
            }
            .padding(Theme.Space.l)
            .frame(width: 300)
        }
    }
}

/// Round profile photo, or initials on amber while it loads or when there is none.
private struct Avatar: View {
    let account: GoogleAccount?
    var size: CGFloat = 22

    var body: some View {
        ZStack {
            Circle().fill(Theme.accent)
            Text(initials)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(Theme.onAccent)
            if let url = account?.pictureURL {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: { Color.clear }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }

    private var initials: String {
        let source = account?.name ?? account?.email ?? "?"
        let parts = source.split(separator: " ").prefix(2)
        return parts.compactMap { $0.first.map(String.init) }.joined().uppercased()
    }
}

struct ScanningView: View {
    let message: String
    let fraction: Double?
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: Theme.Space.l) {
            if let fraction {
                ProgressView(value: fraction).frame(width: 280).tint(Theme.accent)
            } else {
                ProgressView().controlSize(.regular)
            }
            Text(message).foregroundStyle(.secondary)
            Button("Cancel", action: cancel).buttonStyle(.glass)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: Menu bar

struct MenuBarStatus: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            if let job = model.runningJob {
                Text(job.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Track(fraction: job.progress, color: Theme.accent, height: 4)
                HStack {
                    Text("\(Fmt.bytes(job.sentBytes)) of \(Fmt.bytes(job.totalBytes))")
                    Spacer()
                    Text(job.phase == .uploading ? timecode(job.eta) : "Paused")
                }
                .font(.meta)
                .foregroundStyle(.secondary)
                Text(Fmt.speed(job.bytesPerSecond)).font(.meta).foregroundStyle(.tertiary)
                HStack {
                    if job.phase == .uploading {
                        Button("Pause") { job.pause() }
                    } else {
                        Button("Resume") { job.resume() }
                    }
                    Spacer()
                    Button("Open Beemr") { openWindow(id: "main"); NSApp.activate() }
                }
                .controlSize(.small)
            } else {
                Text("Waiting to start the next upload").foregroundStyle(.secondary)
                Button("Open Beemr") { openWindow(id: "main"); NSApp.activate() }
            }
            let waiting = model.jobs.filter { $0.phase == .queued }.count
            if waiting > 0 {
                Text("\(waiting) more in the queue").font(.meta).foregroundStyle(.tertiary)
            }
        }
        .padding(Theme.Space.l)
        .frame(width: 280)
    }
}
