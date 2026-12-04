import Foundation

/// Mirrors the local folder structure at the destination. Looks up which
/// folders already exist (so duplicate checks can see their files) and creates
/// missing ones exactly once, even when many uploads ask at the same moment.
actor RemoteTree {
    let provider: CloudProvider
    let driveID: String?
    /// relative dir ("" is the top) → remote folder id, for folders that exist.
    private var known: [String: String]
    /// Listings of existing folders, keyed by relative dir.
    private(set) var listings: [String: [RemoteItem]] = [:]
    private var creating: [String: Task<String, Error>] = [:]
    private let topName: String?
    private let baseFolderID: String

    /// `topFolderID` is nil when the top folder still has to be created as
    /// `topName` inside `baseFolderID`.
    init(provider: CloudProvider, topFolderID: String?, topName: String?, baseFolderID: String, driveID: String?) {
        self.provider = provider
        self.driveID = driveID
        self.topName = topName
        self.baseFolderID = baseFolderID
        known = [:]
        if let topFolderID { known[""] = topFolderID }
    }

    var topID: String? { known[""] }

    /// Walks the local dirs top-down and lists every remote folder that
    /// already exists. Folders that don't exist yet have nothing to compare.
    func discover(dirs: Set<String>, progress: @Sendable (Int, Int) -> Void) async throws {
        var all = Set<String>([""])
        for d in dirs where !d.isEmpty {
            var path = ""
            for part in d.split(separator: "/") {
                path = path.isEmpty ? String(part) : path + "/" + part
                all.insert(path)
            }
        }
        let ordered = all.sorted { depth($0) == depth($1) ? $0 < $1 : depth($0) < depth($1) }
        var done = 0
        for dir in ordered {
            done += 1
            progress(done, ordered.count)
            guard let id = known[dir] else { continue } // parent missing, so this is missing too
            let items = try await provider.children(of: id, driveID: driveID)
            listings[dir] = items
            for folder in items where folder.isFolder {
                let childPath = dir.isEmpty ? folder.name : dir + "/" + folder.name
                if all.contains(childPath), known[childPath] == nil { known[childPath] = folder.id }
            }
        }
    }

    func existing(in dir: String) -> [RemoteItem] { listings[dir] ?? [] }

    /// Remote folder id for a relative dir, creating it and its parents as needed.
    func folderID(for dir: String) async throws -> String {
        if let id = known[dir] { return id }
        if let running = creating[dir] { return try await running.value }
        let task: Task<String, Error>
        if dir.isEmpty {
            let name = topName ?? "Upload"
            let base = baseFolderID
            task = Task { try await self.provider.createFolder(named: name, in: base).id }
        } else {
            let parts = dir.split(separator: "/")
            let parentDir = parts.dropLast().joined(separator: "/")
            let name = String(parts.last ?? "")
            task = Task {
                let parentID = try await self.folderID(for: parentDir)
                return try await self.provider.createFolder(named: name, in: parentID).id
            }
        }
        creating[dir] = task
        do {
            let id = try await task.value
            known[dir] = id
            creating[dir] = nil
            return id
        } catch {
            creating[dir] = nil
            throw error
        }
    }

    private func depth(_ s: String) -> Int { s.isEmpty ? 0 : s.split(separator: "/").count }
}
