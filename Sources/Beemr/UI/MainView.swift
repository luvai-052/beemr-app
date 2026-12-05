import SwiftUI

struct MainView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 250, ideal: 270, max: 320)
        } detail: {
            detail
                .transition(.opacity)
                .animation(Theme.ease, value: model.selection)
        }
        .tint(Theme.accent)
        .overlay { TourOverlay() }
        .onAppear { Tour.shared.startIfNew() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) { AccountMenu() }
        }
        .sheet(isPresented: $model.showingDropbox) {
            DropboxLinkSheet()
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
        case .download:
            if let d = model.downloadDraft { DownloadSetupView(session: d) }
        case .downloadJob(let id):
            if let d = model.download(id) { DownloadTransferView(session: d) }
            else if let d = model.downloadDraft { DownloadSetupView(session: d) }
        case .offload(let id):
            if let o = model.offload(id) { OffloadView(session: o) } else { DraftView() }
        case .cards:
            CardsHomeView()
        case .stats:
            StatsView()
        case .guide:
            GuideView()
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
        VStack(alignment: .leading, spacing: 0) {
            HStack { Wordmark(); Spacer() }
                .padding(.horizontal, Theme.Space.l)
                .padding(.top, Theme.Space.xs)
                .padding(.bottom, Theme.Space.l)

            // The two things people come here to do, as real buttons rather than list rows.
            HStack(spacing: Theme.Space.s) {
                ActionTile(title: "Upload", detail: "SSD to Drive", symbol: "arrow.up",
                           isOn: model.selection == .newUpload || model.selection == nil) {
                    model.selection = .newUpload
                }
                .tourTarget(.uploadTile)
                ActionTile(title: "Download", detail: "Drive or Dropbox to SSD", symbol: "arrow.down",
                           isOn: model.selection == .download) {
                    model.selection = .download
                }
                .tourTarget(.downloadTile)
            }
            .padding(.horizontal, Theme.Space.m)
            .padding(.bottom, Theme.Space.s)

            ActionTile(title: "Copy a card", detail: "Card to SSD, checked file by file", symbol: "sdcard",
                       isOn: model.selection == .cards || { if case .offload = model.selection { true } else { false } }(),
                       compact: true) {
                model.selection = .cards
            }
            .tourTarget(.cardTile)
            .padding(.horizontal, Theme.Space.m)
            .padding(.bottom, Theme.Space.l)

            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.l) {
                    if !model.offloads.isEmpty {
                        SidebarGroup(title: "Cards",
                                     canClear: model.offloads.contains { $0.phase == .finished && $0.allVerified },
                                     clear: { model.clearFinishedOffloads() }) {
                            ForEach(model.offloads, id: \.id) { o in
                                SidebarRow(isOn: model.selection == .offload(o.id)) {
                                    model.selection = .offload(o.id)
                                } content: {
                                    OffloadRow(session: o)
                                }
                                .contextMenu {
                                    Button(o.phase == .copying ? "Stop and remove" : "Remove from list", role: .destructive) {
                                        model.remove(o)
                                    }
                                }
                            }
                        }
                    }

                    if !model.jobs.isEmpty {
                        SidebarGroup(title: "Uploads",
                                     canClear: model.jobs.contains { $0.phase == .finished },
                                     clear: { model.clearFinished() }) {
                            ForEach(model.jobs, id: \.id) { job in
                                SidebarRow(isOn: model.selection == .job(job.id)) {
                                    model.selection = .job(job.id)
                                } content: {
                                    JobRow(job: job)
                                }
                                .contextMenu {
                                    if job.phase == .queued {
                                        Button("Start now") { model.startNow(job) }
                                        Button("Move up") { model.moveUp(job) }
                                    }
                                    Button(job.phase == .finished ? "Remove from list" : "Stop and remove", role: .destructive) {
                                        model.remove(job)
                                    }
                                }
                            }
                        }
                    }

                    if !model.downloads.isEmpty {
                        SidebarGroup(title: "Downloads",
                                     canClear: model.downloads.contains { $0.phase == .finished },
                                     clear: { model.clearFinishedDownloads() }) {
                            ForEach(model.downloads, id: \.id) { d in
                                SidebarRow(isOn: model.selection == .downloadJob(d.id)) {
                                    model.selection = .downloadJob(d.id)
                                } content: {
                                    DownloadRow(session: d)
                                }
                                .contextMenu {
                                    Button(d.phase == .finished ? "Remove from list" : "Stop and remove", role: .destructive) {
                                        model.remove(d)
                                    }
                                }
                            }
                        }
                    }

                    if model.jobs.isEmpty && model.downloads.isEmpty && model.offloads.isEmpty {
                        Text("Nothing running. Uploads, downloads and card copies you start will show up here.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, Theme.Space.s)
                    }
                }
                .padding(.horizontal, Theme.Space.m)
                .padding(.bottom, Theme.Space.l)
            }
            .scrollIndicators(.never)

            Rectangle().fill(Theme.hairline).frame(height: 1)
                .padding(.horizontal, Theme.Space.m)

            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                StatsTile(isOn: model.selection == .stats, saved: model.stats.runs.reduce(0) { $0 + $1.savedSeconds }) {
                    model.selection = .stats
                }
                .tourTarget(.statsTile)
                SidebarRow(isOn: model.selection == .guide) {
                    model.selection = .guide
                } content: {
                    Label {
                        Text("How it works").font(.system(size: 13))
                    } icon: {
                        Image(systemName: "questionmark.circle")
                            .font(.system(size: 13))
                            .foregroundStyle(model.selection == .guide ? Theme.accent : .secondary)
                            .frame(width: 18)
                    }
                    .padding(.vertical, 1)
                }
                .tourTarget(.guideRow)
                CreditFooter()
                    .padding(.horizontal, Theme.Space.s)
                    .padding(.top, Theme.Space.xs)
            }
            .padding(.horizontal, Theme.Space.m)
            .padding(.vertical, Theme.Space.m)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// One of the two primary actions at the top of the sidebar.
/// Lit tally-amber when it is the screen you are on.
private struct ActionTile: View {
    let title: String
    let detail: String
    let symbol: String
    let isOn: Bool
    /// One row, icon beside the text, for a full-width tile.
    var compact = false
    let action: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            let layout = compact ? AnyLayout(HStackLayout(spacing: Theme.Space.m)) : AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Space.s))
            layout {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .background(
                        Circle().fill(isOn ? Theme.onAccent.opacity(0.14) : Theme.accent.opacity(0.16))
                    )
                    .foregroundStyle(isOn ? Theme.onAccent : Theme.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                    Text(detail)
                        .font(.system(size: 11))
                        .opacity(isOn ? 0.72 : 1)
                        .foregroundStyle(isOn ? AnyShapeStyle(Theme.onAccent) : AnyShapeStyle(.secondary))
                }
            }
            .foregroundStyle(isOn ? Theme.onAccent : Color.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Theme.Space.m)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isOn ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(hovering ? Color.primary.opacity(0.09) : Theme.fill))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isOn ? Color.white.opacity(0.18) : Theme.hairline, lineWidth: 1)
            )
            .shadow(color: isOn ? Theme.accent.opacity(0.25) : .clear, radius: 8, x: 0, y: 3)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: isOn)
        .animation(Theme.quick, value: hovering)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A titled group of rows, with an optional "Clear done".
private struct SidebarGroup<Rows: View>: View {
    let title: String
    let canClear: Bool
    let clear: () -> Void
    @ViewBuilder let rows: Rows

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if canClear {
                    Button("Clear done", action: clear)
                        .buttonStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, Theme.Space.s)
            .padding(.bottom, Theme.Space.xs)
            rows
        }
    }
}

/// A selectable sidebar row. Selection is a warm tint in the app's own accent,
/// not the system blue, so the sidebar reads as part of the same object.
private struct SidebarRow<Content: View>: View {
    let isOn: Bool
    let action: () -> Void
    @ViewBuilder let content: Content
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.Space.s)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isOn ? AnyShapeStyle(Theme.accent.opacity(0.16)) : AnyShapeStyle(hovering ? Theme.fill : Color.clear))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(isOn ? Theme.accent.opacity(0.35) : .clear, lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct JobRow: View {
    @Environment(AppModel.self) private var model
    let job: UploadSession

    static func when(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    var body: some View {
        TransferRowBody(title: job.title, icon: icon, live: job.phase == .uploading,
                        showTrack: job.phase == .uploading || job.isPausedState,
                        fraction: job.progress, status: status)
    }

    private var icon: String {
        switch job.phase {
        case .uploading: "arrow.up.circle.fill"
        case .paused: "pause.circle"
        case .queued: "clock"
        case .finished: job.failed.isEmpty ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
        default: "circle"
        }
    }

    private var status: String {
        switch job.phase {
        case .uploading: "\(Int(job.progress * 100))% · \(Fmt.bytes(Int64(job.bytesPerSecond)))/s"
        case .paused: job.resumeAt.map { "Daily limit · resumes \($0.formatted(date: .omitted, time: .shortened))" } ?? "Paused · \(Int(job.progress * 100))%"
        case .queued:
            job.startAt.map { "Starts \(Self.when($0)) · \(Fmt.bytes(job.totalBytes))" }
                ?? "Queued \(model.position(of: job).map { "#\($0)" } ?? "") · \(Fmt.bytes(job.totalBytes))"
        case .finished: "\(job.doneCount) files · \(Fmt.bytes(job.uploadedBytes))"
        default: ""
        }
    }
}

private struct DownloadRow: View {
    let session: DownloadSession

    var body: some View {
        TransferRowBody(title: session.title, icon: icon, live: session.phase == .downloading,
                        showTrack: session.isActive,
                        fraction: session.progress, status: status)
    }

    private var icon: String {
        switch session.phase {
        case .downloading: "arrow.down.circle.fill"
        case .paused: "pause.circle"
        case .finished: session.failed.isEmpty ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
        default: "circle"
        }
    }

    private var status: String {
        switch session.phase {
        case .downloading: "\(Int(session.progress * 100))% · \(Fmt.bytes(Int64(session.bytesPerSecond)))/s"
        case .paused: "Paused · \(Int(session.progress * 100))%"
        case .finished: "\(session.doneCount) files · \(Fmt.bytes(session.downloadedBytes))"
        default: ""
        }
    }
}

private struct OffloadRow: View {
    let session: OffloadSession

    var body: some View {
        TransferRowBody(title: session.title, icon: icon, live: session.phase == .copying,
                        showTrack: session.phase == .copying || session.phase == .stopped,
                        fraction: session.progress, status: status)
            .foregroundStyle(trouble ? Theme.negative : Color.primary)
    }

    /// Finished or stopped with files not copied: shown in red until fixed.
    private var trouble: Bool {
        (session.phase == .finished || session.phase == .stopped) && !session.allVerified
    }

    private var icon: String {
        switch session.phase {
        case .copying: "sdcard.fill"
        case .finished: session.allVerified ? "checkmark.circle.fill" : "exclamationmark.octagon.fill"
        case .stopped: "exclamationmark.octagon"
        case .failed: "exclamationmark.circle.fill"
        default: "sdcard"
        }
    }

    private var status: String {
        switch session.phase {
        case .scanning: "Reading card…"
        case .ready: "\(session.selected.count.formatted()) files · \(Fmt.bytes(session.selectedBytes)) · ready"
        case .copying: "\(Int(session.progress * 100))% · \(Fmt.bytes(Int64(session.bytesPerSecond)))/s"
        case .stopped: "Stopped · \(session.pendingCount + session.failedEntries.count) not copied"
        case .finished where !session.allVerified: "\(session.failedEntries.count) NOT copied"
        case .finished: session.safeToFormat ? "Safe to format" + (session.ejected || session.removed ? " · ejected" : "")
                                             : "Selected files safe · rest not copied"
        case .failed: "Couldn't read card"
        }
    }
}

/// Stats gets its own small panel at the foot of the sidebar, with the
/// running total, so it reads as a place worth visiting.
private struct StatsTile: View {
    let isOn: Bool
    let saved: Double
    let action: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Space.m) {
                Image(systemName: "chart.bar.xaxis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.accent.opacity(0.16)))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Stats").font(.system(size: 13, weight: .semibold))
                    Text(saved > 0 ? "\(Fmt.duration(saved)) saved" : "Time saved, speeds, history")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(Theme.Space.s)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isOn ? AnyShapeStyle(Theme.accent.opacity(0.16)) : AnyShapeStyle(hovering ? Color.primary.opacity(0.09) : Theme.fill))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isOn ? Theme.accent.opacity(0.4) : Theme.hairline, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Shared layout for an upload or download in the sidebar: name, live track, one status line.
private struct TransferRowBody: View {
    let title: String
    let icon: String
    let live: Bool
    let showTrack: Bool
    let fraction: Double
    let status: String

    private var iconColor: Color {
        if live { return Theme.accent }
        if icon.hasPrefix("checkmark") { return Theme.positive }
        if icon.hasPrefix("exclamationmark") { return Theme.negative }
        return .secondary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: Theme.Space.s) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(iconColor)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            if showTrack {
                Track(fraction: fraction, color: live ? Theme.accent : .secondary, height: 3)
                    .padding(.leading, 26)
            }
            if !status.isEmpty {
                Text(status)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.leading, 26)
                    .lineLimit(1)
            }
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
                Text("v\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") · rigged by Luvai D.")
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
                    Link(destination: URL(string: "https://luvai.dev")!) {
                        Label("More apps at luvai.dev", systemImage: "arrow.up.right.square")
                            .font(.system(size: 12))
                    }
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
                Divider()
                // Rarely needed: uploads to a folder a client shared on Dropbox.
                Button {
                    showing = false
                    model.selection = .newUpload
                    model.showingDropbox = true
                } label: {
                    Label(model.dropboxAuth.account.map { "Upload to a Dropbox folder (\($0.email))" } ?? "Upload to a client's Dropbox folder…",
                          systemImage: "shippingbox")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .buttonStyle(.plain)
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
            } else if model.downloads.contains(where: \.isActive) {
                Button("Open Beemr") { openWindow(id: "main"); NSApp.activate() }
            } else {
                Text("Waiting to start the next upload").foregroundStyle(.secondary)
                Button("Open Beemr") { openWindow(id: "main"); NSApp.activate() }
            }
            ForEach(model.downloads.filter(\.isActive), id: \.id) { d in
                Divider()
                Text("↓ \(d.title)").font(.system(size: 13, weight: .medium)).lineLimit(1)
                Track(fraction: d.progress, color: Theme.accent, height: 4)
                HStack {
                    Text("\(Fmt.bytes(d.receivedBytes)) of \(Fmt.bytes(d.totalBytes))")
                    Spacer()
                    Text(d.phase == .downloading ? Fmt.speed(d.bytesPerSecond) : "Paused")
                }
                .font(.meta)
                .foregroundStyle(.secondary)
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
