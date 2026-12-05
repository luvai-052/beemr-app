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
        guard let dir = existingAncestor(of: url) else { return nil }
        return try? dir.resourceValues(forKeys: [.volumeURLKey]).volume
    }

    static func volumeName(of url: URL) -> String? {
        guard let dir = existingAncestor(of: url) else { return nil }
        return try? dir.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName
    }
}
