import Foundation

/// The browser login belongs only to this copy of the panel. Keep its credentials
/// out of URLs, page scripts, persistent WebKit storage and the native app's session.
actor WebChatSession {
    private let label = "T3 Quick Chat Web \(UUID().uuidString)"
    private let server: T3Server
    private var sessionIDs: [String] = []

    init(cliPath: String) {
        server = T3Server(cliPath: cliPath)
    }

    static func isLocal(_ origin: URL) -> Bool {
        origin.scheme == "http" && ["127.0.0.1", "::1", "localhost"].contains(origin.host)
            && origin.port != nil && origin.user == nil && origin.password == nil
            && origin.path.isEmpty && origin.query == nil && origin.fragment == nil
    }

    nonisolated func isCurrent(_ origin: URL) -> Bool {
        T3App.serverIsRunning && (try? server.serverOrigin()) == origin
    }

    func signIn() async throws -> (URL, HTTPCookie) {
        let origin = try server.serverOrigin()
        guard Self.isLocal(origin) else { throw T3ServerError.auth("Expected a local T3 server.") }
        let data = try await server.runCLI([
            "auth", "pairing", "create", "--ttl", "30s", "--json", "--label", label,
            "--scope", "orchestration:read", "--scope", "orchestration:operate",
            "--scope", "settings:write", "--scope", "filesystem:read",
        ])
        struct Pairing: Codable { let credential: String }
        let pairing = try JSONDecoder().decode(Pairing.self, from: data)
        var request = URLRequest(url: origin.appendingPathComponent("api/auth/browser-session"), timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(pairing)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (_, response) = try await session.data(for: request, delegate: RefuseRedirects())
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let headers = http.allHeaderFields as? [String: String],
              let cookie = HTTPCookie.cookies(withResponseHeaderFields: headers, for: origin)
                .first(where: { $0.isHTTPOnly && $0.name.hasPrefix("t3_session") })
        else { throw T3ServerError.auth("The server didn't return a browser session.") }
        // Resolve our own session while running so the short quit window
        // normally only needs one CLI invocation.
        sessionIDs = await matchingSessionIDs()
        return (origin, cookie)
    }

    private final class RefuseRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private func matchingSessionIDs() async -> [String] {
        // The cookie exchange doesn't return the session ID. The CLI preserves the unique pairing label.
        struct Session: Decodable {
            struct Client: Decodable { let label: String? }
            let client: Client?
            let sessionId: String
        }
        guard let data = try? await server.runCLI(["auth", "session", "list", "--json"]),
              let sessions = try? JSONDecoder().decode([Session].self, from: data) else { return [] }
        return sessions.filter { $0.client?.label == label }.map(\.sessionId)
    }

    func signOut() async {
        let ids = sessionIDs.isEmpty ? await matchingSessionIDs() : sessionIDs
        sessionIDs = []
        for id in ids {
            _ = try? await server.runCLI(["auth", "session", "revoke", id])
        }
    }
}
