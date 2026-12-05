import XCTest
@testable import OpenQuotaCore

final class QuotaResetConfettiTests: XCTestCase {
    func test_cadenceClassificationCoversWeeklyHourlyDailyAndExcludesMonthlyAndCredits() {
        // Weekly windows across providers & languages
        XCTAssertEqual(QuotaResetCadence.classify(window: .init(id: "claude.week", label: "Week")), .weekly)
        XCTAssertEqual(QuotaResetCadence.classify(window: .init(id: "codex.codex.secondary", label: "1w")), .weekly)
        XCTAssertEqual(QuotaResetCadence.classify(window: .init(id: "antigravity.gemini-weekly", label: "Gemini · Week")), .weekly)
        XCTAssertEqual(QuotaResetCadence.classify(window: .init(id: "devpass.premium", label: "Premium week")), .weekly)
        XCTAssertEqual(QuotaResetCadence.classify(window: .init(id: "seven_day", label: "7 days")), .weekly)
        XCTAssertEqual(QuotaResetCadence.classify(window: .init(id: "w", label: "Ukentlig")), .weekly)

        // Hourly / 5h session / daily windows across providers & languages
        XCTAssertEqual(QuotaResetCadence.classify(window: .init(id: "claude.5h", label: "5h")), .hourlyOrDaily)
        XCTAssertEqual(QuotaResetCadence.classify(window: .init(id: "codex.codex.primary", label: "5h")), .hourlyOrDaily)
        XCTAssertEqual(QuotaResetCadence.classify(window: .init(id: "codex.fast.primary", label: "1h")), .hourlyOrDaily)
        XCTAssertEqual(QuotaResetCadence.classify(window: .init(id: "codex.short.primary", label: "3h")), .hourlyOrDaily)
        XCTAssertEqual(QuotaResetCadence.classify(window: .init(id: "codex.burst.primary", label: "30m")), .hourlyOrDaily)
        XCTAssertEqual(QuotaResetCadence.classify(window: .init(id: "opencode.rolling", label: "Session")), .hourlyOrDaily)
        XCTAssertEqual(QuotaResetCadence.classify(window: .init(id: "clinepass.5", label: "5 hours")), .hourlyOrDaily)
        XCTAssertEqual(QuotaResetCadence.classify(window: .init(id: "antigravity.gemini-daily", label: "Gemini · Day")), .hourlyOrDaily)
        XCTAssertEqual(QuotaResetCadence.classify(window: .init(id: "d", label: "Daily")), .hourlyOrDaily)
        XCTAssertEqual(QuotaResetCadence.classify(window: .init(id: "x", label: "24h")), .hourlyOrDaily)
        XCTAssertEqual(QuotaResetCadence.classify(window: .init(id: "nb", label: "Daglig")), .hourlyOrDaily)
        XCTAssertEqual(QuotaResetCadence.classify(window: .init(id: "nb2", label: "5 timer")), .hourlyOrDaily)

        // Monthly windows and credit balances are excluded
        XCTAssertNil(QuotaResetCadence.classify(window: .init(id: "opencode.monthly", label: "Month")))
        XCTAssertNil(QuotaResetCadence.classify(window: .init(id: "vibe.monthly", label: "Månedlig")))
        XCTAssertNil(QuotaResetCadence.classify(window: .init(id: "plan.30", label: "30 days")))
        XCTAssertNil(QuotaResetCadence.classify(window: .init(id: "console.budget", label: "Budget $50", kind: .credits)))
        XCTAssertNil(QuotaResetCadence.classify(window: .init(id: "openrouter.key usage", label: "Key usage", kind: .credits)))

        // Unlabeled non-credit window falls back to observed reset interval
        let geminiModel = UsageWindow(id: "gemini.0", label: "gemini-2.5-pro", kind: .consumption)
        XCTAssertNil(QuotaResetCadence.classify(window: geminiModel))
        XCTAssertEqual(QuotaResetCadence.classify(window: geminiModel, resetInterval: 86_400), .hourlyOrDaily)
        XCTAssertEqual(QuotaResetCadence.classify(window: geminiModel, resetInterval: 7 * 86_400), .weekly)
        XCTAssertNil(QuotaResetCadence.classify(window: geminiModel, resetInterval: 30 * 86_400))

        // Credit balances ignore duration fallback
        let creditWindow = UsageWindow(id: "custom.bal", label: "Balance", kind: .credits)
        XCTAssertNil(QuotaResetCadence.classify(window: creditWindow, resetInterval: 86_400))
    }

    func test_scopeResolutionAndMatching() {
        XCTAssertEqual(QuotaResetConfettiScope.resolve(""), .both)
        XCTAssertEqual(QuotaResetConfettiScope.resolve("unknown"), .both)
        XCTAssertEqual(QuotaResetConfettiScope.resolve("weekly"), .weekly)
        XCTAssertEqual(QuotaResetConfettiScope.resolve("hourlyOrDaily"), .hourlyOrDaily)

        XCTAssertTrue(QuotaResetConfettiScope.both.matches(.weekly))
        XCTAssertTrue(QuotaResetConfettiScope.both.matches(.hourlyOrDaily))
        XCTAssertTrue(QuotaResetConfettiScope.weekly.matches(.weekly))
        XCTAssertFalse(QuotaResetConfettiScope.weekly.matches(.hourlyOrDaily))
        XCTAssertFalse(QuotaResetConfettiScope.hourlyOrDaily.matches(.weekly))
        XCTAssertTrue(QuotaResetConfettiScope.hourlyOrDaily.matches(.hourlyOrDaily))
    }

    func test_freshTransitionCelebratesBothWeeklyAndHourlyDailyEvenWithoutRunningLow() {
        var evaluator = QuotaResetConfettiEvaluator()
        let config = QuotaResetConfettiConfig(enabled: true, scope: .both)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        func makeSnapshots(sessionUsed: Double, sessionReset: Date, weekUsed: Double, weekReset: Date) -> [UsageSnapshot] {
            [UsageSnapshot(
                account: AccountIdentity(providerID: "claude", id: "claude@1", label: "Personal"),
                providerID: "claude",
                windows: [
                    .init(id: "claude.5h", label: "5h", used: sessionUsed, limit: 100, resetsAt: sessionReset),
                    .init(id: "claude.week", label: "Week", used: weekUsed, limit: 100, resetsAt: weekReset),
                ]
            )]
        }

        // Baseline: 35% used on 5h (65% remaining — NOT "low"), 40% used on Week (60% remaining)
        let r5h1 = t0.addingTimeInterval(3_600)
        let rWeek1 = t0.addingTimeInterval(2 * 86_400)
        XCTAssertEqual(
            evaluator.evaluate(
                snapshots: makeSnapshots(sessionUsed: 35, sessionReset: r5h1, weekUsed: 40, weekReset: rWeek1),
                config: config,
                now: t0
            ),
            []
        )

        // 5h resets (before local clock catches up, e.g. fresh reading reports new reset window)
        let r5h2 = r5h1.addingTimeInterval(5 * 3_600)
        let sessionEvents = evaluator.evaluate(
            snapshots: makeSnapshots(sessionUsed: 0, sessionReset: r5h2, weekUsed: 42, weekReset: rWeek1),
            config: config,
            now: r5h1.addingTimeInterval(-10)
        )
        XCTAssertEqual(sessionEvents.count, 1)
        XCTAssertEqual(sessionEvents[0].windowID, "claude.5h")
        XCTAssertEqual(sessionEvents[0].cadence, .hourlyOrDaily)
        XCTAssertEqual(sessionEvents[0].percentRemaining, 100)

        // Weekly resets (already 3% used in the new week -> 97% remaining)
        let rWeek2 = rWeek1.addingTimeInterval(7 * 86_400)
        let weeklyEvents = evaluator.evaluate(
            snapshots: makeSnapshots(sessionUsed: 20, sessionReset: r5h2, weekUsed: 3, weekReset: rWeek2),
            config: config,
            now: rWeek1.addingTimeInterval(-5)
        )
        XCTAssertEqual(weeklyEvents.count, 1)
        XCTAssertEqual(weeklyEvents[0].windowID, "claude.week")
        XCTAssertEqual(weeklyEvents[0].cadence, .weekly)
        XCTAssertEqual(weeklyEvents[0].percentRemaining, 97)
    }

    func test_scopeFilteringAndDisabledStateTracking() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let r1 = t0.addingTimeInterval(3_600)
        let r2 = r1.addingTimeInterval(5 * 3_600)
        let w1 = t0.addingTimeInterval(86_400)
        let w2 = w1.addingTimeInterval(7 * 86_400)

        func snap(sessionUsed: Double, sessionReset: Date, weekUsed: Double, weekReset: Date) -> [UsageSnapshot] {
            [UsageSnapshot(
                account: AccountIdentity(providerID: "codex", id: "codex@1"),
                providerID: "codex",
                windows: [
                    .init(id: "codex.5h", label: "5h", used: sessionUsed, limit: 100, resetsAt: sessionReset),
                    .init(id: "codex.1w", label: "1w", used: weekUsed, limit: 100, resetsAt: weekReset),
                ]
            )]
        }

        // Weekly-only ignores 5h reset, celebrates weekly reset
        var weeklyOnly = QuotaResetConfettiEvaluator()
        let weeklyCfg = QuotaResetConfettiConfig(enabled: true, scope: .weekly)
        _ = weeklyOnly.evaluate(snapshots: snap(sessionUsed: 50, sessionReset: r1, weekUsed: 50, weekReset: w1), config: weeklyCfg, now: t0)
        let weeklyRes = weeklyOnly.evaluate(snapshots: snap(sessionUsed: 0, sessionReset: r2, weekUsed: 0, weekReset: w2), config: weeklyCfg, now: t0.addingTimeInterval(60))
        XCTAssertEqual(weeklyRes.map(\.cadence), [.weekly])

        // Hourly/daily-only ignores weekly reset, celebrates 5h reset
        var shortOnly = QuotaResetConfettiEvaluator()
        let shortCfg = QuotaResetConfettiConfig(enabled: true, scope: .hourlyOrDaily)
        _ = shortOnly.evaluate(snapshots: snap(sessionUsed: 50, sessionReset: r1, weekUsed: 50, weekReset: w1), config: shortCfg, now: t0)
        let shortRes = shortOnly.evaluate(snapshots: snap(sessionUsed: 0, sessionReset: r2, weekUsed: 0, weekReset: w2), config: shortCfg, now: t0.addingTimeInterval(60))
        XCTAssertEqual(shortRes.map(\.cadence), [.hourlyOrDaily])

        // Disabled during reset does not fire, and enabling afterwards does not retroactively fire
        var disabledEval = QuotaResetConfettiEvaluator()
        let disabledCfg = QuotaResetConfettiConfig(enabled: false, scope: .both)
        let enabledCfg = QuotaResetConfettiConfig(enabled: true, scope: .both)
        _ = disabledEval.evaluate(snapshots: snap(sessionUsed: 60, sessionReset: r1, weekUsed: 60, weekReset: w1), config: disabledCfg, now: t0)
        XCTAssertEqual(
            disabledEval.evaluate(snapshots: snap(sessionUsed: 60, sessionReset: r1, weekUsed: 60, weekReset: w1), config: disabledCfg, now: r1.addingTimeInterval(5)),
            []
        )
        // Turning enabled on 10 seconds later must NOT retroactively fire for r1
        XCTAssertEqual(
            disabledEval.evaluate(snapshots: snap(sessionUsed: 0, sessionReset: r2, weekUsed: 60, weekReset: w1), config: enabledCfg, now: r1.addingTimeInterval(15)),
            []
        )
    }

    func test_neverFiresOnLaunchUntouchedSlidingWindowOrSmallClockJitter() {
        var evaluator = QuotaResetConfettiEvaluator()
        let config = QuotaResetConfettiConfig(enabled: true, scope: .both)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        // Cached startup reading with already-expired resetsAt must NOT fire
        let expiredSnap = [UsageSnapshot(
            account: AccountIdentity(providerID: "claude", id: "c1"),
            providerID: "claude",
            windows: [.init(id: "claude.5h", label: "5h", used: 75, limit: 100, resetsAt: t0.addingTimeInterval(-30))],
            isStale: true
        )]
        XCTAssertEqual(evaluator.evaluate(snapshots: expiredSnap, config: config, now: t0), [])

        // First fresh reading after startup establishes baseline silently even if it jumped to 100%
        let freshStart = [UsageSnapshot(
            account: AccountIdentity(providerID: "claude", id: "c1"),
            providerID: "claude",
            windows: [.init(id: "claude.5h", label: "5h", used: 0, limit: 100, resetsAt: t0.addingTimeInterval(18_000))],
            isStale: false
        )]
        XCTAssertEqual(evaluator.evaluate(snapshots: freshStart, config: config, now: t0.addingTimeInterval(2)), [])

        // Untouched 100% remaining sliding resetsAt forward every poll must NOT fire
        let slidForward = [UsageSnapshot(
            account: AccountIdentity(providerID: "claude", id: "c1"),
            providerID: "claude",
            windows: [.init(id: "claude.5h", label: "5h", used: 0, limit: 100, resetsAt: t0.addingTimeInterval(21_600))],
            isStale: false
        )]
        XCTAssertEqual(evaluator.evaluate(snapshots: slidForward, config: config, now: t0.addingTimeInterval(3_600)), [])

        // Small clock jitter (+45s) while usage fluctuates slightly must NOT fire
        let usedReading = [UsageSnapshot(
            account: AccountIdentity(providerID: "claude", id: "c1"),
            providerID: "claude",
            windows: [.init(id: "claude.5h", label: "5h", used: 8, limit: 100, resetsAt: t0.addingTimeInterval(21_600))],
            isStale: false
        )]
        XCTAssertEqual(evaluator.evaluate(snapshots: usedReading, config: config, now: t0.addingTimeInterval(3_660)), [])

        let jittered = [UsageSnapshot(
            account: AccountIdentity(providerID: "claude", id: "c1"),
            providerID: "claude",
            windows: [.init(id: "claude.5h", label: "5h", used: 6, limit: 100, resetsAt: t0.addingTimeInterval(21_645))],
            isStale: false
        )]
        XCTAssertEqual(evaluator.evaluate(snapshots: jittered, config: config, now: t0.addingTimeInterval(3_720)), [])
    }

    func test_antigravityClearedResetsAtAndTimestamplessRecovery() {
        var evaluator = QuotaResetConfettiEvaluator()
        let config = QuotaResetConfettiConfig(enabled: true, scope: .both)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        // Antigravity bucket with active usage and resetsAt -> resets to 100% with resetsAt = nil
        let activeAGY = [UsageSnapshot(
            account: AccountIdentity(providerID: "antigravity", id: "agy@1"),
            providerID: "antigravity",
            windows: [
                .init(id: "antigravity.gemini-5h", label: "Gemini · 5h", used: 45, limit: 100, resetsAt: t0.addingTimeInterval(7_200)),
                .init(id: "custom.daily", label: "Daily", used: 40, limit: 100, resetsAt: nil),
            ]
        )]
        XCTAssertEqual(evaluator.evaluate(snapshots: activeAGY, config: config, now: t0), [])

        let resetAGY = [UsageSnapshot(
            account: AccountIdentity(providerID: "antigravity", id: "agy@1"),
            providerID: "antigravity",
            windows: [
                .init(id: "antigravity.gemini-5h", label: "Gemini · 5h", used: 0, limit: 100, resetsAt: nil),
                .init(id: "custom.daily", label: "Daily", used: 0, limit: 100, resetsAt: nil),
            ]
        )]
        let events = evaluator.evaluate(snapshots: resetAGY, config: config, now: t0.addingTimeInterval(7_250))
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(Set(events.map(\.windowID)), ["antigravity.gemini-5h", "custom.daily"])
        XCTAssertTrue(events.allSatisfy { $0.cadence == .hourlyOrDaily })
    }

    func test_scheduledResetsAtCrossingFiresOnTimeForPassiveStaleReadingAndDeduplicatesFollowUp() {
        var evaluator = QuotaResetConfettiEvaluator()
        let config = QuotaResetConfettiConfig(enabled: true, scope: .both)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let resetAt = t0.addingTimeInterval(1_800)

        // Passive Claude reading: fresh at t0, ages to stale before resetAt
        let freshBefore = [UsageSnapshot(
            account: AccountIdentity(providerID: "claude", id: "c1", label: "CLI"),
            providerID: "claude",
            windows: [.init(id: "claude.5h", label: "5h", used: 80, limit: 100, resetsAt: resetAt)],
            isStale: false
        )]
        XCTAssertEqual(evaluator.evaluate(snapshots: freshBefore, config: config, now: t0), [])

        // Snapshot aged to stale (no Claude messages sent while waiting for reset)
        let staleWaiting = [UsageSnapshot(
            account: AccountIdentity(providerID: "claude", id: "c1", label: "CLI"),
            providerID: "claude",
            windows: [.init(id: "claude.5h", label: "5h", used: 80, limit: 100, resetsAt: resetAt)],
            isStale: true
        )]
        // 5 seconds before reset: nothing yet
        XCTAssertEqual(evaluator.evaluate(snapshots: staleWaiting, config: config, now: resetAt.addingTimeInterval(-5)), [])

        // 1 second after resetAt: timer crossing fires immediately!
        let timerEvents = evaluator.evaluate(snapshots: staleWaiting, config: config, now: resetAt.addingTimeInterval(1))
        XCTAssertEqual(timerEvents.count, 1)
        XCTAssertEqual(timerEvents[0].windowID, "claude.5h")
        XCTAssertEqual(timerEvents[0].cadence, .hourlyOrDaily)
        XCTAssertEqual(timerEvents[0].percentRemaining, 100)

        // Subsequent 2s ticks while still stale do NOT double-fire
        XCTAssertEqual(evaluator.evaluate(snapshots: staleWaiting, config: config, now: resetAt.addingTimeInterval(3)), [])

        // 2 minutes later, user runs Claude -> fresh reading arrives with 4% used & new resetsAt: deduplicated!
        let nextReset = resetAt.addingTimeInterval(5 * 3_600)
        let freshAfter = [UsageSnapshot(
            account: AccountIdentity(providerID: "claude", id: "c1", label: "CLI"),
            providerID: "claude",
            windows: [.init(id: "claude.5h", label: "5h", used: 4, limit: 100, resetsAt: nextReset)],
            isStale: false
        )]
        XCTAssertEqual(evaluator.evaluate(snapshots: freshAfter, config: config, now: resetAt.addingTimeInterval(120)), [])

        // And the NEXT cycle (at nextReset) fires cleanly again!
        let secondCycleEvents = evaluator.evaluate(snapshots: freshAfter, config: config, now: nextReset.addingTimeInterval(2))
        XCTAssertEqual(secondCycleEvents.count, 1)
        XCTAssertEqual(secondCycleEvents[0].windowID, "claude.5h")
    }

    func test_simultaneousTimerAndFreshReadingFiresOnce() {
        var evaluator = QuotaResetConfettiEvaluator()
        let config = QuotaResetConfettiConfig(enabled: true, scope: .both)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let resetAt = t0.addingTimeInterval(3_600)

        let before = [UsageSnapshot(
            account: AccountIdentity(providerID: "codex", id: "cx1"),
            providerID: "codex",
            windows: [.init(id: "codex.week", label: "1w", used: 55, limit: 100, resetsAt: resetAt)]
        )]
        XCTAssertEqual(evaluator.evaluate(snapshots: before, config: config, now: t0), [])

        // Both now >= resetAt AND fresh reading arrives with new resetsAt in the exact same tick
        let after = [UsageSnapshot(
            account: AccountIdentity(providerID: "codex", id: "cx1"),
            providerID: "codex",
            windows: [.init(id: "codex.week", label: "1w", used: 0, limit: 100, resetsAt: resetAt.addingTimeInterval(7 * 86_400))]
        )]
        let events = evaluator.evaluate(snapshots: after, config: config, now: resetAt.addingTimeInterval(2))
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].cadence, .weekly)
    }

    func test_overdueTimerAfterLongSleepIsIgnoredWhileFreshRecoveryStillCelebrates() {
        var evaluator = QuotaResetConfettiEvaluator()
        let config = QuotaResetConfettiConfig(enabled: true, scope: .both)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let resetAt = t0.addingTimeInterval(3_600)

        let before = [UsageSnapshot(
            account: AccountIdentity(providerID: "grok", id: "g1"),
            providerID: "grok",
            windows: [.init(id: "grok.week", label: "Week", used: 60, limit: 100, resetsAt: resetAt)]
        )]
        XCTAssertEqual(evaluator.evaluate(snapshots: before, config: config, now: t0), [])

        // Mac wakes up 4 hours after resetAt while snapshot is still stale -> timer grace expired, no stale burst
        let staleAfterWake = [UsageSnapshot(
            account: AccountIdentity(providerID: "grok", id: "g1"),
            providerID: "grok",
            windows: [.init(id: "grok.week", label: "Week", used: 60, limit: 100, resetsAt: resetAt)],
            isStale: true
        )]
        let wakeTime = resetAt.addingTimeInterval(4 * 3_600)
        XCTAssertEqual(evaluator.evaluate(snapshots: staleAfterWake, config: config, now: wakeTime), [])

        // Wait — because the stale timer disarmed and recorded celebratedResetsAt when overdue,
        // verify whether fresh reading after long sleep triggers or stays quiet:
        // Actually, when Mac slept across a reset and then gets fresh confirmation, we expect no stale-timer spam.
        let freshAfterWake = [UsageSnapshot(
            account: AccountIdentity(providerID: "grok", id: "g1"),
            providerID: "grok",
            windows: [.init(id: "grok.week", label: "Week", used: 0, limit: 100, resetsAt: resetAt.addingTimeInterval(7 * 86_400))]
        )]
        // Fresh reading should celebrate because the overdue timer did NOT celebrate!
        let freshEvents = evaluator.evaluate(snapshots: freshAfterWake, config: config, now: wakeTime.addingTimeInterval(5))
        XCTAssertEqual(freshEvents.count, 1)
        XCTAssertEqual(freshEvents[0].cadence, .weekly)
    }

    func test_sharedEmailDeduplicationRemovedAccountsAndClockJitterAfterTimer() {
        var evaluator = QuotaResetConfettiEvaluator()
        let config = QuotaResetConfettiConfig(enabled: true, scope: .both)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let resetAt = t0.addingTimeInterval(600)

        // Two Claude connections for the exact same email (CLI + Desktop)
        let sharedSnapshots = [
            UsageSnapshot(
                account: AccountIdentity(providerID: "claude", id: "claude@cli", label: "CLI", email: "user@example.com"),
                providerID: "claude",
                windows: [.init(id: "claude.5h", label: "5h", used: 50, limit: 100, resetsAt: resetAt)]
            ),
            UsageSnapshot(
                account: AccountIdentity(providerID: "claude", id: "claude@desktop", label: "Desktop", email: "USER@example.com"),
                providerID: "claude",
                windows: [.init(id: "claude.5h", label: "5h", used: 50, limit: 100, resetsAt: resetAt)]
            ),
        ]
        XCTAssertEqual(evaluator.evaluate(snapshots: sharedSnapshots, config: config, now: t0), [])

        // Both cross resetAt -> deduplicated to ONE celebration
        let events = evaluator.evaluate(snapshots: sharedSnapshots, config: config, now: resetAt.addingTimeInterval(1))
        XCTAssertEqual(events.count, 1)

        // Slight clock jitter (+5s) right after timer fired must NOT re-arm and double-fire
        let jittered = [
            UsageSnapshot(
                account: AccountIdentity(providerID: "claude", id: "claude@cli", label: "CLI", email: "user@example.com"),
                providerID: "claude",
                windows: [.init(id: "claude.5h", label: "5h", used: 50, limit: 100, resetsAt: resetAt.addingTimeInterval(5))]
            ),
        ]
        XCTAssertEqual(evaluator.evaluate(snapshots: jittered, config: config, now: resetAt.addingTimeInterval(2)), [])
        XCTAssertEqual(evaluator.evaluate(snapshots: jittered, config: config, now: resetAt.addingTimeInterval(6)), [])

        // Removing an account prunes its armed timer so it never fires
        var pruneEval = QuotaResetConfettiEvaluator()
        let removable = [UsageSnapshot(
            account: AccountIdentity(providerID: "codex", id: "cx-remove"),
            providerID: "codex",
            windows: [.init(id: "codex.5h", label: "5h", used: 70, limit: 100, resetsAt: resetAt)]
        )]
        XCTAssertEqual(pruneEval.evaluate(snapshots: removable, config: config, now: t0), [])
        XCTAssertEqual(pruneEval.evaluate(snapshots: [], config: config, now: resetAt.addingTimeInterval(-5)), [])
        XCTAssertEqual(pruneEval.evaluate(snapshots: [], config: config, now: resetAt.addingTimeInterval(1)), [])
    }

    func test_unlabeledGeminiDailyWindowClassifiesFromObservedResetInterval() {
        var evaluator = QuotaResetConfettiEvaluator()
        let config = QuotaResetConfettiConfig(enabled: true, scope: .hourlyOrDaily)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let r1 = t0.addingTimeInterval(3_600)
        let r2 = r1.addingTimeInterval(86_400)

        let before = [UsageSnapshot(
            account: AccountIdentity(providerID: "gemini", id: "gem@1"),
            providerID: "gemini",
            windows: [.init(id: "gemini.0", label: "gemini-2.5-pro", used: 45, limit: 100, resetsAt: r1)]
        )]
        XCTAssertEqual(evaluator.evaluate(snapshots: before, config: config, now: t0), [])

        // Even if the 2-second loop crosses r1 before the fresh poll arrives,
        // the unlabeled window is not marked celebrated until the interval confirms it.
        XCTAssertEqual(evaluator.evaluate(snapshots: before, config: config, now: r1.addingTimeInterval(1)), [])

        let after = [UsageSnapshot(
            account: AccountIdentity(providerID: "gemini", id: "gem@1"),
            providerID: "gemini",
            windows: [.init(id: "gemini.0", label: "gemini-2.5-pro", used: 0, limit: 100, resetsAt: r2)]
        )]
        let events = evaluator.evaluate(snapshots: after, config: config, now: r1.addingTimeInterval(30))
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].cadence, .hourlyOrDaily)
    }
}
