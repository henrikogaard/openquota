import Foundation
import XCTest
@testable import OpenQuotaCore

final class UsageSyncTests: XCTestCase {
    func testCorrectedImportClearsTheOldDayOnOtherMacs() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = try XCTUnwrap(SpendLogParser.date("2026-11-01T12:00:00Z"))
        let local = LocalSpendScanner()
        let viewer = LocalSpendScanner()
        let a = UsageSync(folder: root, id: UUID(), name: "Desk")
        let b = UsageSync(folder: root, id: UUID(), name: "Mobile")
        let file = root.appendingPathComponent("cursor.jsonl")
        for daysAgo in [8, 7] {
            let date = now.addingTimeInterval(Double(-daysAgo * 86400))
            let line = #"{"id":"same","model":"basic","timestamp":"\#(date.ISO8601Format())","inputTokens":10}"#
            try Data((line + "\n").utf8).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
            _ = await local.scan(sources: [], now: now, importFolder: root)
            let published = try await local.timeline(sync: a, now: now)
            let viewed = try await viewer.timeline(sync: b, now: now)
            XCTAssertEqual(published.history.total(.days30, now: now).tokens, 10)
            XCTAssertEqual(viewed.history.total(.days30, now: now).tokens, 10)
            XCTAssertEqual(viewed.history.rows.map(\.day), published.history.rows.map(\.day))
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertEqual(files.filter { $0.hasSuffix(".json") }.count, 2)
    }

    func testPeerUpdateInvalidatesCachedDayAndMalformedFilesDoNotHideLocalHistory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = try XCTUnwrap(SpendLogParser.date("2026-11-01T12:00:00Z"))
        let date = now.addingTimeInterval(-8 * 86400)
        let day = Int(date.timeIntervalSince1970 / 86400)
        let a = UsageSync(folder: root, id: UUID(), name: "Desk")
        let b = UsageSync(folder: root, id: UUID(), name: "Mobile")
        let db = root.appendingPathComponent("usage.sqlite")
        let scanner = LocalSpendScanner(databaseURL: db)
        let line = #"{"id":"a","model":"small","timestamp":"\#(date.ISO8601Format())","inputTokens":10}"#
        try Data((line + "\n").utf8).write(to: root.appendingPathComponent("cursor.jsonl"))
        _ = await scanner.scan(sources: [], now: now, importFolder: root)
        var peer = SpendEvent(timestamp: date, provider: .antigravity, model: "Gemini 4 Neon (Extra High)",
                              tokens: TokenBreakdown(input: 300), identity: "123")
        try b.publish([peer], day: day)
        let first = try await scanner.timeline(sync: a, now: now)
        XCTAssertEqual(first.received[b.id], now)
        let later = now.addingTimeInterval(60)
        let unchanged = try await scanner.timeline(sync: a, now: later)
        XCTAssertEqual(unchanged.received[b.id], now)
        let reopened = try await LocalSpendScanner(databaseURL: db).timeline(sync: a, now: later)
        XCTAssertEqual(reopened.received[b.id], now)
        XCTAssertEqual(first.history.total(.days30, now: now).tokens, 310)
        XCTAssertEqual(first.history.filtered(device: b.id).rows.first?.model, peer.model)
        _ = try await scanner.timeline(sync: a, now: now)
        peer.tokens.input = 400
        try b.publish([peer], day: day)
        let second = try await scanner.timeline(sync: a, now: later)
        XCTAssertEqual(second.received[b.id], later)
        XCTAssertEqual(second.unavailableFiles, 0)
        XCTAssertEqual(second.history.total(.days30, now: now).tokens, 410)
        let file = b.file(day: day)
        try FileManager.default.moveItem(at: file, to: root.appendingPathComponent("offline"))
        let missing = try await scanner.timeline(sync: a, now: later)
        XCTAssertEqual(missing.missing[b.id], 1)
        XCTAssertEqual(missing.received[b.id], later)
        XCTAssertEqual(missing.unavailableFiles, 1)
        try Data("broken".utf8).write(to: file, options: .atomic)
        let expired = root.appendingPathComponent(".openquota-1-\(UUID().uuidString).json.icloud")
        try Data().write(to: expired)
        let third = try await scanner.timeline(sync: a, now: now)
        XCTAssertEqual(third.unavailableFiles, 1)
        XCTAssertEqual(third.history.total(.days30, now: now).tokens, 10)
    }

    func testCopiedSessionsAreCountedOnceAcrossMachinesAndTheRollingWindowIsExact() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = try XCTUnwrap(SpendLogParser.date("2026-10-25T13:37:00Z"))
        var oslo = Calendar(identifier: .gregorian)
        oslo.timeZone = TimeZone(identifier: "Europe/Oslo")!
        let syncFolder = root.appendingPathComponent("shared")
        try FileManager.default.createDirectory(at: syncFolder, withIntermediateDirectories: true)
        let ids = [UUID(), UUID()].sorted { $0.uuidString < $1.uuidString }
        let machines = [LocalSpendScanner(), LocalSpendScanner()]
        let configs = ids.enumerated().map { index, id in
            UsageSync(folder: syncFolder, id: id, name: "Mac \(index)")
        }
        for (i, mac) in machines.enumerated() {
            let logs = root.appendingPathComponent("private-\(i)/projects")
            try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
            var file = ""
            for (key, offset) in [("unique-\(i)", -100), ("copy", -86400), ("outside", -86401)] {
                let stamp = now.addingTimeInterval(Double(offset)).ISO8601Format()
                file += """
                {"timestamp":"\(stamp)","sessionId":"private-session","message":{"id":"secret-\(key)","model":"unknown","content":"NEVER SEND","usage":{"input_tokens":8,"output_tokens":2}}}
                """ + "\n"
            }
            try Data(file.utf8).write(to: logs.appendingPathComponent("sample.jsonl"))
            let summary = await mac.scan(sources: [.init(provider: .claude, directory: logs)], now: now, calendar: oslo)
            XCTAssertEqual(summary.days.reduce(0) { $0 + $1.total.tokens }, 30)
            _ = try await mac.timeline(sync: configs[i], now: now, calendar: oslo)
        }
        for (i, mac) in machines.enumerated() {
            let report = try await mac.timeline(sync: configs[i], now: now, calendar: oslo)
            XCTAssertEqual(report.unavailableFiles, 0)
            let recent = report.history.total(.hours24, now: now, calendar: oslo)
            XCTAssertEqual(recent.tokens, 30)
            XCTAssertEqual(report.duplicates, 2)
            for id in ids {
                let single = try XCTUnwrap(report.byDevice[id])
                XCTAssertEqual(single.total(.all, now: now, calendar: oslo).tokens, 30)
                XCTAssertEqual(single.total(.hours24, now: now, calendar: oslo).tokens, 20)
                XCTAssertEqual(single.previousTotal(.hours24, now: now, calendar: oslo)?.tokens, 10)
            }
            XCTAssertEqual(report.history.previousTotal(.hours24, now: now, calendar: oslo)?.tokens, 10)
            XCTAssertEqual(recent.sessions.count, 1)
            XCTAssertEqual(report.history.total(.all, now: now, calendar: oslo).tokens, 40)
            XCTAssertEqual(report.history.filtered(device: UsageSync.shared).total(.all, now: now, calendar: oslo).tokens, 20)
            XCTAssertEqual(report.history.filtered(device: ids[1]).total(.all, now: now, calendar: oslo).tokens, 10)
            XCTAssertEqual(report.history.buckets(.hours24, now: now, calendar: oslo).map(\.total.tokens).reduce(0,+), 30)
            let local = try await mac.timeline(sync: nil, now: now, calendar: oslo)
            XCTAssertEqual(local.history.previousTotal(.hours24, now: now, calendar: oslo)?.tokens, 10)
            XCTAssertEqual(local.history.total(.all, now: now, calendar: oslo).tokens, 30)
        }
        let files = try FileManager.default.contentsOfDirectory(at: syncFolder, includingPropertiesForKeys: nil)
        XCTAssertFalse(files.isEmpty)
        for file in files {
            let body = try String(contentsOf: file, encoding: .utf8)
            for sensitive in ["private-", "NEVER SEND", "secret-", root.path] { XCTAssertFalse(body.contains(sensitive)) }
        }
    }
}
