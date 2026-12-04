import Foundation

/// A link pasted on the Download screen: a Google Drive folder or file, or a
/// Dropbox shared link.
enum DownloadLink: Sendable, Equatable {
    case drive(DriveLink)
    case dropbox(String)

    static func parse(_ text: String) -> DownloadLink? {
        if let d = DriveLink.parse(text) { return .drive(d) }
        if let url = DropboxLink.parse(text) { return .dropbox(url) }
        return nil
    }

    var isDropbox: Bool { if case .dropbox = self { true } else { false } }
}

/// Dropbox shared links people paste: /scl/fo/… and /sh/… (folders),
/// /scl/fi/… and /s/… (files). File request links can't be read by apps.
enum DropboxLink {
    static func parse(_ text: String) -> String? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comps = URLComponents(string: s), let host = comps.host?.lowercased(),
              host == "dropbox.com" || host.hasSuffix(".dropbox.com") else { return nil }
        let path = comps.path
        guard ["/scl/fo/", "/scl/fi/", "/sh/", "/s/"].contains(where: path.hasPrefix) else { return nil }
        return s
    }

    static func isRequestLink(_ text: String) -> Bool { text.contains("dropbox.com/request/") }
}

/// Where a download comes from. Google Drive and Dropbox both bring a folder
/// down as real files through the same download engine.
protocol DownloadSource: AnyObject, Sendable {
    var serviceName: String { get }
    /// Whether big files can be fetched as several byte ranges at once.
    var splitsBigFiles: Bool { get }
    func open(_ link: DownloadLink) async throws -> (name: String, isFolder: Bool, entry: RemoteEntry?)
    func walk(_ link: DownloadLink, progress: @escaping @Sendable (Int, Int) -> Void) async throws -> [RemoteEntry]
    func download(_ entry: RemoteEntry, range: ClosedRange<Int64>, into fd: Int32, lane: Int,
                  onBytes: @escaping @Sendable (Int64) -> Void) async throws
    func exportDoc(_ entry: RemoteEntry, mime: String) async throws -> Data
}

extension GoogleDriveProvider: DownloadSource {
    var splitsBigFiles: Bool { true }

    func open(_ link: DownloadLink) async throws -> (name: String, isFolder: Bool, entry: RemoteEntry?) {
        guard case .drive(let d) = link else { throw DownloadError.notShared }
        let meta = try await metadata(of: d)
        return (meta.name, meta.isFolder, meta.entry)
    }

    func walk(_ link: DownloadLink, progress: @escaping @Sendable (Int, Int) -> Void) async throws -> [RemoteEntry] {
        guard case .drive(let d) = link else { throw DownloadError.notShared }
        return try await walk(d, progress: progress)
    }
}

extension DropboxProvider: DownloadSource {
    /// Shared-link downloads come down as one stream per file; several files
    /// still travel at once.
    var splitsBigFiles: Bool { false }

    func open(_ link: DownloadLink) async throws -> (name: String, isFolder: Bool, entry: RemoteEntry?) {
        guard case .dropbox(let url) = link else { throw DropboxError.message("That isn't a Dropbox link.") }
        let meta: [String: Any]
        do {
            meta = try await rpc("sharing/get_shared_link_metadata", ["url": url])
        } catch DropboxError.api(let s) where s.hasPrefix("shared_link_not_found") || s.hasPrefix("shared_link_access_denied") {
            throw DropboxError.message("That link doesn't open for this Dropbox account. Check it's the full link, that it isn't password protected, and that it's shared with you.")
        }
        let name = meta["name"] as? String ?? "Dropbox folder"
        if meta[".tag"] as? String == "folder" { return (name, true, nil) }
        return (name, false, Self.downloadEntry(meta, path: "", dir: "", link: url))
    }

    /// Every file under the shared folder, listing several folders at once.
    func walk(_ link: DownloadLink, progress: @escaping @Sendable (Int, Int) -> Void) async throws -> [RemoteEntry] {
        guard case .dropbox(let url) = link else { throw DropboxError.message("That isn't a Dropbox link.") }
        var files: [RemoteEntry] = []
        // Path inside the link (as Dropbox names it) and the matching local folder.
        var pending: [(path: String, dir: String)] = [("", "")]
        var foldersSeen = 0
        try await withThrowingTaskGroup(of: ([RemoteEntry], [(String, String)]).self) { group in
            var running = 0
            while !pending.isEmpty || running > 0 {
                while running < 8, !pending.isEmpty {
                    let next = pending.removeFirst()
                    running += 1
                    group.addTask { try await self.listShared(url, path: next.path, dir: next.dir) }
                }
                guard let result = try await group.next() else { break }
                running -= 1
                foldersSeen += 1
                files += result.0
                pending += result.1.map { (path: $0.0, dir: $0.1) }
                progress(foldersSeen, files.count)
            }
        }
        return files.sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
    }

    private func listShared(_ url: String, path: String, dir: String) async throws -> ([RemoteEntry], [(String, String)]) {
        var files: [RemoteEntry] = []
        var folders: [(String, String)] = []
        var json = try await rpc("files/list_folder", ["path": path, "shared_link": ["url": url], "limit": 2000])
        while true {
            for e in json["entries"] as? [[String: Any]] ?? [] {
                guard let name = e["name"] as? String else { continue }
                let childPath = path + "/" + name
                let safe = GoogleDriveProvider.safeName(name)
                switch e[".tag"] as? String {
                case "folder":
                    folders.append((childPath, dir.isEmpty ? safe : dir + "/" + safe))
                case "file":
                    if let entry = Self.downloadEntry(e, path: childPath, dir: dir, link: url) { files.append(entry) }
                default:
                    break
                }
            }
            guard json["has_more"] as? Bool == true, let cursor = json["cursor"] as? String else { break }
            json = try await rpc("files/list_folder/continue", ["cursor": cursor])
        }
        return (files, folders)
    }

    /// Streams one file of a shared link straight to disk. If the connection
    /// drops, it carries on from the last byte written.
    func download(
        _ entry: RemoteEntry, range: ClosedRange<Int64>, into fd: Int32, lane: Int,
        onBytes: @escaping @Sendable (Int64) -> Void
    ) async throws {
        guard let link = entry.sharedLink else { throw DropboxError.message("This file has no Dropbox link.") }
        let session = sessions[lane % sessions.count]
        var arg: [String: Any] = ["url": link]
        if !entry.id.isEmpty { arg["path"] = entry.id }
        let header = try Self.headerJSON(arg)
        var start = range.lowerBound
        var failures = 0
        var refreshed = false
        while start <= range.upperBound {
            try Task.checkCancellation()
            var req = URLRequest(url: URL(string: "https://content.dropboxapi.com/2/sharing/get_shared_link_file")!)
            req.httpMethod = "POST"
            req.setValue("Bearer \(try await tokens.accessToken())", forHTTPHeaderField: "Authorization")
            req.setValue(header, forHTTPHeaderField: "Dropbox-API-Arg")
            if start > 0 || range.upperBound < entry.size - 1 {
                req.setValue("bytes=\(start)-\(range.upperBound)", forHTTPHeaderField: "Range")
            }
            let writer = RangeWriter(fd: fd, offset: start, onBytes: onBytes)
            do {
                let status = try await writer.run(req, session: session)
                switch status {
                case 200, 206:
                    start = writer.offset
                    if start <= range.upperBound {
                        failures += 1
                        if failures > 10 { throw DownloadError.truncated }
                    }
                case 401 where !refreshed:
                    refreshed = true
                    _ = try await tokens.accessToken(forceRefresh: true)
                case 409:
                    let json = (try? JSONSerialization.jsonObject(with: writer.errorBody)) as? [String: Any] ?? [:]
                    let summary = json["error_summary"] as? String ?? "unknown"
                    if summary.hasPrefix("shared_link_access_denied") || summary.hasPrefix("shared_link_not_found") {
                        throw DropboxError.message("This Dropbox link no longer opens for your account.")
                    }
                    throw DropboxError.api(summary)
                case 429, 500...599:
                    throttle.record()
                    failures += 1
                    if failures > 10 { throw ProviderError.http(status, "Dropbox is busy. Try again in a minute.") }
                    try await Task.sleep(for: .seconds(GoogleDriveProvider.backoff(failures)))
                default:
                    let text = String(data: writer.errorBody, encoding: .utf8) ?? ""
                    throw ProviderError.http(status, text.isEmpty ? "Dropbox refused the download" : text)
                }
            } catch let error as URLError where error.code == .cannotParseResponse {
                // Dropbox sent the whole file instead of the rest of it: start this file over.
                let already = start - range.lowerBound
                if already > 0 { onBytes(-already) }
                start = range.lowerBound
                failures += 1
                if failures > 10 { throw DownloadError.truncated }
            } catch let error where GoogleDriveProvider.isRetryable(error) {
                start = writer.offset
                failures += 1
                if failures > 10 { throw error }
                if !NetworkWatch.shared.isOnline { await NetworkWatch.shared.waitUntilOnline() }
                try await Task.sleep(for: .seconds(GoogleDriveProvider.backoff(failures)))
            }
        }
    }

    func exportDoc(_ entry: RemoteEntry, mime: String) async throws -> Data {
        throw DropboxError.message("Dropbox has no Google Docs to export.")
    }

    private static func downloadEntry(_ e: [String: Any], path: String, dir: String, link: String) -> RemoteEntry? {
        guard let name = e["name"] as? String else { return nil }
        let iso = ISO8601DateFormatter()
        return RemoteEntry(
            id: path, name: GoogleDriveProvider.safeName(name), relativeDir: dir,
            mimeType: "",
            size: (e["size"] as? NSNumber)?.int64Value ?? 0,
            md5: nil,
            modified: (e["client_modified"] as? String ?? e["server_modified"] as? String).flatMap { iso.date(from: $0) },
            resourceKey: nil,
            dropboxHash: e["content_hash"] as? String,
            sharedLink: link)
    }
}
