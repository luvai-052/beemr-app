import AppKit
import Combine
import SwiftUI

/// Copy a camera card (all of it, or part of it) to the SSD, and prove nothing was missed.
struct OffloadView: View {
    @Environment(AppModel.self) private var model
    let session: OffloadSession
    @Bindable private var settings = OffloadSettings.shared
    @ViewState private var mode: PickMode = .everything
    @ViewState private var showLeftOut = false
    @ViewState private var viewingLog: LogFile?
    @ViewState private var showAlreadyThere = false

    enum PickMode: String, CaseIterable, Identifiable {
        case everything = "Whole card"
        case folders = "By folder"
        case days = "By day"
        var id: String { rawValue }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.xxl) {
                header
                switch session.phase {
                case .scanning:
                    HStack(spacing: Theme.Space.m) {
                        ProgressView().controlSize(.small)
                        Text("Reading the card…").foregroundStyle(.secondary)
                    }
                case .failed(let message):
                    Card { Text(message).foregroundStyle(Theme.negative) }
                case .ready:
                    if let prev = session.previousCopy { alreadyCopied(prev) }
                    pickCard
                    destinations
                    startRow
                default:
                    if session.phase != .copying { verdict }
                    progressCard
                    if !session.failedEntries.isEmpty { failuresCard }
                    if session.phase != .copying, session.alreadyThereCount > 0 {
                        QuietButton("See the \(session.alreadyThereCount.formatted()) files that were already there", symbol: "list.bullet") { showAlreadyThere = true }
                            .popover(isPresented: $showAlreadyThere) {
                                LeftOutList(files: session.entries.filter { $0.status == .alreadyThere }.map(\.file),
                                            title: "Already on your drive",
                                            note: "These were already in the folder (or copied from this card before). Each one's checksum matched the card, so nothing was copied again.")
                            }
                    }
                    actionsRow
                    if let e = session.ejectError {
                        Text(e).font(.callout).foregroundStyle(Theme.negative)
                    }
                }
            }
            .padding(Theme.Space.xxl)
            .frame(maxWidth: 1040, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: Theme.Space.l) {
            Image(systemName: "sdcard.fill")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(Theme.accent)
                .frame(width: 48, height: 48)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.accent.opacity(0.14)))
            VStack(alignment: .leading, spacing: 4) {
                Text(headline).font(.system(size: 28, weight: .medium))
                Text(subline).foregroundStyle(.secondary)
            }
        }
    }

    private var headline: String {
        switch session.phase {
        case .copying: "Copying \(session.cardName)"
        case .finished: session.safeToFormat ? "\(session.cardName) is safe to format" : session.allVerified ? "Copy successful, card not fully copied" : "Some files were NOT copied"
        case .stopped: "Copy stopped"
        default: "Copy \(session.cardName) to your SSD"
        }
    }

    private var subline: String {
        switch session.phase {
        case .finished where session.allVerified:
            session.ejected || session.removed ? "Every file was checked against the card. The card has been ejected."
                                                : "Every file was checked against the card. Nothing on the card was changed."
        case .finished: "Keep the card as it is. Retry the failed files below."
        case .stopped: "Verified files are kept. Continue and it copies only what's left."
        case .copying: "Each file is read back from the SSD and checked against the card."
        default: "Nothing on the card is ever changed or deleted."
        }
    }

    private func alreadyCopied(_ m: CardHistory.Match) -> some View {
        let when = m.date.formatted(date: .abbreviated, time: .shortened)
        let text = m.all
            ? "You already copied this card on \(when), and all \(m.total.formatted()) files were verified. Copying again checks those copies against the card by checksum instead of copying them twice."
            : "\(m.covered.formatted()) of \(m.total.formatted()) files on this card were already copied and verified on \(when). Copy checks those again against the card and copies the rest."
        return HStack(alignment: .top, spacing: Theme.Space.m) {
            Image(systemName: "clock.arrow.circlepath").font(.system(size: 16))
            Text(text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(Theme.accent)
        .padding(Theme.Space.l)
        .background(Theme.accent.opacity(0.1), in: .rect(cornerRadius: 12))
    }

    // MARK: What to copy

    private var pickCard: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                HStack {
                    Text("What to copy").font(.system(size: 13)).foregroundStyle(.secondary)
                    Spacer()
                    Picker("", selection: $mode) {
                        ForEach(PickMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .onChange(of: mode) { _, new in
                        if new == .everything { session.excluded = [] }
                    }
                }

                summary

                if mode != .everything {
                    HStack(spacing: Theme.Space.m) {
                        Button("Select all") { session.excluded = [] }
                        Button("Select none") { session.setIncluded(session.files.map(\.relativePath), false) }
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 12))

                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(groups) { g in
                            GroupRow(group: g, session: session)
                            if g.id != groups.last?.id { Divider().opacity(0.4) }
                        }
                    }
                    .padding(.horizontal, Theme.Space.m)
                    .background(Theme.fill, in: .rect(cornerRadius: 10))
                }
            }
        }
    }

    private var summary: some View {
        let all = session.files
        let pick = session.selected
        let videos = pick.filter { $0.kind != .photo }
        let photos = pick.filter { $0.kind == .photo }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                Text(pick.count.formatted()).font(.figure)
                Text("of \(all.count.formatted()) files · \(Fmt.bytes(session.selectedBytes))")
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: Theme.Space.l) {
                Label("\(videos.count.formatted()) videos and other files", systemImage: FileKind.video.symbol)
                Label("\(photos.count.formatted()) photos", systemImage: FileKind.photo.symbol)
                if session.leftOutOnCard > 0 {
                    Label("\(session.leftOutOnCard.formatted()) left out by settings", systemImage: "eye.slash")
                        .help("System files like .Spotlight and .Trashes")
                }
                if !session.leftOutFiles.isEmpty {
                    Button { showLeftOut = true } label: {
                        Label("\(session.leftOutFiles.count.formatted()) files left out (proxies, XML, database\(session.hiddenPaths.isEmpty ? "" : ", hidden"))", systemImage: "list.bullet")
                    }
                    .buttonStyle(.plain)
                    .help("Not footage: files the camera uses to index the card. Click to see them.")
                    .popover(isPresented: $showLeftOut) {
                        LeftOutList(files: session.leftOutFiles, hidden: session.hiddenPaths,
                                    note: session.hiddenPaths.isEmpty
                                        ? "Proxies, thumbnails, clip XMLs and card database files. None of them are your full-quality footage."
                                        : "Proxies, thumbnails, clip XMLs, card database files and files hidden on the card. Check the hidden ones: cameras don't normally hide footage.")
                    }
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
    }

    private var groups: [FileGroup] {
        switch mode {
        case .everything: return []
        case .folders:
            let byDir = Dictionary(grouping: session.files, by: \.relativeDir)
            return byDir.keys.sorted().map { dir in
                FileGroup(id: "dir:" + dir, title: dir.isEmpty ? "Top of the card" : dir,
                          files: byDir[dir]!.sorted { $0.relativePath < $1.relativePath })
            }
        case .days:
            let cal = Calendar.current
            let byDay = Dictionary(grouping: session.files) { cal.startOfDay(for: $0.modified) }
            let f = DateFormatter()
            f.dateFormat = "EEEE d MMMM"
            return byDay.keys.sorted().map { day in
                FileGroup(id: "day:\(day.timeIntervalSince1970)", title: f.string(from: day),
                          files: byDay[day]!.sorted { $0.modified < $1.modified })
            }
        }
    }

    // MARK: Where it goes

    private var destinations: some View {
        let pick = session.selected
        return Card {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                if pick.contains(where: { $0.kind != .photo }) {
                    destinationRow("Videos go to", folder: settings.videosFolder) { settings.videosFolder = $0 }
                    Divider().opacity(0.5)
                }
                if pick.contains(where: { $0.kind == .photo }) {
                    destinationRow("Photos go to", folder: settings.photosFolder) { settings.photosFolder = $0 }
                    Divider().opacity(0.5)
                }
                Toggle(isOn: $settings.backupOn) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Also copy to a backup drive")
                        Text("A second verified copy of everything, on another drive.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                if settings.backupOn {
                    destinationRow("Backup goes to", folder: settings.backupFolder) { settings.backupFolder = $0 }
                }
                Divider().opacity(0.5)
                Toggle(isOn: Binding(
                    get: { settings.mediaOnly },
                    set: { settings.mediaOnly = $0; session.scan() })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Camera media only")
                        Text("Copies every video, photo and audio file. Leaves out proxies, thumbnails, clip XMLs and the card's database files, and lists them. Off copies the whole card.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                .disabled(session.phase == .copying)
                if !session.spaceNeeds.isEmpty {
                    Divider().opacity(0.5)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Space").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                        ForEach(session.spaceNeeds) { n in
                            Label {
                                Text(n.free == nil ? "\(n.drive): not plugged in"
                                     : "\(n.drive): needs \(Fmt.bytes(n.need)), \(Fmt.bytes(n.free ?? 0)) free")
                                    .monospacedDigit()
                            } icon: {
                                Image(systemName: n.fits ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                    .foregroundStyle(n.fits ? Theme.positive : Theme.negative)
                            }
                            .font(.system(size: 13))
                        }
                    }
                }
                Text("Clips and photos go straight into these folders. A file with the same name is never overwritten: the card's copy is saved beside it.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .toggleStyle(.switch)
            .tint(Theme.accent)
        }
    }

    private func destinationRow(_ label: String, folder: URL?, set: @escaping (URL) -> Void) -> some View {
        HStack(spacing: Theme.Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                Text(folder.map(displayPath) ?? "Not chosen yet")
                    .font(.system(size: 13))
                    .foregroundStyle(folder == nil ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Button(folder == nil ? "Choose…" : "Change…") {
                if let url = Self.pickFolder(label) { set(url) }
            }
            .buttonStyle(.glass)
        }
    }

    private func displayPath(_ url: URL) -> String {
        let parts = url.pathComponents
        if parts.count > 2, parts[1] == "Volumes" { return parts.dropFirst(2).joined(separator: " › ") }
        return url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    static func pickFolder(_ title: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = title
        panel.prompt = "Use This Folder"
        return panel.runModal() == .OK ? panel.url : nil
    }

    private var startRow: some View {
        HStack(spacing: Theme.Space.m) {
            Button { session.start() } label: {
                Text(session.isPartial ? "Copy \(session.selected.count.formatted()) selected files"
                                       : "Copy all \(session.selected.count.formatted()) files")
                    .padding(.horizontal, Theme.Space.s)
                    .frame(height: 32)
            }
            .buttonStyle(.glassProminent)
            .tint(Theme.accent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(session.blocker != nil)

            Button("Not now") { model.remove(session) }
                .buttonStyle(.glass)
                .controlSize(.large)

            if let blocker = session.blocker {
                Text(blocker).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: During and after

    /// The answer to "is it safe?", in one line, after a copy.
    private var verdict: some View {
        let ok = session.allVerified
        let failed = session.failedEntries.count
        let waiting = session.pendingCount
        let total = session.entries.count
        let backup = session.usedBackup ? ", on the SSD and the backup drive" : ""
        let proxies = session.leftOutFiles.isEmpty ? "" : " Proxies, XMLs and card database files were left out."
        let there = session.alreadyThereCount
        let split = there == 0 ? "All \(total.formatted()) files copied and verified"
            : there == total ? "All \(total.formatted()) files were already on your drive (checksums match the card), nothing new copied"
            : "\((total - there).formatted()) copied and verified, \(there.formatted()) already on your drive (checksums match the card)"
        let text: String = if ok && session.safeToFormat {
            "Safe to format. \(split)\(backup).\(proxies)"
        } else if ok {
            "Copy successful. \(split)\(backup). Only part of the card was copied, so don't format it yet."
        } else if failed > 0 {
            "\(failed.formatted()) of \(total.formatted()) files NOT copied. Don't format this card."
        } else {
            "\(waiting.formatted()) of \(total.formatted()) files not copied yet. Don't format this card."
        }
        return HStack(spacing: Theme.Space.m) {
            Image(systemName: session.safeToFormat ? "checkmark.seal.fill" : ok ? "checkmark.circle.fill" : "exclamationmark.octagon.fill")
                .font(.system(size: 22))
            Text(text).font(.system(size: 15, weight: .semibold))
            Spacer(minLength: 0)
        }
        .foregroundStyle(ok ? Theme.positive : Theme.negative)
        .padding(Theme.Space.l)
        .background((ok ? Theme.positive : Theme.negative).opacity(0.12), in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder((ok ? Theme.positive : Theme.negative).opacity(0.35)))
    }

    private var progressCard: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(Int(session.progress * 100))%").font(.figure)
                    Text("\(Fmt.bytes(session.copiedBytes)) of \(Fmt.bytes(session.manifestBytes))")
                        .foregroundStyle(.secondary)
                    Spacer()
                    if session.phase == .copying, session.bytesPerSecond > 0 {
                        Text("\(Fmt.bytes(Int64(session.bytesPerSecond)))/s")
                            .font(.system(size: 13).monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(timeLeft(session.eta))
                            .font(.meta)
                            .foregroundStyle(.secondary)
                            .help("Time left")
                    }
                }
                Track(fraction: session.progress,
                      color: session.phase == .copying ? Theme.accent : (session.allVerified ? Theme.positive : Theme.negative),
                      height: 6)
                // The reconciliation: these always add up to the manifest total.
                HStack(spacing: 0) {
                    tally("Copied and verified", session.verifiedCount - session.alreadyThereCount, Theme.positive)
                    tally("Already there", session.alreadyThereCount, Theme.accent)
                    tally("Failed", session.failedEntries.count, Theme.negative)
                    tally(session.phase == .copying ? "To go" : "Not copied", session.pendingCount, .secondary)
                    tally("On the list", session.entries.count, .primary)
                }
                .fixedSize(horizontal: false, vertical: true)
                if session.phase == .copying, !session.current.isEmpty {
                    Text(session.current.joined(separator: "  ·  "))
                        .font(.meta)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
        }
    }

    private func tally(_ label: String, _ n: Int, _ color: some ShapeStyle) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(n.formatted())
                .font(.system(size: 17, weight: .semibold).monospacedDigit())
                .foregroundStyle(n == 0 && label != "On the list" ? AnyShapeStyle(.tertiary) : AnyShapeStyle(color))
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var failuresCard: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                HStack {
                    Text("\(session.failedEntries.count.formatted()) not copied")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.negative)
                    Spacer()
                    if session.phase != .copying {
                        Button("Retry failed files") { session.start(retryFailed: true) }
                            .buttonStyle(.glassProminent).tint(Theme.accent)
                    }
                }
                ForEach(session.failedEntries.prefix(200)) { e in
                    HStack(alignment: .firstTextBaseline) {
                        Text(e.file.relativePath).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if case .failed(let reason) = e.status {
                            Text(reason).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.trailing)
                        }
                    }
                    .font(.system(size: 12))
                }
                if session.failedEntries.count > 200 {
                    Text("And \(session.failedEntries.count - 200) more. The report lists every one.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// One main action, the rest quiet text buttons, so it's clear what to do next.
    private var actionsRow: some View {
        HStack(spacing: Theme.Space.l) {
            switch session.phase {
            case .copying:
                Button("Stop") { session.stop() }
                    .buttonStyle(.glass).controlSize(.large)
            case .stopped:
                Button("Continue copying") { session.start() }
                    .buttonStyle(.glassProminent).tint(Theme.accent).controlSize(.large)
                    .disabled(session.removed)
            default:
                if session.allVerified && session.canEject && !session.ejected && !session.removed {
                    Button { session.eject() } label: {
                        Label(session.ejecting ? "Ejecting…" : "Eject card", systemImage: "eject")
                            .padding(.horizontal, Theme.Space.s)
                            .frame(height: 32)
                    }
                    .buttonStyle(.glassProminent).tint(Theme.accent).controlSize(.large)
                    .disabled(session.ejecting)
                } else if session.ejected {
                    Label("Card ejected", systemImage: "checkmark.circle")
                        .foregroundStyle(Theme.positive).font(.system(size: 14, weight: .medium))
                }
                if !session.removed && !session.ejected {
                    QuietButton("Copy more from this card", symbol: "plus") { session.pickMore() }
                }
                if !session.allVerified && session.canEject && !session.ejected && !session.removed {
                    QuietButton("Eject anyway", symbol: "eject") { session.eject() }
                        .help("Ejecting is safe, but don't format the card until every file is copied.")
                }
            }
            if session.verifiedCount > 0 {
                QuietButton("Show in Finder", symbol: "folder") { session.showInFinder() }
            }
            if let log = session.log {
                QuietButton("View log", symbol: "doc.text") { viewingLog = LogFile(url: log.url) }
            }
        }
        .sheet(item: $viewingLog) { LogViewer(file: $0) }
    }
}

/// A plain text button for secondary actions.
struct QuietButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    init(_ title: String, symbol: String, action: @escaping () -> Void) {
        self.title = title; self.symbol = symbol; self.action = action
    }
    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.system(size: 13))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
    }
}

/// The files "Camera media only" left on the card, so nothing is hidden.
private struct LeftOutList: View {
    let files: [LocalFile]
    var hidden: Set<String> = []
    var title = "Left on the card"
    var note = "Proxies, thumbnails, clip XMLs and card database files. None of them are your full-quality footage."

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text(title).font(.headline)
            Text(note)
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(files) { f in
                        HStack {
                            Text(f.relativePath).lineLimit(1).truncationMode(.middle)
                            if hidden.contains(f.relativePath) {
                                Text("hidden").font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(Fmt.bytes(f.size)).foregroundStyle(.secondary).monospacedDigit()
                        }
                        .font(.system(size: 12))
                    }
                }
            }
            .frame(maxHeight: 280)
        }
        .padding(Theme.Space.l)
        .frame(width: 440)
    }
}

// MARK: Picking part of a card

struct FileGroup: Identifiable {
    let id: String
    let title: String
    let files: [LocalFile]
}

/// One folder or day: a tick box for all of it, and its clips underneath.
private struct GroupRow: View {
    let group: FileGroup
    let session: OffloadSession
    @ViewState private var open = false

    private var onCount: Int { group.files.filter { !session.excluded.contains($0.relativePath) }.count }

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(group.files) { f in
                    let on = !session.excluded.contains(f.relativePath)
                    HStack(spacing: Theme.Space.s) {
                        CheckBox(state: on ? .on : .off) { session.setIncluded([f.relativePath], !on) }
                        Image(systemName: f.kind.symbol).foregroundStyle(.secondary).frame(width: 16)
                        Text(f.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(Fmt.bytes(f.size)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .font(.system(size: 12))
                }
            }
            .padding(.leading, Theme.Space.l)
            .padding(.bottom, Theme.Space.s)
        } label: {
            HStack(spacing: Theme.Space.s) {
                let n = onCount
                CheckBox(state: n == 0 ? .off : (n == group.files.count ? .on : .mixed)) {
                    session.setIncluded(group.files.map(\.relativePath), n != group.files.count)
                }
                Text(group.title).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text("\(n == group.files.count ? "" : "\(n) of ")\(group.files.count) files · \(Fmt.bytes(group.files.reduce(0) { $0 + $1.size }))")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .font(.system(size: 13))
            .padding(.vertical, 6)
        }
    }
}

private struct CheckBox: View {
    enum Mark { case on, off, mixed }
    let state: Mark
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Image(systemName: state == .on ? "checkmark.square.fill" : state == .mixed ? "minus.square.fill" : "square")
                .font(.system(size: 14))
                .foregroundStyle(state == .off ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.accent))
        }
        .buttonStyle(.plain)
    }
}

// MARK: Cards home

/// The Card button: cards plugged in right now, and what Beemr does to keep them safe.
struct CardsHomeView: View {
    @Environment(AppModel.self) private var model
    @ViewState private var volumes: [URL] = []
    @ViewState private var verify = HashListVerify()
    @ViewState private var viewingLog: LogFile?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.xxl) {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    Text("Copy a card to your SSD").font(.system(size: 28, weight: .medium))
                    Text("All of it, or just some folders, days or clips. Every file is checked, and nothing on the card is ever deleted.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: 560, alignment: .leading)
                }

                Card {
                    VStack(alignment: .leading, spacing: Theme.Space.m) {
                        Text("Plugged in").font(.system(size: 13)).foregroundStyle(.secondary)
                        if volumes.isEmpty {
                            Text("No card found. Plug one in, or choose a folder.")
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
                        }
                        ForEach(volumes, id: \.self) { v in
                            HStack(spacing: Theme.Space.m) {
                                Image(systemName: OffloadSession.isCameraCard(v) ? "sdcard.fill" : "externaldrive")
                                    .foregroundStyle(Theme.accent)
                                    .frame(width: 22)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(name(v)).font(.system(size: 14, weight: .medium))
                                    Text(detail(v)).font(.system(size: 12)).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Copy…") { model.openOffload(v, activate: false) }
                                    .buttonStyle(.glassProminent).tint(Theme.accent)
                            }
                            .padding(Theme.Space.m)
                            .background(Theme.fill, in: .rect(cornerRadius: 10))
                        }
                        Button("Choose a card or folder…") {
                            if let url = OffloadView.pickFolder("Choose the card or folder to copy") { model.openOffload(url, activate: false) }
                        }
                        .buttonStyle(.glass)
                    }
                }

                verifyCard

                CopyHistoryCard()

                Card {
                    VStack(alignment: .leading, spacing: Theme.Space.l) {
                        Text("How Beemr makes sure nothing is missed").font(.system(size: 13)).foregroundStyle(.secondary)
                        safeguard("list.bullet.rectangle", "A list before it starts",
                                  "Every file you picked goes on a list first. At the end, each one is marked verified or failed, and the numbers must add up.")
                        safeguard("checkmark.seal", "Checked, not just copied",
                                  "Each file is read back from the SSD and its checksum compared with the card. Only a match counts.")
                        safeguard("exclamationmark.octagon", "Failures are loud",
                                  "A red banner, a sound and a notification. Retry copies only the failed files.")
                        safeguard("doc.text", "A log for every copy",
                                  "In Copy history below: every file, its checksum and where it went, kept 15 days.")
                        safeguard("number", "A hash list you can check later",
                                  "Each copy gets a Media Hash List (.mhl). Verify a copy re-checks every file against it, weeks later, without the card.")
                        safeguard("lock.shield", "The card is never touched",
                                  "Nothing on the card is changed or deleted, and nothing on the SSD is overwritten.")
                    }
                }
            }
            .padding(Theme.Space.xxl)
            .frame(maxWidth: 1040, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .onAppear(perform: refresh)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in refresh() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in refresh() }
    }

    /// Re-check an earlier copy against its hash list, without the card.
    private var verifyCard: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Verify a copy").font(.system(size: 14, weight: .medium))
                        Text("Check an earlier card copy is still perfect, for example before you format or archive.")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if verify.isRunning {
                        Button("Stop") { verify.stop() }.buttonStyle(.glass)
                    } else {
                        Button("Choose folder…") {
                            if let url = OffloadView.pickFolder("Choose the folder a card was copied into") { verify.start(url) }
                        }
                        .buttonStyle(.glass)
                    }
                }
                switch verify.phase {
                case .idle:
                    EmptyView()
                case .running:
                    ProgressView(value: verify.bytesTotal > 0 ? Double(verify.bytesDone) / Double(verify.bytesTotal) : 0)
                    Text("Checked \(verify.checked.formatted()) of \(verify.total.formatted()) files")
                        .font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                case .failed(let why):
                    Text(why).font(.callout).foregroundStyle(Theme.negative)
                case .done:
                    Label(verify.problems.isEmpty
                          ? "All \(verify.total.formatted()) files match their checksums."
                          : "\(verify.problems.count.formatted()) of \(verify.total.formatted()) files have problems.",
                          systemImage: verify.problems.isEmpty ? "checkmark.seal.fill" : "xmark.octagon.fill")
                        .foregroundStyle(verify.problems.isEmpty ? Theme.positive : Theme.negative)
                        .font(.system(size: 13, weight: .medium))
                    ForEach(verify.problems.prefix(8)) { p in
                        Text("\(p.why): \(p.path)").font(.system(size: 12)).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    if let url = verify.logURL {
                        QuietButton("View log", symbol: "doc.text") { viewingLog = LogFile(url: url) }
                    }
                }
            }
        }
    }

    private func safeguard(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: Theme.Space.m) {
            Image(systemName: symbol)
                .foregroundStyle(Theme.accent)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func refresh() {
        let keys: [URLResourceKey] = [.volumeIsRemovableKey, .volumeIsEjectableKey, .volumeLocalizedNameKey]
        let all = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        volumes = all.filter { v in
            guard v.path.hasPrefix("/Volumes/") else { return false }
            let r = try? v.resourceValues(forKeys: Set(keys))
            return OffloadSession.isCameraCard(v) || r?.volumeIsRemovable == true
        }
        .sorted { OffloadSession.isCameraCard($0) && !OffloadSession.isCameraCard($1) }
    }

    private func name(_ v: URL) -> String {
        (try? v.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName) ?? v.lastPathComponent
    }

    private func detail(_ v: URL) -> String {
        let r = try? v.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey])
        let used = Int64((r?.volumeTotalCapacity ?? 0) - (r?.volumeAvailableCapacity ?? 0))
        return (OffloadSession.isCameraCard(v) ? "Camera card" : "Removable drive") + " · \(Fmt.bytes(used)) used"
    }
}
