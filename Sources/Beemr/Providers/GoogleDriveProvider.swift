import CryptoKit
import Foundation

/// Google Drive API v3 implementation of `CloudProvider`.
///
/// Speed notes (see README "How it's fast"):
/// - Each lane has its own URLSession, so parallel files use separate TCP
///   connections. One shared session would multiplex everything over a single
///   HTTP/2 connection and cap throughput on high-latency links.
/// - Big files use resumable uploads in large chunks (a multiple of 256 KiB).
/// - Small files go up in one multipart request, saving a round trip each.
/// - 429, 5xx and rate-limit 403s are retried with exponential backoff and jitter.
final class GoogleDriveProvider: CloudProvider, @unchecked Sendable {
    let serviceName = "Google Drive"
    let preferredChunkSize = 32 * 1024 * 1024
    static let multipartLimit: Int64 = 5 * 1024 * 1024

    private let tokens: TokenStore
    let throttle: ThrottleCounter
    private let sessions: [URLSession]
    private let api = "https://www.googleapis.com/drive/v3"
    private let uploadAPI = "https://www.googleapis.com/upload/drive/v3"
    private let fileFields = "id,name,mimeType,size,md5Checksum,driveId,webViewLink"

    init(tokens: TokenStore, throttle: ThrottleCounter = ThrottleCounter(), lanes: Int = 12) {
        self.tokens = tokens
        self.throttle = throttle
        sessions = (0..<max(1, lanes)).map { _ in
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 180
            config.timeoutIntervalForResource = 60 * 60 * 24
            config.httpMaximumConnectionsPerHost = 4
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.urlCache = nil
            // Mark the traffic as something the user is actively waiting on, so
            // macOS and Wi-Fi (WMM) don't treat it as low-priority background data.
            config.networkServiceType = .responsiveData
            config.allowsExpensiveNetworkAccess = true
            config.allowsConstrainedNetworkAccess = true
            return URLSession(configuration: config)
        }
    }

    // MARK: Browsing

    func roots() async throws -> [RemoteRoot] {
        var result = [RemoteRoot(id: "root", name: "My Drive", isShared: false)]
        var pageToken: String?
        repeat {
            var comps = URLComponents(string: "\(api)/drives")!
            comps.queryItems = [.init(name: "pageSize", value: "100")]
            if let pageToken { comps.queryItems?.append(.init(name: "pageToken", value: pageToken)) }
            let json = try await jsonRequest(URLRequest(url: comps.url!))
            for d in json["drives"] as? [[String: Any]] ?? [] {
                if let id = d["id"] as? String, let name = d["name"] as? String {
                    result.append(RemoteRoot(id: id, name: name, isShared: true))
                }
            }
            pageToken = json["nextPageToken"] as? String
        } while pageToken != nil
        return result
    }

    func children(of folderID: String, driveID: String?) async throws -> [RemoteItem] {
        var items: [RemoteItem] = []
        var pageToken: String?
        repeat {
            var comps = URLComponents(string: "\(api)/files")!
            comps.queryItems = [
                .init(name: "q", value: "'\(folderID)' in parents and trashed = false"),
                .init(name: "fields", value: "nextPageToken,files(\(fileFields))"),
                .init(name: "pageSize", value: "1000"),
                .init(name: "supportsAllDrives", value: "true"),
                .init(name: "includeItemsFromAllDrives", value: "true"),
                .init(name: "orderBy", value: "folder,name"),
            ]
            if let driveID {
                comps.queryItems? += [.init(name: "corpora", value: "drive"), .init(name: "driveId", value: driveID)]
            }
            if let pageToken { comps.queryItems?.append(.init(name: "pageToken", value: pageToken)) }
            let json = try await jsonRequest(URLRequest(url: comps.url!))
            for f in json["files"] as? [[String: Any]] ?? [] { if let item = Self.item(from: f) { items.append(item) } }
            pageToken = json["nextPageToken"] as? String
        } while pageToken != nil
        return items
    }

    func createFolder(named name: String, in parentID: String) async throws -> RemoteItem {
        var req = URLRequest(url: URL(string: "\(api)/files?supportsAllDrives=true&fields=\(fileFields)")!)
        req.httpMethod = "POST"
        req.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "name": name,
            "mimeType": "application/vnd.google-apps.folder",
            "parents": [parentID],
        ])
        let json = try await jsonRequest(req)
        guard let item = Self.item(from: json) else { throw ProviderError.http(0, "Folder response was empty") }
        return item
    }

    func folderURL(id: String) -> URL? {
        id == "root" ? URL(string: "https://drive.google.com/drive/my-drive")
            : URL(string: "https://drive.google.com/drive/folders/\(id)")
    }

    // MARK: Uploading

    func upload(
        file: URL, size: Int64, name: String, parentID: String,
        resumeToken: String?, chunkSize: Int, lane: Int,
        onResumeToken: @escaping @Sendable (String) -> Void,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws -> UploadResult {
        let session = sessions[lane % sessions.count]
        let mime = FileKind.mimeType(for: file)
        if size <= Self.multipartLimit {
            return try await multipartUpload(file: file, name: name, parentID: parentID, mime: mime, session: session, onProgress: onProgress)
        }
        return try await resumableUpload(
            file: file, size: size, name: name, parentID: parentID, mime: mime,
            sessionURL: resumeToken.flatMap(URL.init(string:)), chunkSize: chunkSize, session: session,
            onResumeToken: onResumeToken, onProgress: onProgress)
    }

    private func multipartUpload(
        file: URL, name: String, parentID: String, mime: String, session: URLSession,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws -> UploadResult {
        let content = try Data(contentsOf: file, options: .mappedIfSafe)
        let localMD5 = Insecure.MD5.hash(data: content).hex
        let boundary = "beemr-\(UUID().uuidString)"
        let meta = try JSONSerialization.data(withJSONObject: ["name": name, "parents": [parentID]])
        var body = Data()
        body.append("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".data(using: .utf8)!)
        body.append(meta)
        body.append("\r\n--\(boundary)\r\nContent-Type: \(mime)\r\n\r\n".data(using: .utf8)!)
        body.append(content)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        var req = URLRequest(url: URL(string: "\(uploadAPI)/files?uploadType=multipart&supportsAllDrives=true&fields=\(fileFields)")!)
        req.httpMethod = "POST"
        req.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (data, _) = try await send(req, body: body, session: session)
        onProgress(Int64(content.count))
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard let item = Self.item(from: json) else { throw ProviderError.http(0, "Upload response was empty") }
        return UploadResult(item: item, verified: item.md5.map { $0 == localMD5 })
    }

    private func resumableUpload(
        file: URL, size: Int64, name: String, parentID: String, mime: String,
        sessionURL existing: URL?, chunkSize: Int, session: URLSession,
        onResumeToken: @escaping @Sendable (String) -> Void,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws -> UploadResult {
        // Chunks must be a multiple of 256 KiB except the last one.
        let quantum = 256 * 1024
        let chunk = max(quantum, (chunkSize / quantum) * quantum)
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let hasher = StreamingMD5(handle: handle)

        var sessionURL = existing
        var offset: Int64 = 0

        // Ask Google how much of an earlier attempt it already has.
        if let url = sessionURL {
            switch try await queryStatus(url, size: size, session: session) {
            case .complete(let item):
                hasher.finish(upTo: size)
                return UploadResult(item: item, verified: item.md5.map { $0 == hasher.hex })
            case .partial(let have): offset = have
            case .expired: sessionURL = nil
            }
        }
        if sessionURL == nil {
            sessionURL = try await startSession(name: name, parentID: parentID, mime: mime, size: size, session: session)
            onResumeToken(sessionURL!.absoluteString)
            offset = 0
        }
        guard var url = sessionURL else { throw ProviderError.http(0, "No upload session") }
        onProgress(offset)

        var failures = 0
        while true {
            try Task.checkCancellation()
            let length = Int(min(Int64(chunk), size - offset))
            try handle.seek(toOffset: UInt64(offset))
            guard let data = try handle.read(upToCount: length), data.count == length else {
                throw ProviderError.sourceChanged
            }
            hasher.feed(data, at: offset)

            var req = URLRequest(url: url)
            req.httpMethod = "PUT"
            req.setValue("bytes \(offset)-\(offset + Int64(length) - 1)/\(size)", forHTTPHeaderField: "Content-Range")
            req.setValue(mime, forHTTPHeaderField: "Content-Type")
            let base = offset
            let delegate = TaskDelegate { sent in onProgress(base + sent) }

            do {
                let (respData, resp) = try await session.upload(for: req, from: data, delegate: delegate)
                let http = resp as! HTTPURLResponse
                switch http.statusCode {
                case 200, 201:
                    onProgress(size)
                    let json = (try? JSONSerialization.jsonObject(with: respData)) as? [String: Any] ?? [:]
                    guard let item = Self.item(from: json) else { throw ProviderError.http(http.statusCode, "Upload response was empty") }
                    hasher.finish(upTo: size)
                    return UploadResult(item: item, verified: item.md5.map { $0 == hasher.hex })
                case 308:
                    offset = Self.rangeEnd(http).map { $0 + 1 } ?? 0
                    failures = 0
                case 404, 410:
                    // Session expired (they last about a week). Start over.
                    url = try await startSession(name: name, parentID: parentID, mime: mime, size: size, session: session)
                    onResumeToken(url.absoluteString)
                    offset = 0
                default:
                    let reason = Self.errorReason(respData)
                    try classifyFatal(http.statusCode, reason: reason)
                    throw RetryableError.status(http.statusCode)
                }
            } catch let error where Self.isRetryable(error) {
                if case RetryableError.status(let code) = error, code == 429 || code == 403 { throttle.record() }
                failures += 1
                if failures > 10 { throw error }
                if !NetworkWatch.shared.isOnline { await NetworkWatch.shared.waitUntilOnline() }
                try await Task.sleep(for: .seconds(Self.backoff(failures)))
                switch try await queryStatus(url, size: size, session: session) {
                case .complete(let item):
                    hasher.finish(upTo: size)
                    return UploadResult(item: item, verified: item.md5.map { $0 == hasher.hex })
                case .partial(let have): offset = have
                case .expired:
                    url = try await startSession(name: name, parentID: parentID, mime: mime, size: size, session: session)
                    onResumeToken(url.absoluteString)
                    offset = 0
                }
                onProgress(offset)
            }
        }
    }

    private func startSession(name: String, parentID: String, mime: String, size: Int64, session: URLSession) async throws -> URL {
        var req = URLRequest(url: URL(string: "\(uploadAPI)/files?uploadType=resumable&supportsAllDrives=true&fields=\(fileFields)")!)
        req.httpMethod = "POST"
        req.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue(mime, forHTTPHeaderField: "X-Upload-Content-Type")
        req.setValue(String(size), forHTTPHeaderField: "X-Upload-Content-Length")
        let body = try JSONSerialization.data(withJSONObject: ["name": name, "parents": [parentID]])
        let (_, http) = try await send(req, body: body, session: session)
        guard let loc = http.value(forHTTPHeaderField: "Location"), let url = URL(string: loc) else {
            throw ProviderError.http(http.statusCode, "No upload session returned")
        }
        return url
    }

    private enum SessionStatus { case complete(RemoteItem), partial(Int64), expired }

    private func queryStatus(_ url: URL, size: Int64, session: URLSession) async throws -> SessionStatus {
        var attempt = 0
        while true {
            attempt += 1
            var req = URLRequest(url: url)
            req.httpMethod = "PUT"
            req.setValue("bytes */\(size)", forHTTPHeaderField: "Content-Range")
            do {
                let (data, resp) = try await session.upload(for: req, from: Data(), delegate: TaskDelegate(nil))
                let http = resp as! HTTPURLResponse
                switch http.statusCode {
                case 200, 201:
                    let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
                    if let item = Self.item(from: json) { return .complete(item) }
                    return .expired
                case 308: return .partial(Self.rangeEnd(http).map { $0 + 1 } ?? 0)
                case 404, 410: return .expired
                default: throw RetryableError.status(http.statusCode)
                }
            } catch let error where Self.isRetryable(error) && attempt < 8 {
                if !NetworkWatch.shared.isOnline { await NetworkWatch.shared.waitUntilOnline() }
                try await Task.sleep(for: .seconds(Self.backoff(attempt)))
            }
        }
    }

    // MARK: Plumbing

    private enum RetryableError: Error { case status(Int) }

    /// Sends an authorized request, retrying rate limits, server errors and
    /// dropped connections.
    private func send(_ request: URLRequest, body: Data? = nil, session: URLSession? = nil) async throws -> (Data, HTTPURLResponse) {
        let session = session ?? sessions[0]
        var attempt = 0
        var refreshed = false
        while true {
            attempt += 1
            var req = request
            req.setValue("Bearer \(try await tokens.accessToken())", forHTTPHeaderField: "Authorization")
            do {
                let (data, resp): (Data, URLResponse)
                if let body {
                    (data, resp) = try await session.upload(for: req, from: body, delegate: TaskDelegate(nil))
                } else {
                    (data, resp) = try await session.data(for: req, delegate: TaskDelegate(nil))
                }
                let http = resp as! HTTPURLResponse
                if (200..<300).contains(http.statusCode) { return (data, http) }
                if http.statusCode == 401, !refreshed {
                    refreshed = true
                    _ = try await tokens.accessToken(forceRefresh: true)
                    continue
                }
                if http.statusCode == 404 { throw ProviderError.notFound }
                let reason = Self.errorReason(data)
                try classifyFatal(http.statusCode, reason: reason)
                if http.statusCode == 429 || http.statusCode == 403 { throttle.record() }
                if Self.isRetryableStatus(http.statusCode, reason: reason), attempt < 9 {
                    try await Task.sleep(for: .seconds(Self.backoff(attempt)))
                    continue
                }
                throw ProviderError.http(http.statusCode, reason.message)
            } catch let error as URLError where Self.isRetryable(error) && attempt < 9 {
                if !NetworkWatch.shared.isOnline { await NetworkWatch.shared.waitUntilOnline() }
                try await Task.sleep(for: .seconds(Self.backoff(attempt)))
            }
        }
    }

    private func jsonRequest(_ req: URLRequest) async throws -> [String: Any] {
        let (data, _) = try await send(req)
        return (try JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private func classifyFatal(_ status: Int, reason: (reason: String, message: String)) throws {
        guard status == 403 else { return }
        let r = reason.reason, m = reason.message.lowercased()
        if r == "storageQuotaExceeded" || r == "quotaExceeded" && m.contains("storage") { throw ProviderError.quotaExceeded }
        if r == "uploadLimitExceeded" || m.contains("upload limit") { throw ProviderError.dailyLimitReached }
        if r == "insufficientFilePermissions" || r == "forbidden" { throw ProviderError.http(403, reason.message) }
    }

    private static func errorReason(_ data: Data) -> (reason: String, message: String) {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let err = json?["error"] as? [String: Any]
        let first = (err?["errors"] as? [[String: Any]])?.first
        return (first?["reason"] as? String ?? "", err?["message"] as? String ?? "Unknown error")
    }

    private static func isRetryableStatus(_ code: Int, reason: (reason: String, message: String)) -> Bool {
        if code == 429 || (500...599).contains(code) || code == 408 { return true }
        if code == 403 { return ["rateLimitExceeded", "userRateLimitExceeded", "backendError"].contains(reason.reason) }
        return false
    }

    private static func isRetryable(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        if case RetryableError.status(let code) = error {
            return code == 429 || code == 403 || code == 408 || (500...599).contains(code)
        }
        if let urlError = error as? URLError {
            return urlError.code != .cancelled && urlError.code != .userAuthenticationRequired
        }
        return false
    }

    /// Exponential backoff with full jitter, capped at 64 seconds.
    private static func backoff(_ attempt: Int) -> Double {
        let cap = min(64.0, pow(2.0, Double(attempt)) * 0.5)
        return Double.random(in: cap / 2...cap)
    }

    private static func rangeEnd(_ http: HTTPURLResponse) -> Int64? {
        guard let range = http.value(forHTTPHeaderField: "Range"),
              let last = range.split(separator: "-").last else { return nil }
        return Int64(last)
    }

    static func item(from f: [String: Any]) -> RemoteItem? {
        guard let id = f["id"] as? String, let name = f["name"] as? String else { return nil }
        let isFolder = (f["mimeType"] as? String) == "application/vnd.google-apps.folder"
        return RemoteItem(
            id: id, name: name, isFolder: isFolder,
            size: (f["size"] as? String).flatMap(Int64.init),
            md5: f["md5Checksum"] as? String,
            driveID: f["driveId"] as? String,
            webURL: (f["webViewLink"] as? String).flatMap(URL.init(string:)))
    }
}

/// Per-request delegate: reports upload progress (throttled) and stops
/// URLSession from treating Google's "308 Resume Incomplete" as a redirect.
private final class TaskDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let progress: (@Sendable (Int64) -> Void)?
    private var lastReport = Date.distantPast

    init(_ progress: (@Sendable (Int64) -> Void)?) { self.progress = progress }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard let progress else { return }
        let now = Date()
        if now.timeIntervalSince(lastReport) > 0.5 || totalBytesSent == totalBytesExpectedToSend {
            lastReport = now
            progress(totalBytesSent)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

/// MD5 of the file computed from the same bytes we send, so the checksum Google
/// returns proves the upload is byte-for-byte identical without a second read.
private final class StreamingMD5 {
    private var md5 = Insecure.MD5()
    private var hashedUpTo: Int64 = 0
    private let handle: FileHandle
    private(set) var hex = ""

    init(handle: FileHandle) { self.handle = handle }

    func feed(_ data: Data, at offset: Int64) {
        if offset > hashedUpTo { catchUp(to: offset) }
        let end = offset + Int64(data.count)
        guard end > hashedUpTo else { return }
        let skip = Int(hashedUpTo - offset)
        md5.update(data: data.dropFirst(skip))
        hashedUpTo = end
    }

    func finish(upTo size: Int64) {
        if hashedUpTo < size { catchUp(to: size) }
        hex = md5.finalize().hex
    }

    /// Hashes bytes the server already had from an earlier run.
    private func catchUp(to target: Int64) {
        let saved = (try? handle.offset()) ?? 0
        try? handle.seek(toOffset: UInt64(hashedUpTo))
        while hashedUpTo < target {
            let n = Int(min(8 * 1024 * 1024, target - hashedUpTo))
            guard let d = try? handle.read(upToCount: n), !d.isEmpty else { break }
            md5.update(data: d)
            hashedUpTo += Int64(d.count)
        }
        try? handle.seek(toOffset: saved)
    }
}

extension Digest {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}
