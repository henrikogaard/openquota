import XCTest
@testable import OpenQuotaCore

final class UsageImportTests: XCTestCase {
    func testScannerOnlyImportsSelectedFilesAndRetainsStableIdentities() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let scanner = LocalSpendScanner()
        let now = try XCTUnwrap(SpendLogParser.date("2026-11-01T02:02:03Z"))
        let row = #"{"id":"req","timestamp":"2026-11-01T01:02:03Z","model":"example","inputTokens":10,"costUSD":1}"# + "\n"
        let file = root.appendingPathComponent("cursor.jsonl")
        try Data((row + row + "bad\n").utf8).write(to: file)
        try Data(row.utf8).write(to: root.appendingPathComponent("other.jsonl"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("claude.jsonl"), withDestinationURL: file)
        let off = await scanner.scan(sources: [], now: now)
        XCTAssertTrue(off.days.isEmpty)
        let initial = await scanner.scan(sources: [], now: now, importFolder: root)
        XCTAssertEqual(initial.days.map(\.provider), [.cursor])
        XCTAssertEqual(initial.fileProblems[.cursor], 1)
        XCTAssertEqual(initial.days.first?.total.tokens, 10)
        try Data(row.utf8).write(to: root.appendingPathComponent("opencode.jsonl"))
        let next = await scanner.scan(sources: [], now: now, importFolder: root)
        XCTAssertEqual(next.filesReused, 1)
        XCTAssertEqual(next.days.reduce(0) { $0 + $1.total.recordedUSD }, 2)
        let history = try await scanner.timeline(sync: nil, now: now).history
        XCTAssertEqual(history.total(.hours24, now: now).tokens, 20)
    }

    func testImportFilenamesCoverTheRegistryAndSubscriptions() throws {
        let registry = ProviderRegistry(
            http: RecordingHTTP(),
            credentials: FileCredentialStore(directory: FileManager.default.temporaryDirectory),
            environment: [:])
        let subscriptions: [SubscriptionConnectionKind] = [.claudeStatusLine, .codexAppServer, .antigravityStatusLine]
        let builtins = Set(registry.providers.map(\.id) + subscriptions.map(\.providerID))
        XCTAssertEqual(Set(SpendProvider.allCases.map(\.rawValue)), builtins.union(["vibe", "custom"]))
        XCTAssertEqual(Set(SpendProvider.allCases.compactMap(\.coverageProviderID)), builtins)
        XCTAssertEqual(SpendProvider.vibe.coverageProviderID, "mistral-vibe-cli")
        XCTAssertNil(SpendProvider.custom.coverageProviderID)
        let line = Data(#"{"id":"req","timestamp":"2026-11-01T01:02:03Z","model":"example","inputTokens":1}"#.utf8)
        for provider in SpendProvider.allCases {
            XCTAssertEqual(try UsageImport.event(line, provider: provider)?.provider, provider)
        }

        let sources = SpendLogSource.localSources(
            connections: [], home: FileManager.default.temporaryDirectory, environment: [:])
        XCTAssertEqual(Set(SpendProvider.allCases.filter(\.hasLocalReader)), Set(sources.map(\.provider)))
    }

    func testPreservesDisjointBucketsAndRecordedCost() throws {
        let line = try JSONSerialization.data(withJSONObject: [
            "id": "req-1", "timestamp": "2026-11-01T02:02:03.250+01:00", "model": "example",
            "inputTokens": 100, "cacheWrite5mTokens": 8, "cacheWrite1hTokens": 4, "cacheReadTokens": 40,
            "outputTokens": 20, "costUSD": 0.02, "sessionID": "s1", "provider": "claude", "source": "ignored",
        ] as [String: Any])
        let event = try XCTUnwrap(UsageImport.event(line, provider: .cursor))
        XCTAssertEqual(event.provider, .cursor)
        XCTAssertEqual(event.timestamp, SpendLogParser.date("2026-11-01T01:02:03.250Z"))
        XCTAssertEqual(event.model, "example")
        XCTAssertEqual(event.tokens, TokenBreakdown(input: 100, cacheWrite5m: 8, cacheWrite1h: 4, cacheRead: 40, output: 20))
        XCTAssertEqual(event.recordedUSD, 0.02)
        XCTAssertNotNil(event.sessionID)
        XCTAssertTrue(event.source.isEmpty)
    }

    func testPortableIDsDeduplicateCopiesButKeepProvidersAndRequestsSeparate() throws {
        func imported(_ provider: SpendProvider, id: String, extra: String = "") throws -> SpendEvent {
            let line = #"{"id":"\#(id)","timestamp":"2026-11-01T01:02:03Z","model":"example","inputTokens":50,"sessionID":"s1"\#(extra)}"#
            return try XCTUnwrap(UsageImport.event(Data(line.utf8), provider: provider))
        }
        let original = try imported(.cursor, id: "1")
        var copy = try imported(.cursor, id: "1", extra: #","costUSD":0"#)
        copy.source = "cursor:/different/folder:"
        let other = try imported(.cursor, id: "2")
        let custom = try imported(.custom, id: "1")
        XCTAssertEqual(original.identity, copy.identity)
        XCTAssertEqual(original.sessionID, other.sessionID)
        XCTAssertNotEqual(original.identity, custom.identity)
        XCTAssertNotEqual(original.sessionID, custom.sessionID)
        XCTAssertNil(original.recordedUSD)
        let unique = LocalSpendScanner.deduplicate([original, copy, other, custom])
        XCTAssertEqual(unique.count, 3)
        XCTAssertEqual(unique.first { $0.identity == original.identity }?.recordedUSD, 0)
    }

    func testPeriodBreakdownKeepsOnlyProvidersWithRecordedActivity() {
        let now = Date(timeIntervalSince1970: 1_791_374_400)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var usage = SpendTotal()
        usage.inputTokens = 20
        usage.unpricedEvents = 1
        let today = calendar.startOfDay(for: now)
        var summary = SpendSummary()
        summary.days = [
            SpendDay(date: today, provider: .cursor, model: "a", total: usage),
            SpendDay(date: today, provider: .cursor, model: "b", total: usage),
            SpendDay(date: today, provider: .custom, total: usage),
            SpendDay(date: today.addingTimeInterval(-86_400), provider: .gemini, total: usage),
        ]
        let totals = summary.providerTotals(period: .today, now: now, calendar: calendar)
        XCTAssertEqual(Set(totals.keys), [.cursor, .custom])
        XCTAssertEqual(totals[.cursor]?.tokens, 40)
        XCTAssertEqual(totals[.custom]?.unpricedEvents, 1)
    }

    func testRejectsBadFieldsRatherThanCountingPartialRows() throws {
        let valid: [String: Any] = [
            "id": "1", "timestamp": "2026-11-01T01:02:03Z", "model": "example", "outputTokens": 50,
        ]
        func parse(_ row: [String: Any]) throws -> SpendEvent? {
            try UsageImport.event(JSONSerialization.data(withJSONObject: row), provider: .custom)
        }
        XCTAssertEqual(try parse(valid)?.tokens, TokenBreakdown(output: 50))
        XCTAssertNil(try parse(valid)?.sessionID)
        for key in valid.keys {
            XCTAssertThrowsError(try parse(valid.filter { $0.key != key }), key)
        }
        var costOnly = valid
        costOnly["outputTokens"] = nil
        costOnly["costUSD"] = 1
        XCTAssertThrowsError(try parse(costOnly))
        let invalid: [(String, Any)] = [
            ("id", "  "), ("id", String(repeating: "a", count: 513)), ("sessionID", false),
            ("timestamp", "yesterday"), ("model", ""), ("model", "model\ntext"),
            ("inputTokens", -1), ("outputTokens", 0), ("cacheReadTokens", true),
            ("cacheWrite1hTokens", 1.5), ("cacheWrite5mTokens", "2"), ("inputTokens", 1_000_000_001),
            ("costUSD", -0.1), ("costUSD", true), ("costUSD", "1"),
        ]
        for (key, value) in invalid {
            var row = valid
            row[key] = value
            XCTAssertThrowsError(try parse(row), key)
        }
        var oversized = valid
        oversized["other"] = String(repeating: "x", count: 16_384)
        XCTAssertThrowsError(try parse(oversized))
        XCTAssertThrowsError(try UsageImport.event(Data("{".utf8), provider: .gemini))
        XCTAssertNil(try UsageImport.event(Data(" \t\r".utf8), provider: .gemini))
    }
}
