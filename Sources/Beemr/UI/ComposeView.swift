import SwiftUI
import UniformTypeIdentifiers

/// Step 1: pick what to upload and where it goes.
struct ComposeView: View {
    @Environment(AppModel.self) private var model
    @Bindable var session: UploadSession
    @ViewState private var dropTargeted = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.xxl) {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    Text("Beam a folder to Drive").font(.system(size: 28, weight: .medium))
                    Text("Drop in a card dump or a whole shoot. Beemr checks what's already in Drive, then sends the rest several files at a time.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: 560, alignment: .leading)
                }

                if case .failed(let message) = session.phase {
                    HStack(spacing: Theme.Space.s) {
                        Image(systemName: "exclamationmark.triangle")
                        Text(message)
                    }
                    .font(.callout)
                    .foregroundStyle(Theme.negative)
                }

                HStack(alignment: .top, spacing: Theme.Space.l) {
                    sourceCard.tourTarget(.fromCard)
                    destinationCard.tourTarget(.toCard)
                }
                .fixedSize(horizontal: false, vertical: true)

                optionsCard

                HStack(spacing: Theme.Space.m) {
                    Button {
                        model.check()
                    } label: {
                        Text(model.queueIsBusy ? "Check and queue it" : "Check and continue")
                            .padding(.horizontal, Theme.Space.s)
                            .frame(height: 32)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Theme.accent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.readyToCheck)
                    .tourTarget(.checkButton)

                    if !model.readyToCheck {
                        Text(model.source == nil ? "Choose a folder to upload" : "Choose where it goes in Drive")
                            .font(.callout)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(Theme.Space.xxl)
            .frame(maxWidth: 1040, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: From

    private var sourceCard: some View {
        Card(stretch: true) {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                Text("From").font(.system(size: 13)).foregroundStyle(.secondary)
                if let source = model.source {
                    PlacePanel(symbol: source.path.hasPrefix("/Volumes/") ? "externaldrive" : "folder",
                               title: source.lastPathComponent,
                               path: source.deletingLastPathComponent().path(percentEncoded: false),
                               changeTitle: "Change") { model.chooseSource() }
                    if let summary = model.sourceSummary {
                        KindBar(segments: segments(summary))
                        Text("\(summary.files.count) files · \(Fmt.bytes(summary.totalBytes))")
                            .font(.system(size: 13))
                            .monospacedDigit()
                    } else {
                        HStack(spacing: Theme.Space.s) {
                            ProgressView().controlSize(.small)
                            Text("Counting files").foregroundStyle(.secondary)
                        }
                    }
                } else {
                    dropZone
                }
            }
        }
    }

    private var dropZone: some View {
        Button { model.chooseSource() } label: {
            VStack(spacing: Theme.Space.s) {
                Image(systemName: "externaldrive")
                    .font(.system(size: 22))
                    .foregroundStyle(.secondary)
                Text(dropTargeted ? "Let go. Beemr's got it" : "Drop a folder here or click to choose")
                    .foregroundStyle(dropTargeted ? Theme.accent : .secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 136)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                    .foregroundStyle(dropTargeted ? Theme.accent : Color.primary.opacity(0.16))
            )
            .background(dropTargeted ? Theme.accent.opacity(0.06) : .clear, in: .rect(cornerRadius: 12))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            model.setSource(url)
            return true
        } isTargeted: { dropTargeted = $0 }
        .animation(Theme.quick, value: dropTargeted)
    }

    private func segments(_ s: LocalScanner.Result) -> [(FileKind, Int64, Int)] {
        FileKind.allCases.compactMap { kind in
            let files = s.files.filter { $0.kind == kind }
            return files.isEmpty ? nil : (kind, files.reduce(0) { $0 + $1.size }, files.count)
        }
    }

    // MARK: To

    private var destinationCard: some View {
        Card(stretch: true) {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                Text("To").font(.system(size: 13)).foregroundStyle(.secondary)
                if let dest = model.destination {
                    PlacePanel(symbol: dest.isDropbox ? "shippingbox" : dest.root.isShared ? "person.2" : "folder",
                               title: dest.path.last ?? "My Drive",
                               path: dest.displayPath,
                               footnote: landsIn(dest),
                               changeTitle: "Change") {
                        if dest.isDropbox { model.showingDropbox = true } else { model.showingPicker = true }
                    }
                } else {
                    Button { model.showingPicker = true } label: {
                        VStack(spacing: Theme.Space.s) {
                            Image(systemName: "folder.badge.plus")
                                .font(.system(size: 22))
                                .foregroundStyle(.secondary)
                            Text("Choose a Google Drive folder").foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 136)
                        .background(
                            RoundedRectangle(cornerRadius: 12)
                                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                                .foregroundStyle(Color.primary.opacity(0.16))
                        )
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                // Kept small on purpose: Dropbox is only for the odd client folder.
                Button(model.destination?.isDropbox == true ? "Use Google Drive instead" : "Sending to a client's Dropbox link?") {
                    if model.destination?.isDropbox == true { model.destination = nil; model.showingPicker = true }
                    else { model.showingDropbox = true }
                }
                .buttonStyle(.link)
                .font(.system(size: 12))
            }
        }
    }

    /// "Lands in Photos / Day 1", or the account it goes to.
    private func landsIn(_ dest: Destination) -> String? {
        if dest.isDropbox, !session.wrapInFolder {
            return model.dropboxAuth.account.map { "In \($0.email)'s Dropbox" }
        }
        if session.wrapInFolder, let source = model.source {
            return "Lands in \(dest.path.last ?? "My Drive") / \(source.lastPathComponent)"
        }
        return model.auth.account.map { "In \($0.email)'s Drive" }
    }

    // MARK: Options

    private var optionsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                Toggle(isOn: $session.wrapInFolder) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Keep it in its own folder")
                        Text("Creates a folder with the same name in Drive. Uploading the same folder again picks up where it left off.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                Divider().opacity(0.5)
                Toggle(isOn: Binding(
                    get: { session.options.skipCameraProxies },
                    set: { session.options.skipCameraProxies = $0; model.rescanSource() })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Leave out camera proxy files")
                        Text("Skips proxies, thumbnails and XML sidecars: GoPro and DJI .LRV and .THM, Sony XML and SUB proxies, Canon XML and proxy folders.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .toggleStyle(.switch)
            .tint(Theme.accent)
        }
    }
}
