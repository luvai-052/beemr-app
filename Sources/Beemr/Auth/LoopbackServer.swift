import Foundation
import Network

/// A one-shot HTTP listener on 127.0.0.1 that catches Google's OAuth redirect.
/// This is Google's recommended flow for desktop apps (loopback IP redirect).
final class LoopbackServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "beemr.loopback")
    private var finished = false
    private var callback: ((Result<[String: String], Error>) -> Void)?

    /// `port` nil picks any free port (Google). Dropbox needs a fixed one,
    /// because its redirect URI must match exactly.
    init(port: UInt16? = nil) throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port.flatMap(NWEndpoint.Port.init(rawValue:)) ?? .any)
        listener = try NWListener(using: params)
    }

    /// Starts listening and returns the port once the socket is ready.
    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UInt16, Error>) in
            var resumed = false
            listener.stateUpdateHandler = { [weak self] state in
                guard let self, !resumed else { return }
                switch state {
                case .ready:
                    resumed = true
                    cont.resume(returning: self.listener.port?.rawValue ?? 0)
                case .failed(let error):
                    resumed = true
                    cont.resume(throwing: error)
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
            listener.start(queue: queue)
        }
    }

    /// Waits for the browser to hit the redirect URL and returns its query items.
    func waitForRedirect() async throws -> [String: String] {
        try await withCheckedThrowingContinuation { cont in
            queue.async { self.callback = { cont.resume(with: $0) } }
        }
    }

    func stop() {
        queue.async {
            if !self.finished {
                self.finished = true
                self.callback?(.failure(CancellationError()))
                self.callback = nil
            }
            self.listener.cancel()
        }
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, _, _ in
            guard let self else { return }
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let firstLine = request.split(separator: "\r\n").first ?? ""
            let parts = firstLine.split(separator: " ")
            var params: [String: String] = [:]
            if parts.count >= 2, let comps = URLComponents(string: "http://127.0.0.1" + parts[1]) {
                for item in comps.queryItems ?? [] { params[item.name] = item.value ?? "" }
            }
            // Browsers also ask for /favicon.ico; ignore anything without a code or error.
            let isRedirect = params["code"] != nil || params["error"] != nil
            let body = isRedirect ? Self.successPage(error: params["error"]) : ""
            let status = isRedirect ? "200 OK" : "404 Not Found"
            let response = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            conn.send(content: response.data(using: .utf8), completion: .contentProcessed { _ in conn.cancel() })
            if isRedirect, !self.finished {
                self.finished = true
                self.callback?(.success(params))
                self.callback = nil
                self.listener.cancel()
            }
        }
    }

    private static func successPage(error: String?) -> String {
        let title = error == nil ? "You're signed in" : "Sign-in was cancelled"
        let line = error == nil ? "You can close this tab and go back to Beemr." : "Go back to Beemr to try again."
        return """
        <!doctype html><html><head><meta charset="utf-8"><title>Beemr</title>
        <style>body{font:16px -apple-system,system-ui;display:grid;place-items:center;height:100vh;margin:0;background:#f5f5f7;color:#1d1d1f}
        @media(prefers-color-scheme:dark){body{background:#1d1d1f;color:#f5f5f7}}h1{font-size:22px;font-weight:600;margin:0 0 6px}</style></head>
        <body><div><h1>\(title)</h1><p>\(line)</p></div></body></html>
        """
    }
}
