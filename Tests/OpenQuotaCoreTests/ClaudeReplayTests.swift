import Foundation
import XCTest
@testable import OpenQuotaCore

final class ClaudeReplayTests: XCTestCase {
    private func transcript(identified: Bool, client: String = "claude-desktop") -> String {
        let firstOutput = identified ? 100 : 25
        let firstID = identified ? #""requestId":"req-1","# : ""
        let secondID = identified ? #""requestId":"req-2","# : ""
        return """
        {"type":"assistant","entrypoint":"\(client)","timestamp":"2026-11-20T10:01:00Z",\(firstID)"message":{"id":"msg-1","model":"claude-sonnet-4","usage":{"input_tokens":2,"output_tokens":\(firstOutput),"cache_creation_input_tokens":53614,"cache_read_input_tokens":22682}}}
        {"type":"assistant","entrypoint":"\(client)","timestamp":"2026-11-20T10:02:00Z",\(secondID)"message":{"id":"msg-2","model":"claude-sonnet-4","usage":{"input_tokens":2,"output_tokens":30,"cache_creation_input_tokens":656,"cache_read_input_tokens":76296}}}
        {"type":"result","timestamp":"2026-11-20T10:03:00Z","usage":{"input_tokens":4,"output_tokens":\(firstOutput + 30),"cache_creation_input_tokens":54270,"cache_read_input_tokens":98978}}

        """
    }

    private func parse(_ log: String, file: String) -> [SpendEvent] {
        var parser = SpendLogParser(provider: .claude, fileIdentity: file)
        let events = log.split(separator: "\n").enumerated().flatMap { index, line in
            parser.parse(Data(line.utf8), lineNumber: index + 1)
        }
        XCTAssertFalse(parser.incomplete)
        XCTAssertEqual(events.map(\.identity), ["msg-1", "msg-2"])
        return events
    }

    func testDesktopCopiesAndCLIOverlapInEitherOrder() {
        let partial = parse(transcript(identified: false), file: "partial.jsonl")
        let full = parse(transcript(identified: true), file: "complete.jsonl")
        let cli = parse(transcript(identified: true, client: "cli"), file: "cli.jsonl")
        for events in [partial + full, full + partial, cli + partial + full, full + partial + cli] {
            let merged = LocalSpendScanner.deduplicate(events)
            XCTAssertEqual(merged.map(\.requestID), ["req-1", "req-2"])
            XCTAssertEqual(merged.map(\.tokens.output), [100, 30])
            XCTAssertEqual(merged.reduce(0) { $0 + $1.tokens.totalTokens }, 153_382)
        }
    }

    func testRicherAnonymousCopyRetainsRequestThroughRepeatedMerges() throws {
        let anonymous = SpendEvent(timestamp: .distantPast, provider: .claude, model: "example",
                                   tokens: TokenBreakdown(output: 100), recordedUSD: 1.25, identity: "same")
        var first = anonymous
        first.tokens.output = 25
        first.recordedUSD = nil
        first.requestID = "a"
        first.sessionID = "session"
        var second = first
        second.requestID = "b"
        var replay = second
        replay.sidechain = true
        replay.tokens.output = 500
        for pair in [[anonymous, first], [first, anonymous]] {
            let local = LocalSpendScanner.deduplicate(pair)
            XCTAssertEqual(local.map(\.requestID), ["a"])
            XCTAssertEqual(local.first?.recordedUSD, 1.25)
            XCTAssertEqual(local.first?.sessionID, "session")
            let replayFirst = [replay] + pair + [second]
            let replayLast = [second] + pair + [replay]
            let orders: [[SpendEvent]] = [local + [second], [second] + local, replayFirst, replayLast]
            for events in orders {
                let merged = LocalSpendScanner.deduplicate(events)
                XCTAssertEqual(merged.count, 2)
                XCTAssertEqual(try XCTUnwrap(merged.first { $0.requestID == "a" }).tokens.output, 100)
                XCTAssertEqual(try XCTUnwrap(merged.first { $0.requestID == "b" }).tokens.output, 25)
                XCTAssertFalse(merged.contains(where: \.sidechain))
            }
        }
    }

    func testEqualUsageKeepsSpeedAndRecordedPriceInEitherOrder() {
        var charged = SpendEvent(timestamp: .distantPast, provider: .claude, model: "example",
                                 tokens: TokenBreakdown(output: 10), recordedUSD: 0.25, identity: "msg")
        var fast = charged
        fast.recordedUSD = nil
        fast.hasSpeed = true
        fast.tokens.isFast = true
        for chargedHasID in [true, false] {
            charged.requestID = chargedHasID ? "req" : nil
            fast.requestID = chargedHasID ? nil : "req"
            for pair in [[charged, fast], [fast, charged]] {
                let merged = LocalSpendScanner.deduplicate(pair)
                XCTAssertEqual(merged.map(\.requestID), ["req"])
                XCTAssertEqual(merged.first?.tokens.isFast, true)
                XCTAssertEqual(merged.first?.recordedUSD, 0.25)
            }
        }
    }

    func testMissingRequestFallbackIsClaudeOnly() {
        let anonymous = SpendEvent(timestamp: .distantPast, provider: .codex, model: "example",
                                   tokens: TokenBreakdown(output: 10), identity: "msg")
        var identified = anonymous
        identified.requestID = "req"
        XCTAssertEqual(LocalSpendScanner.deduplicate([anonymous, identified, anonymous]).count, 2)
    }

    func testTwoMacsShareOnlyTheCombinedCopies() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = try XCTUnwrap(SpendLogParser.date("2026-11-20T12:00:00Z"))
        let machines = [LocalSpendScanner(), LocalSpendScanner()]
        let configs = machines.indices.map { UsageSync(folder: root, id: UUID(), name: "Mac \($0)") }
        for (index, scanner) in machines.enumerated() {
            let logs = root.appendingPathComponent("mac-\(index)/projects")
            try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
            let log = transcript(identified: index == 1)
            try Data(log.utf8).write(to: logs.appendingPathComponent("session.jsonl"))
            _ = await scanner.scan(sources: [.init(provider: .claude, directory: logs)], now: now)
            _ = try await scanner.timeline(sync: configs[index], now: now)
        }
        for (index, scanner) in machines.enumerated() {
            let timeline = try await scanner.timeline(sync: configs[index], now: now)
            XCTAssertEqual(timeline.unavailableFiles, 0)
            XCTAssertEqual(timeline.duplicates, 2)
            XCTAssertEqual(timeline.history.total(.all, now: now).events, 2)
            XCTAssertEqual(timeline.history.filtered(device: UsageSync.shared).total(.all, now: now).tokens, 153_382)
            XCTAssertEqual(timeline.byDevice[configs[0].id]?.total(.all, now: now).tokens, 153_307)
            XCTAssertEqual(timeline.byDevice[configs[1].id]?.total(.all, now: now).tokens, 153_382)
        }
    }
}
