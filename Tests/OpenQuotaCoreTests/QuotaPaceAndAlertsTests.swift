import XCTest
@testable import OpenQuotaCore

final class QuotaPaceAndAlertsTests: XCTestCase {
    func test_periodKindInfersStandardWindows() {
        XCTAssertEqual(UsageWindow(id: "5h", label: "Session").periodKind, .session)
        XCTAssertEqual(UsageWindow(id: "console.5h", label: "5h").periodKind, .session)
        XCTAssertEqual(UsageWindow(id: "w", label: "Gemini · Week").periodKind, .weekly)
        XCTAssertEqual(UsageWindow(id: "1w", label: "Uke").periodKind, .weekly)
        XCTAssertEqual(UsageWindow(id: "m", label: "Vibe Code · månedlig").periodKind, .monthly)
        XCTAssertEqual(UsageWindow(id: "d", label: "Daily").periodKind, .daily)
        XCTAssertNil(UsageWindow(id: "budget", label: "Budget $50").periodKind)
    }

    func test_paceDetectsAheadOfPaceOnTrackAndSkipsTooEarly() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let week: TimeInterval = 7 * 86_400

        // Too early (only 1% of week elapsed): returns nil to avoid noisy false alarms.
        let tooEarly = UsageWindow(
            id: "week", label: "Weekly", used: 30, limit: 100,
            resetsAt: now.addingTimeInterval(week * 0.99)
        )
        XCTAssertNil(QuotaPace.evaluate(window: tooEarly, now: now))

        // 20% of week elapsed (1.4d), 50% used -> burning 2.5x pace, runs out in 1.4d (well before 5.6d left).
        let burningFast = UsageWindow(
            id: "week", label: "Weekly", used: 50, limit: 100,
            resetsAt: now.addingTimeInterval(week * 0.80)
        )
        let fastPace = try XCTUnwrap(QuotaPace.evaluate(window: burningFast, now: now))
        if case .runsOutBeforeReset(let eta) = fastPace {
            XCTAssertEqual(eta, week * 0.20, accuracy: 60)
        } else {
            XCTFail("Expected runsOutBeforeReset, got \(fastPace)")
        }

        // 50% of week elapsed, 20% used -> comfortably on track.
        let comfortable = UsageWindow(
            id: "week", label: "Weekly", used: 20, limit: 100,
            resetsAt: now.addingTimeInterval(week * 0.50)
        )
        XCTAssertEqual(QuotaPace.evaluate(window: comfortable, now: now), .onTrack)

        // 100% used -> depleted.
        let empty = UsageWindow(
            id: "week", label: "Weekly", used: 100, limit: 100,
            resetsAt: now.addingTimeInterval(week * 0.50)
        )
        XCTAssertEqual(QuotaPace.evaluate(window: empty, now: now), .depleted)
    }

    func test_alertEvaluatorTracksLowCrossingsHysteresisResetAndSkipsBaselineOrStale() {
        var evaluator = QuotaAlertEvaluator()
        let config = QuotaAlertConfig(notifyOnLow: true, lowThresholdPercent: 15, notifyOnReset: true)

        func snap(used: Double, stale: Bool = false) -> [UsageSnapshot] {
            [UsageSnapshot(
                account: AccountIdentity(providerID: "claude", id: "c-1", label: "Desktop"),
                providerID: "claude",
                windows: [.init(id: "5h", label: "Session", used: used, limit: 100)],
                isStale: stale
            )]
        }

        // First sighting establishes baseline silently (even if already below threshold).
        XCTAssertEqual(evaluator.evaluate(snapshots: snap(used: 70), config: config), [])

        // Stale reading crossing threshold is ignored.
        XCTAssertEqual(evaluator.evaluate(snapshots: snap(used: 90, stale: true), config: config), [])

        // Fresh reading drops to 12% remaining -> fires one low-quota alert.
        let lowEvents = evaluator.evaluate(snapshots: snap(used: 88), config: config)
        XCTAssertEqual(lowEvents.count, 1)
        XCTAssertEqual(lowEvents[0].kind, .lowQuota(percentRemaining: 12, thresholdPercent: 15))

        // Further drop while already notified does not double-fire.
        XCTAssertEqual(evaluator.evaluate(snapshots: snap(used: 92), config: config), [])

        // Slight bounce to 18% (< threshold + 5 = 20%) does not re-arm low alert.
        XCTAssertEqual(evaluator.evaluate(snapshots: snap(used: 82), config: config), [])
        XCTAssertEqual(evaluator.evaluate(snapshots: snap(used: 86), config: config), [])

        // Window resets back to 100% remaining -> fires windowReset and re-arms low alert.
        let resetEvents = evaluator.evaluate(snapshots: snap(used: 0), config: config)
        XCTAssertEqual(resetEvents.count, 1)
        XCTAssertEqual(resetEvents[0].kind, .windowReset(percentRemaining: 100))

        // Dropping below threshold again fires a fresh low-quota alert.
        let secondLow = evaluator.evaluate(snapshots: snap(used: 90), config: config)
        XCTAssertEqual(secondLow.count, 1)
        XCTAssertEqual(secondLow[0].kind, .lowQuota(percentRemaining: 10, thresholdPercent: 15))
    }
}
