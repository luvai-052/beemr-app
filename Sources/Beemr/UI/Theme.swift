import SwiftUI

/// Direction (from the unslop pass):
/// - Product: gets a shoot's photos and footage off an SSD and into the team's
///   Drive folder as fast as the connection allows.
/// - Character: steady, exact, field-ready.
/// - World: a camera offload cart. Card readers, checksums, tape labels on cases.
/// - Moments: the transfer lanes (each parallel upload drawn like a track on an
///   editing timeline) and the per-kind size bar before a run.
/// - Signature: the checksum tag. Every verified file gets a small mono
///   "MD5 ✓" like a line in an offload report.
enum Theme {
    /// Tally-light amber. The only accent: primary action, live progress, the key figure.
    static let accent = Color(red: 0.91, green: 0.64, blue: 0.24)
    /// Text drawn on the accent.
    static let onAccent = Color(red: 0.13, green: 0.10, blue: 0.06)
    static let positive = Color(red: 0.30, green: 0.70, blue: 0.50)
    static let negative = Color(red: 0.88, green: 0.30, blue: 0.31)

    /// Kind colors are only used inside the size bar and lane tracks.
    static func kind(_ k: FileKind) -> Color {
        switch k {
        case .video: accent
        case .photo: Color(red: 0.55, green: 0.66, blue: 0.78)
        case .other: Color.secondary.opacity(0.5)
        }
    }

    static let hairline = Color.primary.opacity(0.08)
    static let fill = Color.primary.opacity(0.05)

    enum Space {
        static let xs: CGFloat = 4, s: CGFloat = 8, m: CGFloat = 12, l: CGFloat = 16
        static let xl: CGFloat = 24, xxl: CGFloat = 32, xxxl: CGFloat = 48
    }

    static let ease = Animation.timingCurve(0.22, 1, 0.36, 1, duration: 0.35)
    static let quick = Animation.timingCurve(0.22, 1, 0.36, 1, duration: 0.16)
}

extension FileKind {
    var symbol: String {
        switch self {
        case .photo: "photo"
        case .video: "film"
        case .other: "doc"
        }
    }

    var label: String {
        switch self {
        case .photo: "Photos"
        case .video: "Videos"
        case .other: "Other files"
        }
    }
}

extension Font {
    static let figure = Font.system(size: 30, weight: .medium, design: .default).monospacedDigit()
    static let meta = Font.system(size: 12, weight: .regular, design: .monospaced)
}

/// "01:42:10", timecode style, for time left.
func timecode(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "--:--:--" }
    let s = Int(seconds.rounded())
    return String(format: "%02d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
}
