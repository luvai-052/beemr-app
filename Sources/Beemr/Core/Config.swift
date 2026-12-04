import Foundation

/// The Google OAuth "Desktop app" client this build signs in with.
/// The build script copies Config/google-client.json into the app bundle so
/// teammates never have to set anything up. A copy in Application Support
/// overrides it, which is handy while developing.
struct OAuthClient: Codable, Sendable {
    let clientID: String
    let clientSecret: String
}

enum AppConfig {
    static let appName = "Beemr"

    static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent(appName, isDirectory: true)
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Tighten folders made by older builds too.
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        return dir
    }

    /// Writes a file only the current user can read (upload links, stats).
    static func writePrivate(_ data: Data, to url: URL) {
        do {
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {}
    }

    static func loadGoogleClient() -> OAuthClient? {
        let candidates: [URL?] = [
            supportDirectory.appendingPathComponent("google-client.json"),
            Bundle.main.url(forResource: "google-client", withExtension: "json"),
        ]
        for case let url? in candidates {
            if let data = try? Data(contentsOf: url),
               let client = try? JSONDecoder().decode(OAuthClient.self, from: data),
               !client.clientID.isEmpty, !client.clientID.hasPrefix("1234567890"), !client.clientID.hasPrefix("YOUR_") {
                return client
            }
        }
        return nil
    }
}
