import Foundation

/// The browser login belongs only to this copy of the panel. Keep its credentials
/// out of URLs, page scripts, and persistent WebKit storage.
actor WebChatSession {
    private let label = "T3 Quick Chat Web \(UUID().uuidString)"
    private let cliPath: String
    private var sessionIDs: [String] = []

    init(cliPath: String) {
        self.cliPath = (cliPath as NSString).expandingTildeInPath
    }

    static func isLocal(_ origin: URL) -> Bool {
        origin.scheme == "http" && ["127.0.0.1", "::1", "localhost"].contains(origin.host)
            && origin.port != nil && origin.user == nil && origin.password == nil
            && origin.path.isEmpty && origin.query == nil && origin.fragment == nil
    }

    nonisolated func isCurrent(_ origin: URL) -> Bool {
        T3App.serverOrigin == origin
    }

    func signIn() async throws -> (URL, HTTPCookie) {
        guard let origin = T3App.serverOrigin else { throw T3ServerError.notRunning }
        guard Self.isLocal(origin) else { throw T3ServerError.auth("Expected a local T3 server.") }
        let data = try runCLI([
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
        sessionIDs = matchingSessionIDs()
        return (origin, cookie)
    }

    private final class RefuseRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private func matchingSessionIDs() -> [String] {
        // The cookie exchange doesn't return the session ID. The CLI preserves the unique pairing label.
        struct Session: Decodable {
            struct Client: Decodable { let label: String? }
            let client: Client?
            let sessionId: String
        }
        guard let data = try? runCLI(["auth", "session", "list", "--json"]),
              let sessions = try? JSONDecoder().decode([Session].self, from: data) else { return [] }
        return sessions.filter { $0.client?.label == label }.map(\.sessionId)
    }

    func signOut() {
        let ids = sessionIDs.isEmpty ? matchingSessionIDs() : sessionIDs
        sessionIDs = []
        for id in ids {
            _ = try? runCLI(["auth", "session", "revoke", id])
        }
    }

    private func runCLI(_ args: [String]) throws -> Data {
        guard FileManager.default.isExecutableFile(atPath: cliPath) else { throw T3ServerError.cliNotFound(cliPath) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cliPath)
        process.arguments = args
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        var environment = ProcessInfo.processInfo.environment
        environment["NO_COLOR"] = "1"
        process.environment = environment
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw T3ServerError.auth("t3 \(args.prefix(3).joined(separator: " ")) exited with status \(process.terminationStatus)")
        }
        return data
    }
}

enum T3ServerError: LocalizedError {
    case notRunning
    case didNotStart
    case cliNotFound(String)
    case auth(String)

    var errorDescription: String? {
        switch self {
        case .notRunning: return "T3 Code isn't running."
        case .didNotStart: return "Couldn't start T3 Code. Open it and try again."
        case let .cliNotFound(path): return "Couldn't find the t3 CLI at \(path). Open T3 Code once, or set t3Path in the config."
        case let .auth(message): return "Couldn't sign in to T3 Code: \(message)"
        }
    }
}
