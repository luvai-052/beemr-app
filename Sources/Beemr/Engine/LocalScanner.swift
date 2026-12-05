import Foundation

struct LocalFile: Sendable, Identifiable, Hashable {
    var id: String { relativePath }
    let url: URL
    /// Path inside the chosen folder, using "/" separators, e.g. "Day 1/A001.mov".
    let relativePath: String
    let size: Int64
    let modified: Date
    let kind: FileKind

    var name: String { url.lastPathComponent }
    /// Folder part of `relativePath`, "" for files at the top level.
    var relativeDir: String {
        let parts = relativePath.split(separator: "/")
        return parts.dropLast().joined(separator: "/")
    }
}

struct ScanOptions: Sendable {
    /// .DS_Store, AppleDouble "._" files, Thumbs.db and other system clutter.
    var skipSystemFiles = true
    /// Low-res proxies, thumbnails and metadata sidecars cameras write next
    /// to clips: GoPro/DJI .LRV and .THM, Sony XML sidecars and SUB proxies,
    /// Canon XML sidecars and proxy folders. Editors rarely need them.
    var skipCameraProxies = false
    /// Keep only camera media and its metadata, leaving out the card's
    /// database files. See CameraMedia. Left-out files are returned, not hidden.
    var cameraMediaOnly = false
    /// Look inside folders macOS shows as a single file. Cards need this:
    /// Finder treats Sony PRIVATE/AVCHD (and RED .RDM with some apps
    /// installed) as one item, and skipping it would miss the footage.
    var openPackages = false

    static let systemNames: Set<String> = [".ds_store", "thumbs.db", "desktop.ini", ".localized", "icon\r"]
    static let proxyExtensions: Set<String> = ["lrv", "thm"]
    /// Folders holding only proxies or thumbnails, matched case-insensitively.
    static let proxyFolders: Set<String> = ["proxy", "proxies", "thmbnl"]
    /// Sony card housekeeping files inside PRIVATE/M4ROOT.
    static let sonyCardFiles: Set<String> = ["mediapro.xml", "cueup.xml", "status.bin"]

    /// True for a folder that only holds camera proxies or thumbnails.
    static func isProxyFolder(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        if proxyFolders.contains(name) { return true }
        // Sony writes proxy clips (C0001S03.MP4) to PRIVATE/M4ROOT/SUB.
        return name == "sub" && url.deletingLastPathComponent().lastPathComponent.lowercased() == "m4root"
    }

    /// Clip names an XML sidecar could belong to. Sony names it C0001M01.XML
    /// for clip C0001.MP4; Canon uses the clip's own name.
    static func clipStems(ofSidecar url: URL) -> [String] {
        let stem = url.deletingPathExtension().lastPathComponent.lowercased()
        if let r = stem.range(of: #"m\d{2}$"#, options: .regularExpression) {
            return [stem, String(stem[..<r.lowerBound])]
        }
        return [stem]
    }
}

enum LocalScanner {
    struct Result: Sendable {
        let files: [LocalFile]
        let skipped: Int
        /// Files left out by `cameraMediaOnly`, so they can be shown and logged.
        var leftOut: [LocalFile] = []
        var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }
    }

    static func scan(_ root: URL, options: ScanOptions) throws -> Result {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .isPackageKey]
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
            throw CocoaError(.fileReadNoPermission)
        }
        let rootPath = root.standardizedFileURL.path
        var files: [LocalFile] = []
        var skipped = 0
        for case let url as URL in walker {
            let values = try url.resourceValues(forKeys: Set(keys))
            // Treat packages like .fcpbundle or .photoslibrary as opaque: skip with a count.
            if values.isPackage == true, !options.openPackages { walker.skipDescendants(); skipped += 1; continue }
            if values.isDirectory == true {
                if options.skipCameraProxies, ScanOptions.isProxyFolder(url) {
                    walker.skipDescendants()
                    skipped += (try? fm.subpathsOfDirectory(atPath: url.path).count) ?? 1
                }
                continue
            }
            guard values.isRegularFile == true else { continue }
            let name = url.lastPathComponent
            let lower = name.lowercased()
            if options.skipSystemFiles, ScanOptions.systemNames.contains(lower) || name.hasPrefix("._") {
                skipped += 1; continue
            }
            if options.skipCameraProxies,
               ScanOptions.proxyExtensions.contains(url.pathExtension.lowercased())
                || (ScanOptions.sonyCardFiles.contains(lower) && url.path.lowercased().contains("/m4root/")) {
                skipped += 1; continue
            }
            var rel = url.standardizedFileURL.path
            if rel.hasPrefix(rootPath) { rel.removeFirst(rootPath.count) }
            while rel.hasPrefix("/") { rel.removeFirst() }
            files.append(LocalFile(
                url: url, relativePath: rel,
                size: Int64(values.fileSize ?? 0),
                modified: values.contentModificationDate ?? .distantPast,
                kind: FileKind.of(url)))
        }
        if options.skipCameraProxies {
            // XML sidecars sit next to their clip (Sony C0001M01.XML, Canon A001C001_....XML).
            // Only drop an XML when a video with the matching name is in the same folder,
            // so unrelated XML files (project exports, FCPXML) still upload.
            var clips = Set<String>()
            for f in files where f.kind == .video {
                clips.insert(f.relativeDir + "/" + f.url.deletingPathExtension().lastPathComponent.lowercased())
            }
            let before = files.count
            files.removeAll { f in
                f.url.pathExtension.lowercased() == "xml"
                    && ScanOptions.clipStems(ofSidecar: f.url).contains { clips.contains(f.relativeDir + "/" + $0) }
            }
            skipped += before - files.count
        }
        files.sort { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
        if options.cameraMediaOnly {
            let (keep, leftOut) = CameraMedia.split(files)
            return Result(files: keep, skipped: skipped, leftOut: leftOut)
        }
        return Result(files: files, skipped: skipped)
    }
}
