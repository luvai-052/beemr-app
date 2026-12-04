import AppKit
import CryptoKit
import Foundation

/// The Dropbox app this build signs in with. Only the app key is needed: the
/// sign-in uses PKCE, so there is no secret. The build script copies
/// Config/dropbox-client.json into the app; a copy in Application Support wins.
struct DropboxClient: Codable, Sendable {
    let appKey: String

    /// Must be listed exactly under Redirect URIs in the Dropbox App Console.
    static let redirectPort: UInt16 = 53682
    static var redirectURI: String { "http://127.0.0.1:\(redirectPort)" }

    static func load() -> DropboxClient? {
        let candidates: [URL?] = [
            AppConfig.supportDirectory.appendingPathComponent("dropbox-client.json"),
            Bundle.main.url(forResource: "dropbox-client", withExtension: "json"),
        ]
        for case let url? in candidates {
            if let data = try? Data(contentsOf: url),
               let c = try? JSONDecoder().decode(DropboxClient.self, from: data),
               !c.appKey.isEmpty, !c.appKey.hasPrefix("YOUR_") {
                return c
            }
        }
        return nil
    }
}

struct DropboxAccount: Codable, Sendable, Equatable {
    let email: String
    let name: String?
}

/// Dropbox tokens, refreshed on demand. Same shape as the Google store.
actor DropboxTokenStore {
    private let client: DropboxClient
    private var tokens: TokenSet?
    private var refreshTask: Task<TokenSet, Error>?
    private static let keychainAccount = "dropbox-tokens"

    init(client: DropboxClient) {
        self.client = client
        if let data = Keychain.load(account: Self.keychainAccount) {
            tokens = try? JSONDecoder().decode(TokenSet.self, from: data)
        }
    }

    var hasTokens: Bool { tokens != nil }

    func set(_ t: TokenSet) {
        tokens = t
        if let data = try? JSONEncoder().encode(t) { Keychain.save(data, account: Self.keychainAccount) }
    }

    func clear() {
        let access = tokens?.accessToken
        tokens = nil
        Keychain.delete(account: Self.keychainAccount)
        if let access { Task { await DropboxOAuth.revoke(access) } }
    }

    func accessToken(forceRefresh: Bool = false) async throws -> String {
        guard let t = tokens else { throw DropboxAuthError.notSignedIn }
        if !forceRefresh, t.expiry.timeIntervalSinceNow > 60 { return t.accessToken }
        if let running = refreshTask { return try await running.value.accessToken }
        let client = self.client
        let refreshToken = t.refreshToken
        let task = Task { try await DropboxOAuth.refresh(client: client, refreshToken: refreshToken) }
        refreshTask = task
        defer { refreshTask = nil }
        let fresh = try await task.value
        set(fresh)
        return fresh.accessToken
    }
}

enum DropboxAuthError: LocalizedError {
    case notConfigured, notSignedIn, denied(String), badResponse(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: "This copy of Beemr has no Dropbox sign-in set up. See DROPBOX.md."
        case .notSignedIn: "You're signed out of Dropbox. Sign in again in Settings › Dropbox."
        case .denied(let why): "Dropbox sign-in didn't finish (\(why))."
        case .badResponse(let why): "Dropbox returned an unexpected answer: \(why)"
        }
    }
}

/// Authorization code with PKCE over a loopback redirect, no client secret.
enum DropboxOAuth {
    static let session = URLSession(configuration: .ephemeral)

    static func signIn(client: DropboxClient) async throws -> (TokenSet, DropboxAccount) {
        let server = try LoopbackServer(port: DropboxClient.redirectPort)
        _ = try await server.start()
        let redirect = DropboxClient.redirectURI
        let verifier = randomURLSafe(64)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let state = randomURLSafe(24)

        var comps = URLComponents(string: "https://www.dropbox.com/oauth2/authorize")!
        comps.queryItems = [
            .init(name: "client_id", value: client.appKey),
            .init(name: "redirect_uri", value: redirect),
            .init(name: "response_type", value: "code"),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state),
            .init(name: "token_access_type", value: "offline"),
        ]
        await MainActor.run { _ = NSWorkspace.shared.open(comps.url!) }

        let params = try await withTaskCancellationHandler {
            try await server.waitForRedirect()
        } onCancel: {
            server.stop()
        }
        if let err = params["error"] { throw DropboxAuthError.denied(params["error_description"] ?? err) }
        guard params["state"] == state, let code = params["code"] else { throw DropboxAuthError.denied("state mismatch") }

        let json = try await tokenRequest([
            "code": code,
            "client_id": client.appKey,
            "redirect_uri": redirect,
            "grant_type": "authorization_code",
            "code_verifier": verifier,
        ])
        guard let access = json["access_token"] as? String,
              let refresh = json["refresh_token"] as? String else {
            throw DropboxAuthError.badResponse("missing tokens")
        }
        let expiresIn = json["expires_in"] as? Double ?? 14400
        let tokens = TokenSet(accessToken: access, refreshToken: refresh, expiry: Date().addingTimeInterval(expiresIn))
        return (tokens, try await fetchAccount(accessToken: access))
    }

    static func refresh(client: DropboxClient, refreshToken: String) async throws -> TokenSet {
        let json = try await tokenRequest([
            "client_id": client.appKey,
            "refresh_token": refreshToken,
            "grant_type": "refresh_token",
        ])
        guard let access = json["access_token"] as? String else { throw DropboxAuthError.notSignedIn }
        let expiresIn = json["expires_in"] as? Double ?? 14400
        return TokenSet(accessToken: access, refreshToken: refreshToken, expiry: Date().addingTimeInterval(expiresIn))
    }

    static func revoke(_ accessToken: String) async {
        var req = URLRequest(url: URL(string: "https://api.dropboxapi.com/2/auth/token/revoke")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        _ = try? await session.data(for: req)
    }

    static func fetchAccount(accessToken: String) async throws -> DropboxAccount {
        var req = URLRequest(url: URL(string: "https://api.dropboxapi.com/2/users/get_current_account")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (data, _) = try await session.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let name = (json["name"] as? [String: Any])?["display_name"] as? String
        return DropboxAccount(email: json["email"] as? String ?? "Dropbox account", name: name)
    }

    private static func tokenRequest(_ form: [String: String]) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: "https://api.dropboxapi.com/oauth2/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = form.map { "\($0.key)=\($0.value.formEncoded)" }.joined(separator: "&").data(using: .utf8)
        let (data, resp) = try await session.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            if json["error"] as? String == "invalid_grant" { throw DropboxAuthError.notSignedIn }
            throw DropboxAuthError.badResponse(json["error_description"] as? String ?? json["error"] as? String ?? "HTTP \(http.statusCode)")
        }
        return json
    }

    private static func randomURLSafe(_ count: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes).base64URL
    }
}

/// UI-facing Dropbox state. Optional and out of the way: only used when an
/// upload goes to a Dropbox folder.
@MainActor @Observable
final class DropboxAuthModel {
    private(set) var account: DropboxAccount?
    private(set) var isSigningIn = false
    var errorMessage: String?
    let client: DropboxClient?
    let tokens: DropboxTokenStore?
    private var signInTask: Task<Void, Never>?
    private static let accountKey = "dropboxAccount"

    init() {
        client = DropboxClient.load()
        tokens = client.map(DropboxTokenStore.init(client:))
        if let data = UserDefaults.standard.data(forKey: Self.accountKey),
           let saved = try? JSONDecoder().decode(DropboxAccount.self, from: data) {
            account = saved
        }
        Task { [tokens] in
            if let tokens, await !tokens.hasTokens { self.account = nil }
        }
    }

    var isConfigured: Bool { client != nil }

    func signIn() {
        guard let client, let tokens else { errorMessage = DropboxAuthError.notConfigured.localizedDescription; return }
        errorMessage = nil
        isSigningIn = true
        signInTask = Task {
            defer { isSigningIn = false }
            do {
                let (set, acct) = try await DropboxOAuth.signIn(client: client)
                await tokens.set(set)
                account = acct
                UserDefaults.standard.set(try? JSONEncoder().encode(acct), forKey: Self.accountKey)
            } catch is CancellationError {
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func cancelSignIn() {
        signInTask?.cancel()
        isSigningIn = false
    }

    func signOut() {
        Task { await tokens?.clear() }
        account = nil
        UserDefaults.standard.removeObject(forKey: Self.accountKey)
    }
}
