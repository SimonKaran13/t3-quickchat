import Foundation

/// Anonymous usage counts, on unless the user runs `t3qc analytics off`.
///
/// There is no install ID. The app works out for itself whether this is its first
/// report of the week or month, so the server only ever has to add to totals.
@MainActor
final class UsageReporter {
    /// The request body. The X-Usage-Day header carries the UTC date. Keep the guide's "Usage counts" section in step.
    struct Report: Codable, Equatable {
        let version: String
        /// Weeks since the first report: new or existing on first report, then 0, 1, 2-4, 5-12 or 13+.
        let age: String
        let newWeek: Bool
        let newMonth: Bool
        /// Messages since the previous report: 0, 1-4, 5-19, 20-99 or 100+.
        let messages: String
    }

    private enum Key {
        static let enabled = "shareUsage"
        static let fresh = "usageFreshLaunch"
        static let first = "usageFirstReport"
        static let last = "usageLastReport"
        static let messages = "usageMessages"
    }

    private static let endpoint = URL(string: "https://simonkaran.com/api/quickchat")!
    // The server totals days in UTC, so decide "already reported today" the same way.
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = .gmt
        return calendar
    }()

    private let version: String?
    private let defaults: UserDefaults
    private var pending: Task<Void, Never>?
    private var lastAttempt: Date?

    /// Development and side-by-side test builds pass nil and never report.
    init(version: String?, defaults: UserDefaults = .standard) {
        self.version = version
        self.defaults = defaults
    }

    // `t3qc` changes this from another process, so read it every time.
    private var enabled: Bool { version != nil && Self.isEnabled(in: defaults) }

    nonisolated static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: Key.enabled) as? Bool ?? true
    }

    nonisolated static func setEnabled(_ enabled: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: Key.enabled)
        if !enabled { defaults.removeObject(forKey: Key.messages) }
    }

    func prepare(firstLaunch: Bool) {
        if firstLaunch && enabled { defaults.set(true, forKey: Key.fresh) }
    }

    func cancel() {
        pending?.cancel()
        lastAttempt = nil
    }

    func messageSent() {
        guard enabled else { return }
        defaults.set(defaults.integer(forKey: Key.messages) + 1, forKey: Key.messages)
        used()
    }

    /// Call when the bar opens or sends. Running doesn't count, as the app starts at login.
    func used() {
        let now = Date()
        guard enabled, pending == nil, report(at: now) != nil,
              lastAttempt.map({ abs(now.timeIntervalSince($0)) >= 3600 }) ?? true else { return }
        pending = Task(priority: .background) { [weak self] in
            // Stay clear of the entrance animation and the first keystrokes.
            try? await Task.sleep(for: .seconds(10), tolerance: .seconds(5))
            await self?.send()
        }
    }

    private func send() async {
        defer { pending = nil }
        let now = Date()
        guard !Task.isCancelled, enabled, let report = report(at: now) else { return }
        lastAttempt = now
        let counted = defaults.integer(forKey: Key.messages)
        guard let request = Self.request(for: report, at: now) else { return }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (_, response) = try? await session.data(for: request, delegate: RefuseRedirects()),
              let http = response as? HTTPURLResponse, http.statusCode == 204,
              !Task.isCancelled, enabled else { return }
        markSent(at: now, messages: counted)
    }

    func markSent(at now: Date, messages: Int) {
        lastAttempt = nil
        if defaults.object(forKey: Key.first) == nil { defaults.set(now, forKey: Key.first) }
        defaults.set(now, forKey: Key.last)
        defaults.set(max(0, defaults.integer(forKey: Key.messages) - messages), forKey: Key.messages)
    }

    /// Only advance to a later UTC day, even if the Mac's clock moves back.
    func report(at now: Date) -> Report? {
        guard let version else { return nil }
        let last = defaults.object(forKey: Key.last) as? Date
        if let last, Self.calendar.compare(now, to: last, toGranularity: .day) != .orderedDescending {
            return nil
        }
        let first = defaults.object(forKey: Key.first) as? Date
        func same(_ unit: Calendar.Component) -> Bool {
            last.map { Self.calendar.isDate($0, equalTo: now, toGranularity: unit) } ?? false
        }
        let initial = defaults.bool(forKey: Key.fresh) ? "new" : "existing"
        return Report(version: version, age: first.map { Self.age(from: $0, to: now) } ?? initial,
                      newWeek: !same(.weekOfYear), newMonth: !same(.month),
                      messages: Self.bucket(defaults.integer(forKey: Key.messages)))
    }

    private static func age(from first: Date, to now: Date) -> String {
        // Compare the starts of both weeks, so "1" always means the week after the first.
        func start(_ date: Date) -> Date { calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? date }
        switch calendar.dateComponents([.weekOfYear], from: start(first), to: start(now)).weekOfYear ?? 0 {
        case ...0: return "0"
        case 1: return "1"
        case 2...4: return "2-4"
        case 5...12: return "5-12"
        default: return "13+"
        }
    }

    static func bucket(_ messages: Int) -> String {
        switch messages {
        case ...0: return "0"
        case 1...4: return "1-4"
        case 5...19: return "5-19"
        case 20...99: return "20-99"
        default: return "100+"
        }
    }

    static func request(for report: Report, at now: Date) -> URLRequest? {
        guard let body = try? JSONEncoder().encode(report) else { return nil }
        var request = URLRequest(url: endpoint, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpBody = body
        // The server must bucket the report by the same day as its week/month flags.
        request.setValue(now.ISO8601Format(.iso8601.year().month().day()), forHTTPHeaderField: "X-Usage-Day")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // The defaults would add the macOS build and the user's preferred languages.
        request.setValue("T3QuickChat", forHTTPHeaderField: "User-Agent")
        request.setValue("*", forHTTPHeaderField: "Accept-Language")
        return request
    }
}
