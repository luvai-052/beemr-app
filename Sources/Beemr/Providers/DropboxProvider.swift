import CryptoKit
import Foundation

/// Dropbox API v2 implementation of `CloudProvider`, for uploading to a folder
/// someone shared with your Dropbox account.
///
/// IDs are Dropbox paths ("" is the top of your Dropbox). Small files go up in
/// one request; big ones use an upload session in large chunks that can resume
/// after a dropped connection or a restart. Dropbox's own content hash is
/// computed from the bytes sent and compared with what Dropbox stored.
final class DropboxProvider: CloudProvider, @unchecked Sendable {
    let serviceName = "Dropbox"
    let preferredChunkSize = 64 * 1024 * 1024
    static let singleRequestLimit: Int64 = 8 * 1024 * 1024
    /// Dropbox accepts at most 150 MB per request.
    static let maxChunk = 148 * 1024 * 1024
    static let block = 4 * 1024 * 1024

    let tokens: DropboxTokenStore
    let throttle: ThrottleCounter
    let sessions: [URLSession]
    private let api = "https://api.dropboxapi.com/2"
    private let content = "https://content.dropboxapi.com/2"

    init(tokens: DropboxTokenStore, throttle: ThrottleCounter = ThrottleCounter(), lanes: Int = 12) {
        self.tokens = tokens
        self.throttle = throttle
        sessions = (0..<max(1, lanes)).map { _ in
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 300
            config.timeoutIntervalForResource = 60 * 60 * 24
            config.httpMaximumConnectionsPerHost = 4
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.urlCache = nil
            config.networkServiceType = .responsiveData
            return URLSession(configuration: config)
        }
    }

    // MARK: Browsing

    func roots() async throws -> [RemoteRoot] { [RemoteRoot(id: "", name: "Dropbox", isShared: false)] }

    func children(of folderID: String, driveID: String?) async throws -> [RemoteItem] {
        var result: [RemoteItem] = []
        var json = try await rpc("files/list_folder", ["path": folderID, "limit": 2000])
        while true {
            for e in json["entries"] as? [[String: Any]] ?? [] {
                if let item = Self.item(from: e) { result.append(item) }
            }
            guard json["has_more"] as? Bool == true, let cursor = json["cursor"] as? String else { break }
            json = try await rpc("files/list_folder/continue", ["cursor": cursor])
        }
        return result
    }

    func createFolder(named name: String, in parentID: String) async throws -> RemoteItem {
        let path = parentID + "/" + name
        do {
            let json = try await rpc("files/create_folder_v2", ["path": path, "autorename": false])
            if let meta = json["metadata"] as? [String: Any], var item = Self.item(from: meta) {
                item = RemoteItem(id: item.id, name: item.name, isFolder: true, size: nil, md5: nil, driveID: nil, webURL: item.webURL)
                return item
            }
        } catch DropboxError.api(let summary) where summary.hasPrefix("path/conflict") {
            // Made by a parallel upload a moment ago: use it.
            let json = try await rpc("files/get_metadata", ["path": path])
            if let item = Self.item(from: json), item.isFolder { return item }
        }
        throw ProviderError.http(0, "Couldn't create the folder \(name) in Dropbox")
    }

    func folderURL(id: String) -> URL? {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        return URL(string: "https://www.dropbox.com/home" + encoded)
    }

    func contentHash(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let hasher = DropboxContentHasher()
        while let data = try handle.read(upToCount: Self.block * 2), !data.isEmpty { hasher.update(data) }
        return hasher.finalize()
    }

    // MARK: Shared links

    /// Turns a shared folder link into a destination you can upload to. The
    /// folder must be shared with this Dropbox account (with edit access); if
    /// it was shared but not added yet, it is added to your Dropbox here.
    func resolveSharedFolder(link: String) async throws -> Destination {
        let url = link.trimmingCharacters(in: .whitespacesAndNewlines)
        let meta: [String: Any]
        do {
            meta = try await rpc("sharing/get_shared_link_metadata", ["url": url])
        } catch DropboxError.api(let s) where s.hasPrefix("shared_link_not_found") || s.hasPrefix("shared_link_access_denied") {
            throw DropboxError.message("That link doesn't open for this Dropbox account. Check it's the full link, and that it isn't password protected.")
        }
        guard meta[".tag"] as? String == "folder" else {
            throw DropboxError.message("That link is to a file, not a folder. Ask for the folder's link.")
        }
        let name = meta["name"] as? String ?? "Shared folder"

        var path = meta["path_lower"] as? String
        if path == nil {
            path = try await mountInvitedFolder(named: name)
        }
        guard let lower = path else {
            throw DropboxError.message("Your Dropbox account doesn't have this folder yet. Ask the client to share \u{201C}\(name)\u{201D} with your Dropbox email with \u{201C}Can edit\u{201D}, then try again.")
        }
        let info = try await rpc("files/get_metadata", ["path": lower])
        let display = info["path_display"] as? String ?? lower
        let parts = display.split(separator: "/").map(String.init)
        return Destination(
            root: RemoteRoot(id: "", name: "Dropbox", isShared: false),
            folder: RemoteItem(id: display, name: parts.last ?? name, isFolder: true, size: nil, md5: nil, driveID: nil,
                               webURL: folderURL(id: display)),
            path: ["Dropbox"] + parts,
            service: Destination.dropbox)
    }

    /// A folder shared with you that you haven't added to your Dropbox yet.
    private func mountInvitedFolder(named name: String) async throws -> String? {
        var json = try await rpc("sharing/list_mountable_folders", ["limit": 1000])
        var match: [String: Any]?
        while match == nil {
            match = (json["entries"] as? [[String: Any]] ?? []).first { ($0["name"] as? String)?.lowercased() == name.lowercased() }
            guard match == nil, let cursor = json["cursor"] as? String else { break }
            json = try await rpc("sharing/list_mountable_folders/continue", ["cursor": cursor])
        }
        guard let id = match?["shared_folder_id"] as? String else { return nil }
        if match?["access_type"].flatMap({ ($0 as? [String: Any])?[".tag"] as? String }) == "viewer" {
            throw DropboxError.message("\u{201C}\(name)\u{201D} is shared with you as view only. Ask the client for \u{201C}Can edit\u{201D} access.")
        }
        let mounted = try await rpc("sharing/mount_folder", ["shared_folder_id": id])
        return mounted["path_lower"] as? String
    }

    // MARK: Upload

    func upload(
        file: URL, size: Int64, name: String, parentID: String,
        resumeToken: String?, chunkSize: Int, lane: Int,
        onResumeToken: @escaping @Sendable (String) -> Void,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws -> UploadResult {
        let session = sessions[lane % sessions.count]
        let path = parentID + "/" + name
        if size <= Self.singleRequestLimit {
            let data = try Data(contentsOf: file, options: .mappedIfSafe)
            guard Int64(data.count) == size else { throw ProviderError.sourceChanged }
            let hasher = DropboxContentHasher()
            hasher.update(data)
            let local = hasher.finalize()
            let (resp, _) = try await send(url: "\(content)/files/upload", arg: commit(path), body: data, session: session,
                                           progress: onProgress)
            onProgress(size)
            return try result(resp, local: local)
        }

        let chunk = max(Self.block, min(Self.maxChunk, (chunkSize / Self.block) * Self.block))
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let hasher = DropboxContentHasher()
        var hashedUpTo: Int64 = 0

        // "sessionID:offset" from an earlier attempt.
        var sessionID: String?
        var offset: Int64 = 0
        if let token = resumeToken, let colon = token.lastIndex(of: ":") {
            sessionID = String(token[..<colon])
            offset = Int64(token[token.index(after: colon)...]) ?? 0
        }

        func hashUpTo(_ target: Int64) throws {
            guard hashedUpTo < target else { return }
            try handle.seek(toOffset: UInt64(hashedUpTo))
            while hashedUpTo < target {
                let n = Int(min(Int64(Self.block), target - hashedUpTo))
                guard let d = try handle.read(upToCount: n), !d.isEmpty else { throw ProviderError.sourceChanged }
                hasher.update(d)
                hashedUpTo += Int64(d.count)
            }
        }

        if sessionID == nil {
            let (json, _) = try await send(url: "\(content)/files/upload_session/start", arg: ["close": false],
                                           body: Data(), session: session)
            sessionID = json["session_id"] as? String
            guard let id = sessionID else { throw ProviderError.http(0, "Dropbox didn't start an upload session") }
            offset = 0
            onResumeToken("\(id):0")
        }
        onProgress(offset)

        while true {
            try Task.checkCancellation()
            guard let id = sessionID else { throw ProviderError.http(0, "No upload session") }
            try hashUpTo(offset)
            let length = Int(min(Int64(chunk), size - offset))
            let last = offset + Int64(length) == size
            try handle.seek(toOffset: UInt64(offset))
            guard let data = try handle.read(upToCount: length), data.count == length else { throw ProviderError.sourceChanged }

            let cursor: [String: Any] = ["session_id": id, "offset": offset]
            let base = offset
            do {
                if last {
                    let (json, _) = try await send(url: "\(content)/files/upload_session/finish",
                                                   arg: ["cursor": cursor, "commit": commit(path)],
                                                   body: data, session: session, progress: { onProgress(base + $0) })
                    hasher.update(data)
                    hashedUpTo += Int64(data.count)
                    onProgress(size)
                    return try result(json, local: hasher.finalize())
                }
                _ = try await send(url: "\(content)/files/upload_session/append_v2",
                                   arg: ["cursor": cursor, "close": false],
                                   body: data, session: session, progress: { onProgress(base + $0) })
                hasher.update(data)
                hashedUpTo += Int64(data.count)
                offset += Int64(length)
                onResumeToken("\(id):\(offset)")
            } catch DropboxError.incorrectOffset(let correct) {
                // Dropbox already has more (or less) than we thought: continue from there.
                offset = correct
                if correct < hashedUpTo { hasher.reset(); hashedUpTo = 0 }
                onResumeToken("\(id):\(offset)")
            } catch DropboxError.api(let s) where s.hasPrefix("lookup_failed/not_found") || s.hasPrefix("lookup_failed/closed")
                        || s.hasPrefix("not_found") || s.hasPrefix("closed") {
                // Session expired (they last a week). Start over.
                let (json, _) = try await send(url: "\(content)/files/upload_session/start", arg: ["close": false],
                                               body: Data(), session: session)
                sessionID = json["session_id"] as? String
                offset = 0
                hasher.reset(); hashedUpTo = 0
                if let id = sessionID { onResumeToken("\(id):0") }
                onProgress(0)
            }
        }
    }

    /// "add" never replaces a file: a same-named different file gets " (1)".
    private func commit(_ path: String) -> [String: Any] {
        ["path": path, "mode": "add", "autorename": true, "mute": true]
    }

    private func result(_ json: [String: Any], local: String) throws -> UploadResult {
        guard let item = Self.item(from: json) else { throw ProviderError.http(0, "Upload response was empty") }
        return UploadResult(item: item, verified: item.md5.map { $0 == local })
    }

    // MARK: Requests

    private func rpc(_ endpoint: String, _ body: [String: Any]) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: "\(api)/\(endpoint)")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let data = try JSONSerialization.data(withJSONObject: body)
        return try await perform(req, body: data, session: sessions[0], progress: nil)
    }

    private func send(url: String, arg: [String: Any], body: Data, session: URLSession,
                      progress: (@Sendable (Int64) -> Void)? = nil) async throws -> ([String: Any], Int) {
        var req = URLRequest(url: URL(string: url)!)
        req.httpMethod = "POST"
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.setValue(try Self.headerJSON(arg), forHTTPHeaderField: "Dropbox-API-Arg")
        return (try await perform(req, body: body, session: session, progress: progress), body.count)
    }

    /// Sends with auth, retrying rate limits ("too many write operations" is
    /// common when many files finish at once), server errors and dropped connections.
    private func perform(_ request: URLRequest, body: Data, session: URLSession,
                         progress: (@Sendable (Int64) -> Void)?) async throws -> [String: Any] {
        var attempt = 0
        var refreshed = false
        while true {
            attempt += 1
            var req = request
            req.setValue("Bearer \(try await tokens.accessToken())", forHTTPHeaderField: "Authorization")
            do {
                let (data, resp) = try await session.upload(for: req, from: body, delegate: TaskDelegate(progress))
                let http = resp as! HTTPURLResponse
                let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
                switch http.statusCode {
                case 200..<300:
                    return json
                case 401 where !refreshed:
                    refreshed = true
                    _ = try await tokens.accessToken(forceRefresh: true)
                    continue
                case 409:
                    throw Self.apiError(json)
                case 429, 500...599:
                    throttle.record()
                    if attempt >= 10 { throw ProviderError.http(http.statusCode, "Dropbox is busy. Try again in a minute.") }
                    let wait = http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? GoogleDriveProvider.backoff(attempt)
                    try await Task.sleep(for: .seconds(min(60, max(wait, GoogleDriveProvider.backoff(attempt)))))
                    continue
                default:
                    let message = json["error_summary"] as? String ?? String(data: data, encoding: .utf8) ?? "Unknown error"
                    throw ProviderError.http(http.statusCode, message)
                }
            } catch let error as URLError where error.code != .cancelled && attempt < 9 {
                if !NetworkWatch.shared.isOnline { await NetworkWatch.shared.waitUntilOnline() }
                try await Task.sleep(for: .seconds(GoogleDriveProvider.backoff(attempt)))
            }
        }
    }

    private static func apiError(_ json: [String: Any]) -> Error {
        let summary = json["error_summary"] as? String ?? "unknown"
        if summary.contains("insufficient_space") { return ProviderError.quotaExceeded }
        if summary.contains("no_write_permission") {
            return DropboxError.message("You can only view this Dropbox folder. Ask for \u{201C}Can edit\u{201D} access.")
        }
        if summary.contains("incorrect_offset"),
           let err = json["error"] as? [String: Any] {
            let inner = (err["lookup_failed"] as? [String: Any]) ?? err
            if let correct = (inner["correct_offset"] as? NSNumber)?.int64Value { return DropboxError.incorrectOffset(correct) }
        }
        if summary.hasPrefix("path/not_found") || summary.hasPrefix("path_lookup/not_found") { return ProviderError.notFound }
        return DropboxError.api(summary)
    }

    /// Dropbox-API-Arg must be ASCII: anything else is written as \uXXXX.
    static func headerJSON(_ object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
        let text = String(decoding: data, as: UTF8.self)
        var out = ""
        for unit in text.utf16 {
            if unit < 0x80 { out.unicodeScalars.append(Unicode.Scalar(unit)!) } else { out += String(format: "\\u%04x", unit) }
        }
        return out
    }

    static func item(from e: [String: Any]) -> RemoteItem? {
        guard let name = e["name"] as? String, let path = e["path_display"] as? String ?? e["path_lower"] as? String else { return nil }
        let tag = e[".tag"] as? String
        let isFolder = tag == "folder"
        let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        return RemoteItem(
            id: path, name: name, isFolder: isFolder,
            size: (e["size"] as? NSNumber)?.int64Value,
            md5: e["content_hash"] as? String,
            driveID: nil,
            webURL: URL(string: "https://www.dropbox.com/home" + (isFolder ? encoded : (encoded as NSString).deletingLastPathComponent)))
    }
}

enum DropboxError: LocalizedError {
    case api(String)
    case incorrectOffset(Int64)
    case message(String)

    var errorDescription: String? {
        switch self {
        case .api(let s): "Dropbox said: \(s)"
        case .incorrectOffset: "Dropbox lost track of the upload position."
        case .message(let m): m
        }
    }
}

/// Dropbox's content hash: SHA-256 of each 4 MB block, then SHA-256 of those.
final class DropboxContentHasher {
    private var blockHashes = Data()
    private var current = SHA256()
    private var inBlock = 0

    func update(_ data: Data) {
        var rest = data[...]
        while !rest.isEmpty {
            let take = min(DropboxProvider.block - inBlock, rest.count)
            current.update(data: rest.prefix(take))
            inBlock += take
            rest = rest.dropFirst(take)
            if inBlock == DropboxProvider.block { closeBlock() }
        }
    }

    func reset() {
        blockHashes = Data()
        current = SHA256()
        inBlock = 0
    }

    func finalize() -> String {
        if inBlock > 0 { closeBlock() }
        return SHA256.hash(data: blockHashes).hex
    }

    private func closeBlock() {
        blockHashes.append(contentsOf: current.finalize())
        current = SHA256()
        inBlock = 0
    }
}
