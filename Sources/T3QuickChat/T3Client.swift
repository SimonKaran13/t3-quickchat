import Foundation

struct T3Message: Identifiable, Equatable {
    enum Delivery: Equatable {
        case queueing, checking, unconfirmed, sent, queued, wasQueued, steerPending, steered, steeredFromQueue

        var label: String {
            switch self {
            case .queueing: return "Queueing…"
            case .checking: return "Confirming delivery…"
            case .unconfirmed: return "Delivery unconfirmed"
            case .sent: return "Sent"
            case .queued: return "Queued"
            case .wasQueued: return "Sent from queue"
            case .steerPending: return "Steer pending"
            case .steered: return "Steered"
            case .steeredFromQueue: return "Steered from queue"
            }
        }
    }

    let id: String
    let role: String // "user" | "assistant" | "system"
    let text: String
    let runId: String?
    var delivery: Delivery? = nil
    /// When T3 Code dates the message: a user message when it was sent, an assistant message
    /// when it last changed. Nil until known.
    var date: Date? = nil
}

struct T3ThreadSnapshot {
    let threadId: String
    let title: String?
    let status: String
    let link: String?
    let latestRunId: String?
    let pendingRequestCount: Int
    let messages: [T3Message]
    let error: String?
}

struct T3Launch {
    let threadId: String
    let link: String?
    let runId: String?
    let title: String?
}

enum T3ClientError: LocalizedError {
    case cliNotFound(String)
    case commandFailed(String)
    case unexpectedOutput(String)

    var errorDescription: String? {
        switch self {
        case let .cliNotFound(path):
            return "Couldn't find the t3 CLI at \(path). Open T3 Code once, or set \"t3Path\" in the config."
        case let .commandFailed(message):
            return message
        case let .unexpectedOutput(output):
            return "Unexpected output from t3: \(output.prefix(300))"
        }
    }
}

/// Talks to the running T3 Code server through its public `t3 thread` CLI.
/// The CLI authenticates locally as the host user, so no token setup is needed.
struct T3Client {
    let executablePath: String

    init(path: String) {
        executablePath = (path as NSString).expandingTildeInPath
    }

    /// Starts a thread on the project's default model. `worktreeBase` runs it in a new worktree
    /// based on that branch; nil runs it in the project's current checkout.
    func startThread(project: QuickChatProject, message: String, worktreeBase: String?) async throws -> T3Launch {
        var args = ["thread", "start", "--json", "--generate-title"]
        if let worktreeBase { args += ["--worktree", worktreeBase] }
        args += [project.cliTarget, "-"]
        let json = try await runJSON(args, input: message)
        guard let threadId = json["threadId"] as? String else {
            throw T3ClientError.unexpectedOutput(String(describing: json))
        }
        return T3Launch(
            threadId: threadId,
            link: json["link"] as? String,
            runId: json["runId"] as? String,
            title: json["title"] as? String
        )
    }

    func show(threadId: String, messages: Int = 50) async throws -> T3ThreadSnapshot {
        let json = try await runJSON(["thread", "show", "--json", "--messages", String(messages), threadId])
        guard let thread = json["thread"] as? [String: Any] else {
            throw T3ClientError.unexpectedOutput(String(describing: json))
        }
        let rawMessages = json["messages"] as? [[String: Any]] ?? []
        let messages = rawMessages.enumerated().map { index, raw in
            T3Message(
                id: "\(raw["runId"] as? String ?? "none")#\(index)",
                role: raw["role"] as? String ?? "assistant",
                text: raw["text"] as? String ?? "",
                runId: raw["runId"] as? String
            )
        }
        return T3ThreadSnapshot(
            threadId: thread["threadId"] as? String ?? threadId,
            title: thread["title"] as? String,
            status: thread["status"] as? String ?? "idle",
            link: thread["link"] as? String,
            latestRunId: thread["latestRunId"] as? String,
            pendingRequestCount: thread["pendingRequestCount"] as? Int ?? 0,
            messages: messages,
            error: json["error"] as? String
        )
    }

    // MARK: - Process plumbing

    private func runJSON(_ args: [String], input: String? = nil) async throws -> [String: Any] {
        let data = try await run(args, input: input)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw T3ClientError.unexpectedOutput(String(decoding: data, as: UTF8.self))
        }
        return object
    }

    private func run(_ args: [String], input: String?) async throws -> Data {
        let path = executablePath
        guard FileManager.default.isExecutableFile(atPath: path) else {
            throw T3ClientError.cliNotFound(path)
        }
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = args
                process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
                var environment = ProcessInfo.processInfo.environment
                environment["NO_COLOR"] = "1"
                process.environment = environment

                let stdout = Pipe(), stderr = Pipe(), stdin = Pipe()
                process.standardOutput = stdout
                process.standardError = stderr
                process.standardInput = stdin

                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: T3ClientError.commandFailed("Couldn't run t3: \(error.localizedDescription)"))
                    return
                }

                if let input { stdin.fileHandleForWriting.write(Data(input.utf8)) }
                try? stdin.fileHandleForWriting.close()

                // Drain stderr on another thread so a chatty CLI can't fill the pipe and stall.
                var errorData = Data()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global().async {
                    errorData = stderr.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                let outputData = stdout.fileHandleForReading.readDataToEndOfFile()
                group.wait()
                process.waitUntilExit()

                if process.terminationStatus == 0 {
                    continuation.resume(returning: outputData)
                } else {
                    let message = [errorData, outputData]
                        .map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
                        .first { !$0.isEmpty } ?? "t3 exited with status \(process.terminationStatus)"
                    if message.hasPrefix("No running T3 Code server ") {
                        continuation.resume(throwing: T3ServerError.notRunning)
                    } else {
                        continuation.resume(throwing: T3ClientError.commandFailed(message))
                    }
                }
            }
        }
    }
}
