import XCTest
@testable import OpenQuotaCore

final class MenuBarReadingTests: XCTestCase {
    private func snapshot(_ id: String, windows: [UsageWindow], stale: Bool = false) -> UsageSnapshot {
        UsageSnapshot(
            account: AccountIdentity(providerID: "test", id: id),
            providerID: "test", windows: windows, isStale: stale)
    }

    private let weekly = UsageWindow(id: "week", label: "Week", used: 87, limit: 100)
    private let session = UsageWindow(id: "session", label: "5h", used: 20, limit: 100)

    func test_automaticSelectsLowestWindowAndPreservesSource() throws {
        let snapshots = [
            snapshot("codex", windows: [session, weekly], stale: true),
            snapshot("devin", windows: [.init(id: "week", label: "Week", used: 62, limit: 100)])
        ]
        let reading = try XCTUnwrap(MenuBarReading.select(from: snapshots))
        XCTAssertEqual(reading.snapshot.account.id, "codex")
        XCTAssertEqual(reading.window.id, "week")
        XCTAssertEqual(reading.percentRemaining, 13, accuracy: 0.001)
        XCTAssertTrue(reading.snapshot.isStale)
    }

    func test_pinsAccountOrSpecificWindowWithoutFallingBack() throws {
        let snapshots = [
            snapshot("one", windows: [session, weekly]),
            snapshot("two", windows: [session])
        ]
        XCTAssertEqual(MenuBarReading.select(from: snapshots, accountID: "two")?.window.id, "session")
        let pinned = try XCTUnwrap(MenuBarReading.select(from: snapshots, accountID: "one", windowID: "session"))
        XCTAssertEqual(pinned.percentRemaining, 80, accuracy: 0.001)
        XCTAssertNil(MenuBarReading.select(from: snapshots, accountID: "deleted"))
        XCTAssertNil(MenuBarReading.select(from: snapshots, accountID: "one", windowID: "missing"))
    }

    func test_unknownBalancesAndInvalidNumbersDoNotBecomePercentages() {
        let snapshots = [snapshot("one", windows: [
            .init(id: "balance", label: "Balance", kind: .credits, remaining: 62, unit: "USD"),
            .init(id: "invalid", label: "Invalid", used: .infinity, limit: 100),
            .init(id: "nan", label: "Invalid", used: .nan, limit: 100),
            .init(id: "zero", label: "Invalid", used: 5, limit: 0)
        ])]
        XCTAssertNil(MenuBarReading.select(from: snapshots))
        XCTAssertNil(MenuBarReading.select(from: []))
    }

    func test_tiesAreStableAndAutomaticIgnoresOldPinnedWindow() {
        let one = snapshot("a", windows: [session])
        let two = snapshot("b", windows: [session])
        XCTAssertEqual(MenuBarReading.select(from: [two, one], windowID: "old")?.snapshot.account.id, "a")
        XCTAssertEqual(MenuBarReading.select(from: [one, two])?.snapshot.account.id, "a")
    }

    func test_legacyIconPreferenceAndNewStyles() {
        XCTAssertEqual(MenuBarDisplayStyle.resolve("", legacyShowsPercent: false), .iconOnly)
        XCTAssertEqual(MenuBarDisplayStyle.resolve("", legacyShowsPercent: true), .iconAndPercentage)
        for style in MenuBarDisplayStyle.allCases {
            XCTAssertEqual(MenuBarDisplayStyle.resolve(style.rawValue, legacyShowsPercent: false), style)
        }
    }

    func test_scopeResolutionPreservesLegacyPinnedAccount() {
        XCTAssertEqual(MenuBarScope.resolve("", legacyAccountID: ""), .lowest)
        XCTAssertEqual(MenuBarScope.resolve("", legacyAccountID: "claude@123"), .singleAccount)
        for scope in MenuBarScope.allCases {
            XCTAssertEqual(MenuBarScope.resolve(scope.rawValue, legacyAccountID: "ignored"), scope)
        }
    }

    func test_selectionCodecRoundTripsAndHandlesInvalidInput() {
        let keys = ["claude", "codex", "opencode-go"]
        let encoded = MenuBarSelectionCodec.encode(keys)
        XCTAssertEqual(MenuBarSelectionCodec.decode(encoded), keys)
        XCTAssertEqual(MenuBarSelectionCodec.decode(""), [])
        XCTAssertEqual(MenuBarSelectionCodec.decode("not json"), [])
    }

    func test_allProvidersSeparateListsEachPercentageAccountAndSkipsBalanceOnly() {
        let claudeA = UsageSnapshot(
            account: AccountIdentity(providerID: "claude", id: "claude-a", label: "Desktop"),
            providerID: "claude",
            windows: [.init(id: "week", label: "Week", used: 8, limit: 100)]
        )
        let claudeB = UsageSnapshot(
            account: AccountIdentity(providerID: "claude", id: "claude-b", label: "Octant"),
            providerID: "claude",
            windows: [.init(id: "week", label: "Week", used: 20, limit: 100)]
        )
        let codex = UsageSnapshot(
            account: AccountIdentity(providerID: "codex", id: "codex-1", label: "ChatGPT"),
            providerID: "codex",
            windows: [.init(id: "1w", label: "1w", used: 64, limit: 100)]
        )
        let openRouter = UsageSnapshot(
            account: AccountIdentity(providerID: "openrouter", id: "or-1", label: "Key"),
            providerID: "openrouter",
            windows: [.init(id: "credits", label: "Key usage", kind: .credits, used: 2, unit: "$")],
            creditsRemaining: 9.17,
            creditsUnit: "USD"
        )

        let items = MenuBarReading.selectItems(
            from: [claudeA, claudeB, codex, openRouter],
            scope: .allProviders,
            strategy: .separate
        )
        XCTAssertEqual(items.map(\.id), ["claude-a", "claude-b", "codex-1"])
        XCTAssertEqual(items[0].accountLabel, "Desktop")
        XCTAssertEqual(items[1].accountLabel, "Octant")
        XCTAssertNil(items[2].accountLabel)
        XCTAssertEqual(items[0].percentRemaining ?? -1, 92, accuracy: 0.001)
        XCTAssertEqual(items[1].percentRemaining ?? -1, 80, accuracy: 0.001)
        XCTAssertEqual(items[2].percentRemaining ?? -1, 36, accuracy: 0.001)
    }

    func test_mergeStrategiesSummarizePerProviderAndDeduplicateSameEmail() throws {
        let claudeFresh = UsageSnapshot(
            account: AccountIdentity(providerID: "claude", id: "c-1", label: "Desktop", email: "user@example.com"),
            providerID: "claude",
            windows: [.init(id: "week", label: "Week", used: 10, limit: 100)],
            isStale: false
        )
        let claudeDuplicateStale = UsageSnapshot(
            account: AccountIdentity(providerID: "claude", id: "c-dup", label: "Mirror", email: "USER@example.com"),
            providerID: "claude",
            windows: [.init(id: "week", label: "Week", used: 50, limit: 100)],
            isStale: true
        )
        let claudeSecond = UsageSnapshot(
            account: AccountIdentity(providerID: "claude", id: "c-2", label: "Work", email: "work@example.com"),
            providerID: "claude",
            windows: [.init(id: "week", label: "Week", used: 40, limit: 100)],
            isStale: true
        )
        // opencode and opencode-go share one canonical provider key.
        let openCodeLocal = UsageSnapshot(
            account: AccountIdentity(providerID: "opencode", id: "oc-1", label: "Local"),
            providerID: "opencode",
            windows: [.init(id: "week", label: "Week", used: 20, limit: 100)]
        )
        let openCodeKey = UsageSnapshot(
            account: AccountIdentity(providerID: "opencode-go", id: "oc-2", label: "Key"),
            providerID: "opencode-go",
            windows: [.init(id: "week", label: "Week", used: 60, limit: 100)]
        )

        let snapshots = [claudeDuplicateStale, claudeFresh, claudeSecond, openCodeLocal, openCodeKey]

        let avg = MenuBarReading.selectItems(from: snapshots, scope: .allProviders, strategy: .mergeAverage)
        XCTAssertEqual(avg.map(\.groupKey), ["claude", "opencode-go"])
        // Distinct Claude accounts: 90% (fresh) and 60% (stale) -> avg 75%, not all stale.
        XCTAssertEqual(avg[0].sourceReadings.count, 2)
        XCTAssertEqual(avg[0].percentRemaining ?? -1, 75, accuracy: 0.001)
        XCTAssertFalse(avg[0].isStale)
        XCTAssertTrue(avg[0].hasMixedFreshness)
        XCTAssertEqual(avg[0].compactPercentage, "75%*")
        XCTAssertEqual(avg[0].mergeStrategy, .mergeAverage)
        // OpenCode Go merged: 80% and 40% -> avg 60%.
        XCTAssertEqual(avg[1].percentRemaining ?? -1, 60, accuracy: 0.001)
        XCTAssertEqual(avg[1].compactPercentage, "60%")

        let highest = MenuBarReading.selectItems(from: snapshots, scope: .allProviders, strategy: .mergeHighest)
        XCTAssertEqual(highest[0].percentRemaining ?? -1, 90, accuracy: 0.001)
        XCTAssertEqual(highest[1].percentRemaining ?? -1, 80, accuracy: 0.001)

        let lowest = MenuBarReading.selectItems(from: snapshots, scope: .allProviders, strategy: .mergeLowest)
        XCTAssertEqual(lowest[0].percentRemaining ?? -1, 60, accuracy: 0.001)
        XCTAssertEqual(lowest[1].percentRemaining ?? -1, 40, accuracy: 0.001)
    }

    func test_mixedMarkerOnlyAppliesToGroupsUsingBothSavedAndFreshReadings() throws {
        let saved = snapshot("saved", windows: [weekly], stale: true)
        let fresh = snapshot("fresh", windows: [session])
        for strategy in [MenuBarMultiAccountStrategy.mergeLowest, .mergeHighest, .mergeAverage] {
            let merged = try XCTUnwrap(MenuBarReading.selectItems(
                from: [saved, fresh], scope: .selected, strategy: strategy, selectedProviderKeys: ["test"]).first)
            XCTAssertTrue(merged.hasMixedFreshness)
            XCTAssertFalse(merged.isStale)
        }
        let pinned = try XCTUnwrap(MenuBarReading.selectItems(
            from: [saved, fresh], scope: .singleAccount, pinnedAccountID: "saved").first)
        XCTAssertTrue(pinned.isStale)
        XCTAssertEqual(pinned.compactPercentage, "13%")
        let stale = try XCTUnwrap(MenuBarReading.selectItems(
            from: [saved, snapshot("old", windows: [weekly], stale: true)], scope: .allProviders).first)
        XCTAssertTrue(stale.isStale)
        XCTAssertFalse(stale.hasMixedFreshness)
        XCTAssertEqual(stale.compactPercentage, "13%")
        let separate = MenuBarReading.selectItems(from: [saved, fresh], scope: .allProviders, strategy: .separate)
        XCTAssertEqual(separate.map(\.compactPercentage), ["13%", "80%"])
    }

    func test_deduplicationPreservesDistinctOpenCodeWorkspacesAndOtherProviderAccounts() {
        let earlier = Date(timeIntervalSince1970: 1_000)
        let later = Date(timeIntervalSince1970: 2_000)

        // One OpenCode sign-in with two distinct workspaces sharing the same email:
        // ws-low (10% left, fetched earlier) and ws-high (90% left, fetched later).
        let wsLow = UsageSnapshot(
            account: AccountIdentity(
                providerID: "opencode-console",
                id: "opencode-console@11111111#ws-low",
                label: "Personal",
                email: "user@example.com"
            ),
            providerID: "opencode-console",
            windows: [.init(id: "go-week", label: "Weekly", used: 90, limit: 100)],
            fetchedAt: earlier
        )
        let wsHigh = UsageSnapshot(
            account: AccountIdentity(
                providerID: "opencode-console",
                id: "opencode-console@11111111#ws-high",
                label: "Team",
                email: "user@example.com"
            ),
            providerID: "opencode-console",
            windows: [.init(id: "go-week", label: "Weekly", used: 10, limit: 100)],
            fetchedAt: later
        )
        // A second stale sign-in targeting the same ws-high workspace should still dedupe.
        let wsHighDuplicateStale = UsageSnapshot(
            account: AccountIdentity(
                providerID: "opencode-console",
                id: "opencode-console@22222222#ws-high",
                label: "Team (old)",
                email: "USER@example.com"
            ),
            providerID: "opencode-console",
            windows: [.init(id: "go-week", label: "Weekly", used: 50, limit: 100)],
            fetchedAt: earlier,
            isStale: true
        )

        // Unknown/custom provider accounts with the same email must not be collapsed.
        let customA = UsageSnapshot(
            account: AccountIdentity(providerID: "custom", id: "custom-a", label: "Org A", email: "user@example.com"),
            providerID: "custom",
            windows: [.init(id: "month", label: "Monthly", used: 80, limit: 100)],
            fetchedAt: earlier
        )
        let customB = UsageSnapshot(
            account: AccountIdentity(providerID: "custom", id: "custom-b", label: "Org B", email: "user@example.com"),
            providerID: "custom",
            windows: [.init(id: "month", label: "Monthly", used: 20, limit: 100)],
            fetchedAt: later
        )

        let snapshots = [wsLow, wsHighDuplicateStale, wsHigh, customA, customB]

        let lowest = MenuBarReading.selectItems(from: snapshots, scope: .allProviders, strategy: .mergeLowest)
        XCTAssertEqual(lowest.map(\.groupKey), ["opencode-console", "custom"])
        XCTAssertEqual(lowest[0].sourceReadings.count, 2)
        XCTAssertEqual(lowest[0].percentRemaining ?? -1, 10, accuracy: 0.001)
        XCTAssertEqual(lowest[1].sourceReadings.count, 2)
        XCTAssertEqual(lowest[1].percentRemaining ?? -1, 20, accuracy: 0.001)

        let avg = MenuBarReading.selectItems(from: snapshots, scope: .allProviders, strategy: .mergeAverage)
        XCTAssertEqual(avg[0].sourceReadings.count, 2)
        XCTAssertFalse(avg[0].hasMixedFreshness, "A deduplicated stale workspace must not mark the summary")
        XCTAssertEqual(avg[0].percentRemaining ?? -1, 50, accuracy: 0.001)
        XCTAssertEqual(avg[1].percentRemaining ?? -1, 50, accuracy: 0.001)

        let highest = MenuBarReading.selectItems(from: snapshots, scope: .allProviders, strategy: .mergeHighest)
        XCTAssertEqual(highest[0].percentRemaining ?? -1, 90, accuracy: 0.001)
        XCTAssertEqual(highest[1].percentRemaining ?? -1, 80, accuracy: 0.001)
    }

    func test_selectedScopeRespectsChosenAccountsOrProvidersAndShowsUnavailableAsNil() {
        let claudeA = UsageSnapshot(
            account: AccountIdentity(providerID: "claude", id: "c-1", label: "Personal"),
            providerID: "claude",
            windows: [.init(id: "week", label: "Week", used: 10, limit: 100)]
        )
        let claudeB = UsageSnapshot(
            account: AccountIdentity(providerID: "claude", id: "c-2", label: "Work"),
            providerID: "claude",
            windows: [.init(id: "week", label: "Week", used: 30, limit: 100)]
        )
        let brokenCodex = UsageSnapshot(
            account: AccountIdentity(providerID: "codex", id: "codex-1", label: "ChatGPT"),
            providerID: "codex",
            windows: [],
            errorMessage: "Offline"
        )

        let separateSelected = MenuBarReading.selectItems(
            from: [claudeA, claudeB, brokenCodex],
            scope: .selected,
            strategy: .separate,
            selectedAccountIDs: ["c-2", "codex-1"]
        )
        XCTAssertEqual(separateSelected.map(\.id), ["c-2", "codex-1"])
        XCTAssertEqual(separateSelected[0].accountLabel, "Work")
        XCTAssertEqual(separateSelected[0].percentRemaining ?? -1, 70, accuracy: 0.001)
        XCTAssertNil(separateSelected[1].percentRemaining)

        let mergedSelected = MenuBarReading.selectItems(
            from: [claudeA, claudeB, brokenCodex],
            scope: .selected,
            strategy: .mergeAverage,
            selectedProviderKeys: ["claude", "codex"]
        )
        XCTAssertEqual(mergedSelected.map(\.groupKey), ["claude", "codex"])
        XCTAssertEqual(mergedSelected[0].percentRemaining ?? -1, 80, accuracy: 0.001)
        XCTAssertNil(mergedSelected[1].percentRemaining)
        XCTAssertEqual(mergedSelected[1].compactPercentage, "—")
    }

    func test_shortCodeMapsBuiltinsDisambiguatesAccountsAndFallsBack() {
        XCTAssertEqual(MenuBarReading.shortCode(providerID: "antigravity", displayName: "Antigravity"), "AGY")
        XCTAssertEqual(MenuBarReading.shortCode(providerID: "claude", displayName: "Claude Code"), "CLD")
        XCTAssertEqual(MenuBarReading.shortCode(providerID: "codex", displayName: "Codex"), "CDX")
        XCTAssertEqual(MenuBarReading.shortCode(providerID: "grok", displayName: "Grok"), "GRK")
        XCTAssertEqual(MenuBarReading.shortCode(providerID: "mistral-vibe-cli", displayName: "Mistral Vibe CLI"), "VIB")
        XCTAssertEqual(MenuBarReading.shortCode(providerID: "opencode-go", displayName: "OpenCode Go", hasDistinctOpenCodeProducts: false), "OC")
        XCTAssertEqual(MenuBarReading.shortCode(providerID: "opencode-go", displayName: "OpenCode Go", hasDistinctOpenCodeProducts: true), "OCG")
        XCTAssertEqual(MenuBarReading.shortCode(providerID: "opencode-console", displayName: "OpenCode", hasDistinctOpenCodeProducts: true), "OC")
        XCTAssertEqual(
            MenuBarReading.shortCode(providerID: "claude", displayName: "Claude Code", accountLabel: "Octant", disambiguateAccount: true),
            "OCT"
        )
        XCTAssertEqual(MenuBarReading.shortCode(providerID: "custom-llm", displayName: "Moonshot AI"), "MOO")
        XCTAssertEqual(MenuBarReading.shortCode(providerID: "empty", displayName: "---"), "OQ")
    }

    func test_windowFilterPrefersMatchingPeriodAndFallsBackWhenAbsent() {
        let claude = UsageSnapshot(
            account: AccountIdentity(providerID: "claude", id: "c-1", label: "Personal"),
            providerID: "claude",
            windows: [
                .init(id: "5h", label: "Session", used: 84, limit: 100),   // 16% left
                .init(id: "week", label: "Weekly", used: 12, limit: 100), // 88% left
            ]
        )
        let vibeMonthlyOnly = UsageSnapshot(
            account: AccountIdentity(providerID: "mistral-vibe-cli", id: "v-1", label: "Vibe"),
            providerID: "mistral-vibe-cli",
            windows: [
                .init(id: "monthly", label: "Vibe Code · månedlig", used: 20, limit: 100), // 80% left
            ]
        )

        let weekly = MenuBarReading.selectItems(
            from: [claude, vibeMonthlyOnly],
            scope: .allProviders,
            strategy: .mergeAverage,
            windowFilter: .weekly
        )
        XCTAssertEqual(weekly.count, 2)
        // Claude picks its 88% weekly window instead of the 16% session burst.
        XCTAssertEqual(weekly[0].percentRemaining ?? -1, 88, accuracy: 0.001)
        // Vibe has no weekly window, so it falls back to its monthly reading.
        XCTAssertEqual(weekly[1].percentRemaining ?? -1, 80, accuracy: 0.001)

        let sessionOnly = MenuBarReading.selectItems(
            from: [claude],
            scope: .allProviders,
            strategy: .mergeAverage,
            windowFilter: .session
        )
        XCTAssertEqual(sessionOnly[0].percentRemaining ?? -1, 16, accuracy: 0.001)
    }

    func test_selectedScopePreservesExactCustomOrder() {
        let antigravity = UsageSnapshot(
            account: AccountIdentity(providerID: "antigravity", id: "a-1", label: "Main"),
            providerID: "antigravity",
            windows: [.init(id: "week", label: "Week", used: 24, limit: 100)]
        )
        let claude = UsageSnapshot(
            account: AccountIdentity(providerID: "claude", id: "c-1", label: "Desktop"),
            providerID: "claude",
            windows: [.init(id: "week", label: "Week", used: 8, limit: 100)]
        )
        let codex = UsageSnapshot(
            account: AccountIdentity(providerID: "codex", id: "x-1", label: "ChatGPT"),
            providerID: "codex",
            windows: [.init(id: "1w", label: "1w", used: 64, limit: 100)]
        )
        let snapshots = [antigravity, claude, codex]

        let merged = MenuBarReading.selectItems(
            from: snapshots,
            scope: .selected,
            strategy: .mergeAverage,
            selectedProviderKeys: ["codex", "claude", "antigravity"]
        )
        XCTAssertEqual(merged.map(\.groupKey), ["codex", "claude", "antigravity"])

        let separate = MenuBarReading.selectItems(
            from: snapshots,
            scope: .selected,
            strategy: .separate,
            selectedAccountIDs: ["c-1", "x-1", "a-1"]
        )
        XCTAssertEqual(separate.map(\.id), ["c-1", "x-1", "a-1"])
    }

    func test_compactSpendFormatter() {
        XCTAssertEqual(MenuBarSpendFormatter.compactUSD(5.10), "$5.10")
        XCTAssertEqual(MenuBarSpendFormatter.compactUSD(42.5), "$42.50")
        XCTAssertEqual(MenuBarSpendFormatter.compactUSD(340.2), "$340")
        XCTAssertEqual(MenuBarSpendFormatter.compactUSD(1_141.23), "$1.1k")
        XCTAssertEqual(MenuBarSpendFormatter.compactUSD(12_400), "$12k")
        XCTAssertEqual(MenuBarSpendFormatter.compactUSD(.nan), "—")
        XCTAssertEqual(MenuBarSpendFormatter.compactUSD(-1), "—")
    }
}
