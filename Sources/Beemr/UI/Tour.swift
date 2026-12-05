import AppKit
import SwiftUI

/// The guided tour: dims the window, spotlights the real control and explains it
/// in a line or two, with Back, Next and Skip.
///
/// RELEASE RULE: when a feature ships or moves, update `Tour.steps` (and mark the
/// control with `.tourTarget(...)`) in the same commit as `Guide.flows`. See RELEASING.md.
enum TourTarget: String {
    case uploadTile, fromCard, toCard, checkButton
    case downloadTile, linkField, saveTo, cardTile, cardModes
    case statsTile, guideRow
}

@MainActor @Observable
final class Tour {
    static let shared = Tour()

    struct Step {
        let target: TourTarget
        let title: String
        let text: String
        let selection: SidebarItem?
    }

    static let steps: [Step] = [
        Step(target: .uploadTile, title: "Upload",
             text: "Send a folder from your SSD or card to a Google Drive folder, several files at once.",
             selection: .newUpload),
        Step(target: .fromCard, title: "Pick what to send",
             text: "Drop a folder here, or click to choose one. Subfolders come along.",
             selection: .newUpload),
        Step(target: .toCard, title: "Pick where it goes",
             text: "Choose a folder in My Drive or a shared drive. Beemr remembers it next time.",
             selection: .newUpload),
        Step(target: .checkButton, title: "Check, then start",
             text: "Beemr looks for files already in Drive so nothing is sent twice. Then press Start upload, or Start later to run it overnight.",
             selection: .newUpload),
        Step(target: .downloadTile, title: "Download",
             text: "Got a Drive link from someone? Bring the whole folder down as real files. No zips.",
             selection: .download),
        Step(target: .linkField, title: "Paste the link",
             text: "Copy the folder link in Drive. Beemr fills it in from your clipboard, or click Paste.",
             selection: .download),
        Step(target: .saveTo, title: "Choose where it lands",
             text: "For example a folder on your editing SSD. Big videos come down in several pieces at once.",
             selection: .download),
        Step(target: .cardTile, title: "Cards",
             text: "Plug in a camera card to copy its clips and photos to your SSD, or check a copy you made before. Every file is checked against the card, and nothing on the card is ever changed.",
             selection: .cards),
        Step(target: .cardModes, title: "Copy, or verify",
             text: "Copy a card is four steps: pick the card, choose where it goes, check the settings, copy. You confirm the settings for every card, so nothing is missed. It only says Safe to format once all of it is verified. Verify a copy checks an earlier copy against the card itself, or its saved hash list.",
             selection: .cards),
        Step(target: .statsTile, title: "Your stats",
             text: "Time saved, speeds and every past transfer. Camera cards: just plug one in and Beemr offers to copy it to your SSD.",
             selection: nil),
        Step(target: .guideRow, title: "Come back any time",
             text: "How it works has this tour and a short step-by-step for everything Beemr does.",
             selection: nil),
    ]

    private(set) var index: Int?
    @ObservationIgnored var targets: [TourTarget: WeakView] = [:]
    @ObservationIgnored let overlayAnchor = WeakView()

    private static var seenKey: String { "tour.seen.\(Guide.version)" }

    var current: Step? { index.map { Self.steps[$0] } }

    func start() {
        index = 0
        apply()
    }

    /// First launch of each release: show the tour once, after the window settles.
    func startIfNew() {
        guard !UserDefaults.standard.bool(forKey: Self.seenKey), index == nil else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            if index == nil { start() }
        }
    }

    func next() {
        guard let i = index else { return }
        if i + 1 < Self.steps.count { index = i + 1; apply() } else { finish() }
    }

    func back() {
        guard let i = index, i > 0 else { return }
        index = i - 1
        apply()
    }

    func finish() {
        index = nil
        UserDefaults.standard.set(true, forKey: Self.seenKey)
    }

    private func apply() {
        if let sel = current?.selection { AppModel.shared.selection = sel }
    }

    /// Where a target sits inside the overlay, in the overlay's own top-left coordinates.
    func rect(for target: TourTarget) -> CGRect? {
        guard let v = targets[target]?.view, let o = overlayAnchor.view,
              let w = v.window, w === o.window, !v.isHiddenOrHasHiddenAncestor else { return nil }
        let a = v.convert(v.bounds, to: nil)
        let b = o.convert(o.bounds, to: nil)
        let r = CGRect(x: a.minX - b.minX, y: b.maxY - a.maxY, width: a.width, height: a.height)
        guard r.width > 4, r.height > 4 else { return nil }
        return r
    }
}

final class WeakView {
    weak var view: NSView?
    init(_ view: NSView? = nil) { self.view = view }
}

/// An invisible AppKit view the size of the control, so the tour can find it
/// in window coordinates even across the sidebar and detail columns.
private struct TourProbe: NSViewRepresentable {
    let register: @MainActor (NSView) -> Void

    final class Passthrough: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> NSView {
        let v = Passthrough()
        register(v)
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        register(nsView)
    }
}

extension View {
    func tourTarget(_ target: TourTarget) -> some View {
        background(TourProbe { v in Tour.shared.targets[target] = WeakView(v) }
            .allowsHitTesting(false))
    }
}

/// Dim layer with a rounded cut-out around the current control and a small card.
struct TourOverlay: View {
    private var tour: Tour { Tour.shared }

    var body: some View {
        ZStack {
            Color.clear
                .background(TourProbe { v in Tour.shared.overlayAnchor.view = v }.allowsHitTesting(false))
                .allowsHitTesting(false)
            if let i = tour.index, let step = tour.current {
                TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                    GeometryReader { geo in
                        let target = tour.rect(for: step.target)?.insetBy(dx: -6, dy: -6)
                        ZStack(alignment: .topLeading) {
                            Spotlight(hole: target)
                                .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
                                .contentShape(Rectangle())
                                .onTapGesture { }
                            if let target {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(Theme.accent, lineWidth: 2)
                                    .frame(width: target.width, height: target.height)
                                    .offset(x: target.minX, y: target.minY)
                                    .allowsHitTesting(false)
                            }
                            TourCard(step: step, number: i + 1, total: Tour.steps.count)
                                .frame(width: 300)
                                .fixedSize(horizontal: false, vertical: true)
                                .position(cardCenter(target: target, in: geo.size))
                        }
                        .animation(Theme.ease, value: i)
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(Theme.ease, value: tour.index == nil)
    }

    private func cardCenter(target: CGRect?, in size: CGSize) -> CGPoint {
        let w: CGFloat = 300, h: CGFloat = 170, gap: CGFloat = 18
        guard let t = target else { return CGPoint(x: size.width / 2, y: size.height / 2) }
        func clampY(_ y: CGFloat) -> CGFloat { min(max(y, h / 2 + 12), size.height - h / 2 - 12) }
        func clampX(_ x: CGFloat) -> CGFloat { min(max(x, w / 2 + 12), size.width - w / 2 - 12) }
        if t.maxX + gap + w < size.width - 12 {
            return CGPoint(x: t.maxX + gap + w / 2, y: clampY(t.midY))
        }
        if t.maxY + gap + h < size.height - 12 {
            return CGPoint(x: clampX(t.midX), y: t.maxY + gap + h / 2)
        }
        if t.minY - gap - h > 12 {
            return CGPoint(x: clampX(t.midX), y: t.minY - gap - h / 2)
        }
        return CGPoint(x: clampX(t.minX - gap - w / 2), y: clampY(t.midY))
    }
}

private struct Spotlight: Shape {
    let hole: CGRect?
    func path(in rect: CGRect) -> Path {
        var p = Path(rect)
        if let hole { p.addRoundedRect(in: hole, cornerSize: CGSize(width: 14, height: 14), style: .continuous) }
        return p
    }
}

private struct TourCard: View {
    let step: Tour.Step
    let number: Int
    let total: Int

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text("\(number) of \(total)")
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
            Text(step.title).font(.system(size: 16, weight: .semibold))
            Text(step.text)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Theme.Space.s) {
                Button("Skip tour") { Tour.shared.finish() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if number > 1 {
                    Button("Back") { Tour.shared.back() }
                        .buttonStyle(.glass)
                }
                Button(number == total ? "Done" : "Next") { Tour.shared.next() }
                    .buttonStyle(.glassProminent)
                    .tint(Theme.accent)
            }
            .padding(.top, Theme.Space.xs)
        }
        .padding(Theme.Space.l)
        .background(.regularMaterial, in: .rect(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.hairline))
        .shadow(color: .black.opacity(0.3), radius: 18, x: 0, y: 8)
    }
}
