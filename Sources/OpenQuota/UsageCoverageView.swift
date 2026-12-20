#if os(macOS)
import SwiftUI
import OpenQuotaCore

/// Content for Usage → Limits. Only the refresh engine reads accounts. The
/// token indicator describes a tool's saved history, never a specific login.
struct UsageCoverageView: View {
    let model: AppModel

    private struct Provider: Identifiable {
        let id: String
        let name: String
        let accounts: [UsageSnapshot]
        let tokenStatus: String
        let filename: String
    }

    var body: some View {
        let saved = Set(model.spendHistory.rows.lazy.filter { $0.total.tokens > 0 }.map(\.provider))
        let providers = providersWithCoverage(saved: saved)
        let connected = providers.filter { !$0.accounts.isEmpty }
        let others = providers.filter { $0.accounts.isEmpty }.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Each account shows its reported limits, balances and activity. Rings show what’s left. Token history comes from logs or imports and can span accounts.",
                   "Hver konto viser rapporterte grenser, saldo og aktivitet. Ringene viser hvor mye som er igjen. Tokenhistorikk fra logger eller import kan omfatte flere kontoer."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if connected.isEmpty {
                NoticeCallout(icon: "person.crop.circle",
                              text: L("No account readings yet. Connect a provider in Accounts.",
                                      "Ingen kontomålinger ennå. Koble til en leverandør under Kontoer."),
                              tint: .secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 12, alignment: .top)], spacing: 12) {
                    ForEach(connected) { provider in
                        VStack(alignment: .leading, spacing: 10) {
                            heading(provider)
                            ForEach(provider.accounts, id: \.account.id) { snapshot in
                                CardDivider()
                                AccountLimits(snapshot: snapshot, accounts: provider.accounts)
                            }
                        }
                        .card(horizontal: 14, vertical: 12)
                    }
                }
            }
            if !others.isEmpty {
                SectionHeader(title: L("Providers without account readings", "Leverandører uten kontomålinger"))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 14, alignment: .top)], spacing: 14) {
                    ForEach(others) { heading($0) }
                }
                .card(horizontal: 14, vertical: 14)
            }
            Text(saved.contains(.custom)
                 ? L("Custom imports have saved token history in a shared group.",
                     "Egendefinerte importer har lagret tokenhistorikk i en felles gruppe.")
                 : L("Custom providers share one token import file, custom.jsonl.",
                     "Egendefinerte leverandører deler én fil for tokenimport, custom.jsonl."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // Start with the user's account order, then include custom specs, hidden
    // adapters and subscriptions that aren't registered until first connected.
    private func providersWithCoverage(saved: Set<SpendProvider>) -> [Provider] {
        let groups = Dictionary(grouping: model.snapshots, by: \.providerID)
        let builtins = SpendProvider.allCases.compactMap(\.coverageProviderID)
        let readers = Set(SpendProvider.allCases.filter(\.hasLocalReader).compactMap(\.coverageProviderID))
        let history = Set(saved.compactMap(\.coverageProviderID))
        let ids = model.snapshots.map(\.providerID) + model.providers.map(\.id) + builtins
        var seen = Set<String>()
        var result: [Provider] = []
        for id in ids where seen.insert(id).inserted {
            let accounts = groups[id] ?? []
            let builtin = builtins.contains(id) ? SpendProvider(rawValue: id) : nil
            let name: String
            if id == "opencode" {
                name = model.providerName(id) + " · CLI"
            } else if let builtin, model.isDemo, !["claude", "codex"].contains(id) {
                name = HistoryPane.name(builtin)
            } else {
                name = model.providerName(id)
            }
            let status: String
            if history.contains(id) {
                status = readers.contains(id)
                    ? L("Saved tokens · logs or imports", "Lagrede tokens · logger eller import")
                    : L("Imported token history", "Importert tokenhistorikk")
            } else if readers.contains(id) {
                status = model.spendEnabled
                    ? L("Local logs · no saved tokens", "Lokale logger · ingen lagrede tokens")
                    : L("Local logs off", "Lokale logger er av")
            } else {
                status = L("Tokens via import only", "Tokens kun via import")
            }
            result.append(Provider(id: id, name: name, accounts: accounts, tokenStatus: status,
                                   filename: (builtin ?? .custom).rawValue + ".jsonl"))
        }
        return result
    }

    private func heading(_ provider: Provider) -> some View {
        HStack(spacing: 8) {
            ProviderGlyph(providerID: provider.id, name: provider.name, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(provider.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(provider.name)
                    if !provider.accounts.isEmpty, model.isExperimentalProvider(provider.id) {
                        ExperimentalBadge()
                    }
                }
                Text(provider.tokenStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if provider.accounts.isEmpty, model.hiddenProviderIDs.contains(provider.id) {
                Image(systemName: "eye.slash")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(L("Hidden", "Skjult"))
            }
        }
        .help(L("Token import file", "Fil for tokenimport") + " · " + provider.filename)
    }
}

private struct AccountLimits: View {
    let snapshot: UsageSnapshot
    let accounts: [UsageSnapshot]

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            let detail = MultiAccountRows.detail(snapshot.account)
            Text(detail)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(2)
                .truncationMode(.middle)
                .help(detail)
            ForEach(snapshot.windows) { window in
                if snapshot.openRouter != nil, window.kind == .credits {
                    OpenRouterKeyUsage(window: window, totalSpend: snapshot.openRouter?.totalSpend)
                } else if window.unit == "%", CompactQuotaRow.fits(window) {
                    CompactQuotaRow(window: window, isStale: snapshot.isStale)
                } else if !duplicatesBalance(window) {
                    amountRow(window)
                }
            }
            if snapshot.openRouter != nil {
                OpenRouterAccountReadings(snapshot: snapshot, showsPeriodSpend: true)
            } else if let balance = snapshot.creditsRemaining {
                let unit = snapshot.creditsUnit ?? snapshot.windows.first(where: duplicatesBalance)?.unit
                MetricLine(label: L("Balance", "Saldo"),
                           value: Format.amount(balance, unit: unit), detail: nil)
            }
            let same = snapshot.sameAccount(in: accounts)
            if !same.isEmpty {
                SameAccountWarning(labels: same.map { MultiAccountRows.name($0.account) }, compact: true)
            }
            if let error = snapshot.errorMessage {
                NoticeCallout(icon: "exclamationmark.triangle.fill",
                              text: providerError(error, providerID: snapshot.providerID), tint: .orange)
            }
            freshness
        }
    }

    // Some specs expose the same wallet twice. Prefer its reported currency.
    private func duplicatesBalance(_ window: UsageWindow) -> Bool {
        window.kind == .credits && window.label == "Balance" && window.used == nil && window.resetsAt == nil
            && window.limit == nil && window.remaining != nil && window.remaining == snapshot.creditsRemaining
    }

    private func amountRow(_ window: UsageWindow) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(Localized.windowLabel(window.label)) {
                Text(amount(window)).monospacedDigit().fontWeight(.medium)
            }
            .font(.system(size: 12))
            if let fraction = window.fractionUsed {
                Meter(fractionUsed: fraction)
            }
            if let reset = Format.reset(window) {
                Text(reset == Format.resetting ? L("Resetting now", "Nullstilles nå")
                     : L("Resets in \(reset)", "Nullstilles om \(reset)"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func amount(_ window: UsageWindow) -> String {
        guard let limit = window.limit else { return Format.value(window) }
        let cap = Format.amount(limit, unit: window.unit)
        if let used = window.used {
            let value = Format.amount(used, unit: window.unit)
            return L("\(value) of \(cap) used", "\(value) av \(cap) brukt")
        }
        if let remaining = window.remaining {
            let value = Format.amount(remaining, unit: window.unit)
            return L("\(value) of \(cap) left", "\(value) av \(cap) igjen")
        }
        return "—"
    }

    private var freshness: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let date = snapshot.lastSuccessfulAt {
                let label = snapshot.isStale ? L("Stale · last updated", "Utdatert · sist oppdatert") : L("Updated", "Oppdatert")
                Text(label + " · " + timestamp(date))
                    .foregroundStyle(snapshot.isStale ? Color.orange : Color.secondary)
            } else {
                Text(L("No successful reading yet", "Ingen vellykket måling ennå"))
            }
            if snapshot.errorMessage != nil, let attempted = snapshot.lastAttemptedAt {
                Text(L("Last attempt", "Siste forsøk") + " · " + timestamp(attempted))
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func timestamp(_ date: Date) -> String {
        date.formatted(.dateTime.year().month(.abbreviated).day().hour().minute().locale(Localized.appLocale))
    }
}
#endif
