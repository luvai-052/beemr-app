import AppKit
import SwiftUI

/// The Download screen: paste a Drive or Dropbox link, pick where it goes, review, go.
struct DownloadSetupView: View {
    @Environment(AppModel.self) private var model
    @Bindable var session: DownloadSession
    @ViewState private var fromClipboard = false

    var body: some View {
        switch session.phase {
        case .scanning(let message, let fraction):
            ScanningView(message: message, fraction: fraction) { model.cancelDownloadCheck() }
        case .review:
            DownloadReviewView(session: session)
        default:
            compose
        }
    }

    private var compose: some View {
        @Bindable var model = model
        return ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.xxl) {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    Text("Pull a folder down").font(.system(size: 28, weight: .medium))
                    Text("Paste the Google Drive or Dropbox link you were sent. Beemr brings the whole folder down as real files and folders, several at a time, with no zips to unpack.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: 560, alignment: .leading)
                }

                if case .failed(let message) = session.phase {
                    HStack(spacing: Theme.Space.s) {
                        Image(systemName: "exclamationmark.triangle")
                        Text(message).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.callout)
                    .foregroundStyle(Theme.negative)
                }

                HStack(alignment: .top, spacing: Theme.Space.l) {
                    Card(stretch: true) {
                        VStack(alignment: .leading, spacing: Theme.Space.m) {
                            Text("Drive or Dropbox link").font(.system(size: 13)).foregroundStyle(.secondary)
                            HStack(spacing: Theme.Space.s) {
                                TextField("https://drive.google.com/drive/folders/…", text: $model.downloadLinkText)
                                    .textFieldStyle(.roundedBorder)
                                    .onSubmit { if model.readyToCheckDownload { model.checkDownload() } }
                                Button("Paste") { pasteFromClipboard(force: true) }
                                    .buttonStyle(.glass)
                            }
                            if case .drive(let link) = model.parsedDownloadLink {
                                PlacePanel(symbol: "link",
                                           title: fromClipboard ? "Link pasted from your clipboard" : "Drive link ready",
                                           path: "ID " + link.id,
                                           footnote: "Beemr reads the folder when you continue",
                                           changeTitle: "Clear") { model.downloadLinkText = "" }
                            } else if case .dropbox(let url) = model.parsedDownloadLink {
                                dropboxPanel(url)
                            } else if DropboxLink.isRequestLink(model.downloadLinkText) {
                                hintPanel(symbol: "exclamationmark.triangle",
                                          text: "That's a Dropbox file request link, for sending files to someone. Ask for the folder's share link instead.",
                                          warning: true)
                            } else if !model.downloadLinkText.isEmpty {
                                hintPanel(symbol: "exclamationmark.triangle",
                                          text: "That doesn't look like a Google Drive or Dropbox link. Copy it again from Share › Copy link.",
                                          warning: true)
                            } else {
                                hintPanel(symbol: "link.badge.plus",
                                          text: "In Drive or Dropbox, open Share › Copy link on a folder or file, then click Paste. Shared drives work too.",
                                          warning: false)
                            }
                        }
                    }
                    .tourTarget(.linkField)
                    Card(stretch: true) {
                        VStack(alignment: .leading, spacing: Theme.Space.m) {
                            Text("Save to").font(.system(size: 13)).foregroundStyle(.secondary)
                            if let dest = model.downloadDestination {
                                PlacePanel(symbol: dest.path.hasPrefix("/Volumes/") ? "externaldrive" : "folder",
                                           title: dest.lastPathComponent,
                                           path: dest.deletingLastPathComponent().path(percentEncoded: false),
                                           footnote: freeSpace(dest),
                                           changeTitle: "Change") { model.chooseDownloadDestination() }
                            } else {
                                Button { model.chooseDownloadDestination() } label: {
                                    VStack(spacing: Theme.Space.s) {
                                        Image(systemName: "externaldrive.badge.plus")
                                            .font(.system(size: 22))
                                            .foregroundStyle(.secondary)
                                        Text("Choose a folder, for example on your editing SSD").foregroundStyle(.secondary)
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 136, maxHeight: .infinity)
                                    .background(
                                        RoundedRectangle(cornerRadius: 12)
                                            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                                            .foregroundStyle(Color.primary.opacity(0.16))
                                    )
                                    .contentShape(.rect)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .tourTarget(.saveTo)
                }
                .fixedSize(horizontal: false, vertical: true)

                options

                HStack(spacing: Theme.Space.m) {
                    Button { model.checkDownload() } label: {
                        Text("Check and continue").padding(.horizontal, Theme.Space.s).frame(height: 32)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Theme.accent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.readyToCheckDownload)
                    if !model.readyToCheckDownload {
                        Text(model.parsedDownloadLink == nil ? "Paste a Drive or Dropbox link"
                             : model.downloadNeedsDropboxSignIn ? "Sign in to Dropbox first" : "Choose where it goes")
                            .font(.callout).foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(Theme.Space.xxl)
            .frame(maxWidth: 1040, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .onAppear { pasteFromClipboard(force: false) }
    }

    private var options: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                Toggle(isOn: $session.options.exportDocs) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Save Google Docs, Sheets and Slides as Office files")
                        Text("They have no file of their own in Drive, so Beemr saves them as Word, Excel and PowerPoint.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                Divider().opacity(0.5)
                Toggle(isOn: $session.options.verify) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Check every file when it lands")
                        Text("Compares each file's checksum with Drive's or Dropbox's. Takes a moment per file, and catches anything that arrived damaged.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .toggleStyle(.switch)
            .tint(Theme.accent)
        }
    }

    /// A Dropbox link: download it (after a one-time Dropbox sign-in), or upload to it instead.
    @ViewBuilder
    private func dropboxPanel(_ url: String) -> some View {
        let auth = model.dropboxAuth
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            PlacePanel(symbol: "shippingbox",
                       title: fromClipboard ? "Dropbox link pasted from your clipboard" : "Dropbox link ready",
                       path: URLComponents(string: url).map { ($0.host ?? "") + $0.path } ?? url,
                       footnote: auth.account.map { "Read with \($0.email)'s Dropbox" } ?? "Beemr reads the folder when you continue",
                       changeTitle: "Clear") { model.downloadLinkText = "" }
            if !auth.isConfigured {
                Text("This copy of Beemr isn't set up for Dropbox yet.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            } else if auth.account == nil {
                HStack(spacing: Theme.Space.m) {
                    Button(auth.isSigningIn ? "Waiting for Dropbox…" : "Sign in to Dropbox") { auth.signIn() }
                        .buttonStyle(.glassProminent).tint(Theme.accent)
                        .disabled(auth.isSigningIn)
                    Text("Once. Your browser opens to approve Beemr, then come back here.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let error = auth.errorMessage {
                    Text(error).font(.system(size: 12)).foregroundStyle(Theme.negative)
                }
            }
            Button("Upload to this Dropbox folder instead") {
                model.openDropbox(link: url)
                model.downloadLinkText = ""
            }
            .buttonStyle(.plain)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
    }

    /// Fills the link field from the clipboard when it holds a Drive link,
    /// so an editor who just copied the link only has to open Beemr.
    private func hintPanel(symbol: String, text: String, warning: Bool) -> some View {
        VStack(spacing: Theme.Space.s) {
            Image(systemName: symbol)
                .font(.system(size: 20))
                .foregroundStyle(warning ? Theme.negative : .secondary)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(warning ? Theme.negative : .secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Theme.Space.l)
        .frame(maxWidth: .infinity, minHeight: 136, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                .foregroundStyle(Color.primary.opacity(0.16))
        )
    }

    private func freeSpace(_ url: URL) -> String? {
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return v?.volumeAvailableCapacityForImportantUsage.map { "\(Fmt.bytes($0)) free on this drive" }
    }

    private func pasteFromClipboard(force: Bool) {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        guard force || model.downloadLinkText.isEmpty, DownloadLink.parse(text) != nil else { return }
        model.downloadLinkText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        fromClipboard = true
    }
}

/// What's in the folder, what's already here, and the button to start.
struct DownloadReviewView: View {
    @Environment(AppModel.self) private var model
    @Bindable var session: DownloadSession

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.xxl) {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    Text(session.folderName.isEmpty ? "Ready to download" : session.folderName)
                        .font(.system(size: 28, weight: .medium))
                    if let target = session.targetFolder {
                        Text("Into \(target.path)").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }

                Card {
                    VStack(alignment: .leading, spacing: Theme.Space.l) {
                        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                            Text(Fmt.bytes(session.totalBytes)).font(.system(size: 40, weight: .medium)).monospacedDigit()
                            Text("in \(session.live.included) files to download").font(.system(size: 17)).foregroundStyle(.secondary)
                        }
                        KindBar(segments: [FileKind.video, .photo, .other].map { k in
                            (k, session.items.filter { $0.include && $0.kind == k }.reduce(0) { $0 + $1.size },
                             session.items.filter { $0.include && $0.kind == k }.count)
                        })
                    }
                }

                kinds

                if !session.alreadyHere.isEmpty {
                    Card {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                                Text("\(session.alreadyHere.count) files are already here").font(.system(size: 15, weight: .medium))
                                Text("Same name and size, \(Fmt.bytes(session.skippedBytes)). Beemr skips them so only what's new comes down.")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Toggle("Skip them", isOn: Binding(
                                get: { session.alreadyHere.allSatisfy { !$0.include } },
                                set: { session.setAlreadyHere(download: !$0) }))
                                .toggleStyle(.switch).tint(Theme.accent)
                        }
                    }
                }

                if !session.differing.isEmpty {
                    let place = session.serviceName == "Dropbox" ? "Dropbox" : "Drive"
                    NoteBanner(text: "\(session.differing.count) files here have the same name as in \(place) but a different size. \(place)'s version replaces them.",
                               symbol: "arrow.triangle.2.circlepath")
                }
                if session.notEnoughSpace, let free = session.freeSpace {
                    NoteBanner(text: "Not enough space: this needs \(Fmt.bytes(session.totalBytes)) and the drive has \(Fmt.bytes(free)) free.",
                               symbol: "externaldrive.badge.exclamationmark")
                } else if let free = session.freeSpace {
                    Text("\(Fmt.bytes(free)) free on this drive").font(.meta).foregroundStyle(.tertiary)
                }

                HStack(spacing: Theme.Space.m) {
                    Button { model.startDownload() } label: {
                        Text(session.live.included == 0 ? "Nothing to download" : "Start download")
                            .padding(.horizontal, Theme.Space.s).frame(height: 32)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Theme.accent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .disabled(session.live.included == 0 || session.notEnoughSpace)
                    Button("Back") { model.cancelDownloadCheck() }.buttonStyle(.glass)
                }
            }
            .padding(Theme.Space.xxl)
            .frame(maxWidth: 1040, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    private var kinds: some View {
        HStack(spacing: Theme.Space.l) {
            kindToggle("Videos", kind: .video, isOn: $session.options.videos)
            kindToggle("Photos", kind: .photo, isOn: $session.options.photos)
            kindToggle("Other files", kind: .other, isOn: $session.options.other)
        }
    }

    private func kindToggle(_ title: String, kind: FileKind, isOn: Binding<Bool>) -> some View {
        Card {
            Toggle(isOn: isOn) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text("\(session.count(kind)) · \(Fmt.bytes(session.bytes(kind)))").font(.meta).foregroundStyle(.tertiary)
                }
            }
            .toggleStyle(.switch)
            .tint(Theme.accent)
            .disabled(session.count(kind) == 0)
        }
    }
}

/// A running or finished download.
struct DownloadTransferView: View {
    @Environment(AppModel.self) private var model
    let session: DownloadSession

    private var isFinished: Bool { session.phase == .finished }
    private var pausedReason: String? {
        if case .paused(let why) = session.phase { return why ?? "Paused" }
        return nil
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.xxl) {
                    header
                    if isFinished { summary } else { lanes }
                    if !session.failed.isEmpty { failures }
                    recent
                }
                .padding(Theme.Space.xxl)
                .padding(.bottom, 96)
                .frame(maxWidth: 1040, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            transport.padding(.bottom, Theme.Space.xl)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text(isFinished ? "Landed on your drive." : (pausedReason ?? "Pulling down \(session.parallel) piece\(session.parallel == 1 ? "" : "s") at once"))
                        .font(.system(size: 13))
                        .foregroundStyle(pausedReason != nil && !isFinished ? Theme.accent : .secondary)
                    HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                        Text(Fmt.bytes(session.receivedBytes)).font(.system(size: 40, weight: .medium)).monospacedDigit()
                        Text("of \(Fmt.bytes(session.totalBytes))").font(.system(size: 17)).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if !isFinished {
                    VStack(alignment: .trailing, spacing: Theme.Space.xs) {
                        Text("Time left").font(.system(size: 13)).foregroundStyle(.secondary)
                        Text(session.phase == .downloading ? timecode(session.eta) : "--:--:--")
                            .font(.system(size: 28, weight: .regular, design: .monospaced))
                    }
                }
            }
            Track(fraction: session.progress, color: isFinished && session.failed.isEmpty ? Theme.positive : Theme.accent, height: 6)
            HStack(spacing: Theme.Space.xl) {
                Text("\(session.doneCount) of \(session.live.included) files").monospacedDigit()
                if !isFinished {
                    Text(Fmt.speed(session.bytesPerSecond))
                    Text("\(session.parallel) connections")
                }
            }
            .font(.meta)
            .foregroundStyle(.secondary)
            if let note = session.networkNote, !isFinished { NoteBanner(text: note) }
        }
    }

    private var lanes: some View {
        let active = session.live.active
        return VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack {
                Text("Coming down").font(.system(size: 13)).foregroundStyle(.secondary)
                Spacer()
                Text("Big files come down in several pieces at once")
                    .font(.system(size: 12)).foregroundStyle(.tertiary)
            }
            VStack(spacing: Theme.Space.s) {
                if active.isEmpty {
                    Text(pausedReason != nil ? "Resting while paused" : "Opening connections")
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, minHeight: 72)
                }
                ForEach(Array(active.prefix(12).enumerated()), id: \.element.id) { i, item in
                    LaneRow(
                        index: i + 1,
                        name: item.entry.relativePath,
                        kind: item.kind,
                        fraction: item.size == 0 ? 0 : Double(item.received) / Double(item.size),
                        detail: "\(Fmt.bytes(item.received)) / \(Fmt.bytes(item.size))")
                }
            }
            .padding(Theme.Space.l)
            .background(.background.secondary, in: .rect(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.hairline))
            .animation(Theme.ease, value: active.map(\.id))
        }
    }

    private var summary: some View {
        let duration = (session.finishedAt ?? Date()).timeIntervalSince(session.startedAt ?? Date())
        let verified = session.items.lazy.filter { $0.verified == true }.count
        return Card {
            HStack(alignment: .top, spacing: Theme.Space.xl) {
                Stat(label: "Files", value: "\(session.doneCount)")
                Stat(label: "Took", value: Fmt.duration(duration))
                Stat(label: "Average speed", value: session.activeSeconds > 0 ? Fmt.speed(Double(session.downloadedBytes) / session.activeSeconds) : "–")
                Stat(label: "Checksums matched", value: "\(verified)", note: "of \(session.doneCount) downloaded")
            }
        }
    }

    private var failures: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack {
                Text("\(session.failed.count) files didn't download").font(.system(size: 15, weight: .medium))
                Spacer()
                Button("Retry these") { session.retryFailed() }.buttonStyle(.glass)
                    .disabled(session.phase == .downloading)
            }
            VStack(spacing: 0) {
                ForEach(session.failed.prefix(50)) { item in
                    HStack(spacing: Theme.Space.s) {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(Theme.negative).frame(width: 16)
                        Text(item.entry.relativePath).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if case .failed(let why) = item.status {
                            Text(why).foregroundStyle(.secondary).lineLimit(1).help(why)
                        }
                    }
                    .font(.system(size: 13))
                    .frame(height: 28)
                }
            }
        }
    }

    private var recent: some View {
        let done = session.live.recent
        return Group {
            if !done.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    Text(isFinished ? "Last files" : "Just landed").font(.system(size: 13)).foregroundStyle(.secondary)
                    ForEach(done) { item in
                        HStack(spacing: Theme.Space.s) {
                            Image(systemName: item.kind.symbol).foregroundStyle(.secondary).frame(width: 16)
                            Text(item.entry.relativePath).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            ChecksumTag(verified: item.verified)
                            Text(Fmt.bytes(item.size)).font(.meta).foregroundStyle(.tertiary)
                                .frame(width: 72, alignment: .trailing)
                        }
                        .font(.system(size: 13))
                        .frame(height: 28)
                    }
                }
            }
        }
    }

    private var transport: some View {
        GlassEffectContainer(spacing: Theme.Space.s) {
            HStack(spacing: Theme.Space.s) {
                if isFinished {
                    Button { showInFinder() } label: {
                        Label("Show in Finder", systemImage: "folder").padding(.horizontal, Theme.Space.xs)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Theme.accent)
                    Button { model.selection = .download } label: { Label("New download", systemImage: "plus") }
                        .buttonStyle(.glass)
                } else {
                    if session.phase == .downloading {
                        Button { session.pause() } label: { Label("Pause", systemImage: "pause.fill").padding(.horizontal, Theme.Space.xs) }
                            .buttonStyle(.glassProminent)
                            .tint(Theme.accent)
                    } else {
                        Button { session.resume() } label: { Label("Resume", systemImage: "play.fill").padding(.horizontal, Theme.Space.xs) }
                            .buttonStyle(.glassProminent)
                            .tint(Theme.accent)
                    }
                    Button { showInFinder() } label: { Label("Show in Finder", systemImage: "folder") }
                        .buttonStyle(.glass)
                    Button(role: .destructive) { model.remove(session) } label: { Label("Stop", systemImage: "stop.fill") }
                        .buttonStyle(.glass)
                }
            }
            .controlSize(.large)
        }
    }

    private func showInFinder() {
        guard let folder = session.targetFolder else { return }
        if FileManager.default.fileExists(atPath: folder.path) {
            NSWorkspace.shared.activateFileViewerSelecting([folder])
        } else if let parent = session.destination {
            NSWorkspace.shared.open(parent)
        }
    }
}
