import Foundation
import XCTest
@testable import OpenQuotaCore

final class ClaudeHistoryTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var db: URL { root.appendingPathComponent("usage.sqlite") }
    private var now: Date { SpendLogParser.date("2026-12-13T13:37:00Z")! }
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        return value
    }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    @discardableResult private func write(_ name: String, _ content: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url, options: .atomic)
        return url
    }

    private func message(_ id: String, _ count: Int = 90, date: String = "2026-01-02") -> String {
        """
        {"timestamp":"\(date)T12:15:00Z","sessionId":"unshared","message":{"id":"\(id)","model":"basic","content":"PRIVATE_TEXT","usage":{"input_tokens":\(count),"output_tokens":10}}}

        """
    }

    func testDesktopAndExtractedBackupsOptInReplayAndPersistAcrossRestarts() async throws {
        let desktop = "Library/Application Support/Claude/local-agent-mode-sessions/anon/account/session"
        try write(desktop + "/audit.jsonl", message("old"))
        try write(desktop + "/.claude/projects/demo/copy.jsonl", message("old") + message("hidden"))
        let a = try write("A/projects/dir/a.jsonl", message("old") + message("unique"))
        let b = try write("B/projects/dir/b.jsonl", message("unique") + message("other").trimmingCharacters(in: .newlines))
        let scanner = LocalSpendScanner(databaseURL: db)
        let off = await scanner.scan(sources: [], now: now, calendar: calendar)
        XCTAssertTrue(off.days.isEmpty)
        let first = await scanner.scan(sources: [], now: now, calendar: calendar, claude: .init(
            includeDesktop: true, backups: [a.deletingLastPathComponent().deletingLastPathComponent()], home: root))
        XCTAssertEqual(first.days.reduce(0) { $0 + $1.total.tokens }, 300)
        let reopened = LocalSpendScanner(databaseURL: db)
        let options = ClaudeHistoryOptions(backups: [b.deletingLastPathComponent().deletingLastPathComponent()])
        for _ in 0..<2 {
            let result = await reopened.scan(sources: [], now: now, calendar: calendar, claude: options)
            XCTAssertEqual(result.days.reduce(0) { $0 + $1.total.tokens }, 400)
        }
    }

    func testCacheCoverageIsSeparateAndSurvivesRemovalAndClearing() async throws {
        let cache = try write("copy/stats-cache.json", """
        {"version":2,"dailyActivity":[{"date":"2026-12-09","messageCount":2,"sessionCount":1,"toolCallCount":0}],
         "dailyModelTokens":[{"date":"2026-12-11","tokensByModel":{"basic":72}}],
         "modelUsage":{"basic":{"inputTokens":20,"outputTokens":52}}}
        """)
        let archive = try write("copy/projects/dir/a.jsonl", message("recent", date: "2026-12-12"))
        let scanner = LocalSpendScanner(databaseURL: db)
        let summary = await scanner.scan(sources: [], now: now, calendar: calendar, claude: .init(
            backups: [cache, cache.deletingLastPathComponent()]))
        XCTAssertEqual(summary.days.reduce(0) { $0 + $1.total.tokens }, 100)
        XCTAssertEqual(summary.claudeCaches.count, 1)
        let next = LocalSpendScanner(databaseURL: db)
        let persisted = await next.scan(sources: [], now: now, calendar: calendar)
        let view = ClaudeCoverage(history: SpendHistory(days: persisted.days, calendar: calendar),
                                  caches: persisted.claudeCaches, now: now, calendar: calendar)
        XCTAssertEqual(view.days.map(\.status), [.partial, .missing, .partial, .complete, .missing])
        XCTAssertEqual(view.days[2].cachedTokens, 72)
        XCTAssertEqual(view.days[2].tokens, 0)
        XCTAssertTrue(view.days[0].hasActivity)
        XCTAssertEqual(view.cacheTotals, [72])
        XCTAssertTrue(FileManager.default.fileExists(atPath: archive.path))
        await next.deleteAll()
        let cleared = await next.scan(sources: [], now: now, calendar: calendar)
        XCTAssertTrue(cleared.claudeCaches.isEmpty)
        XCTAssertTrue(cleared.days.isEmpty)
    }

    func testPreviouslyPrunedDayDoesNotStackWithBackupOrOtherComputer() async throws {
        let folder = root.appendingPathComponent("sync")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let config = UsageSync(folder: folder, id: UUID(), name: "Desk", includeHistory: true)
        let peer = UsageSync(folder: folder, id: UUID(), name: "Laptop", includeHistory: true)
        let old = try write("original/projects/log.jsonl", message("old"))
        let backup = try write("other/projects/log.jsonl", message("old") + message("extra"))
        let local = LocalSpendScanner(databaseURL: db)
        _ = await local.scan(sources: [.init(provider: .claude, directory: old.deletingLastPathComponent())],
                             now: now, calendar: calendar)
        let result = await local.scan(sources: [], now: now, calendar: calendar,
                                      claude: .init(backups: [backup.deletingLastPathComponent()]))
        XCTAssertEqual(result.days.reduce(0) { $0 + $1.total.tokens }, 100)
        XCTAssertTrue(result.partialClaudeDays.contains("2026-01-02"))
        _ = try await local.timeline(sync: config, now: now, calendar: calendar)
        let viewer = LocalSpendScanner()
        let saved = try await viewer.timeline(sync: peer, now: now, calendar: calendar)
        XCTAssertEqual(saved.history.total(.all, now: now, calendar: calendar).tokens, 100)
        XCTAssertNotNil(saved.received[config.id])
        _ = await viewer.scan(sources: [], now: now, calendar: calendar,
                              claude: .init(backups: [backup.deletingLastPathComponent()]), retainHistory: true)
        for (scanner, sync) in [(viewer, peer), (local, config)] {
            let both = try await scanner.timeline(sync: sync, now: now, calendar: calendar)
            XCTAssertEqual(both.history.total(.all, now: now, calendar: calendar).tokens, 200)
            XCTAssertEqual(both.byDevice[config.id]?.total(.all, now: now, calendar: calendar).tokens, 100)
            XCTAssertEqual(both.byDevice[peer.id]?.total(.all, now: now, calendar: calendar).tokens, 200)
            XCTAssertTrue(both.partialClaudeDays.contains("2026-01-02"))
        }
    }

    func testCopiesReplayedAfterMidnightKeepOneRequestOnTheOriginalDay() async throws {
        let copy = try write("backup/projects/copy.jsonl", message("same", 110, date: "2026-12-12"))
        let original = try write("original/projects/local.jsonl", message("same", date: "2026-12-11"))
        let recovery = ClaudeHistoryOptions(backups: [copy.deletingLastPathComponent()])
        let scanner = LocalSpendScanner()
        _ = await scanner.scan(sources: [], now: now, calendar: calendar, claude: recovery)
        let source = SpendLogSource(provider: .claude, directory: original.deletingLastPathComponent())
        let result = await scanner.scan(sources: [source], now: now, calendar: calendar, claude: recovery)
        XCTAssertEqual(result.days.map { SpendHistory.dayKey($0.date, calendar: calendar) }, ["2026-12-11"])
        XCTAssertEqual(result.days.first?.total.tokens, 120)
    }

    func testDefaultSyncOmitsOlderRequestsFromTheFirstUTCDay() async throws {
        var oslo = calendar
        oslo.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Oslo"))
        let first = try XCTUnwrap(oslo.date(byAdding: .day, value: -89, to: oslo.startOfDay(for: now)))
        func line(_ id: String, _ interval: TimeInterval) -> String {
            message(id).replacingOccurrences(of: "2026-01-02T12:15:00Z", with: first.addingTimeInterval(interval).ISO8601Format())
        }
        let file = try write("projects/log.jsonl", line("before", -1) + line("inside", 1))
        let scanner = LocalSpendScanner()
        _ = await scanner.scan(sources: [.init(provider: .claude, directory: file.deletingLastPathComponent())],
                               now: now, calendar: oslo)
        let sync = UsageSync(folder: root, id: UUID(), name: "A")
        let report = try await scanner.timeline(sync: sync, now: now, calendar: oslo)
        XCTAssertEqual(report.history.total(.all, now: now, calendar: oslo).tokens, 200)
        let data = try Data(contentsOf: sync.file(day: Int(first.timeIntervalSince1970 / 86400)))
        let partition = try JSONDecoder().decode(UsageSync.Partition.self, from: data)
        XCTAssertEqual(partition.records.map(\.timestamp), [first.addingTimeInterval(1)])
    }

    func testCacheRotationAndCorruptReplacementKeepPastEvidence() async throws {
        let name = "profile/stats-cache.json"
        let file = try write(name, #"{"dailyActivity":[{"date":"2026-01-02","messageCount":3}]}"#)
        let scanner = LocalSpendScanner(databaseURL: db)
        let settings = ClaudeHistoryOptions(backups: [file])
        _ = await scanner.scan(sources: [], claude: settings)
        try write(name, #"{"dailyModelTokens":[{"date":"2026-11-02","tokensByModel":{"basic":50}}]}"#)
        _ = await scanner.scan(sources: [], claude: settings)
        try write(name, "broken")
        let latest = await scanner.scan(sources: [], claude: settings)
        XCTAssertEqual(latest.claudeProblems, 1)
        XCTAssertEqual(latest.claudeCaches.first?.activeDays, ["2026-01-02"])
        XCTAssertEqual(latest.claudeCaches.first?.dailyTokens, ["2026-11-02": 50])
        XCTAssertTrue(latest.days.isEmpty)
    }

    func testOldSharedRequestsReconcileWithoutInflatingNewerHistory() async throws {
        let folder = root.appendingPathComponent("sync")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let configs = ["Desk", "Laptop"].map { UsageSync(folder: folder, id: UUID(), name: $0, includeHistory: true) }
        let scanners = [LocalSpendScanner(), LocalSpendScanner()]
        for (i, scanner) in scanners.enumerated() {
            let file = try write("device\(i)/projects/log.jsonl", message("shared-id") + message("individual-\(i)")
                + message("recent", date: "2026-12-12"))
            _ = await scanner.scan(sources: [.init(provider: .claude, directory: file.deletingLastPathComponent())],
                                   now: now, calendar: calendar, retainHistory: true)
            _ = try await scanner.timeline(sync: configs[i], now: now, calendar: calendar)
        }
        for (i, scanner) in scanners.enumerated() {
            let report = try await scanner.timeline(sync: configs[i], now: now, calendar: calendar)
            XCTAssertEqual(report.history.total(.all, now: now, calendar: calendar).tokens, 400)
            XCTAssertEqual(report.history.total(.days90, now: now, calendar: calendar).tokens, 100)
            XCTAssertEqual(report.duplicates, 2)
            for mac in configs {
                XCTAssertEqual(report.byDevice[mac.id]?.total(.all, now: now, calendar: calendar).tokens, 300)
            }
        }
        let viewer = LocalSpendScanner()
        let off = try await viewer.timeline(sync: UsageSync(folder: folder, id: UUID(), name: "Viewer"), now: now, calendar: calendar)
        XCTAssertEqual(off.history.total(.all, now: now, calendar: calendar).tokens, 100)
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            let body = try String(contentsOf: file, encoding: .utf8)
            for secret in [root.path, "PRIVATE_TEXT", "individual-", "unshared", "shared-id"] {
                XCTAssertFalse(body.contains(secret))
            }
        }
    }
}
