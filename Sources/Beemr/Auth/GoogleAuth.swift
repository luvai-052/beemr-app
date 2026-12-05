import AppKit
import CryptoKit
import Foundation

struct GoogleAccount: Codable, Sendable, Equatable {
    let email: String
    let name: String?
    let pictureURL: URL?
}

struct TokenSet: Codable, Sendable {
    var accessToken: String
    var refreshToken: String
    var expiry: Date
}

enum AuthError: LocalizedError {
    case notConfigured, notSignedIn, denied(String), badResponse(String), noDriveAccess

    var errorDescription: String? {
        switch self {
        case .notConfigured: "This copy of Beemr has no Google sign-in set up yet."
        case .notSignedIn: "You're signed out. Sign in with Google to continue."
        case .denied(let why): "Google sign-in didn't finish (\(why))."
        case .badResponse(let why): "Google returned an unexpected answer: \(why)"
        case .noDriveAccess: "Beemr can't see your Google Drive yet. Sign in again and, on Google's screen, tick the box that lets Beemr see and edit your Drive files."
        }
    }
}

/// Holds tokens and refreshes them. An actor so many parallel uploads can ask
/// for a token at once and only one refresh happens.
actor TokenStore {
    private let client: OAuthClient
    private var tokens: TokenSet?
    private var refreshTask: Task<TokenSet, Error>?
    private static let keychainAccount = "google-tokens"

    init(client: OAuthClient) {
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
        let refresh = tokens?.refreshToken
        tokens = nil
        Keychain.delete(account: Self.keychainAccount)
        if let refresh { Task { await GoogleOAuth.revoke(refresh) } }
    }

    /// A valid access token, refreshing a minute before expiry.
    func accessToken(forceRefresh: Bool = false) async throws -> String {
        guard let t = tokens else { throw AuthError.notSignedIn }
        if !forceRefresh, t.expiry.timeIntervalSinceNow > 60 { return t.accessToken }
        if let running = refreshTask { return try await running.value.accessToken }
        let client = self.client
        let refreshToken = t.refreshToken
        let task = Task { try await GoogleOAuth.refresh(client: client, refreshToken: refreshToken) }
        refreshTask = task
        defer { refreshTask = nil }
        let fresh = try await task.value
        set(fresh)
        return fresh.accessToken
    }
}

/// Raw OAuth calls: authorization code with PKCE over a loopback redirect.
enum GoogleOAuth {
    /// No disk cache or cookies for anything carrying tokens or account details.
    static let session = URLSession(configuration: .ephemeral)

    static let scopes = [
        "openid", "email", "profile",
        "https://www.googleapis.com/auth/drive",
    ]

    static func signIn(client: OAuthClient) async throws -> (TokenSet, GoogleAccount) {
        let server = try LoopbackServer()
        let port = try await server.start()
        let redirect = "http://127.0.0.1:\(port)"
        let verifier = randomURLSafe(64)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let state = randomURLSafe(24)

        var comps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        comps.queryItems = [
            .init(name: "client_id", value: client.clientID),
            .init(name: "redirect_uri", value: redirect),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: scopes.joined(separator: " ")),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state),
            .init(name: "access_type", value: "offline"),
            .init(name: "prompt", value: "consent select_account"),
        ]
        await MainActor.run { _ = NSWorkspace.shared.open(comps.url!) }

        let params = try await withTaskCancellationHandler {
            try await server.waitForRedirect()
        } onCancel: {
            server.stop()
        }
        if let err = params["error"] { throw AuthError.denied(err) }
        guard params["state"] == state, let code = params["code"] else { throw AuthError.denied("state mismatch") }

        let json = try await tokenRequest([
            "code": code,
            "client_id": client.clientID,
            "client_secret": client.clientSecret,
            "redirect_uri": redirect,
            "grant_type": "authorization_code",
            "code_verifier": verifier,
        ])
        guard let access = json["access_token"] as? String,
              let refresh = json["refresh_token"] as? String else {
            throw AuthError.badResponse("missing tokens")
        }
        // Google lets people untick Drive access on the consent screen. Without
        // it every Drive call fails, so stop here with a clear message.
        if let granted = json["scope"] as? String, !granted.split(separator: " ").contains("https://www.googleapis.com/auth/drive") {
            await revoke(refresh)
            throw AuthError.noDriveAccess
        }
        let expiresIn = json["expires_in"] as? Double ?? 3600
        let tokens = TokenSet(accessToken: access, refreshToken: refresh, expiry: Date().addingTimeInterval(expiresIn))
        let account = try await fetchAccount(accessToken: access)
        return (tokens, account)
    }

    static func refresh(client: OAuthClient, refreshToken: String) async throws -> TokenSet {
        let json = try await tokenRequest([
            "client_id": client.clientID,
            "client_secret": client.clientSecret,
            "refresh_token": refreshToken,
            "grant_type": "refresh_token",
        ])
        guard let access = json["access_token"] as? String else {
            throw AuthError.notSignedIn
        }
        let expiresIn = json["expires_in"] as? Double ?? 3600
        return TokenSet(accessToken: access, refreshToken: refreshToken, expiry: Date().addingTimeInterval(expiresIn))
    }

    static func fetchAccount(accessToken: String) async throws -> GoogleAccount {
        var req = URLRequest(url: URL(string: "https://openidconnect.googleapis.com/v1/userinfo")!)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (data, _) = try await session.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return GoogleAccount(
            email: json["email"] as? String ?? "Google account",
            name: json["name"] as? String,
            pictureURL: (json["picture"] as? String).flatMap(URL.init(string:))
        )
    }

    private static func tokenRequest(_ form: [String: String]) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = form.map { "\($0.key)=\($0.value.formEncoded)" }.joined(separator: "&").data(using: .utf8)
        let (data, resp) = try await session.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            let why = json["error_description"] as? String ?? json["error"] as? String ?? "HTTP \(http.statusCode)"
            if json["error"] as? String == "invalid_grant" { throw AuthError.notSignedIn }
            throw AuthError.badResponse(why)
        }
        return json
    }

    /// Tells Google to invalidate a token (and the grant behind a refresh token).
    static func revoke(_ token: String) async {
        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/revoke")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = "token=\(token.formEncoded)".data(using: .utf8)
        _ = try? await session.data(for: req)
    }

    private static func randomURLSafe(_ count: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes).base64URL
    }
}

/// UI-facing auth state.
@MainActor @Observable
final class AuthModel {
    private(set) var account: GoogleAccount?
    private(set) var isSigningIn = false
    var errorMessage: String?
    let client: OAuthClient?
    let tokens: TokenStore?

    private var signInTask: Task<Void, Never>?
    private static let accountKey = "googleAccount"

    init() {
        client = AppConfig.loadGoogleClient()
        tokens = client.map(TokenStore.init(client:))
        if let data = UserDefaults.standard.data(forKey: Self.accountKey),
           let saved = try? JSONDecoder().decode(GoogleAccount.self, from: data) {
            account = saved
        }
        Task { [tokens] in
            if let tokens, await !tokens.hasTokens { self.account = nil }
        }
    }

    var isConfigured: Bool { client != nil }

    func signIn() {
        guard let client, let tokens else { errorMessage = AuthError.notConfigured.localizedDescription; return }
        errorMessage = nil
        isSigningIn = true
        signInTask = Task {
            defer { isSigningIn = false }
            do {
                let (set, acct) = try await GoogleOAuth.signIn(client: client)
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
        Task { await tokens?.clear(); await ResumeStore.shared.removeAll() }
        account = nil
        UserDefaults.standard.removeObject(forKey: Self.accountKey)
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

extension String {
    var formEncoded: String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return addingPercentEncoding(withAllowedCharacters: allowed) ?? self
    }
}
