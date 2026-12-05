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
                switch session.phase {
                case .scanning, .failed, .ready:
                    // Setting up: the same three steps as the Cards screen.
                    VStack(alignment: .leading, spacing: Theme.Space.xl) {
                        CardsTop()
                        step1
                        step2
                        step3
                        step4
                    }
                default:
                    header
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
        .onAppear {
            if !session.excluded.isEmpty, mode == .everything { mode = .folders }
        }
    }

    // MARK: Step 1, the card

    private var step1: some View {
        StepCard(number: 1, title: "Pick the card", state: session.phase == .ready ? .done : .active) {
            HStack(spacing: Theme.Space.m) {
                Image(systemName: OffloadSession.isCameraCard(session.card) ? "sdcard.fill" : "folder.fill")
                    .font(.system(size: 20)).foregroundStyle(.secondary).frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.cardName).font(.system(size: 15, weight: .semibold))
                    switch session.phase {
                    case .scanning:
                        HStack(spacing: Theme.Space.s) {
                            ProgressView().controlSize(.mini)
                            Text("Reading the card…").font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                    case .failed(let message):
                        Text(message).font(.system(size: 12)).foregroundStyle(Theme.negative)
                    default:
                        Text("\(session.files.count.formatted()) files · \(Fmt.bytes(session.files.reduce(0) { $0 + $1.size }))")
                            .font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                Spacer()
                Button("Change card") {
                    model.remove(session)
                    model.selection = .cards
                }
                .buttonStyle(.link)
                .font(.system(size: 12))
                .disabled(session.phase == .copying)
            }
            if session.phase == .ready {
                leftOutLine
                if let prev = session.previousCopy { alreadyCopied(prev) }
            }
        }
    }

    @ViewBuilder private var leftOutLine: some View {
        if !session.leftOutFiles.isEmpty || session.leftOutOnCard > 0 {
            HStack(spacing: Theme.Space.l) {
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
                if session.leftOutOnCard > 0 {
                    Label("\(session.leftOutOnCard.formatted()) system file\(session.leftOutOnCard == 1 ? "" : "s") skipped", systemImage: "eye.slash")
                        .help("System files like .Spotlight and .Trashes")
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
    }

    // MARK: Step 2, where it goes

    /// The folder for each kind on this card, if it's chosen, there, and big enough.
    private var destinationsOK: Bool {
        let pick = session.selected.isEmpty ? session.files : session.selected
        var folders: [URL?] = []
        if pick.contains(where: { $0.kind != .photo }) { folders.append(settings.videosFolder) }
        if pick.contains(where: { $0.kind == .photo }) { folders.append(settings.photosFolder) }
        for f in folders {
            guard let f else { return false }
            if let n = session.spaceNeed(for: f) {
                if n.free == nil || !n.fits { return false }
            } else if DiskSpace.free(at: f) == nil {
                return false
            }
        }
        return true
    }

    private var step2: some View {
        let pick = session.selected.isEmpty ? session.files : session.selected
        return StepCard(number: 2, title: "Choose where it goes",
                        state: session.phase != .ready ? .locked : (destinationsOK ? .done : .active)) {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                if pick.contains(where: { $0.kind != .photo }) {
                    destinationRow("Videos go to", folder: settings.videosFolder) { settings.videosFolder = $0 }
                }
                if pick.contains(where: { $0.kind == .photo }) {
                    destinationRow("Photos go to", folder: settings.photosFolder) { settings.photosFolder = $0 }
                }
                Text("Clips and photos go straight into these folders. A file with the same name is never overwritten: the card's copy is saved beside it.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Step 3, check the settings

    private var step3State: StepState {
        guard session.phase == .ready, destinationsOK else { return .locked }
        return session.settingsConfirmed ? .done : .active
    }

    /// A problem with the settings in step 3 (the backup drive, or nothing picked).
    private var settingsProblem: String? {
        guard let b = session.blocker, destinationsOK else { return nil }
        if b.hasPrefix("Choose where") { return nil }
        return b
    }

    private var step3: some View {
        let confirmed = session.settingsConfirmed
        return StepCard(number: 3, title: "Check the settings", state: step3State) {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                Text(confirmed ? "Confirmed for this card." : "Check these for every card, so nothing is missed.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                settingsList
                    .disabled(confirmed)
                    .opacity(confirmed ? 0.75 : 1)
                if let p = settingsProblem {
                    Label(p, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 13)).foregroundStyle(Theme.negative)
                }
                if confirmed {
                    Button("Edit") { session.settingsConfirmed = false }
                        .buttonStyle(.link)
                        .font(.system(size: 12))
                } else {
                    PrimaryStepButton(title: "Looks right", symbol: "checkmark") { session.settingsConfirmed = true }
                        .disabled(settingsProblem != nil)
                }
            }
        }
    }

    private var settingsList: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            setting("Camera media only",
                    value: settings.mediaOnly
                        ? "On: copies every video, photo and audio file. Leaves out proxies, thumbnails, clip XMLs and the card's database files, and lists them."
                        : "Off: copies every file on the card.",
                    isOn: Binding(get: { settings.mediaOnly },
                                  set: { settings.mediaOnly = $0; session.settingsConfirmed = false; session.scan() }))
            Divider().opacity(0.5)
            setting("Also copy to a backup drive",
                    value: settings.backupOn
                        ? "On: a second verified copy goes to \(settings.backupFolder.map(displayPath) ?? "a folder you choose below")."
                        : "Off: one copy, in the folders from step 2.",
                    isOn: Binding(get: { settings.backupOn },
                                  set: { settings.backupOn = $0; session.settingsConfirmed = false }))
            if settings.backupOn {
                destinationRow("Backup goes to", folder: settings.backupFolder) {
                    settings.backupFolder = $0
                    session.settingsConfirmed = false
                }
                .padding(.leading, Theme.Space.l)
            }
            Divider().opacity(0.5)
            setting("Copy only part of the card",
                    value: session.isPartial
                        ? "On: \(session.selected.count.formatted()) of \(session.files.count.formatted()) files (\(Fmt.bytes(session.selectedBytes))). Don't format the card after."
                        : mode != .everything ? "On: tick the folders, days or clips below."
                        : "Off: the whole card, all \(session.files.count.formatted()) files (\(Fmt.bytes(session.files.reduce(0) { $0 + $1.size }))).",
                    isOn: Binding(get: { mode != .everything },
                                  set: { on in
                                      mode = on ? .folders : .everything
                                      if !on { session.excluded = [] }
                                      session.settingsConfirmed = false
                                  }))
            if mode != .everything { partPicker }
        }
        .toggleStyle(.switch)
        // The Mac's own accent colour: the step's button stays the only yellow thing.
        .tint(Color(nsColor: .controlAccentColor))
        .onChange(of: session.excluded) { _, _ in session.settingsConfirmed = false }
    }

    private func setting(_ title: String, value: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(value).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var partPicker: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack(spacing: Theme.Space.m) {
                Picker("", selection: $mode) {
                    Text("By folder").tag(PickMode.folders)
                    Text("By day").tag(PickMode.days)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Button("Select all") { session.excluded = [] }
                Button("Select none") { session.setIncluded(session.files.map(\.relativePath), false) }
                Spacer()
                Text("\(session.selected.count.formatted()) of \(session.files.count.formatted()) files · \(Fmt.bytes(session.selectedBytes))")
                    .font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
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
        .padding(.leading, Theme.Space.l)
    }

    // MARK: Step 4, copy

    private var step4: some View {
        StepCard(number: 4, title: "Copy",
                 state: session.phase == .ready && session.settingsConfirmed && session.blocker == nil ? .active : .locked) {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                PrimaryStepButton(title: copyTitle) { session.start() }
                Text("Each file is checked against the card. Nothing on the card is changed.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
    }

    private var copyTitle: String {
        let pick = session.selected
        func n(_ count: Int, _ one: String, _ many: String) -> String? {
            count == 0 ? nil : "\(count.formatted()) \(count == 1 ? one : many)"
        }
        let parts = [n(pick.filter { $0.kind == .photo }.count, "photo", "photos"),
                     n(pick.filter { $0.kind == .video }.count, "clip", "clips"),
                     n(pick.filter { $0.kind == .other }.count, "other file", "other files")].compactMap { $0 }
        let list = parts.count > 1 ? parts.dropLast().joined(separator: ", ") + " and " + parts.last! : parts.first ?? "0 files"
        return "Copy \(list) (\(Fmt.bytes(session.selectedBytes)))"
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
        .foregroundStyle(.secondary)
        .padding(Theme.Space.m)
        .background(Theme.fill, in: .rect(cornerRadius: 10))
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

    private func destinationRow(_ label: String, folder: URL?, set: @escaping (URL) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: Theme.Space.m) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    Text(folder.map(displayPath) ?? "Not chosen yet")
                        .font(.system(size: 14))
                        .foregroundStyle(folder == nil ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                if folder == nil {
                    Button("Choose…") { if let url = Self.pickFolder(label) { set(url) } }
                        .buttonStyle(.glass)
                } else {
                    Button("Change") { if let url = Self.pickFolder(label) { set(url) } }
                        .buttonStyle(.link)
                        .font(.system(size: 12))
                }
            }
            if let folder { spaceLine(folder) }
        }
    }

    /// Will it fit? Green if it does, red if not, right under the drive.
    private func spaceLine(_ folder: URL) -> some View {
        let name = DiskSpace.volumeName(of: folder) ?? folder.lastPathComponent
        let (text, ok): (String, Bool) = {
            if let n = session.spaceNeed(for: folder) {
                if n.free == nil { return ("\(n.drive) isn't plugged in", false) }
                return n.fits ? ("Fits: needs \(Fmt.bytes(n.need)), \(Fmt.bytes(n.free ?? 0)) free on \(n.drive)", true)
                              : ("Not enough space: needs \(Fmt.bytes(n.need)), only \(Fmt.bytes(n.free ?? 0)) free on \(n.drive)", false)
            }
            guard let free = DiskSpace.free(at: folder) else { return ("\(name) isn't plugged in", false) }
            return ("Fits: \(Fmt.bytes(free)) free on \(name)", true)
        }()
        return Label(text, systemImage: ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
            .font(.system(size: 12).monospacedDigit())
            .foregroundStyle(ok ? Theme.positive : Theme.negative)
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
                .font(.system(size: ok ? 30 : 22))
            Text(text).font(.system(size: ok ? 18 : 15, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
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

    /// The folder this card was copied into, for Verify this copy.
    private var copiedFolder: URL? {
        let kinds = Set(session.entries.map { $0.file.kind == .photo })
        if kinds == [true] { return settings.photosFolder }
        if kinds == [false] { return settings.videosFolder }
        if let v = settings.videosFolder, let p = settings.photosFolder {
            if v.standardizedFileURL == p.standardizedFileURL { return v }
            // Different folders: their common parent, if it isn't the drive itself.
            let a = v.standardizedFileURL.pathComponents, b = p.standardizedFileURL.pathComponents
            let common = zip(a, b).prefix { $0 == $1 }.map(\.0)
            if common.count > 3 { return URL(fileURLWithPath: NSString.path(withComponents: common)) }
            return v
        }
        return settings.videosFolder ?? settings.photosFolder
    }

    /// One main action, the rest quiet text buttons, so it's clear what to do next.
    private var actionsRow: some View {
        HStack(spacing: Theme.Space.l) {
            switch session.phase {
            case .copying:
                Button("Stop") { session.stop() }
                    .buttonStyle(.glass).controlSize(.large)
            case .stopped:
                PrimaryStepButton(title: "Continue copying") { session.start() }
                    .disabled(session.removed)
            default:
                if session.allVerified && session.canEject && !session.ejected && !session.removed {
                    PrimaryStepButton(title: session.ejecting ? "Ejecting…" : "Eject card", symbol: "eject") { session.eject() }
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
            if session.phase == .finished, session.allVerified, let folder = copiedFolder {
                QuietButton("Verify this copy", symbol: "checkmark.seal") {
                    model.verifier.reset()
                    model.verifyFolder = folder
                    model.cardsVerify = true
                    model.selection = .cards
                }
                .help("Check the copy again later, against the card or its hash list")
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
                .fixedSize()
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
