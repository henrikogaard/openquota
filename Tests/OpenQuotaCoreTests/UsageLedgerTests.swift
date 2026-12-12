import XCTest
@testable import OpenQuotaCore

final class UsageLedgerTests: XCTestCase {
    func testPricingCoverageUsesTokensEvenWithMixedCostsForOneModel() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let stamp = now.addingTimeInterval(-10).ISO8601Format()
        let rows = """
        {"id":"a","model":"unknown","timestamp":"\(stamp)","inputTokens":5,"costUSD":0.5}
        {"id":"b","model":"unknown","timestamp":"\(stamp)","inputTokens":2,"cacheReadTokens":13}
        """
        try Data((rows + "\n").utf8).write(to: root.appendingPathComponent("cursor.jsonl"))
        let db = root.appendingPathComponent("usage.sqlite")
        _ = await LocalSpendScanner(databaseURL: db).scan(sources: [], now: now, importFolder: root)
        let saved = await LocalSpendScanner(databaseURL: db).savedDays()
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved.first?.total.pricingCoverage, 0.25)
    }

    func testManagedProfilesAndExtraRoots() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let t3 = home.appendingPathComponent(".t3/userdata/providers/antigravity/profile/antigravity-acp/conversations")
        try FileManager.default.createDirectory(at: t3, withIntermediateDirectories: true)
        let sources = SpendLogSource.localSources(connections: [], home: home,
            environment: ["ANTIGRAVITY_DATA_DIR": home.appendingPathComponent("other").path])
        XCTAssertEqual(sources.filter { $0.directory.path == t3.resolvingSymlinksInPath().path }.count, 1)
        XCTAssertTrue(sources.contains { $0.directory.path.hasSuffix("/other/conversations") })
    }

    func testCompactionsAreNotUsageButUnknownOversizeRecordsStayVisible() {
        let data = Data(#"{"timestamp":"2026-01-01","ordinal":12,"type":"compacted","payload":{}}"#.utf8)
        XCTAssertFalse(LocalSpendScanner.oversizedLineMatters(.codex, head: data))
        XCTAssertTrue(LocalSpendScanner.oversizedLineMatters(.codex, head: Data(#"{"type":"token_usage_record"}"#.utf8)))
        XCTAssertTrue(LocalSpendScanner.oversizedLineMatters(.claude, head: data))
    }

    func testMigrationKeepsFrozenHistoryAndRejectsFutureVersions() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("usage.sqlite")
        let db = try SQLiteDatabase(url: url)
        try db.execute("""
            CREATE TABLE days(day,provider,source,model,estimated,recorded,priced,unpriced,input,cache_write,cache_read,output);
            INSERT INTO days VALUES('2025-01-01','codex','old','unknown',1,0,1,0,7,0,0,2);
            CREATE TABLE events(day,ts);
            CREATE TABLE files(key,state,offset,size,mtime,parser,unreadable);
            PRAGMA user_version=4;
        """)
        let days = await LocalSpendScanner(databaseURL: url).savedDays()
        XCTAssertEqual(days.first?.total.tokens, 9)
        XCTAssertEqual(days.first?.total.pricingCoverage, 1)
        try db.setUserVersion(999)
        let newer = await LocalSpendScanner(databaseURL: url).savedDays()
        XCTAssertTrue(newer.isEmpty)
        XCTAssertEqual(db.userVersion, 999)
        XCTAssertEqual(try db.prepare("SELECT COUNT(*) FROM days").first { $0.int(0) }, 1)
    }
}
