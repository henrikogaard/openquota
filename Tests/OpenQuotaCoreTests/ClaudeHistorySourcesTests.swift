import XCTest
@testable import OpenQuotaCore

final class ClaudeHistorySourcesTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    private let desktop = "Library/Application Support/Claude"

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func directory(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func cache(_ json: String, in name: String = "config") throws -> URL {
        let url = try directory(name).appendingPathComponent("stats-cache.json")
        try Data(json.utf8).write(to: url)
        return url
    }

    func testLiveHomesOnlyAddCachesAndDesktopIsOptIn() throws {
        let profile = try directory("config")
        let projects = try directory("config/projects")
        let stats = try cache("{}")
        let cowork = try directory("\(desktop)/local-agent-mode-sessions")
        let code = try directory("\(desktop)/claude-code-sessions")
        _ = try directory("\(desktop)/unrelated")
        _ = try cache("{}", in: ".claude-other")

        let off = ClaudeHistorySources.discover(homes: [profile], backups: [], includeDesktop: false, home: root)
        XCTAssertEqual(off.caches, [stats])
        XCTAssertTrue(off.logs.isEmpty)
        let on = ClaudeHistorySources.discover(homes: [profile, profile], backups: [profile, projects, stats, code],
                                               includeDesktop: true, home: root)
        XCTAssertEqual(on.caches, [stats])
        XCTAssertEqual(on.logs.count, 2)
        XCTAssertEqual(Set(on.logs), Set([cowork, code].map { SpendLogSource(provider: .claude, directory: $0) }))
        XCTAssertEqual(on.problems, 0)
    }

    func testMacHomeBackupChecksProfilesAndKnownSessionsOnly() throws {
        let backup = try directory("backup")
        let projects = try directory("backup/.claude/projects")
        let work = try directory("backup/.claude-work/projects")
        let stats = try cache("{}", in: "backup/.claude-work")
        let cowork = try directory("backup/\(desktop)/local-agent-mode-sessions")
        try Data().write(to: backup.appendingPathComponent(".claude.json"))
        _ = try directory("backup/projects")
        _ = try directory("backup/Documents/.claude/projects")
        _ = try cache("{}", in: "backup/Documents")

        let found = ClaudeHistorySources.discover(homes: [], backups: [backup, stats], includeDesktop: false)
        XCTAssertEqual(found.problems, 0)
        XCTAssertEqual(found.caches, [stats])
        XCTAssertEqual(Set(found.logs), Set([projects, work, cowork].map { SpendLogSource(provider: .claude, directory: $0) }))
    }

    func testExplicitRootsStayWithinSelection() throws {
        let config = try directory("config")
        let configLogs = try directory("config/projects")
        let configStats = try cache("{}")
        let projects = try directory("other/projects")
        _ = try cache("{}", in: "other")
        let stats = try cache("{}", in: "stats")
        let code = try directory("Claude/claude-code-sessions")
        let cowork = try directory("local-agent-mode-sessions")
        let found = ClaudeHistorySources.discover(homes: [], backups: [
            config, projects, stats, code.deletingLastPathComponent(), cowork, root.appendingPathComponent("missing"),
        ], includeDesktop: false)
        XCTAssertEqual(Set(found.logs), Set([configLogs, projects, code, cowork].map {
            SpendLogSource(provider: .claude, directory: $0)
        }))
        XCTAssertEqual(Set(found.caches), [configStats, stats])
        XCTAssertEqual(found.problems, 1)
    }

    func testProfileLimitReportsPartialDiscovery() throws {
        let backup = try directory("backup")
        for index in 0..<65 { _ = try directory("backup/.claude-\(index)/projects") }
        let found = ClaudeHistorySources.discover(homes: [], backups: [backup], includeDesktop: false)
        XCTAssertEqual(found.logs.count, 64)
        XCTAssertGreaterThan(found.problems, 0)
    }

    func testNoLinkedFilesOrLinkedIntermediateDirectories() throws {
        let backup = try directory("backup")
        let target = try directory("outside/projects")
        let stats = try cache(#"{"dailyActivity":[]}"#, in: "outside")
        _ = try directory("outside/Application Support/Claude/claude-code-sessions")
        let alias = backup.appendingPathComponent("Library")
        let linked = backup.appendingPathComponent("stats-cache.json")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: target.deletingLastPathComponent())
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: stats)
        try FileManager.default.createSymbolicLink(at: backup.appendingPathComponent("projects"), withDestinationURL: target)
        let nested = alias.appendingPathComponent("stats-cache.json")
        let found = ClaudeHistorySources.discover(homes: [backup], backups: [backup, linked, nested],
                                                  includeDesktop: true, home: backup)
        XCTAssertTrue(found.caches.isEmpty)
        XCTAssertTrue(found.logs.isEmpty)
        XCTAssertGreaterThan(found.problems, 0)
        XCTAssertThrowsError(try ClaudeStatsCache.read(linked))
        XCTAssertThrowsError(try ClaudeStatsCache.read(nested))
    }

    func testCacheKeepsDailyActivityAndLifetimeAggregatesSeparate() throws {
        let url = try cache("""
            {"dailyModelTokens":[{"date":"2024-02-29","tokensByModel":{"private-model":10,"other":5}}],
             "dailyActivity":[{"date":"2024-03-02","messageCount":7,"sessionCount":1,"toolCallCount":3},
                              {"date":"2024-03-03","messageCount":0,"sessionCount":0,"toolCallCount":0}],
             "modelUsage":{"private-model":{"inputTokens":10,"outputTokens":5,"cacheReadInputTokens":100,
                 "cacheCreationInputTokens":20,"webSearchRequests":5,"maxOutputTokens":16000},"other":{"outputTokens":2}},
             "longestSession":{"sessionId":"private-session"}}
            """)
        let result = try ClaudeStatsCache.read(url)
        XCTAssertEqual(result.dailyTokens, ["2024-02-29": 15])
        XCTAssertEqual(result.activeDays, ["2024-03-02"])
        XCTAssertEqual(result.lifetimeTokens, 137)
        let encoded = try JSONEncoder().encode(result)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("private"))
        XCTAssertEqual(try JSONDecoder().decode(ClaudeStatsCache.self, from: encoded), result)
        let onlyDays = try ClaudeStatsCache.read(cache(#"{"dailyModelTokens":[{"date":"2026-01-01","tokensByModel":{"m":1}}]}"#))
        XCTAssertNil(onlyDays.lifetimeTokens)
        XCTAssertTrue(onlyDays.activeDays.isEmpty)
    }

    func testCacheRejectsInvalidDatesCountsAndOversizedFiles() throws {
        for json in [
            "{}", #"{"dailyActivity":[{"date":"2026-02-29"}]}"#, #"{"dailyActivity":[{"date":"2026-1-01"}]}"#,
            #"{"dailyActivity":[{"date":"2026-01-01","messageCount":-1}]}"#,
            #"{"dailyModelTokens":[{"date":"2026-01-01","tokensByModel":{"m":false}}]}"#,
            #"{"dailyModelTokens":[{"date":"2026-01-01","tokensByModel":{"m":-1}}]}"#,
            #"{"modelUsage":{"m":{"inputTokens":1.5}}}"#, #"{"modelUsage":{"m":{"outputTokens":"100"}}}"#,
            #"{"modelUsage":{"m":{"inputTokens":9223372036854775807,"cacheReadInputTokens":1}}}"#,
        ] {
            let url = try cache(json)
            XCTAssertThrowsError(try ClaudeStatsCache.read(url), json)
        }
        let large = try cache(#"{"dailyActivity":[]}"# + String(repeating: " ", count: 4 * 1_024 * 1_024))
        XCTAssertThrowsError(try ClaudeStatsCache.read(large))
    }
}
