import XCTest
@testable import OpenQuotaCore

final class AntigravityUsageParityTests: XCTestCase {
    private func varint(_ value: Int) -> Data {
        var value = value
        var data = Data()
        while value >= 128 {
            data.append(UInt8(value & 127) | 128)
            value >>= 7
        }
        data.append(UInt8(value))
        return data
    }

    private func number(_ field: Int, _ value: Int) -> Data { varint(field << 3) + varint(value) }
    private func blob(_ field: Int, _ value: Data) -> Data { varint(field << 3 | 2) + varint(value.count) + value }
    private func text(_ field: Int, _ value: String) -> Data { blob(field, Data(value.utf8)) }
    private func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    private func read(steps: [Data]? = nil, generations: [Data]? = nil, trajectory: Int? = nil,
                      limit: Int = 20) throws -> AntigravityUsage.Usage {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("conversation-id.db")
        let db = try SQLiteDatabase(url: url)
        if let steps {
            try db.execute("CREATE TABLE steps(idx INTEGER PRIMARY KEY, metadata BLOB)")
            for (index, step) in steps.enumerated() {
                try db.execute("INSERT INTO steps VALUES (\(index),x'\(hex(step))')")
            }
        }
        if let generations {
            try db.execute("CREATE TABLE gen_metadata(idx INTEGER PRIMARY KEY, data BLOB)")
            for (index, generation) in generations.enumerated() {
                try db.execute("INSERT INTO gen_metadata VALUES (\(index),x'\(hex(blob(1, generation)))')")
            }
        }
        if let trajectory {
            try db.execute("CREATE TABLE trajectory_metadata_blob(data BLOB)")
            try db.execute("INSERT INTO trajectory_metadata_blob VALUES (x'\(hex(blob(2, number(1, trajectory))))')")
        }
        return try AntigravityUsage.read(databaseURL: url, limit: limit)
    }

    func testStepAndGenerationAliasesMergeTransitivelyAndDistinctRetriesSurvive() throws {
        let stamp = 1_790_000_000
        let main = number(2, 80) + number(3, 7) + text(11, "a")
        let retry = number(1, 1026) + number(2, 11) + text(12, "b")
        let extra = number(1, 246) + number(2, 9) + text(7, "c")
        var step = blob(8, number(1, stamp)) + blob(1, number(1, stamp - 10)) + blob(9, main)
        step += blob(28, blob(2, retry)) + blob(28, blob(2, extra))
        let other = blob(9, number(4, 4) + number(5, 50) + text(7, "alias"))
        let bridge = text(11, "a") + text(7, "alias") + number(9, 6) + number(10, 3)
        var generation = text(19, "Gemini 3 Pro") + blob(4, bridge) + blob(9, blob(4, number(1, stamp + 2)))
        generation += blob(17, blob(2, retry)) + blob(17, blob(2, extra))
        let usage = try read(steps: [step, other], generations: [generation])
        XCTAssertEqual(usage.events.count, 3)
        XCTAssertEqual(Set(usage.events.compactMap(\.sessionID)), ["conversation-id"])
        let event = try XCTUnwrap(usage.events.first { $0.model == "gemini-3-pro" })
        XCTAssertEqual(event.tokens, TokenBreakdown(input: 80, cacheWrite5m: 4, cacheRead: 50, output: 9))
        XCTAssertEqual(event.timestamp.timeIntervalSince1970, Double(stamp))
        XCTAssertEqual(usage.events.first { $0.model == "claude-opus-4-6" }?.tokens.input, 11)
        XCTAssertEqual(usage.events.first { $0.model == "gemini-2.5-pro" }?.tokens.input, 9)
        XCTAssertFalse(usage.truncated)
    }

    func testStepOnlyStoreUsesTrajectoryAndLearnedModelsAndCapsRetries() throws {
        let stamp = 1_790_000_000
        let first = blob(9, number(1, 8001) + number(2, 25))
        let second = blob(24, number(1, 8001) + text(12, "Claude Opus 4.6")) + blob(9, number(2, 19))
        let steps = [first, second]
        let usage = try read(steps: steps, trajectory: stamp)
        XCTAssertEqual(usage.events.map(\.model), ["claude-opus-4-6", "claude-opus-4-6"])
        XCTAssertEqual(usage.events.map(\.timestamp.timeIntervalSince1970), [Double(stamp), Double(stamp)])
        let copy = try read(steps: steps, trajectory: stamp)
        XCTAssertEqual(usage.events.map(\.identity), copy.events.map(\.identity))
        XCTAssertEqual(Set(usage.events.map(\.identity)).count, 2)
        let capped = try read(steps: [first + blob(28, blob(2, number(2, 1)))], limit: 1)
        XCTAssertTrue(capped.truncated)
        XCTAssertEqual(capped.events.count, 1)
    }

    func testGenerationTimeAndModelFallbackByMatchingStepIndex() throws {
        let stamp = 1_790_000_000
        let named = text(21, "Claude Sonnet 4.6")
        let timed = blob(9, blob(4, number(1, stamp))) + blob(4, number(2, 20) + number(1, 246))
        let usage = try read(steps: [blob(9, number(2, 10))], generations: [named, timed], trajectory: stamp + 50)
        XCTAssertEqual(usage.events.first { $0.tokens.input == 10 }?.model, "claude-sonnet-4-6")
        XCTAssertEqual(usage.events.first { $0.tokens.input == 20 }?.timestamp.timeIntervalSince1970, Double(stamp))
        let generationOnly = try read(generations: [timed])
        XCTAssertEqual(generationOnly.events.first?.model, "gemini-2.5-pro")
    }
}
