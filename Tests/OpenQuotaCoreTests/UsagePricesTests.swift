import Foundation
import XCTest
@testable import OpenQuotaCore

final class UsagePricesTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_795_824_000)

    func testPriceChangesRecomputeSavedRequestsWithoutReadingTheLogAgain() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appendingPathComponent("usage.sqlite")
        let line = #"{"id":"req","timestamp":"\#(now.ISO8601Format())","model":"custom-tier","inputTokens":1000000,"cacheReadTokens":1000000}"#
        try Data((line + "\n").utf8).write(to: directory.appendingPathComponent("cursor.jsonl"))
        for input in [2.0, 4.0, 0.0] {
            var prices = UsagePrices()
            XCTAssertTrue(prices.set(.rates(input: input, output: 1, cacheRead: 0, cacheWrite: 1), for: "custom-tier"))
            let scanner = LocalSpendScanner(limits: .init(), pricing: prices.applying(to: .empty), databaseURL: database)
            let scan = await scanner.scan(sources: [], now: now, importFolder: directory)
            XCTAssertEqual(scan.filesReused, input == 2 ? 0 : 1)
            XCTAssertEqual(scan.days.first?.total.dollars, input)
            XCTAssertEqual(scan.days.first?.total.savingsUSD, input)
            let report = try await scanner.timeline(sync: nil, now: now)
            XCTAssertEqual(report.history.total(.hours24, now: now).savingsUSD, input)
        }
    }

    func testPublishedPricesAndAliases() throws {
        let pricing = try ModelPricing.bundled()
        for model in ["gpt-6.3-astra", "gpt-6.2-astra", "gpt-6.2-sol"] {
            let input = model.hasSuffix("sol") ? 2.0 : 8.0
            let rates = try XCTUnwrap(pricing.resolve(model: model))
            XCTAssertEqual(rates.inputPerMillion, input)
            XCTAssertEqual(rates.outputPerMillion, input * 5)
            XCTAssertEqual(rates.cacheReadPerMillion, input / 20)
            XCTAssertEqual(rates.cacheWritePerMillion, input * 1.25)
            XCTAssertEqual(pricing.resolve(model: "openai/\(model)-xhigh"), rates)
            XCTAssertEqual(pricing.resolve(model: "\(model)-2026-12-09"), rates)
            XCTAssertEqual(pricing.resolve(model: "\(model)-max-fast"), rates.scaled(by: 2))
            let short = TokenBreakdown(input: 270_000, cacheWrite5m: 1_000, cacheRead: 1_000, output: 1_000)
            var long = short
            long.cacheRead += 1
            XCTAssertEqual(rates.costDollars(for: short), input * 0.2763, accuracy: 1e-10)
            XCTAssertEqual(rates.costDollars(for: long), input * 0.5501001, accuracy: 1e-10)
        }
        for model in ["gemini-4-neon", "gemini-4-neon-low", "gemini-4-neon-medium", "gemini-4-neon-high",
                      "gemini-4-neon-xhigh", "Gemini 4 Neon (Extra High)", "google/antigravity-gemini-4-neon"] {
            let rates = try XCTUnwrap(pricing.resolve(model: model))
            XCTAssertEqual(rates.inputPerMillion, 3)
            XCTAssertEqual(rates.cacheReadPerMillion, 0.15)
            XCTAssertEqual(rates.outputPerMillion, 15)
        }
        XCTAssertEqual(pricing.resolve(model: "claude-sonnet-5.5")?.cacheReadPerMillion, 0.1)
        XCTAssertEqual(pricing.resolve(model: "gpt-5.6-sol")?.inputPerMillion, 5)
        XCTAssertNil(pricing.resolve(model: "gpt-6.4-astra"))
        XCTAssertNil(pricing.resolve(model: "gemini-4-neon-unpublished"))
    }

    func testSavingsUseRequestWideRatesAndOnlyOneSpeedMultiplier() throws {
        let pricing = try ModelPricing.bundled()
        var event = SpendEvent(timestamp: now, provider: .codex, model: "gpt-6.3-astra-high-fast",
                               tokens: .init(input: 271_000, cacheRead: 1_000), identity: "sample", fast: true)
        XCTAssertEqual(pricing.cacheSavings(for: event), 0.0152, accuracy: 1e-10)
        event.tokens.input += 1
        XCTAssertEqual(pricing.cacheSavings(for: event), 0.0304, accuracy: 1e-10)
        event.model = "gpt-6.2-astra"
        event.ultrafast = true
        XCTAssertEqual(pricing.cacheSavings(for: event), 0.0456, accuracy: 1e-10)
        event.model = "gpt-6.2-sol"
        XCTAssertEqual(pricing.cacheSavings(for: event), 0.0114, accuracy: 1e-10)
        let rates = try XCTUnwrap(pricing.resolve(model: event.model))
        XCTAssertEqual(CodexUsagePricing.cost(rates: rates, tokens: event.tokens, model: event.model,
                                            fastTier: true, ultrafastTier: true, at: event.timestamp),
                       (271_001 * 4.0 + 1_000 * 0.2) * 3 / 1_000_000, accuracy: 1e-10)
        event.timestamp = Date(timeIntervalSince1970: 1_803_888_000) // March 1, 2027, midnight Pacific
        XCTAssertEqual(pricing.cacheSavings(for: event), 0.0228, accuracy: 1e-10)
        event.model = "gpt-6.1-sol"
        XCTAssertEqual(pricing.cacheSavings(for: event), 0.0228, accuracy: 1e-10)
        event.model = "gpt-5.5-pro"
        XCTAssertEqual(pricing.cacheSavings(for: event), 0)
        event.provider = .claude
        event.model = "claude-haiku-5-5"
        XCTAssertEqual(pricing.cacheSavings(for: event), 0.00045, accuracy: 1e-10)
        event.model = "claude-fable-5-2"
        event.tokens.isFast = true
        XCTAssertEqual(pricing.cacheSavings(for: event), 0.0156, accuracy: 1e-10)
        event.model = "unpublished"
        XCTAssertEqual(pricing.cacheSavings(for: event), 0)
    }

    func testCustomRatesAliasResetAndPreferences() async throws {
        let suite = "UsagePricesTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var prices = UsagePrices.current(in: defaults)
        XCTAssertFalse(prices.automaticUpdates)
        let bundled = await prices.resolvePricing()
        XCTAssertFalse(prices.set(.rates(input: -1, output: 2, cacheRead: 0, cacheWrite: 1), for: "model"))
        XCTAssertFalse(prices.set(.rates(input: .infinity, output: 2, cacheRead: 0, cacheWrite: 1), for: "model"))
        XCTAssertFalse(prices.set(.alias(""), for: "model"))
        XCTAssertTrue(prices.set(.alias("gpt-6.3-astra"), for: "experimental"))
        XCTAssertFalse(prices.set(.alias("experimental"), for: "gpt-6.3-astra"))
        XCTAssertTrue(prices.set(.rates(input: 1, output: 3, cacheRead: 0, cacheWrite: 2), for: "gpt-6.3-astra"))
        prices.save(to: defaults)
        let restored = UsagePrices.current(in: defaults)
        XCTAssertEqual(restored, prices)
        let edited = await restored.resolvePricing()
        XCTAssertNotEqual(edited.revision, bundled.revision)
        XCTAssertEqual(edited.resolve(model: "experimental")?.cacheWritePerMillion, 2)
        let event = SpendEvent(timestamp: now, provider: .codex, model: "experimental",
                               tokens: .init(input: 300_000, cacheRead: 100_000), identity: "sample")
        XCTAssertEqual(edited.cacheSavings(for: event), 0.1, accuracy: 1e-10)
        XCTAssertTrue(prices.set(nil, for: "gpt-6.3-astra"))
        let reset = await prices.resolvePricing()
        XCTAssertEqual(reset.resolve(model: "experimental"), bundled.resolve(model: "gpt-6.3-astra"))
        XCTAssertTrue(prices.set(nil, for: "experimental"))
        let original = await prices.resolvePricing()
        XCTAssertEqual(original.revision, bundled.revision)
    }

    func testPartialOrIncompatibleFeedTiersCannotReplaceCuratedRates() async throws {
        let model = "gpt-6.2-astra"
        let base = try XCTUnwrap(ModelPricing.bundled().resolve(model: model))
        var prices = UsagePrices()
        prices.automaticUpdates = true
        for (threshold, complete) in [(272, false), (200, true), (272, true)] {
            let suffix = "_above_\(threshold)k_tokens"
            var entry = ["input_cost_per_token": 9e-6, "output_cost_per_token": 41e-6,
                         "cache_read_input_token_cost": 0.5e-6, "cache_creation_input_token_cost": 11e-6,
                         "input_cost_per_token" + suffix: 18e-6]
            if complete {
                entry["output_cost_per_token" + suffix] = 65e-6
                entry["cache_read_input_token_cost" + suffix] = 1e-6
                entry["cache_creation_input_token_cost" + suffix] = 22e-6
            }
            let payload = try JSONSerialization.data(withJSONObject: [model: entry])
            let feed = UsagePriceFeed(cacheURL: nil) { payload }
            let refreshed = await feed.resolve(prices)
            let rates = try XCTUnwrap(refreshed.resolve(model: model))
            if threshold == 272 && complete {
                XCTAssertEqual(rates.inputPerMillion, 9)
                XCTAssertEqual(rates.outputAbove200kPerMillion, 65)
            } else {
                XCTAssertTrue(rates == base, "Curated tier was replaced for \(threshold)k, complete = \(complete)")
            }
        }
    }

    func testOptInDailyRefreshOfflineCacheAndRevisions() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("catalog.json")
        let http = PriceResponses()
        let feed = UsagePriceFeed(cacheURL: url) { try await http.fetch() }
        var prices = UsagePrices()
        let bundled = await feed.resolve(prices, now: now)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let disabledCount = await http.count
        XCTAssertEqual(disabledCount, 0)
        prices.automaticUpdates = true
        let preview = await feed.resolve(prices, now: now, refresh: false)
        XCTAssertEqual(preview.revision, bundled.revision)
        let fresh = await feed.resolve(prices, now: now)
        XCTAssertNotEqual(fresh.revision, bundled.revision)
        XCTAssertEqual(fresh.resolve(model: "synthetic")?.inputPerMillion, 3)
        XCTAssertEqual(fresh.resolve(model: "synthetic")?.longContextThresholdTokens, 272_000)
        XCTAssertNotNil(fresh.resolve(model: "gemini-4-neon"))
        let restarted = UsagePriceFeed(cacheURL: url) { try await http.fetch() }
        let reused = await restarted.resolve(prices, now: now.addingTimeInterval(86_399))
        XCTAssertEqual(reused.revision, fresh.revision)
        XCTAssertEqual(reused.resolve(model: "synthetic"), fresh.resolve(model: "synthetic"))
        let failed = await restarted.resolve(prices, now: now.addingTimeInterval(86_400))
        XCTAssertEqual(failed.revision, fresh.revision)
        let offline = UsagePriceFeed(cacheURL: url) { try await http.fetch() }
        let lastGood = await offline.resolve(prices, now: now.addingTimeInterval(86_401))
        XCTAssertEqual(lastGood.revision, fresh.revision)
        let attempts = await http.count
        XCTAssertEqual(attempts, 2)
        let invalid = await offline.resolve(prices, now: now.addingTimeInterval(2 * 86_400))
        XCTAssertEqual(invalid.revision, fresh.revision)
        let changed = await offline.resolve(prices, now: now.addingTimeInterval(3 * 86_400))
        XCTAssertNotEqual(changed.revision, fresh.revision)
        XCTAssertEqual(changed.resolve(model: "synthetic")?.inputPerMillion, 4)
        let unchanged = await offline.resolve(prices, now: now.addingTimeInterval(4 * 86_400))
        XCTAssertEqual(unchanged.revision, changed.revision)
        let oversized = UsagePriceFeed(cacheURL: url) {
            var data = Data(#"{"synthetic":{"input_cost_per_token":0,"output_cost_per_token":0}}"#.utf8)
            data.append(Data(repeating: 32, count: 8 * 1_048_576))
            return data
        }
        let retained = await oversized.resolve(prices, now: now.addingTimeInterval(5 * 86_400))
        XCTAssertEqual(retained.revision, changed.revision)
        XCTAssertTrue(prices.set(.rates(input: 5, output: 1, cacheRead: 0, cacheWrite: 0), for: "synthetic"))
        let local = await oversized.resolve(prices, now: now.addingTimeInterval(5 * 86_400))
        XCTAssertEqual(local.resolve(model: "synthetic")?.inputPerMillion, 5)
        prices.automaticUpdates = false
        XCTAssertTrue(prices.set(nil, for: "synthetic"))
        let disabled = await oversized.resolve(prices, now: now.addingTimeInterval(6 * 86_400))
        XCTAssertEqual(disabled.revision, bundled.revision)
        XCTAssertNil(disabled.resolve(model: "synthetic"))
    }
}

private actor PriceResponses {
    private(set) var count = 0
    func fetch() throws -> Data {
        count += 1
        if count == 2 { throw URLError(.notConnectedToInternet) }
        if count == 3 { return Data(#"{"bad":{"input_cost_per_token":-1,"output_cost_per_token":true}}"#.utf8) }
        let input = count == 1 ? 3 : 4
        return Data("""
        {"synthetic":{"input_cost_per_token":\(input)e-6,"output_cost_per_token":12e-6,
                      "input_cost_per_token_above_272k_tokens":6e-6}}
        """.utf8)
    }
}
