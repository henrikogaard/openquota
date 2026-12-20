#if os(macOS)
import SwiftUI
import OpenQuotaCore

enum MenuBarPreferences {
    static let legacyShowsPercentKey = "menuBarShowsPercent"
    static let displayStyleKey = "menuBarDisplayStyle"
    static let scopeKey = "menuBarScope"
    static let multiAccountStrategyKey = "menuBarMultiAccountStrategy"
    static let windowFilterKey = "menuBarWindowFilter"
    static let showsTodaySpendKey = "menuBarShowsTodaySpend"
    static let accountIDKey = "menuBarAccountID"
    static let windowIDKey = "menuBarWindowID"
    static let selectedProvidersKey = "menuBarSelectedProviders"
    static let selectedAccountsKey = "menuBarSelectedAccounts"
}

struct MenuBarLabel: View {
    @Environment(\.colorScheme) private var colorScheme
    var model: AppModel
    @AppStorage(MenuBarPreferences.legacyShowsPercentKey) private var showsPercent = true
    @AppStorage(MenuBarPreferences.displayStyleKey) private var storedStyle = ""
    @AppStorage(MenuBarPreferences.scopeKey) private var storedScope = ""
    @AppStorage(MenuBarPreferences.multiAccountStrategyKey) private var storedStrategy = ""
    @AppStorage(MenuBarPreferences.windowFilterKey) private var storedWindowFilter = ""
    @AppStorage(MenuBarPreferences.showsTodaySpendKey) private var showsTodaySpend = false
    @AppStorage(MenuBarPreferences.accountIDKey) private var accountID = ""
    @AppStorage(MenuBarPreferences.windowIDKey) private var windowID = ""
    @AppStorage(MenuBarPreferences.selectedProvidersKey) private var storedSelectedProviders = ""
    @AppStorage(MenuBarPreferences.selectedAccountsKey) private var storedSelectedAccounts = ""
    @AppStorage(Localized.languageKey) private var language = ""

    private var style: MenuBarDisplayStyle {
        .resolve(storedStyle, legacyShowsPercent: showsPercent)
    }

    private var scope: MenuBarScope {
        .resolve(storedScope, legacyAccountID: accountID)
    }

    private var strategy: MenuBarMultiAccountStrategy {
        .resolve(storedStrategy)
    }

    private var windowFilter: MenuBarWindowFilter {
        .resolve(storedWindowFilter)
    }

    private var selectedProviderKeys: [String] {
        MenuBarSelectionCodec.decode(storedSelectedProviders)
    }

    private var selectedAccountIDs: [String] {
        MenuBarSelectionCodec.decode(storedSelectedAccounts)
    }

    private var items: [MenuBarItem] {
        MenuBarReading.selectItems(
            from: model.snapshots,
            scope: scope,
            strategy: strategy,
            windowFilter: windowFilter,
            pinnedAccountID: accountID,
            pinnedWindowID: windowID,
            selectedProviderKeys: selectedProviderKeys,
            selectedAccountIDs: selectedAccountIDs
        )
    }

    private var todaySpendReading: (dollars: Double, isIncomplete: Bool)? {
        guard showsTodaySpend, model.spendEnabled else { return nil }
        let total = model.spend.total(period: .today)
        guard model.spend.showsDollarTotal(for: total) else { return nil }
        let isIncomplete = model.spend.warning(for: total)?.indicatesIncompleteTotal == true
        return (total.dollars, isIncomplete)
    }

    private var todaySpendCompact: String? {
        todaySpendReading.map { MenuBarSpendFormatter.compactUSD($0.dollars) }
    }

    private var lowestDisplayedPercent: Double? {
        items.compactMap(\.percentRemaining).min()
    }

    private var allItemsStale: Bool {
        !items.isEmpty && items.allSatisfy(\.isStale)
    }

    private var hasDistinctOpenCodeProducts: Bool {
        let keys = Set(items.map(\.groupKey))
        return keys.contains("opencode-go") && keys.contains("opencode-console")
    }

    private var symbol: String {
        guard let left = lowestDisplayedPercent else { return "gauge.with.dots.needle.33percent" }
        switch left {
        case ..<10: return "gauge.with.dots.needle.0percent"
        case ..<40: return "gauge.with.dots.needle.33percent"
        case ..<60: return "gauge.with.dots.needle.50percent"
        case ..<90: return "gauge.with.dots.needle.67percent"
        default: return "gauge.with.dots.needle.100percent"
        }
    }

    /// Single attributed string so NSStatusBarButton renders all items reliably,
    /// dimming stale entries individually and highlighting low percentages like Tidegauge.
    private var attributedLabel: AttributedString {
        var out = AttributedString()
        switch style {
        case .iconOnly:
            let marker = items.contains(where: \.hasMixedFreshness) ? "*" : nil
            return AttributedString([marker, todaySpendCompact].compactMap { $0 }.joined(separator: " "))
        case .providerIconAndPercentage, .stackedIconAndPercentage, .stackedCodeAndPercentage, .ringIcons:
            return AttributedString("")
        case .percentageOnly, .iconAndPercentage:
            if items.isEmpty {
                out = AttributedString("—")
            } else {
                for (index, item) in items.enumerated() {
                    if index > 0 {
                        var sep = AttributedString(" · ")
                        sep.foregroundColor = .secondary
                        out += sep
                    }
                    out += percentSegment(for: item)
                }
            }
        case .providerAndPercentage:
            if items.isEmpty {
                out = AttributedString("OpenQuota —")
            } else {
                let compact = items.count > 1
                for (index, item) in items.enumerated() {
                    if index > 0 {
                        out += AttributedString("   ")
                    }
                    var name = AttributedString("\(itemTitle(item, compact: compact)) ")
                    if item.isStale {
                        name.foregroundColor = .secondary
                    }
                    out += name
                    out += percentSegment(for: item)
                }
            }
        }
        if let spend = todaySpendCompact {
            var sep = AttributedString(" · ")
            sep.foregroundColor = .secondary
            var spendPart = AttributedString(spend)
            spendPart.foregroundColor = .secondary
            out += sep + spendPart
        }
        return out
    }

    private func percentSegment(for item: MenuBarItem) -> AttributedString {
        var text = AttributedString(item.compactPercentage)
        if let pct = item.percentRemaining {
            let fractionUsed = min(max(1 - pct / 100, 0), 1)
            if fractionUsed >= Tokens.moderateThreshold {
                let tint = Tokens.healthColor(fractionUsed: fractionUsed, colorScheme: colorScheme)
                text.foregroundColor = item.isStale ? tint.opacity(0.6) : tint
            } else if item.isStale {
                text.foregroundColor = .secondary
            }
        } else {
            text.foregroundColor = .secondary
        }
        return text
    }

    private var usesGraphicRenderer: Bool {
        switch style {
        case .providerIconAndPercentage, .stackedIconAndPercentage, .stackedCodeAndPercentage, .ringIcons:
            return true
        case .iconOnly, .percentageOnly, .iconAndPercentage, .providerAndPercentage:
            return false
        }
    }

    private var graphicEntries: [MenuBarGraphicRenderer.Entry] {
        var counts: [String: Int] = [:]
        for item in items { counts[item.groupKey, default: 0] += 1 }
        return items.map { item in
            let displayName = model.providerName(item.providerID)
            let multipleInGroup = (counts[item.groupKey] ?? 0) > 1
            let code = MenuBarReading.shortCode(
                providerID: item.providerID,
                displayName: displayName,
                accountLabel: item.accountLabel,
                disambiguateAccount: multipleInGroup,
                hasDistinctOpenCodeProducts: hasDistinctOpenCodeProducts
            )
            let disambiguator: String?
            if multipleInGroup,
               let label = item.accountLabel?.trimmingCharacters(in: .whitespacesAndNewlines),
               let first = label.unicodeScalars.first(where: CharacterSet.alphanumerics.contains) {
                disambiguator = String(first).uppercased()
            } else {
                disambiguator = nil
            }
            return MenuBarGraphicRenderer.Entry(
                summary: item,
                displayName: displayName,
                shortCode: code,
                disambiguator: disambiguator
            )
        }
    }

    var body: some View {
        let _ = language
        Group {
            if usesGraphicRenderer {
                Image(nsImage: MenuBarGraphicRenderer.render(
                    style: style,
                    entries: graphicEntries,
                    spendText: todaySpendCompact,
                    fallbackSymbol: symbol,
                    colorScheme: colorScheme
                ))
            } else {
                HStack(spacing: 3) {
                    if style == .iconOnly || style == .iconAndPercentage {
                        Image(systemName: symbol)
                            .opacity(allItemsStale ? 0.5 : 1)
                    }
                    let label = attributedLabel
                    if !label.characters.isEmpty {
                        Text(label)
                            .lineLimit(1)
                            .monospacedDigit()
                    }
                }
            }
        }
        .help(sourceDescription)
        .accessibilityLabel(sourceDescription)
    }

    private func itemTitle(_ item: MenuBarItem, compact: Bool) -> String {
        let base = compact || item.accountLabel != nil
            ? shortProviderName(item.providerID)
            : model.providerName(item.providerID)
        if let label = item.accountLabel?.trimmingCharacters(in: .whitespacesAndNewlines),
           !label.isEmpty,
           label.caseInsensitiveCompare(base) != .orderedSame,
           label.caseInsensitiveCompare(model.providerName(item.providerID)) != .orderedSame {
            return "\(base) · \(label)"
        }
        return base
    }

    private func shortProviderName(_ providerID: String) -> String {
        switch providerID {
        case "claude": return "Claude"
        case "codex": return "Codex"
        case "opencode", "opencode-go":
            return hasDistinctOpenCodeProducts ? "OpenCode Go" : "OpenCode"
        case "opencode-console":
            return "OpenCode"
        case "mistral-vibe-cli": return "Vibe"
        default: return model.providerName(providerID)
        }
    }

    private var sourceDescription: String {
        guard !items.isEmpty else {
            switch scope {
            case .lowest:
                return L("OpenQuota — no percentage available", "OpenQuota — ingen prosent tilgjengelig")
            case .singleAccount:
                return L("OpenQuota — the selected account or window has no percentage available",
                         "OpenQuota — den valgte kontoen eller perioden har ingen prosent tilgjengelig")
            case .allProviders:
                return L("OpenQuota — no providers with percentage readings available",
                         "OpenQuota — ingen leverandører med prosentmålinger tilgjengelig")
            case .selected:
                return L("OpenQuota — no selected providers or accounts with percentage readings",
                         "OpenQuota — ingen valgte leverandører eller kontoer med prosentmålinger")
            }
        }

        var description: String
        if items.count == 1, let item = items.first, item.sourceReadings.count == 1, let reading = item.sourceReadings.first {
            description = singleReadingDescription(reading)
        } else {
            let lines = items.map { item -> String in
                let name = itemTitle(item, compact: false)
                guard let pct = item.percentRemaining else {
                    return "\(name): " + L("unavailable", "utilgjengelig")
                }
                let value = Int(pct.rounded())
                if let merge = item.mergeStrategy, item.sourceReadings.count > 1 {
                    let detail = item.sourceReadings.map { reading in
                        let label = reading.snapshot.account.label ?? L("Default", "Standard")
                        let window = Localized.windowLabel(reading.window.label)
                        let status = reading.snapshot.isStale ? L("Saved", "Lagret") : L("Updated", "Oppdatert")
                        let date = reading.snapshot.fetchedAt.formatted(
                            Date.FormatStyle(date: .abbreviated, time: .shortened).locale(Localized.appLocale))
                        return "  \(label) · \(window) \(Int(reading.percentRemaining.rounded()))% · \(status) \(date)"
                    }.joined(separator: "\n")
                    let summary = merge.shortSummary(count: item.sourceReadings.count)
                    return "\(name) \(item.compactPercentage) (\(summary))\n\(detail)"
                }
                if let reading = item.sourceReadings.first {
                    let windowName = Localized.windowLabel(reading.window.label)
                    let staleSuffix = reading.snapshot.isStale ? " · " + L("cached", "bufret") : ""
                    return "\(name) · \(windowName): " + L("\(value)% remaining", "\(value)% igjen") + staleSuffix
                }
                return "\(name): \(value)%"
            }
            description = ([scope.title] + lines).joined(separator: "\n")
            if items.contains(where: \.hasMixedFreshness) {
                description += "\n" + L("* Includes saved and current readings", "* Inkluderer lagrede og ferske målinger")
            }
        }

        if let spend = todaySpendReading {
            let formatted = spend.dollars.formatted(.currency(code: "USD"))
            let suffix = spend.isIncomplete ? " (" + L("partial", "delvis") + ")" : ""
            description += "\n" + L("Estimated spend today: \(formatted)", "Estimert forbruk i dag: \(formatted)") + suffix
        }
        return description
    }

    private func singleReadingDescription(_ reading: MenuBarReading) -> String {
        let snapshot = reading.snapshot
        let source = [
            model.providerName(snapshot.providerID),
            snapshot.account.label,
            Localized.windowLabel(reading.window.label)
        ].compactMap { $0 }.joined(separator: " · ")
        let value = Int(reading.percentRemaining.rounded())
        let freshness = snapshot.isStale ? L("Cached reading", "Bufret avlesning") : L("Updated", "Oppdatert")
        let updated = snapshot.fetchedAt.formatted(
            Date.FormatStyle(date: .abbreviated, time: .shortened).locale(Localized.appLocale))
        return "\(source): " + L("\(value)% remaining", "\(value)% igjen") +
            "\n\(scope.title)\n\(freshness) \(updated)"
    }
}

extension MenuBarDisplayStyle {
    var title: String {
        switch self {
        case .iconOnly: L("Icon only", "Kun ikon")
        case .percentageOnly: L("Percentage only", "Kun prosent")
        case .iconAndPercentage: L("Icon and percentage", "Ikon og prosent")
        case .providerAndPercentage: L("Provider and percentage", "Leverandør og prosent")
        case .providerIconAndPercentage: L("Provider icon and percentage", "Leverandørikon og prosent")
        case .stackedIconAndPercentage: L("Stacked icon over percentage", "Stablet ikon over prosent")
        case .stackedCodeAndPercentage: L("Stacked short code over percentage", "Stablet forkortelse over prosent")
        case .ringIcons: L("Mini quota rings around icons", "Miniringer rundt ikoner")
        }
    }
}

extension MenuBarScope {
    var title: String {
        switch self {
        case .lowest: L("Lowest across all accounts", "Lavest blant alle kontoer")
        case .singleAccount: L("One account", "Én konto")
        case .allProviders: L("All providers", "Alle leverandører")
        case .selected: L("Selected providers or accounts", "Valgte leverandører eller kontoer")
        }
    }
}

extension MenuBarWindowFilter {
    var title: String {
        switch self {
        case .tightest: L("Tightest window", "Strammeste periode")
        case .weekly: L("Weekly (fallback to tightest)", "Ukentlig (ellers strammeste)")
        case .session: L("Session / 5h (fallback to tightest)", "Økt / 5t (ellers strammeste)")
        }
    }
}

extension MenuBarMultiAccountStrategy {
    var title: String {
        switch self {
        case .separate: L("Choose per account", "Velg per konto")
        case .mergeAverage: L("Merge per provider (average)", "Slå sammen per leverandør (snitt)")
        case .mergeHighest: L("Merge per provider (highest left)", "Slå sammen per leverandør (høyest igjen)")
        case .mergeLowest: L("Merge per provider (lowest left)", "Slå sammen per leverandør (lavest igjen)")
        }
    }

    func shortSummary(count: Int) -> String {
        switch self {
        case .separate: L("\(count) accounts", "\(count) kontoer")
        case .mergeAverage: L("average of \(count)", "snitt av \(count)")
        case .mergeHighest: L("highest of \(count)", "høyest av \(count)")
        case .mergeLowest: L("lowest of \(count)", "lavest av \(count)")
        }
    }
}
#endif
