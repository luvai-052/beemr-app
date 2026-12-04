import Foundation

/// Remembers upload sessions on disk so an upload interrupted by sleep, a
/// dropped connection, an unplugged SSD or quitting the app continues from the
/// last confirmed byte. Google keeps a session for about a week.
actor ResumeStore {
    static let shared = ResumeStore()

    private struct Entry: Codable { var token: String; var saved: Date }
    private var entries: [String: Entry] = [:]
    private let url = AppConfig.supportDirectory.appendingPathComponent("resume.json")

    init() {
        if let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode([String: Entry].self, from: data) {
            let cutoff = Date().addingTimeInterval(-6 * 24 * 3600)
            entries = saved.filter { $0.value.saved > cutoff }
        }
    }

    static func key(destination: String, file: LocalFile) -> String {
        "\(destination)|\(file.relativePath)|\(file.size)|\(Int(file.modified.timeIntervalSince1970))"
    }

    func token(for key: String) -> String? { entries[key]?.token }

    func save(_ token: String, for key: String) {
        entries[key] = Entry(token: token, saved: Date())
        persist()
    }

    func remove(_ key: String) {
        entries[key] = nil
        persist()
    }

    /// Forgets every saved upload link (used on sign-out).
    func removeAll() {
        entries = [:]
        try? FileManager.default.removeItem(at: url)
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(entries) { AppConfig.writePrivate(data, to: url) }
    }
}
