import Darwin
import Foundation

/// Free space on the drive holding a folder, matching what Finder shows.
/// macOS reports 0 "for important usage" on many external drives (exFAT,
/// some APFS), so that number is only trusted when it's above zero. The
/// folder itself may not exist yet (a new "Card 2" subfolder), so the
/// nearest folder that does exist is asked instead.
enum DiskSpace {
    /// The folder, or the closest parent of it that exists.
    static func existingAncestor(of url: URL) -> URL? {
        var u = url.standardizedFileURL
        let fm = FileManager.default
        while !fm.fileExists(atPath: u.path) {
            let up = u.deletingLastPathComponent()
            if up.path == u.path { return nil }
            u = up
        }
        return u
    }

    /// Bytes free on the drive holding `url`, or nil if the drive isn't there.
    static func free(at url: URL) -> Int64? {
        guard let dir = existingAncestor(of: url) else { return nil }
        // A folder under /Volumes whose drive is gone resolves to /Volumes
        // itself (the startup disk), which would report the wrong drive.
        if url.path.hasPrefix("/Volumes/"), dir.path == "/Volumes" || dir.path == "/" { return nil }
        let v = try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let important = v?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        if let plain = v?.volumeAvailableCapacity, plain > 0 { return Int64(plain) }
        var s = statfs()
        if statfs(dir.path, &s) == 0 { return Int64(s.f_bavail) * Int64(s.f_bsize) }
        return nil
    }

    /// The drive's mount point, for grouping folders by drive.
    static func volume(of url: URL) -> URL? {
        if let d = driveName(of: url), !FileManager.default.fileExists(atPath: "/Volumes/" + d) {
            return URL(fileURLWithPath: "/Volumes/" + d)
        }
        guard let dir = existingAncestor(of: url) else { return nil }
        return try? dir.resourceValues(forKeys: [.volumeURLKey]).volume
    }

    static func volumeName(of url: URL) -> String? {
        // A drive that isn't plugged in: name it from the saved path
        // (/Volumes/T9/Test -> "T9"), not from the Mac's own disk.
        if let d = driveName(of: url), !FileManager.default.fileExists(atPath: "/Volumes/" + d) { return d }
        guard let dir = existingAncestor(of: url) else { return nil }
        return try? dir.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName
    }

    /// "T9" for /Volumes/T9/Test, nil for folders on the Mac's own disk.
    static func driveName(of url: URL) -> String? {
        let p = url.standardizedFileURL.pathComponents
        return p.count > 2 && p[1] == "Volumes" ? p[2] : nil
    }

    /// macOS mounts a second drive with the same name as "T9 1". If a saved
    /// folder's drive isn't at its old place but the same folder exists on
    /// a drive mounted under a numbered name, return that folder instead.
    static func relocated(_ url: URL) -> URL? {
        let fm = FileManager.default
        guard let d = driveName(of: url), !fm.fileExists(atPath: "/Volumes/" + d) else { return nil }
        let rest = url.standardizedFileURL.pathComponents.dropFirst(3).joined(separator: "/")
        let vols = (try? fm.contentsOfDirectory(atPath: "/Volumes")) ?? []
        for v in vols where v.hasPrefix(d + " ") && Int(v.dropFirst(d.count + 1)) != nil {
            let candidate = URL(fileURLWithPath: "/Volumes/" + v, isDirectory: true).appendingPathComponent(rest, isDirectory: true)
            if fm.fileExists(atPath: candidate.path) { return candidate }
        }
        return nil
    }
}
