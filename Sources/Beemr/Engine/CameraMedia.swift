import Foundation
import UniformTypeIdentifiers

/// "Camera media only": what a card copy keeps when it leaves out the card's
/// database files. Built to never miss footage, so the rules lean towards
/// keeping:
/// - every video, photo and audio file, wherever it sits on the card
/// - metadata files named after a kept clip or photo (.XMP, DJI .SRT,
///   RED .RMD, Blackmagic .sidecar). Clip .XML files (Sony C0001M01.XML) are
///   left out: Luvai doesn't use them, and they're listed like the rest.
/// - everything inside RED .RDM/.RDC folders, Sony PRIVATE/AVCHD and the
///   CONTENTS folder Canon XF and Panasonic P2 cards use, since editors need
///   those structures whole
/// - any file of 50 MB or more, whatever it is, in case it's media Beemr
///   doesn't recognise
/// What's also left out is card housekeeping the camera rebuilds itself: Sony
/// AVF_INFO, M4ROOT/GENERAL and MEDIAPRO.XML, Canon CANONMSC and .CTG files,
/// and thumbnails (.THM, THMBNL folders). Every left-out file is listed and
/// written to the report and the log.
enum CameraMedia {
    static let bigFile: Int64 = 50_000_000
    static let sidecarExtensions: Set<String> = ["xmp", "rmd", "srt", "sidecar", "rtl", "cpf"]
    static let extraMediaExtensions: Set<String> = ["ari", "arx", "cine", "crm", "r3d", "braw", "mxf", "bwf", "wav"]
    static let thumbnailFolders: Set<String> = ["thmbnl", "thumbnail", "thumbnails", "icon"]
    static let thumbnailExtensions: Set<String> = ["thm"]
    /// Folders whose whole contents belong to the footage.
    static let wholeFolders: Set<String> = ["avchd", "contents"]

    static func isMedia(_ f: LocalFile) -> Bool {
        if f.kind == .video || f.kind == .photo { return true }
        let ext = f.url.pathExtension.lowercased()
        if extraMediaExtensions.contains(ext) { return true }
        if let t = UTType(filenameExtension: ext), t.conforms(to: .audio) || t.conforms(to: .audiovisualContent) { return true }
        return false
    }

    /// Names a sidecar could belong to: C0001M01 -> c0001, C0001.MP4.xmp -> c0001.
    static func stems(_ url: URL) -> [String] {
        var out = ScanOptions.clipStems(ofSidecar: url)
        let inner = url.deletingPathExtension()
        if !inner.pathExtension.isEmpty { out.append(inner.deletingPathExtension().lastPathComponent.lowercased()) }
        return out
    }

    static func split(_ files: [LocalFile]) -> (keep: [LocalFile], leftOut: [LocalFile]) {
        var keep: [LocalFile] = []
        var unsure: [LocalFile] = []
        var keptStems = Set<String>()
        for f in files {
            let dirs = f.relativeDir.lowercased().split(separator: "/").map(String.init)
            let ext = f.url.pathExtension.lowercased()
            let yes: Bool
            let proxy = dirs.contains(where: ScanOptions.proxyFolders.contains)
                || zip(dirs, dirs.dropFirst()).contains { $0 == "m4root" && $1 == "sub" }
                || ScanOptions.proxyExtensions.contains(ext)
            if proxy {
                // Low-res proxies and thumbnails (Sony SUB, GoPro/DJI .LRV, PROXY folders).
                yes = false
            } else if f.size >= bigFile {
                yes = true
            } else if dirs.contains(where: { $0.hasSuffix(".rdm") || $0.hasSuffix(".rdc") }) {
                yes = true
            } else if dirs.contains(where: thumbnailFolders.contains) || thumbnailExtensions.contains(ext) {
                yes = false
            } else if dirs.contains(where: wholeFolders.contains) {
                yes = true
            } else {
                yes = isMedia(f)
            }
            if yes {
                keep.append(f)
                keptStems.insert(f.relativeDir.lowercased() + "/" + f.url.deletingPathExtension().lastPathComponent.lowercased())
            } else {
                unsure.append(f)
            }
        }
        var leftOut: [LocalFile] = []
        for f in unsure {
            let dir = f.relativeDir.lowercased() + "/"
            if sidecarExtensions.contains(f.url.pathExtension.lowercased()),
               stems(f.url).contains(where: { keptStems.contains(dir + $0) }) {
                keep.append(f)
            } else {
                leftOut.append(f)
            }
        }
        let order: (LocalFile, LocalFile) -> Bool = { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
        return (keep.sorted(by: order), leftOut.sorted(by: order))
    }
}
