import Foundation
import Testing
@testable import T3QuickChat

@MainActor
struct UsageReporterTests {
    private func withReporter(version: String? = "0.3.6", _ body: (UsageReporter, UserDefaults) throws -> Void) throws {
        let suite = "UsageReporterTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(UsageReporter(version: version, defaults: defaults), defaults)
    }

    private func date(_ day: String) throws -> Date {
        try Date(day + "T12:00:00Z", strategy: .iso8601)
    }

    @Test func countingIsOnUntilTurnedOff() throws {
        try withReporter { usage, defaults in
            #expect(UsageReporter.isEnabled(in: defaults))
            usage.messageSent()
            #expect(defaults.integer(forKey: "usageMessages") == 1)
            UsageReporter.setEnabled(false, in: defaults)
            usage.messageSent()
            #expect(!UsageReporter.isEnabled(in: defaults))
            #expect(defaults.object(forKey: "usageMessages") == nil)
        }
        try withReporter(version: nil) { usage, defaults in
            usage.messageSent()
            #expect(defaults.object(forKey: "usageMessages") == nil)
        }
    }

    @Test func reportsOncePerDayWithCoarseHistory() throws {
        try withReporter { usage, _ in
            #expect(usage.report(at: try date("2026-12-31"))?.age == "existing")
            usage.prepare(firstLaunch: true)
            // Thursday 31 December and Friday 1 January share an ISO week but not a month.
            for (day, age, newWeek, newMonth) in [
                ("2026-12-31", "new", true, true), ("2027-01-01", "0", false, true),
                ("2027-01-04", "1", true, false), ("2027-01-11", "2-4", true, false),
                ("2027-02-01", "5-12", true, true), ("2027-04-01", "13+", true, true),
            ] {
                let now = try date(day)
                #expect(usage.report(at: now) == .init(version: "0.3.6", age: age, newWeek: newWeek,
                                                       newMonth: newMonth, messages: "0"))
                usage.markSent(at: now, messages: 0)
                #expect(usage.report(at: now) == nil)
            }
        }
    }

    @Test func sundayReportInTransitDoesNotConsumeMonday() throws {
        try withReporter { usage, _ in
            usage.markSent(at: try date("2027-01-30"), messages: 0)
            let sunday = try Date("2027-01-31T23:59:59Z", strategy: .iso8601)
            let report = try #require(usage.report(at: sunday))
            #expect(!report.newWeek && !report.newMonth)
            let request = try #require(UsageReporter.request(for: report, at: sunday))
            #expect(request.value(forHTTPHeaderField: "X-Usage-Day") == "2027-01-31")
            usage.markSent(at: sunday, messages: 0)
            #expect(usage.report(at: sunday) == nil)
            let monday = try #require(usage.report(at: sunday.addingTimeInterval(2)))
            #expect(monday.newWeek && monday.newMonth && monday.age == "1")
            usage.markSent(at: sunday.addingTimeInterval(2), messages: 0)
            // A clock correction back to Sunday must not reopen either day.
            #expect(usage.report(at: sunday) == nil)
            #expect(usage.report(at: sunday.addingTimeInterval(3)) == nil)
            #expect(usage.report(at: try date("2027-02-02")) != nil)
        }
    }

    @Test func messagesSentDuringAReportCarryOver() throws {
        try withReporter { usage, defaults in
            defaults.set(7, forKey: "usageMessages")
            #expect(usage.report(at: try date("2026-12-31"))?.messages == "5-19")
            usage.markSent(at: try date("2026-12-31"), messages: 5)
            #expect(usage.report(at: try date("2027-01-01"))?.messages == "1-4")
        }
    }

    @Test func requestCarriesOnlyTheReport() throws {
        let report = UsageReporter.Report(version: "0.3.6", age: "0", newWeek: false, newMonth: false, messages: "1-4")
        let now = try date("2026-12-31")
        let request = try #require(UsageReporter.request(for: report, at: now))
        let data = try #require(request.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(body.keys) == ["version", "age", "newWeek", "newMonth", "messages"])
        #expect(request.url?.scheme == "https" && request.url?.query == nil)
        #expect(request.allHTTPHeaderFields == ["Content-Type": "application/json", "User-Agent": "T3QuickChat",
                                                "Accept-Language": "*", "X-Usage-Day": "2026-12-31"])
    }
}
