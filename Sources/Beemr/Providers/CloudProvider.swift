import CryptoKit
import Foundation

/// A file or folder at the destination.
struct RemoteItem: Hashable, Identifiable, Sendable, Codable {
    let id: String
    let name: String
    let isFolder: Bool
    let size: Int64?
    let md5: String?
    /// Set for shared drive roots and items inside a shared drive.
    let driveID: String?
    var webURL: URL?
}

/// A place the user can browse into, such as My Drive or a shared drive.
struct RemoteRoot: Hashable, Identifiable, Sendable, Codable {
    let id: String
    let name: String
    let isShared: Bool
}

/// Everything the engine needs from a storage service. Google Drive is the
/// first implementation; Dropbox can be added by conforming to this.
protocol CloudProvider: Sendable {
    var serviceName: String { get }
    /// Best chunk size for large uploads on this service.
    var preferredChunkSize: Int { get }

    func roots() async throws -> [RemoteRoot]
    func children(of folderID: String, driveID: String?) async throws -> [RemoteItem]
    func createFolder(named name: String, in parentID: String) async throws -> RemoteItem
    func folderURL(id: String) -> URL?

    /// Uploads one file. `resumeToken` lets an interrupted upload continue where
    /// it stopped; `onResumeToken` is called as soon as a new one exists so the
    /// engine can save it. `onProgress` receives total bytes sent so far.
    /// `lane` picks a separate connection pool so parallel files really travel
    /// over separate TCP connections instead of sharing one HTTP/2 connection.
    func upload(
        file: URL,
        size: Int64,
        name: String,
        parentID: String,
        resumeToken: String?,
        chunkSize: Int,
        lane: Int,
        onResumeToken: @escaping @Sendable (String) -> Void,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws -> UploadResult

    /// The checksum this service reports for files, computed from a local
    /// file, so duplicates can be confirmed. Drive uses MD5.
    func contentHash(of url: URL) throws -> String
}

extension CloudProvider {
    func contentHash(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var md5 = Insecure.MD5()
        while let data = try handle.read(upToCount: 8 * 1024 * 1024), !data.isEmpty { md5.update(data: data) }
        return md5.finalize().hex
    }
}

struct UploadResult: Sendable {
    let item: RemoteItem
    /// True when the checksum the service computed matches the bytes we read.
    let verified: Bool?
}

enum ProviderError: LocalizedError {
    case http(Int, String)
    case quotaExceeded
    case dailyLimitReached
    case notFound
    case sourceChanged

    var errorDescription: String? {
        switch self {
        case .http(let code, let msg):
            ProviderError.isMissingScope(code, msg) ? AuthError.noDriveAccess.localizedDescription : "The server said \(code): \(msg)"
        case .quotaExceeded: "The destination storage is full."
        case .dailyLimitReached: "Google's 750 GB daily upload limit was reached. Uploads can resume in about 24 hours."
        case .notFound: "The destination folder no longer exists."
        case .sourceChanged: "The file changed on disk while uploading."
        }
    }

    static func isMissingScope(_ code: Int, _ msg: String) -> Bool {
        code == 403 && (msg.localizedCaseInsensitiveContains("insufficient authentication scopes")
                        || msg.localizedCaseInsensitiveContains("insufficientPermissions") && msg.localizedCaseInsensitiveContains("scope"))
    }

    var needsSignInAgain: Bool {
        if case .http(let c, let m) = self { return Self.isMissingScope(c, m) }
        return false
    }

    var isFatalForRun: Bool {
        switch self {
        case .quotaExceeded, .dailyLimitReached: true
        case .http(let c, let m): Self.isMissingScope(c, m)
        default: false
        }
    }
}
