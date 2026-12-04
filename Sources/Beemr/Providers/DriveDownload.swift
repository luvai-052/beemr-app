import Foundation

/// A file found inside a Drive folder that is being downloaded.
struct RemoteEntry: Sendable, Hashable {
    let id: String
    let name: String
    /// Folder part of the path inside the downloaded folder, "" at the top.
    let relativeDir: String
    let mimeType: String
    let size: Int64
    let md5: String?
    let modified: Date?
    let resourceKey: String?
    /// Dropbox's content hash, used to check a file from Dropbox instead of an MD5.
    var dropboxHash: String? = nil
    /// The Dropbox shared link the file is read through; `id` is its path inside the link.
    var sharedLink: String? = nil

    var relativePath: String { relativeDir.isEmpty ? name : relativeDir + "/" + name }
    var isGoogleDoc: Bool { mimeType.hasPrefix("application/vnd.google-apps.") }
    /// Office format a Google Doc, Sheet or Slides file is saved as, if any.
    var export: (mime: String, ext: String)? {
        switch mimeType {
        case "application/vnd.google-apps.document":
            ("application/vnd.openxmlformats-officedocument.wordprocessingml.document", "docx")
        case "application/vnd.google-apps.spreadsheet":
            ("application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", "xlsx")
        case "application/vnd.google-apps.presentation":
            ("application/vnd.openxmlformats-officedocument.presentationml.presentation", "pptx")
        case "application/vnd.google-apps.drawing": ("application/pdf", "pdf")
        default: nil
        }
    }
    var kind: FileKind { FileKind.of(URL(fileURLWithPath: name)) }
}

/// The Drive folder (or single file) a link points to.
struct DriveLink: Sendable, Equatable, Codable {
    let id: String
    var resourceKey: String?

    /// Understands the links people paste: folders/ID, file/d/ID, open?id=ID,
    /// u/0/folders/ID, links with ?resourcekey=, and a bare ID.
    static func parse(_ text: String) -> DriveLink? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let idChars = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        if !s.contains("/"), !s.contains("."), s.count >= 10,
           s.unicodeScalars.allSatisfy({ idChars.contains($0) }) {
            return DriveLink(id: s)
        }
        guard let comps = URLComponents(string: s), let host = comps.host,
              host.hasSuffix("google.com") else { return nil }
        let query = Dictionary((comps.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") },
                               uniquingKeysWith: { a, _ in a })
        let key = query["resourcekey"].flatMap { $0.isEmpty ? nil : $0 }
        let parts = comps.path.split(separator: "/").map(String.init)
        for marker in ["folders", "d"] {
            if let i = parts.firstIndex(of: marker), i + 1 < parts.count {
                return DriveLink(id: parts[i + 1], resourceKey: key)
            }
        }
        if let id = query["id"], !id.isEmpty { return DriveLink(id: id, resourceKey: key) }
        return nil
    }
}

enum DownloadError: LocalizedError {
    case notShared
    case quotaExceeded
    case abuse
    case truncated

    var errorDescription: String? {
        switch self {
        case .notShared: "You don't have access to this. Ask for the folder to be shared with your Google account."
        case .quotaExceeded: "Google has limited downloads of this file for today because it was downloaded a lot. Try again tomorrow, or ask the owner to make a copy."
        case .abuse: "Google flagged this file, so only its owner can download it."
        case .truncated: "The download was cut short."
        }
    }
}

extension GoogleDriveProvider {
    private static let entryFields = "id,name,mimeType,size,md5Checksum,modifiedTime,resourceKey,shortcutDetails"

    /// Looks up what a link points to.
    func metadata(of link: DriveLink) async throws -> (name: String, isFolder: Bool, driveID: String?, entry: RemoteEntry?) {
        var comps = URLComponents(string: "\(api)/files/\(link.id)")!
        comps.queryItems = [
            .init(name: "fields", value: Self.entryFields + ",driveId"),
            .init(name: "supportsAllDrives", value: "true"),
        ]
        var req = URLRequest(url: comps.url!)
        Self.addResourceKey(link, to: &req)
        do {
            let (data, _) = try await send(req)
            let f = (try JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            let isFolder = (f["mimeType"] as? String) == "application/vnd.google-apps.folder"
            return (f["name"] as? String ?? "Drive folder", isFolder, f["driveId"] as? String,
                    isFolder ? nil : Self.entry(from: f, dir: ""))
        } catch ProviderError.notFound {
            throw DownloadError.notShared
        }
    }

    /// Every file under a folder, with paths, listing several folders at once.
    func walk(_ link: DriveLink, progress: @escaping @Sendable (Int, Int) -> Void) async throws -> [RemoteEntry] {
        var files: [RemoteEntry] = []
        var pending: [(id: String, key: String?, dir: String)] = [(link.id, link.resourceKey, "")]
        var foldersSeen = 0
        try await withThrowingTaskGroup(of: ([RemoteEntry], [(String, String?, String)]).self) { group in
            var running = 0
            while !pending.isEmpty || running > 0 {
                while running < 8, !pending.isEmpty {
                    let next = pending.removeFirst()
                    running += 1
                    group.addTask { try await self.list(folder: next.id, key: next.key, dir: next.dir) }
                }
                guard let result = try await group.next() else { break }
                let found = result.0, subfolders = result.1
                running -= 1
                foldersSeen += 1
                files += found
                pending += subfolders.map { (id: $0.0, key: $0.1, dir: $0.2) }
                progress(foldersSeen, files.count)
            }
        }
        return files.sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
    }

    private func list(folder: String, key: String?, dir: String) async throws -> ([RemoteEntry], [(String, String?, String)]) {
        var files: [RemoteEntry] = []
        var folders: [(String, String?, String)] = []
        var pageToken: String?
        repeat {
            var comps = URLComponents(string: "\(api)/files")!
            comps.queryItems = [
                .init(name: "q", value: "'\(folder)' in parents and trashed = false"),
                .init(name: "fields", value: "nextPageToken,files(\(Self.entryFields))"),
                .init(name: "pageSize", value: "1000"),
                .init(name: "supportsAllDrives", value: "true"),
                .init(name: "includeItemsFromAllDrives", value: "true"),
            ]
            if let pageToken { comps.queryItems?.append(.init(name: "pageToken", value: pageToken)) }
            var req = URLRequest(url: comps.url!)
            if let key { req.setValue("\(folder)/\(key)", forHTTPHeaderField: "X-Goog-Drive-Resource-Keys") }
            let (data, _) = try await send(req)
            let json = (try JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            for f in json["files"] as? [[String: Any]] ?? [] {
                guard let id = f["id"] as? String, let name = f["name"] as? String else { continue }
                let mime = f["mimeType"] as? String ?? ""
                let safe = Self.safeName(name)
                if mime == "application/vnd.google-apps.folder" {
                    folders.append((id, f["resourceKey"] as? String, dir.isEmpty ? safe : dir + "/" + safe))
                } else if mime == "application/vnd.google-apps.shortcut" {
                    // Shortcuts point somewhere else in Drive; follow folder shortcuts once.
                    if let details = f["shortcutDetails"] as? [String: Any],
                       details["targetMimeType"] as? String == "application/vnd.google-apps.folder",
                       let target = details["targetId"] as? String {
                        folders.append((target, details["targetResourceKey"] as? String, dir.isEmpty ? safe : dir + "/" + safe))
                    }
                } else if let entry = Self.entry(from: f, dir: dir) {
                    files.append(entry)
                }
            }
            pageToken = json["nextPageToken"] as? String
        } while pageToken != nil
        return (files, folders)
    }

    /// Downloads `range` of a file and writes it at the same offset of `fd`.
    /// Each lane is a separate connection, so one big file split into several
    /// ranges really travels over several TCP connections in parallel.
    func download(
        _ entry: RemoteEntry, range: ClosedRange<Int64>, into fd: Int32, lane: Int,
        onBytes: @escaping @Sendable (Int64) -> Void
    ) async throws {
        let session = sessions[lane % sessions.count]
        var start = range.lowerBound
        var failures = 0
        var refreshed = false
        while start <= range.upperBound {
            try Task.checkCancellation()
            var comps = URLComponents(string: "\(api)/files/\(entry.id)")!
            comps.queryItems = [.init(name: "alt", value: "media"), .init(name: "supportsAllDrives", value: "true")]
            var req = URLRequest(url: comps.url!)
            req.setValue("Bearer \(try await tokens.accessToken())", forHTTPHeaderField: "Authorization")
            req.setValue("bytes=\(start)-\(range.upperBound)", forHTTPHeaderField: "Range")
            if let key = entry.resourceKey { req.setValue("\(entry.id)/\(key)", forHTTPHeaderField: "X-Goog-Drive-Resource-Keys") }
            let writer = RangeWriter(fd: fd, offset: start, onBytes: onBytes)
            do {
                let status = try await writer.run(req, session: session)
                switch status {
                case 200, 206:
                    start = writer.offset
                    if start <= range.upperBound {
                        // Connection closed early: continue from where it stopped.
                        failures += 1
                        if failures > 10 { throw DownloadError.truncated }
                    }
                case 401 where !refreshed:
                    refreshed = true
                    _ = try await tokens.accessToken(forceRefresh: true)
                case 404:
                    throw DownloadError.notShared
                default:
                    let reason = Self.errorReason(writer.errorBody)
                    if reason.reason == "downloadQuotaExceeded" { throw DownloadError.quotaExceeded }
                    if reason.reason == "cannotDownloadAbusiveFile" { throw DownloadError.abuse }
                    if status == 403, reason.reason == "insufficientFilePermissions" || reason.reason == "forbidden" {
                        throw DownloadError.notShared
                    }
                    guard Self.isRetryableStatus(status, reason: reason) else {
                        throw ProviderError.http(status, reason.message)
                    }
                    if status == 429 || status == 403 { throttle.record() }
                    failures += 1
                    if failures > 10 { throw ProviderError.http(status, reason.message) }
                    try await Task.sleep(for: .seconds(Self.backoff(failures)))
                }
            } catch let error where Self.isRetryable(error) {
                start = writer.offset
                failures += 1
                if failures > 10 { throw error }
                if !NetworkWatch.shared.isOnline { await NetworkWatch.shared.waitUntilOnline() }
                try await Task.sleep(for: .seconds(Self.backoff(failures)))
            }
        }
    }

    /// Saves a Google Doc, Sheet or Slides file as an Office file.
    func exportDoc(_ entry: RemoteEntry, mime: String) async throws -> Data {
        var comps = URLComponents(string: "\(api)/files/\(entry.id)/export")!
        comps.queryItems = [.init(name: "mimeType", value: mime)]
        var req = URLRequest(url: comps.url!)
        if let key = entry.resourceKey { req.setValue("\(entry.id)/\(key)", forHTTPHeaderField: "X-Goog-Drive-Resource-Keys") }
        return try await send(req).0
    }

    private static func addResourceKey(_ link: DriveLink, to req: inout URLRequest) {
        if let key = link.resourceKey { req.setValue("\(link.id)/\(key)", forHTTPHeaderField: "X-Goog-Drive-Resource-Keys") }
    }

    private static func entry(from f: [String: Any], dir: String) -> RemoteEntry? {
        guard let id = f["id"] as? String, let name = f["name"] as? String else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return RemoteEntry(
            id: id, name: safeName(name), relativeDir: dir,
            mimeType: f["mimeType"] as? String ?? "",
            size: (f["size"] as? String).flatMap(Int64.init) ?? 0,
            md5: f["md5Checksum"] as? String,
            modified: (f["modifiedTime"] as? String).flatMap { iso.date(from: $0) },
            resourceKey: f["resourceKey"] as? String)
    }

    /// Drive allows "/" and ":" in names; a Mac folder path can't hold "/".
    /// Also refuses "." and ".." so a name can never point outside the folder.
    static func safeName(_ name: String) -> String {
        var s = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty || s == "." || s == ".." { s = "Untitled" }
        return s
    }
}

/// Streams one HTTP response straight to disk at the right offset, so even a
/// 40 GB file never sits in memory.
final class RangeWriter: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let fd: Int32
    private(set) var offset: Int64
    private let onBytes: @Sendable (Int64) -> Void
    private(set) var errorBody = Data()
    private var status = 0
    private var buffer = Data()
    private var writeError: Error?
    private var continuation: CheckedContinuation<Int, Error>?
    private var lastReport = Date.distantPast
    private var unreported: Int64 = 0

    init(fd: Int32, offset: Int64, onBytes: @escaping @Sendable (Int64) -> Void) {
        self.fd = fd
        self.offset = offset
        self.onBytes = onBytes
    }

    func run(_ request: URLRequest, session: URLSession) async throws -> Int {
        let task = session.dataTask(with: request)
        task.delegate = self
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                continuation = cont
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 200, offset > 0 {
            // The server ignored the byte range and is sending the whole file.
            // Writing it here would land in the wrong place, so stop and retry.
            writeError = URLError(.cannotParseResponse)
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard status == 200 || status == 206 else { errorBody.append(data); return }
        guard writeError == nil else { return }
        buffer.append(data)
        if buffer.count >= 4 * 1024 * 1024 { flush() }
        if writeError != nil { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if status == 200 || status == 206 { flush() }
        if unreported > 0 { onBytes(unreported); unreported = 0 }
        let cont = continuation
        continuation = nil
        if let writeError { cont?.resume(throwing: writeError) }
        else if let error { cont?.resume(throwing: error) }
        else { cont?.resume(returning: status) }
    }

    private func flush() {
        guard !buffer.isEmpty else { return }
        let written = buffer.withUnsafeBytes { raw -> Int in
            var done = 0
            while done < raw.count {
                let n = pwrite(fd, raw.baseAddress! + done, raw.count - done, off_t(offset + Int64(done)))
                if n < 0 { return -1 }
                done += n
            }
            return done
        }
        if written < 0 {
            writeError = CocoaError(.fileWriteUnknown)
            return
        }
        offset += Int64(written)
        unreported += Int64(written)
        buffer.removeAll(keepingCapacity: true)
        let now = Date()
        if now.timeIntervalSince(lastReport) > 0.5 {
            lastReport = now
            onBytes(unreported)
            unreported = 0
        }
    }
}
