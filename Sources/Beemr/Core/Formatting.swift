import Foundation
import UniformTypeIdentifiers

enum Fmt {
    static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    /// Bytes per second shown as megabytes per second plus megabits, since
    /// people know their connection in Mbps.
    static func speed(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond > 0 else { return "0 MB/s" }
        let mbps = bytesPerSecond * 8 / 1_000_000
        let mBps = bytesPerSecond / 1_000_000
        return String(format: "%.1f MB/s · %.0f Mbps", mBps, mbps)
    }

    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "calculating" }
        let f = DateComponentsFormatter()
        f.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute, .second]
        f.unitsStyle = .abbreviated
        f.maximumUnitCount = 2
        return f.string(from: seconds) ?? "calculating"
    }
}

enum FileKind: String, Sendable, CaseIterable {
    case photo, video, other

    static let rawPhotoExtensions: Set<String> = [
        "cr2", "cr3", "nef", "nrw", "arw", "srf", "sr2", "dng", "raf", "orf", "rw2", "pef", "srw", "x3f", "iiq", "3fr",
    ]
    static let proVideoExtensions: Set<String> = ["mxf", "braw", "r3d", "mts", "m2ts", "insv", "360", "crm"]

    static func of(_ url: URL) -> FileKind {
        let ext = url.pathExtension.lowercased()
        if rawPhotoExtensions.contains(ext) { return .photo }
        if proVideoExtensions.contains(ext) { return .video }
        if let type = UTType(filenameExtension: ext) {
            if type.conforms(to: .image) { return .photo }
            if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        }
        return .other
    }

    static func mimeType(for url: URL) -> String {
        UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }
}
