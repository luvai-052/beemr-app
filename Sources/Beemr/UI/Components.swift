import SwiftUI

/// One parallel upload drawn like a track on an editing timeline.
struct LaneRow: View {
    let index: Int
    let name: String
    let kind: FileKind
    let fraction: Double
    let detail: String
    var live = true

    var body: some View {
        HStack(spacing: Theme.Space.m) {
            Text(String(format: "%02d", index))
                .font(.meta)
                .foregroundStyle(.tertiary)
                .frame(width: 20, alignment: .leading)
            Image(systemName: kind.symbol)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(name).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: Theme.Space.s)
                    Text(detail).font(.meta).foregroundStyle(.secondary)
                }
                BeamTrack(fraction: fraction, color: Theme.kind(kind), live: live)
            }
        }
        .frame(height: 36)
    }
}

struct Track: View {
    let fraction: Double
    var color: Color = Theme.accent
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.fill)
                Capsule().fill(color)
                    .frame(width: max(height, geo.size.width * min(max(fraction, 0), 1)))
                    .animation(.linear(duration: 0.25), value: fraction)
            }
        }
        .frame(height: height)
    }
}

/// Size share by kind, one stacked bar with a legend underneath.
struct KindBar: View {
    let segments: [(FileKind, Int64, Int)]

    private var total: Int64 { max(1, segments.reduce(0) { $0 + $1.1 }) }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(segments, id: \.0) { seg in
                        Rectangle()
                            .fill(Theme.kind(seg.0))
                            .frame(width: max(2, geo.size.width * Double(seg.1) / Double(total) - 2))
                    }
                }
                .clipShape(.rect(cornerRadius: 4))
            }
            .frame(height: 8)
            HStack(spacing: Theme.Space.xl) {
                ForEach(segments, id: \.0) { seg in
                    HStack(spacing: Theme.Space.s) {
                        Circle().fill(Theme.kind(seg.0)).frame(width: 6, height: 6)
                        Text(seg.0.label).foregroundStyle(.secondary)
                        Text("\(seg.2) · \(Fmt.bytes(seg.1))").font(.meta).foregroundStyle(.tertiary)
                    }
                    .font(.system(size: 12))
                }
            }
        }
    }
}

/// The signature: a small mono tag like a line in an offload report.
struct ChecksumTag: View {
    let verified: Bool?

    var body: some View {
        switch verified {
        case true?:
            Text("MD5 ✓").font(.meta).foregroundStyle(Theme.positive)
        case false?:
            Text("MD5 ✕").font(.meta).foregroundStyle(Theme.negative)
        case nil:
            Text("MD5 –").font(.meta).foregroundStyle(.tertiary)
        }
    }
}

/// A quiet stat: label, figure, optional note.
struct Stat: View {
    let label: String
    let value: String
    var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(label).font(.system(size: 12)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 20, weight: .medium)).monospacedDigit()
            if let note { Text(note).font(.meta).foregroundStyle(.tertiary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A grouped card with a hairline, used for setup steps.
struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(Theme.Space.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.secondary, in: .rect(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.hairline))
    }
}

/// Network banner shown when offline or on a hotspot.
struct NoteBanner: View {
    let text: String
    var symbol = "wifi.exclamationmark"

    var body: some View {
        HStack(spacing: Theme.Space.s) {
            Image(systemName: symbol).foregroundStyle(.secondary)
            Text(text).font(.system(size: 13)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, Theme.Space.l)
        .padding(.vertical, Theme.Space.s)
        .glassEffect(.regular, in: .capsule)
    }
}

/// A lane track with a small beam of light running along the filled part,
/// so a live upload looks alive. The motion is a single Core Animation loop
/// on an offset, so it costs next to nothing.
struct BeamTrack: View {
    let fraction: Double
    var color: Color = Theme.accent
    var height: CGFloat = 4
    var live = true
    @ViewState private var phase: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            let filled = max(height, geo.size.width * min(max(fraction, 0), 1))
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.fill)
                Capsule().fill(color)
                    .frame(width: filled)
                    .animation(.linear(duration: 0.5), value: fraction)
                if live && fraction < 1 {
                    Capsule()
                        .fill(LinearGradient(colors: [.white.opacity(0), .white.opacity(0.7), .white.opacity(0)],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: 28)
                        .offset(x: -28 + (filled + 28) * phase)
                        .frame(width: filled, alignment: .leading)
                        .clipShape(Capsule())
                        .blendMode(.plusLighter)
                }
            }
        }
        .frame(height: height)
        .onAppear {
            withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false)) { phase = 1 }
        }
    }
}

/// Playful but honest scale for saved time.
enum FunScale {
    static func equivalent(_ seconds: Double) -> String? {
        guard seconds >= 600 else { return nil }
        if seconds < 2 * 3600 {
            let coffees = Int(seconds / 600)
            return "About \(coffees) coffee break\(coffees == 1 ? "" : "s") you didn't spend staring at a progress bar"
        }
        let films = seconds / 7200
        return String(format: "About %.0f feature film%@ worth of waiting, skipped", films, films >= 1.5 ? "s" : "")
    }
}
