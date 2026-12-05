import AppKit
import Combine
import SwiftUI

// MARK: Shared pieces of the Cards screens

/// The two things the Cards screen does. Copy is the default; the picked one is lit.
struct CardsModeTiles: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: Theme.Space.l) {
            tile("sdcard", "Copy a card", "Card to your SSD, checked file by file", on: !model.cardsVerify) {
                model.cardsVerify = false
                if model.selection != .cards, case .offload = model.selection {} else { model.selection = .cards }
            }
            tile("checkmark.seal", "Verify a copy", "Check a copy is still perfect", on: model.cardsVerify) {
                model.cardsVerify = true
                model.selection = .cards
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .tourTarget(.cardModes)
    }

    private func tile(_ symbol: String, _ title: String, _ text: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Theme.Space.l) {
                Image(systemName: symbol)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(on ? Theme.accent : .secondary)
                    .frame(width: 44, height: 44)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(on ? Theme.accent.opacity(0.16) : Theme.fill))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(on ? .primary : .secondary)
                    Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(Theme.Space.l)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16).fill(on ? Theme.accent.opacity(0.07) : Color.clear))
            .background(.background.secondary, in: .rect(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16)
                .strokeBorder(on ? Theme.accent : Theme.hairline, lineWidth: on ? 2 : 1))
            .contentShape(.rect(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// One numbered step. A step you can't reach yet is greyed out and can't be clicked.
enum StepState { case active, done, locked }

struct StepCard<Content: View>: View {
    let number: Int
    let title: String
    let state: StepState
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.l) {
            badge
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                Text(title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(state == .locked ? .secondary : .primary)
                    .frame(minHeight: 28)
                if state != .locked { content }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(Theme.Space.xl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: .rect(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.hairline))
        .opacity(state == .locked ? 0.5 : 1)
        .disabled(state == .locked)
    }

    private var badge: some View {
        ZStack {
            Circle().fill(state == .done ? Theme.positive : state == .active ? Color.primary : Theme.fill)
            if state == .done {
                Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
            } else {
                Text("\(number)").font(.system(size: 14, weight: .bold).monospacedDigit())
                    .foregroundStyle(state == .active ? AnyShapeStyle(.background) : AnyShapeStyle(.secondary))
            }
        }
        .frame(width: 28, height: 28)
    }
}

/// The two quiet links under the tiles: History and how files are kept safe.
struct CardsLinks: View {
    @ViewState private var showHistory = false
    @ViewState private var showSafe = false

    var body: some View {
        HStack(spacing: Theme.Space.xl) {
            QuietButton("History", symbol: "clock") { showHistory = true }
                .sheet(isPresented: $showHistory) { HistorySheet() }
            QuietButton("How Beemr keeps your files safe", symbol: "lock.shield") { showSafe = true }
                .popover(isPresented: $showSafe, arrowEdge: .bottom) { Safeguards().padding(Theme.Space.xl).frame(width: 440) }
            Spacer()
        }
    }
}

/// Every card copy and verify from the last 15 days, in a sheet.
private struct HistorySheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            HStack {
                Text("History").font(.system(size: 22, weight: .medium))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            ScrollView { CopyHistoryCard() }
        }
        .padding(Theme.Space.xl)
        .frame(width: 680, height: 560)
    }
}

/// What Beemr does so nothing on a card is missed.
struct Safeguards: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            Text("How Beemr keeps your files safe").font(.system(size: 15, weight: .semibold))
            row("list.bullet.rectangle", "A list before it starts",
                "Every file you picked goes on a list first. At the end, each one is marked verified or failed, and the numbers must add up.")
            row("checkmark.seal", "Checked, not just copied",
                "Each file is read back from the SSD and its checksum compared with the card. Only a match counts.")
            row("exclamationmark.octagon", "Failures are loud",
                "A red banner, a sound and a notification. Retry copies only the failed files.")
            row("doc.text", "A log for every copy",
                "In History: every file, its checksum and where it went, kept 15 days.")
            row("number", "A hash list you can check later",
                "Each copy gets a Media Hash List (.mhl). Verify a copy checks every file again, against the card or the hash list.")
            row("lock.shield", "The card is never touched",
                "Nothing on the card is changed or deleted, and nothing on the SSD is overwritten.")
        }
    }

    private func row(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: Theme.Space.m) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The title, the two tiles and the links: the top of every Cards screen.
struct CardsTop: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            Text("Cards").font(.system(size: 28, weight: .medium))
            CardsModeTiles()
            CardsLinks()
        }
    }
}

/// The big primary button of a step. There is only ever one on screen, and it
/// stays yellow when the window is in the background, so it is always the one.
struct PrimaryStepButton: View {
    let title: String
    var symbol: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Space.s) {
                if let symbol { Image(systemName: symbol) }
                Text(title)
            }
        }
        .buttonStyle(PrimaryStepStyle())
        .keyboardShortcut(.defaultAction)
    }
}

private struct PrimaryStepStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(enabled ? AnyShapeStyle(Theme.onAccent) : AnyShapeStyle(.tertiary))
            .padding(.horizontal, Theme.Space.xl)
            .frame(minWidth: 280, minHeight: 44)
            .background(Capsule().fill(enabled ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.fill)))
            .overlay(Capsule().strokeBorder(.white.opacity(enabled ? 0.18 : 0.06)))
            .opacity(configuration.isPressed ? 0.85 : 1)
            .contentShape(Capsule())
    }
}

// MARK: Cards home

/// The Cards button: copy a card (step 1 is picking it), or verify a copy.
struct CardsHomeView: View {
    @Environment(AppModel.self) private var model
    @ViewState private var volumes: [URL] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.xl) {
                CardsTop()
                if model.cardsVerify {
                    VerifySteps()
                } else {
                    StepCard(number: 1, title: "Pick the card", state: .active) { pickCard }
                    StepCard(number: 2, title: "Choose where it goes", state: .locked) { EmptyView() }
                    StepCard(number: 3, title: "Check the settings", state: .locked) { EmptyView() }
                    StepCard(number: 4, title: "Copy", state: .locked) { EmptyView() }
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

    private var pickCard: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            if volumes.isEmpty {
                HStack(spacing: Theme.Space.l) {
                    Image(systemName: "sdcard")
                        .font(.system(size: 34, weight: .light))
                        .foregroundStyle(.secondary)
                        .frame(width: 60, height: 60)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Plug in a card").font(.system(size: 15, weight: .medium))
                        Text("It shows up here as soon as the Mac sees it.")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, Theme.Space.s)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 300), spacing: Theme.Space.m, alignment: .leading)],
                          alignment: .leading, spacing: Theme.Space.m) {
                    ForEach(volumes, id: \.self) { v in cardTile(v) }
                }
            }
            Button("or choose a folder…") {
                if let url = OffloadView.pickFolder("Choose the card or folder to copy") { model.openOffload(url, activate: false) }
            }
            .buttonStyle(.link)
            .font(.system(size: 12))
        }
    }

    private func cardTile(_ v: URL) -> some View {
        Button { model.openOffload(v, activate: false) } label: {
            HStack(spacing: Theme.Space.m) {
                Image(systemName: OffloadSession.isCameraCard(v) ? "sdcard.fill" : "externaldrive.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(.secondary)
                    .frame(width: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name(v)).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    Text(detail(v)).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .padding(Theme.Space.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.fill, in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline))
            .contentShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .help("Copy this card")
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

// MARK: Verify a copy

/// Verify in three steps: the copied folder, what to check it against, then check.
/// Nothing is ever copied or changed here.
private struct VerifySteps: View {
    @Environment(AppModel.self) private var model
    @ViewState private var found: Found?
    @ViewState private var againstCard = true
    @ViewState private var cardID: String?
    @ViewState private var mounted: [String: URL] = [:]
    @ViewState private var viewingLog: LogFile?

    struct Found: Equatable {
        let folder: URL
        let lists: Int
        let listFiles: Int
        let cards: [CardHistory.CardCopies]
        static func == (a: Found, b: Found) -> Bool { a.folder == b.folder && a.lists == b.lists && a.listFiles == b.listFiles && a.cards.map(\.id) == b.cards.map(\.id) }
    }

    private var verify: HashListVerify { model.verifier }
    private var card: CardHistory.CardCopies? { found?.cards.first { $0.id == cardID } ?? found?.cards.first }
    private var cardRoot: URL? { card.flatMap { mounted[$0.volume] } }
    private var useCard: Bool { againstCard && card != nil }
    private var count: Int { useCard ? (card?.files.count ?? 0) : (found?.listFiles ?? 0) }
    private var started: Bool { verify.phase != .idle && verify.folder == model.verifyFolder }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xl) {
            StepCard(number: 1, title: "Pick the copied folder", state: model.verifyFolder == nil ? .active : .done) { step1 }
            StepCard(number: 2, title: "Check against", state: found == nil ? .locked : (started ? .done : .active)) { step2 }
            StepCard(number: 3, title: "Verify", state: canVerify || started ? (verify.phase == .done && verify.problems.isEmpty ? .done : .active) : .locked) { step3 }
        }
        .task(id: model.verifyFolder) { await look() }
        .onAppear(perform: refreshMounted)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in refreshMounted() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in refreshMounted() }
        .sheet(item: $viewingLog) { LogViewer(file: $0) }
    }

    private var canVerify: Bool {
        guard found != nil, count > 0, !verify.isRunning else { return false }
        return useCard ? cardRoot != nil : true
    }

    // Step 1

    @ViewBuilder private var step1: some View {
        if let folder = model.verifyFolder {
            HStack(spacing: Theme.Space.m) {
                Image(systemName: "folder.fill").foregroundStyle(.secondary)
                Text(display(folder)).font(.system(size: 14, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Spacer()
                if !verify.isRunning {
                    Button("Change") { choose() }.buttonStyle(.link).font(.system(size: 12))
                }
            }
            if let f = found {
                Text(foundText(f)).font(.system(size: 13)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: Theme.Space.s) {
                    ProgressView().controlSize(.small)
                    Text("Looking for hash lists…").font(.system(size: 13)).foregroundStyle(.secondary)
                }
            }
        } else {
            Text("The folder on your SSD that a card was copied into.")
                .font(.system(size: 13)).foregroundStyle(.secondary)
            Button("Choose folder…") { choose() }.buttonStyle(.glass)
        }
    }

    private func foundText(_ f: Found) -> String {
        var parts: [String] = []
        if f.lists > 0 {
            parts.append("Found hash lists for \(f.lists.formatted()) card cop\(f.lists == 1 ? "y" : "ies"), \(f.listFiles.formatted()) files.")
        } else {
            parts.append("No hash list here.")
        }
        for c in f.cards {
            parts.append("Beemr copied \(c.files.count.formatted()) files from card \(c.cardName) into this folder.")
        }
        if f.lists == 0 && f.cards.isEmpty {
            parts.append("Pick the folder a card was copied into with Beemr.")
        }
        return parts.joined(separator: " ")
    }

    // Step 2

    @ViewBuilder private var step2: some View {
        if let f = found {
            option(on: useCard, enabled: !f.cards.isEmpty && !verify.isRunning,
                   title: "The card itself (most thorough)",
                   text: "Reads every file on the card and every copy, and compares them with each other and with the checksum saved when it was copied.") {
                againstCard = true
            }
            if againstCard, f.cards.count > 1 {
                Picker("Card", selection: Binding(get: { card?.id ?? "" }, set: { cardID = $0 })) {
                    ForEach(f.cards) { c in Text("\(c.cardName) (\(c.files.count.formatted()) files)").tag(c.id) }
                }
                .fixedSize()
                .padding(.leading, 30)
            }
            if useCard, let c = card {
                if cardRoot == nil {
                    Label("Plug in card \(c.cardName) to check against it, or use the saved hash list.", systemImage: "sdcard")
                        .font(.system(size: 13)).foregroundStyle(Theme.negative)
                        .padding(.leading, 30)
                } else {
                    Label("Card \(c.cardName) is plugged in.", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 13)).foregroundStyle(Theme.positive)
                        .padding(.leading, 30)
                }
            } else if f.cards.isEmpty {
                Text("Beemr has no record of copying a card into this folder, so it can't find the card to compare with.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).padding(.leading, 30)
            }
            option(on: !useCard, enabled: f.listFiles > 0 && !verify.isRunning,
                   title: "The saved hash list (no card needed)",
                   text: f.listFiles > 0 ? "Checks every file against the .mhl saved beside the copy. Good for weeks later, when the card is formatted."
                                         : "There's no hash list in this folder.") {
                againstCard = false
            }
        }
    }

    private func option(on: Bool, enabled: Bool, title: String, text: String, pick: @escaping () -> Void) -> some View {
        Button(action: pick) {
            HStack(alignment: .top, spacing: Theme.Space.m) {
                Image(systemName: on ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(on ? Color.primary : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 14, weight: on ? .semibold : .regular))
                    Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
    }

    // Step 3

    @ViewBuilder private var step3: some View {
        switch started ? verify.phase : .idle {
        case .running:
            ProgressView(value: verify.bytesTotal > 0 ? Double(verify.bytesDone) / Double(verify.bytesTotal) : 0)
                .tint(Theme.accent)
            HStack {
                Text("Checked \(verify.checked.formatted()) of \(verify.total.formatted()) files · \(Fmt.bytes(verify.bytesDone)) of \(Fmt.bytes(verify.bytesTotal)) read")
                    .font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("Stop") { verify.stop() }.buttonStyle(.glass)
            }
        case .failed(let why):
            Text(why).font(.callout).foregroundStyle(Theme.negative)
            verifyButton
        case .done:
            result
        case .idle:
            verifyButton
        }
    }

    private var verifyButton: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            PrimaryStepButton(title: "Verify \(count.formatted()) files", symbol: "checkmark.seal") { start() }
                .disabled(!canVerify)
            Text("Only reads. Nothing is copied, moved or changed, on the card or the SSD.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var result: some View {
        let ok = verify.problems.isEmpty
        HStack(spacing: Theme.Space.m) {
            Image(systemName: ok ? "checkmark.seal.fill" : "xmark.octagon.fill").font(.system(size: 26))
            Text(ok ? "All \(verify.total.formatted()) match" : "\(verify.problems.count.formatted()) of \(verify.total.formatted()) files don't match or are missing")
                .font(.system(size: 18, weight: .semibold))
            Spacer(minLength: 0)
        }
        .foregroundStyle(ok ? Theme.positive : Theme.negative)
        .padding(Theme.Space.l)
        .background((ok ? Theme.positive : Theme.negative).opacity(0.12), in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder((ok ? Theme.positive : Theme.negative).opacity(0.35)))
        if !ok {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(verify.problems.prefix(100)) { p in
                    HStack(alignment: .firstTextBaseline) {
                        Text(p.path).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(p.why).foregroundStyle(Theme.negative)
                    }
                    .font(.system(size: 12))
                }
                if verify.problems.count > 100 {
                    Text("And \(verify.problems.count - 100) more. The log lists every one.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
        }
        HStack(spacing: Theme.Space.l) {
            if let url = verify.logURL {
                QuietButton("View log", symbol: "doc.text") { viewingLog = LogFile(url: url) }
            }
            QuietButton("Verify again", symbol: "arrow.clockwise") { start() }
            QuietButton("Verify another folder", symbol: "folder") { choose() }
        }
    }

    // Actions

    private func choose() {
        guard let url = OffloadView.pickFolder("Choose the folder a card was copied into") else { return }
        verify.reset()
        found = nil
        cardID = nil
        model.verifyFolder = url
    }

    private func start() {
        guard let folder = model.verifyFolder else { return }
        if useCard, let c = card, let root = cardRoot {
            verify.startAgainstCard(folder, card: c, at: root)
        } else {
            verify.start(folder)
        }
    }

    private func look() async {
        guard let folder = model.verifyFolder else { found = nil; return }
        let lists = await Task.detached { () -> (Int, Int) in
            // One card copied into Videos and Photos has a list in each: count cards, not lists.
            let fm = FileManager.default
            var names = Set<String>()
            if let walker = fm.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                for case let u as URL in walker where u.pathExtension.lowercased() == "mhl" { names.insert(u.lastPathComponent) }
            }
            return (names.count, names.isEmpty ? 0 : HashListVerify.load(folder).count)
        }.value
        let cards = CardHistory.shared.copies(under: folder)
        refreshMounted(cards)
        found = Found(folder: folder, lists: lists.0, listFiles: lists.1, cards: cards)
        againstCard = !cards.isEmpty
    }

    private func refreshMounted() { refreshMounted(found?.cards ?? []) }

    private func refreshMounted(_ cards: [CardHistory.CardCopies]) {
        var m: [String: URL] = [:]
        for c in cards { if let u = CardHistory.mounted(c.volume) { m[c.volume] = u } }
        mounted = m
    }

    private func display(_ url: URL) -> String {
        let parts = url.pathComponents
        if parts.count > 2, parts[1] == "Volumes" { return parts.dropFirst(2).joined(separator: " › ") }
        return url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }
}
