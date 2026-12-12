import XCTest
@testable import OpenQuotaCore

final class UsageParserParityTests: XCTestCase {
    private let stamp = "2026-11-15T00:00:00Z"
    private typealias Object = [String: Any]

    @discardableResult
    private func read(_ parser: inout SpendLogParser, _ type: String, _ payload: Object, at seconds: Int = 0) throws -> [SpendEvent] {
        let date = try XCTUnwrap(SpendLogParser.date(stamp)).addingTimeInterval(Double(seconds))
        let line: Object = ["type": type, "timestamp": date.ISO8601Format(), "payload": payload]
        return parser.parse(try JSONSerialization.data(withJSONObject: line), lineNumber: 1)
    }

    private func resume(_ parser: SpendLogParser) throws -> SpendLogParser {
        var next = SpendLogParser(provider: parser.provider, fileIdentity: parser.fileIdentity)
        next.state = try JSONDecoder().decode(SpendLogParser.State.self, from: JSONEncoder().encode(parser.state))
        return next
    }

    private func counts(_ input: Int, _ output: Int) -> Object {
        ["input_tokens": input, "output_tokens": output]
    }

    private func snapshot(_ last: Object, _ total: Object? = nil) -> Object {
        var info: Object = ["last_token_usage": last]
        info["total_token_usage"] = total
        return ["type": "token_count", "info": info]
    }

    func testLedgerWinsAcrossReadsResumptionsAndCompactionThenLegacyCanResume() throws {
        var parser = SpendLogParser(provider: .codex, fileIdentity: "/local/log.jsonl")
        try read(&parser, "session_meta", ["session_id": "thread"])
        try read(&parser, "turn_context", ["model": "gpt-6-astra"])
        let old = try read(&parser, "event_msg", snapshot(counts(100, 20), counts(900, 90)))
        XCTAssertEqual(old.first?.tokens.input, 100)
        try read(&parser, "event_msg", ["type": "thread_settings_applied", "thread_settings": ["service_tier": "priority"]])
        let usage = ["input_tokens": 60, "cached_input_tokens": 20, "cache_write_input_tokens": 5,
                     "output_tokens": 10, "reasoning_output_tokens": 4]
        let request: Object = ["response_id": "r1", "usage": usage]
        let first = try XCTUnwrap(read(&parser, "token_usage_record", request, at: 1).first)
        XCTAssertEqual(first.sessionID, "thread")
        XCTAssertTrue(first.fast)
        XCTAssertEqual(first.tokens, TokenBreakdown(input: 35, cacheWrite5m: 5, cacheRead: 20, output: 10))
        parser = try resume(parser)
        XCTAssertTrue(try read(&parser, "token_usage_record", request, at: 2).isEmpty)
        let rewound = snapshot(counts(60, 10), counts(510, 60))
        XCTAssertTrue(try read(&parser, "event_msg", rewound, at: 3).isEmpty)
        XCTAssertTrue(try read(&parser, "event_msg", rewound, at: 4).isEmpty)
        let compact = try read(&parser, "token_usage_record", ["response_id": "compact", "usage": counts(70, 6)], at: 5)
        XCTAssertEqual(compact.first?.tokens.output, 6)
        try read(&parser, "turn_context", ["model": "gpt-5", "service_tier": "default"])
        let marker = snapshot(["input_tokens": 0, "output_tokens": 0, "total_tokens": 48], counts(510, 60))
        XCTAssertTrue(try read(&parser, "event_msg", marker, at: 6).isEmpty)
        let legacy = try read(&parser, "event_msg", snapshot(counts(40, 3), counts(550, 63)), at: 7)
        XCTAssertEqual(legacy.first?.tokens.totalTokens, 43)
        XCTAssertEqual(legacy.first?.fast, false)
        XCTAssertFalse(parser.incomplete)
    }

    func testAnonymousRequestsKeepOriginalAttributionOnlyWhenTheyExplainTheGap() throws {
        var parser = SpendLogParser(provider: .codex, fileIdentity: "rollout")
        try read(&parser, "turn_context", ["model": "old", "service_tier": "ultrafast"])
        try read(&parser, "event_msg", snapshot(counts(50, 5), counts(50, 5)))
        XCTAssertTrue(try read(&parser, "token_usage_record", ["usage": counts(20, 2)], at: 1).isEmpty)
        parser = try resume(parser)
        try read(&parser, "turn_context", ["model": "new", "service_tier": "default"])
        try read(&parser, "token_usage_record", ["usage": counts(30, 3)], at: 2)
        let events = try read(&parser, "event_msg", snapshot(counts(30, 3), counts(100, 10)), at: 3)
        XCTAssertEqual(events.map(\.model), ["old", "new"])
        XCTAssertEqual(events.map(\.ultrafast), [true, false])
        XCTAssertEqual(events.map(\.tokens.totalTokens), [22, 33])
        XCTAssertEqual(events.first?.timestamp, SpendLogParser.date(stamp)?.addingTimeInterval(1))
        try read(&parser, "token_usage_record", ["usage": counts(10, 1)], at: 4)
        let transition = try read(&parser, "token_usage_record", ["response_id": "id", "usage": counts(40, 4)], at: 5)
        XCTAssertEqual(transition.map(\.tokens.totalTokens), [11, 44])
        try read(&parser, "turn_context", ["model": "new"])
        let next = try read(&parser, "event_msg", snapshot(counts(5, 1), counts(155, 16)), at: 6)
        XCTAssertEqual(next.first?.tokens.totalTokens, 6)
        XCTAssertFalse(parser.incomplete)
        try read(&parser, "token_usage_record", ["usage": counts(11, 1)], at: 7)
        XCTAssertTrue(try read(&parser, "event_msg", snapshot(counts(4, 2), counts(900, 90)), at: 8).isEmpty)
        XCTAssertTrue(parser.incomplete)
    }

    func testForkReplaySeedsBaselineAndLiveUsageDoesNotRequireTaskStarted() throws {
        var parser = SpendLogParser(provider: .codex, fileIdentity: "rollout")
        try read(&parser, "session_meta", ["id": "child", "source": ["subagent": ["thread_spawn": ["parent_thread_id": "p"]]]])
        try read(&parser, "session_meta", ["id": "p"])
        try read(&parser, "turn_context", ["model": "gpt-5"])
        XCTAssertTrue(try read(&parser, "token_usage_record", ["response_id": "parent", "usage": counts(50, 5)]).isEmpty)
        XCTAssertTrue(try read(&parser, "event_msg", snapshot(counts(50, 5), counts(50, 5))).isEmpty)
        parser = try resume(parser)
        let live = try read(&parser, "event_msg", snapshot(counts(50, 5), counts(100, 10)), at: 5)
        XCTAssertEqual(live.first?.sessionID, "child")
        XCTAssertEqual(live.first?.tokens.totalTokens, 55)
        let restarted = snapshot(counts(20, 2), counts(20, 2))
        XCTAssertEqual(try read(&parser, "event_msg", restarted, at: 6).count, 1)
        try read(&parser, "event_msg", snapshot(counts(10, 1), counts(30, 3)), at: 7)
        XCTAssertTrue(try read(&parser, "event_msg", restarted, at: 6).isEmpty)
        XCTAssertEqual(try read(&parser, "event_msg", snapshot(counts(10, 1), counts(40, 4)), at: 8).count, 1)
        XCTAssertFalse(parser.incomplete)
    }

    func testLegacyLastOnlyReplaysOldStateAndInvalidCacheCounts() throws {
        var parser = SpendLogParser(provider: .codex, fileIdentity: "rollout")
        let old = #"{"model":"gpt-5","sessionID":"s","sawMeta":true,"previous":[100,0,10,0],"fast":false,"ultrafast":false}"#
        parser.state = try JSONDecoder().decode(SpendLogParser.State.self, from: Data(old.utf8))
        let last = snapshot(counts(20, 4))
        XCTAssertEqual(try read(&parser, "event_msg", last).count, 1)
        parser = try resume(parser)
        XCTAssertTrue(try read(&parser, "event_msg", last, at: 1).isEmpty)
        XCTAssertTrue(try read(&parser, "event_msg", snapshot(counts(20, 4), counts(120, 14)), at: 2).isEmpty)
        XCTAssertFalse(parser.incomplete)
        let broken = ["input_tokens": 2, "cached_input_tokens": 2, "cache_write_input_tokens": 1, "output_tokens": 1]
        XCTAssertTrue(try read(&parser, "token_usage_record", ["response_id": "bad", "usage": broken]).isEmpty)
        XCTAssertTrue(parser.incomplete)
    }

    func testRestartSignatureIncludesUsageAndPendingStateIsBounded() throws {
        var parser = SpendLogParser(provider: .codex, fileIdentity: "rollout")
        try read(&parser, "turn_context", ["model": "m"])
        try read(&parser, "event_msg", snapshot(counts(50, 5), counts(50, 5)))
        let restarted = try read(&parser, "event_msg", snapshot(counts(20, 2), counts(20, 2)))
        XCTAssertEqual(restarted.first?.tokens.totalTokens, 22)
        XCTAssertFalse(parser.incomplete)
        let anonymous: Object = ["type": "token_usage_record", "timestamp": stamp,
                                 "payload": ["usage": counts(1, 1)]]
        let line = try JSONSerialization.data(withJSONObject: anonymous)
        for i in 1...257 { _ = parser.parse(line, lineNumber: i) }
        XCTAssertTrue(parser.incomplete)
        XCTAssertEqual(try resume(parser).state.ledger?.pending.count, 256)
    }

    func testSessionAndRequestIdentitiesTravelWithCopies() throws {
        func events(home: String) throws -> [SpendEvent] {
            var claude = SpendLogParser(provider: .claude, fileIdentity: "\(home)/a.jsonl")
            let message: Object = ["timestamp": stamp, "sessionId": "c", "requestId": "req",
                                   "message": ["model": "m", "usage": counts(1, 2)]]
            var events = claude.parse(try JSONSerialization.data(withJSONObject: message), lineNumber: 1)
            var copilot = SpendLogParser(provider: .copilot, fileIdentity: "\(home)/pilot/events.jsonl")
            let shutdown: Object = ["type": "session.shutdown", "timestamp": stamp,
                                    "data": ["modelMetrics": ["m": ["usage": ["inputTokens": 1]]]]]
            events += copilot.parse(try JSONSerialization.data(withJSONObject: shutdown), lineNumber: 5)
            let vibe: Object = ["session_id": "v", "start_time": stamp, "stats": ["session_prompt_tokens": 2]]
            events.append(try XCTUnwrap(VibeUsage.event(from: JSONSerialization.data(withJSONObject: vibe))))
            var codex = SpendLogParser(provider: .codex, fileIdentity: "\(home)/rollout.jsonl")
            try read(&codex, "session_meta", ["id": "x"])
            try read(&codex, "turn_context", ["model": "gpt-5"])
            for id in ["one", "two"] {
                events += try read(&codex, "token_usage_record", ["response_id": id, "usage": counts(8, 2)])
            }
            return events
        }
        let a = try events(home: "/first")
        let b = try events(home: "/second")
        XCTAssertEqual(a.compactMap(\.sessionID), ["c", "pilot", "v", "x", "x"])
        XCTAssertEqual(a.map(\.identity), b.map(\.identity))
        XCTAssertEqual(LocalSpendScanner.deduplicate(a + b).count, 5)
    }

    func testOpenCodeOptionalSessionColumnPreservesCursor() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("opencode.db")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let database = try SQLiteDatabase(url: url)
        try database.execute("""
            CREATE TABLE message (id TEXT, time_updated INTEGER, data TEXT);
            INSERT INTO message VALUES ('m',1,'{"role":"assistant","time":{"created":1300000000000},"tokens":{"input":3}}');
            """)
        let old = try OpenCodeUsage.read(databaseURL: url, after: 0, limit: 5)
        XCTAssertNil(try XCTUnwrap(old.events.first).sessionID)
        try database.execute("ALTER TABLE message ADD COLUMN session_id TEXT; UPDATE message SET session_id='o', time_updated=2")
        let new = try OpenCodeUsage.read(databaseURL: url, after: old.cursor, afterID: old.cursorID, limit: 5)
        XCTAssertEqual(new.events.first?.sessionID, "o")
        XCTAssertEqual(new.events.first?.identity, "m")
    }
}
