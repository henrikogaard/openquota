import Foundation

public enum MenuBarDisplayStyle: String, CaseIterable, Sendable {
    case iconOnly
    case percentageOnly
    case iconAndPercentage
    case providerAndPercentage
    case providerIconAndPercentage
    case stackedIconAndPercentage
    case stackedCodeAndPercentage
    case ringIcons

    public static func resolve(_ stored: String, legacyShowsPercent: Bool) -> Self {
        Self(rawValue: stored) ?? (legacyShowsPercent ? .iconAndPercentage : .iconOnly)
    }
}

/// Which readings appear in the macOS menu bar item.
public enum MenuBarScope: String, CaseIterable, Sendable {
    case lowest
    case singleAccount
    case allProviders
    case selected

    public static func resolve(_ stored: String, legacyAccountID: String) -> Self {
        if let explicit = Self(rawValue: stored) { return explicit }
        return legacyAccountID.isEmpty ? .lowest : .singleAccount
    }
}

/// How multiple accounts belonging to the same provider are handled when
/// showing multiple menu bar entries.
public enum MenuBarMultiAccountStrategy: String, CaseIterable, Sendable {
    case separate
    case mergeAverage
    case mergeHighest
    case mergeLowest

    public var mergesByProvider: Bool {
        self != .separate
    }

    public static func resolve(_ stored: String) -> Self {
        Self(rawValue: stored) ?? .mergeAverage
    }
}

/// Which window type to prefer per account in multi-provider menu bar modes.
public enum MenuBarWindowFilter: String, CaseIterable, Sendable {
    case tightest
    case weekly
    case session

    public static func resolve(_ stored: String) -> Self {
        Self(rawValue: stored) ?? .tightest
    }

    func matches(_ window: UsageWindow) -> Bool {
        switch self {
        case .tightest: return true
        case .weekly: return window.periodKind == .weekly
        case .session: return window.periodKind == .session || window.periodKind == .daily
        }
    }
}

/// Compact USD formatter for optional today's spend display in the menu bar.
public enum MenuBarSpendFormatter {
    private static let posix = Locale(identifier: "en_US_POSIX")

    public static func compactUSD(_ dollars: Double) -> String {
        guard dollars.isFinite, dollars >= 0 else { return "—" }
        if dollars >= 10_000 {
            return String(format: "$%.0fk", locale: posix, dollars / 1_000)
        }
        if dollars >= 1_000 {
            return String(format: "$%.1fk", locale: posix, dollars / 1_000)
        }
        if dollars >= 100 {
            return String(format: "$%.0f", locale: posix, dollars.rounded())
        }
        return String(format: "$%.2f", locale: posix, dollars)
    }
}

/// JSON string codec for persisting selected provider/account lists in AppStorage.
public enum MenuBarSelectionCodec {
    public static func decode(_ raw: String) -> [String] {
        guard !raw.isEmpty,
              let data = raw.data(using: .utf8),
              let values = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return values
    }

    public static func encode(_ values: [String]) -> String {
        guard let data = try? JSONEncoder().encode(values),
              let string = String(data: data, encoding: .utf8) else {
            return ""
        }
        return string
    }
}

/// One displayed entry in the menu bar, backed by one reading or several
/// merged accounts from the same provider.
public struct MenuBarItem: Sendable, Equatable, Identifiable {
    public var id: String
    public var providerID: String
    public var groupKey: String
    /// Shown to distinguish individual accounts when a provider has several.
    public var accountLabel: String?
    /// Remaining percentage 0...100, or nil when an explicitly chosen source has no reading.
    public var percentRemaining: Double?
    public var isStale: Bool
    public var sourceReadings: [MenuBarReading]
    public var mergeStrategy: MenuBarMultiAccountStrategy?

    /// Only count readings that survived quota-pool deduplication. A fully
    /// saved item is dimmed separately, including a pinned account.
    public var hasMixedFreshness: Bool {
        sourceReadings.contains { $0.snapshot.isStale } && sourceReadings.contains { !$0.snapshot.isStale }
    }

    public var compactPercentage: String {
        guard let percentRemaining, let percent = Int(exactly: percentRemaining.rounded()) else { return "—" }
        return "\(percent)%" + (hasMixedFreshness ? "*" : "")
    }

    public init(
        id: String,
        providerID: String,
        groupKey: String,
        accountLabel: String? = nil,
        percentRemaining: Double?,
        isStale: Bool,
        sourceReadings: [MenuBarReading],
        mergeStrategy: MenuBarMultiAccountStrategy? = nil
    ) {
        self.id = id
        self.providerID = providerID
        self.groupKey = groupKey
        self.accountLabel = accountLabel
        self.percentRemaining = percentRemaining
        self.isStale = isStale
        self.sourceReadings = sourceReadings
        self.mergeStrategy = mergeStrategy
    }
}

public struct MenuBarReading: Sendable, Equatable {
    public var snapshot: UsageSnapshot
    public var window: UsageWindow
    public var percentRemaining: Double

    /// An unavailable pinned source stays unavailable; it never switches accounts.
    public static func select(
        from snapshots: [UsageSnapshot],
        accountID: String = "",
        windowID: String = "",
        windowFilter: MenuBarWindowFilter = .tightest
    ) -> Self? {
        let filteredSnapshots = snapshots.filter { accountID.isEmpty || $0.account.id == accountID }
        let candidates = filteredSnapshots.flatMap { snapshot -> [Self] in
            let valid = snapshot.windows.compactMap { window -> Self? in
                guard accountID.isEmpty || windowID.isEmpty || window.id == windowID,
                      [window.used, window.limit, window.remaining]
                        .compactMap({ $0 }).allSatisfy({ $0.isFinite }),
                      let percent = window.percentRemaining, percent.isFinite else { return nil }
                return Self(snapshot: snapshot, window: window, percentRemaining: percent)
            }
            guard windowFilter != .tightest, accountID.isEmpty || windowID.isEmpty else {
                return valid
            }
            let preferred = valid.filter { windowFilter.matches($0.window) }
            return preferred.isEmpty ? valid : preferred
        }
        return candidates.min {
            if $0.percentRemaining != $1.percentRemaining {
                return $0.percentRemaining < $1.percentRemaining
            }
            if $0.snapshot.account.id != $1.snapshot.account.id {
                return $0.snapshot.account.id < $1.snapshot.account.id
            }
            return $0.window.id < $1.window.id
        }
    }

    /// Stable group key for a provider so persisted selections survive display-name changes
    /// and equivalent local/key OpenCode Go IDs stay grouped together.
    public static func canonicalProviderKey(_ providerID: String) -> String {
        providerID == "opencode" ? "opencode-go" : providerID
    }

    /// Compact 2–3 character uppercase code for stacked menu bar displays.
    public static func shortCode(
        providerID: String,
        displayName: String,
        accountLabel: String? = nil,
        disambiguateAccount: Bool = false,
        hasDistinctOpenCodeProducts: Bool = false
    ) -> String {
        if disambiguateAccount, let label = accountLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            let clean = label.unicodeScalars.filter(CharacterSet.alphanumerics.contains)
            let derived = String(String.UnicodeScalarView(clean)).prefix(3).uppercased()
            if !derived.isEmpty { return derived }
        }
        switch providerID {
        case "antigravity": return "AGY"
        case "claude", "anthropic": return "CLD"
        case "codex": return "CDX"
        case "cursor": return "CUR"
        case "grok": return "GRK"
        case "gemini": return "GEM"
        case "mistral": return "MST"
        case "mistral-vibe-cli": return "VIB"
        case "opencode", "opencode-go": return hasDistinctOpenCodeProducts ? "OCG" : "OC"
        case "opencode-console": return "OC"
        case "openrouter": return "OR"
        case "copilot": return "COP"
        case "deepseek": return "DSK"
        case "devin": return "DEV"
        case "perplexity": return "PPX"
        case "openai", "openai-admin": return "OAI"
        case "v0": return "V0"
        case "warp": return "WRP"
        case "requesty": return "REQ"
        case "elevenlabs": return "11L"
        case "vercel-ai-gateway": return "VCL"
        default:
            let clean = displayName.unicodeScalars.filter(CharacterSet.alphanumerics.contains)
            let derived = String(String.UnicodeScalarView(clean)).prefix(3).uppercased()
            return derived.isEmpty ? "OQ" : derived
        }
    }

    /// Resolves the ordered list of items to render in the menu bar according
    /// to scope, multi-account strategy, window preference, and user selections.
    /// In `.selected` scope, items preserve the exact order of `selectedProviderKeys` / `selectedAccountIDs`.
    public static func selectItems(
        from snapshots: [UsageSnapshot],
        scope: MenuBarScope,
        strategy: MenuBarMultiAccountStrategy = .mergeAverage,
        windowFilter: MenuBarWindowFilter = .tightest,
        pinnedAccountID: String = "",
        pinnedWindowID: String = "",
        selectedProviderKeys: [String] = [],
        selectedAccountIDs: [String] = [],
        providerGroupKey: (UsageSnapshot) -> String = { canonicalProviderKey($0.providerID) }
    ) -> [MenuBarItem] {
        switch scope {
        case .lowest:
            guard let reading = select(from: snapshots, windowFilter: windowFilter) else { return [] }
            let key = providerGroupKey(reading.snapshot)
            return [MenuBarItem(
                id: reading.snapshot.account.id,
                providerID: reading.snapshot.providerID,
                groupKey: key,
                accountLabel: nil,
                percentRemaining: reading.percentRemaining,
                isStale: reading.snapshot.isStale,
                sourceReadings: [reading]
            )]

        case .singleAccount:
            guard !pinnedAccountID.isEmpty,
                  let reading = select(from: snapshots, accountID: pinnedAccountID, windowID: pinnedWindowID) else {
                return []
            }
            let key = providerGroupKey(reading.snapshot)
            return [MenuBarItem(
                id: reading.snapshot.account.id,
                providerID: reading.snapshot.providerID,
                groupKey: key,
                accountLabel: nil,
                percentRemaining: reading.percentRemaining,
                isStale: reading.snapshot.isStale,
                sourceReadings: [reading]
            )]

        case .allProviders, .selected:
            if strategy.mergesByProvider {
                return selectMergedItems(
                    from: snapshots,
                    scope: scope,
                    strategy: strategy,
                    windowFilter: windowFilter,
                    selectedProviderKeys: selectedProviderKeys,
                    providerGroupKey: providerGroupKey
                )
            } else {
                return selectSeparateItems(
                    from: snapshots,
                    scope: scope,
                    windowFilter: windowFilter,
                    selectedAccountIDs: selectedAccountIDs,
                    providerGroupKey: providerGroupKey
                )
            }
        }
    }

    private static func selectSeparateItems(
        from snapshots: [UsageSnapshot],
        scope: MenuBarScope,
        windowFilter: MenuBarWindowFilter,
        selectedAccountIDs: [String],
        providerGroupKey: (UsageSnapshot) -> String
    ) -> [MenuBarItem] {
        var groupCounts: [String: Int] = [:]
        var byID: [String: UsageSnapshot] = [:]
        for snapshot in snapshots {
            groupCounts[providerGroupKey(snapshot), default: 0] += 1
            byID[snapshot.account.id] = snapshot
        }

        let orderedSnapshots: [UsageSnapshot]
        if scope == .selected {
            var seen = Set<String>()
            orderedSnapshots = selectedAccountIDs.compactMap { id in
                guard seen.insert(id).inserted else { return nil }
                return byID[id]
            }
        } else {
            orderedSnapshots = snapshots
        }

        var items: [MenuBarItem] = []
        for snapshot in orderedSnapshots {
            let key = providerGroupKey(snapshot)
            let reading = select(from: [snapshot], windowFilter: windowFilter)
            if scope == .allProviders && reading == nil { continue }
            let needsLabel = (groupCounts[key] ?? 0) > 1
            items.append(MenuBarItem(
                id: snapshot.account.id,
                providerID: snapshot.providerID,
                groupKey: key,
                accountLabel: needsLabel ? snapshot.account.label : nil,
                percentRemaining: reading?.percentRemaining,
                isStale: reading?.snapshot.isStale ?? snapshot.isStale,
                sourceReadings: reading.map { [$0] } ?? []
            ))
        }
        return items
    }

    private static func selectMergedItems(
        from snapshots: [UsageSnapshot],
        scope: MenuBarScope,
        strategy: MenuBarMultiAccountStrategy,
        windowFilter: MenuBarWindowFilter,
        selectedProviderKeys: [String],
        providerGroupKey: (UsageSnapshot) -> String
    ) -> [MenuBarItem] {
        var order: [String] = []
        var grouped: [String: [UsageSnapshot]] = [:]
        for snapshot in snapshots {
            let key = providerGroupKey(snapshot)
            if grouped[key] == nil { order.append(key) }
            grouped[key, default: []].append(snapshot)
        }

        let orderedKeys: [String]
        if scope == .selected {
            var seen = Set<String>()
            orderedKeys = selectedProviderKeys.filter { seen.insert($0).inserted && grouped[$0] != nil }
        } else {
            orderedKeys = order
        }

        var items: [MenuBarItem] = []
        for key in orderedKeys {
            guard let group = grouped[key], let first = group.first else { continue }
            let readings = deduplicatedReadings(in: group, windowFilter: windowFilter)

            if readings.isEmpty {
                if scope == .selected {
                    items.append(MenuBarItem(
                        id: "provider:\(key)",
                        providerID: first.providerID,
                        groupKey: key,
                        accountLabel: nil,
                        percentRemaining: nil,
                        isStale: group.allSatisfy(\.isStale),
                        sourceReadings: [],
                        mergeStrategy: strategy
                    ))
                }
                continue
            }

            let mergedPercent: Double
            switch strategy {
            case .mergeLowest:
                mergedPercent = readings.map(\.percentRemaining).min() ?? 0
            case .mergeHighest:
                mergedPercent = readings.map(\.percentRemaining).max() ?? 0
            case .mergeAverage, .separate:
                mergedPercent = readings.reduce(0) { $0 + $1.percentRemaining } / Double(readings.count)
            }

            items.append(MenuBarItem(
                id: "provider:\(key)",
                providerID: first.providerID,
                groupKey: key,
                accountLabel: nil,
                percentRemaining: mergedPercent,
                isStale: readings.allSatisfy(\.snapshot.isStale),
                sourceReadings: readings,
                mergeStrategy: readings.count > 1 ? strategy : nil
            ))
        }
        return items
    }

    /// One tightest reading per distinct quota pool inside a provider group.
    /// Connections reading the same shared quota pool count once so merged
    /// summaries aren't double-weighted (fresh reading wins over stale).
    private static func deduplicatedReadings(
        in group: [UsageSnapshot],
        windowFilter: MenuBarWindowFilter
    ) -> [MenuBarReading] {
        let rawReadings = group.compactMap { select(from: [$0], windowFilter: windowFilter) }
        var seenKeys: [String: Int] = [:]
        var result: [MenuBarReading] = []

        for reading in rawReadings {
            if let dedupeKey = duplicateAccountKey(for: reading.snapshot) {
                if let existingIndex = seenKeys[dedupeKey] {
                    let existing = result[existingIndex]
                    let preferNew = (existing.snapshot.isStale && !reading.snapshot.isStale)
                        || (existing.snapshot.isStale == reading.snapshot.isStale
                            && reading.snapshot.fetchedAt > existing.snapshot.fetchedAt)
                    if preferNew {
                        result[existingIndex] = reading
                    }
                    continue
                }
                seenKeys[dedupeKey] = result.count
            }
            result.append(reading)
        }
        return result
    }

    /// Deduplication key for snapshots known to read the same underlying quota pool.
    ///
    /// - `claude`, `codex`, and `antigravity` share one quota pool per signed-in email
    ///   across local connections.
    /// - `opencode-console` scopes quotas and budgets per workspace (`<entryID>#<workspaceID>`),
    ///   so distinct workspaces under one sign-in email remain separate while duplicate
    ///   connections to the same workspace still deduplicate.
    /// - Other providers are never collapsed by email alone.
    private static func duplicateAccountKey(for snapshot: UsageSnapshot) -> String? {
        guard let email = snapshot.account.email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !email.isEmpty else {
            return nil
        }
        switch snapshot.providerID {
        case "claude", "codex", "antigravity":
            return "\(snapshot.providerID)|\(email)"
        case "opencode-console":
            guard let workspaceID = OpenCodeConsoleProvider.split(snapshot.account.id)?.workspaceID,
                  !workspaceID.isEmpty else {
                return nil
            }
            return "\(snapshot.providerID)|\(email)|\(workspaceID)"
        default:
            return nil
        }
    }
}
