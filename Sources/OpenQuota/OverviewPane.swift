#if os(macOS)
import SwiftUI
import OpenQuotaCore

/// Tidegauge-aligned main dashboard: ambient-tinted summary tiles at the top,
/// followed by a responsive grid of live provider quota cards.
struct OverviewPane: View {
    @Environment(\.colorScheme) private var colorScheme
    var model: AppModel
    var onAddAccount: () -> Void
    var onOpenAccounts: () -> Void = {}
    var onOpenHistory: () -> Void
    @State private var showingSpendConsent = false

    private var groups: [(providerID: String, snapshots: [UsageSnapshot])] {
        var order: [String] = []
        var firstID: [String: String] = [:]
        var byName: [String: [UsageSnapshot]] = [:]
        for snapshot in model.snapshots {
            let name = model.providerName(snapshot.providerID)
            if byName[name] == nil { order.append(name); firstID[name] = snapshot.providerID }
            byName[name, default: []].append(snapshot)
        }
        return order.map { (firstID[$0] ?? $0, byName[$0] ?? []) }
    }

    private var lowestReading: MenuBarReading? {
        .select(from: model.snapshots, accountID: "", windowID: "")
    }

    private var lastUpdated: Date? {
        model.snapshots.compactMap(\.lastSuccessfulAt).max()
    }

    private var freshnessText: String {
        if model.isDemo { return L("Demo Data", "Demodata") }
        if model.refreshing { return L("Refreshing…", "Oppdaterer…") }
        if let lastUpdated {
            return L("Updated", "Oppdatert") + " " + lastUpdated.formatted(.relative(presentation: .named).locale(Localized.appLocale))
        }
        return L("Ready", "Klar")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                heroTiles
                if model.snapshots.isEmpty {
                    emptyState
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeader(title: L("Plans", "Abonnementer"))
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 340), spacing: 12, alignment: .top)],
                            alignment: .leading,
                            spacing: 12
                        ) {
                            ForEach(groups, id: \.providerID) { group in
                                ProviderSection(
                                    model: model,
                                    providerID: group.providerID,
                                    name: model.providerName(group.providerID),
                                    dashboardURL: model.dashboardURL(group.providerID),
                                    snapshots: group.snapshots,
                                    isExperimental: group.snapshots.contains {
                                        model.isExperimentalProvider($0.providerID)
                                    }
                                )
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .scrollBounceBehavior(.basedOnSize)
        .alert(SpendCopy.enable, isPresented: $showingSpendConsent) {
            Button(SpendCopy.enableShort) { model.setSpendEnabled(true) }
            Button(SpendCopy.cancel, role: .cancel) {}
        } message: {
            Text(SpendCopy.privacy + "\n\n" + SpendCopy.scope)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("OpenQuota")
                    .font(.system(size: 20, weight: .semibold))
                HStack(spacing: 6) {
                    Circle()
                        .fill(model.isDemo
                              ? Color.secondary.opacity(0.6)
                              : model.refreshing
                              ? Tokens.healthColor(fractionUsed: 0.6, colorScheme: colorScheme)
                              : Tokens.healthColor(fractionUsed: 0.1, colorScheme: colorScheme))
                        .frame(width: 6, height: 6)
                    Text(freshnessText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    if !model.snapshots.isEmpty {
                        Text("·")
                            .foregroundStyle(.tertiary)
                        let count = model.snapshots.count
                        Text(count == 1 ? L("1 account", "1 konto") : L("\(count) accounts", "\(count) kontoer"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
            Spacer()
            Button {
                onAddAccount()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                    Text(L("Add Account", "Legg til konto"))
                }
            }
            .buttonStyle(TidegaugePillButtonStyle(compact: true))
            .disabled(model.isDemo)

            Button {
                model.refreshNow()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .symbolEffect(.rotate, isActive: model.refreshing)
                    Text(L("Refresh", "Oppdater"))
                }
            }
            .buttonStyle(TidegaugePillButtonStyle(compact: true))
            .keyboardShortcut("r")
            .disabled(model.refreshing || model.isDemo)
        }
    }

    private var heroTiles: some View {
        HStack(alignment: .top, spacing: 12) {
            quotaHealthTile
            todaySpendTile
            thirtyDaySpendTile
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var quotaHealthTile: some View {
        let fraction = lowestReading?.window.fractionUsed ?? 0
        let tint = lowestReading == nil
            ? (colorScheme == .dark ? Color(red: 0.42, green: 0.67, blue: 0.98) : Color(red: 0.14, green: 0.44, blue: 0.86))
            : Tokens.healthColor(fractionUsed: fraction, colorScheme: colorScheme)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                Text(L("Tightest Quota", "Strammeste kvote"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint)
                Spacer()
                let count = model.snapshots.count
                Text(count == 1 ? L("1 account", "1 konto") : L("\(count) accounts", "\(count) kontoer"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Button(action: onOpenAccounts) {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10, weight: .semibold))
                        .modifier(InlineIconHover())
                }
                .buttonStyle(.plain)
                .help(L("Manage Accounts", "Administrer kontoer"))
            }
            .frame(height: 22)

            if let reading = lowestReading {
                HStack(alignment: .center, spacing: 10) {
                    Ring(fractionUsed: reading.window.fractionUsed ?? 0, lineWidth: 3.2)
                        .frame(width: 26, height: 26)
                    Text("\(Int(reading.percentRemaining.rounded()))%")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                }
                let source = [
                    model.providerName(reading.snapshot.providerID),
                    Localized.windowLabel(reading.window.label),
                    Format.reset(reading.window).map { $0 == Format.resetting ? L("now", "nå") : $0 }
                ].compactMap { $0 }.joined(separator: " · ")
                Text(source)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(source)
            } else {
                Text("—")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .foregroundStyle(.secondary)
                Text(L("Connect a plan to monitor limits", "Koble til et abonnement for å følge kvoter"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 112, maxHeight: .infinity, alignment: .topLeading)
        .card(tint: tint, horizontal: 14, vertical: 12)
    }

    private var todaySpendTile: some View {
        let total = model.spend.total(period: .today)
        let hasReading = model.spendEnabled && model.spend.hasReading
        let showTotal = model.spendEnabled && model.spend.showsDollarTotal(for: total)
        let warning = model.spendEnabled ? model.spend.warning(for: total) : nil
        let isIncomplete = showTotal && (warning?.indicatesIncompleteTotal == true)
        let amber = colorScheme == .dark
            ? Color(red: 0.96, green: 0.68, blue: 0.25)
            : Color(red: 0.82, green: 0.44, blue: 0.04)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                Text(L("Spend Today", "Forbruk i dag"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(amber)
                Spacer()
                Text(SpendCopy.thisMac)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Button(action: onOpenHistory) {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10, weight: .semibold))
                        .modifier(InlineIconHover())
                }
                .buttonStyle(.plain)
                .help(L("Open History", "Åpne historikk"))
            }
            .frame(height: 22)

            if model.spendEnabled {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(showTotal ? total.dollars.formatted(.currency(code: "USD")) : "—")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    if isIncomplete, let warning {
                        partialSpendBadge(warning: warning)
                    }
                }

                if hasReading {
                    todaySplitBar(hasWarning: warning != nil)
                }
                if let warning {
                    spendWarningCallout(warning)
                } else if !hasReading {
                    Text(SpendCopy.notBill)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("—")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .foregroundStyle(.secondary)
                Button(SpendCopy.enableShort) { showingSpendConsent = true }
                    .buttonStyle(TidegaugePillButtonStyle(active: true, compact: true))
                    .disabled(model.isDemo)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 112, maxHeight: .infinity, alignment: .topLeading)
        .card(tint: amber, horizontal: 14, vertical: 12)
    }

    @ViewBuilder private func todaySplitBar(hasWarning: Bool) -> some View {
        let shares = SpendProvider.allCases
            .map { ($0, model.spend.total(provider: $0, period: .today).dollars) }
            .filter { $0.1 > 0 }
        let sum = shares.reduce(0) { $0 + $1.1 }
        if !shares.isEmpty || !hasWarning {
            VStack(alignment: .leading, spacing: 6) {
                if sum > 0 {
                    GeometryReader { proxy in
                        let width = proxy.size.width - CGFloat(shares.count - 1) * 3
                        ZStack(alignment: .leading) {
                            Capsule().fill(.primary.opacity(0.08))
                            HStack(spacing: 3) {
                                ForEach(shares, id: \.0) { provider, dollars in
                                    Capsule().fill(SpendPanel.tileAccent(provider, colorScheme: colorScheme))
                                        .frame(width: max(width * dollars / sum, 4))
                                }
                            }
                        }
                    }
                    .frame(height: 5)
                }
                HStack(spacing: 10) {
                    ForEach(shares.prefix(2), id: \.0) { provider, dollars in
                        HStack(spacing: 4) {
                            Circle()
                                .fill(SpendPanel.tileAccent(provider, colorScheme: colorScheme))
                                .frame(width: 5.5, height: 5.5)
                            Text(HistoryPane.name(provider))
                                .foregroundStyle(.secondary)
                            Text(dollars.formatted(.currency(code: "USD")))
                                .fontWeight(.medium)
                                .monospacedDigit()
                        }
                        .font(.system(size: 11))
                        .lineLimit(1)
                    }
                    if shares.isEmpty {
                        Text(SpendCopy.notBill)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var thirtyDaySpendTile: some View {
        let total = model.spend.total(period: .thirtyDays)
        let hasReading = model.spendEnabled && model.spend.hasReading
        let showTotal = model.spendEnabled && model.spend.showsDollarTotal(for: total)
        let warning = model.spendEnabled ? model.spend.warning(for: total) : nil
        let isIncomplete = showTotal && (warning?.indicatesIncompleteTotal == true)
        let series = hasReading ? SpendPanel.dailySeries(from: model.spend.days, dayCount: 30) : nil
        let purple = colorScheme == .dark
            ? Color(red: 0.70, green: 0.56, blue: 0.98)
            : Color(red: 0.48, green: 0.28, blue: 0.84)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                Text(L("30-Day Spend", "Forbruk 30 dager"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(purple)
                Spacer()
                Text(L("API value", "API-verdi"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Button(action: onOpenHistory) {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10, weight: .semibold))
                        .modifier(InlineIconHover())
                }
                .buttonStyle(.plain)
                .help(L("Open History", "Åpne historikk"))
            }
            .frame(height: 22)

            if model.spendEnabled {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(showTotal ? total.dollars.formatted(.currency(code: "USD")) : "—")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    if isIncomplete, let warning {
                        partialSpendBadge(warning: warning)
                    }
                }

                if let series {
                    SpendSparkline(values: series, tint: purple)
                        .frame(height: 28)
                }
                if let warning {
                    spendWarningCallout(warning)
                } else if series == nil {
                    Text(SpendCopy.notBill)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("—")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .foregroundStyle(.secondary)
                Text(SpendCopy.notBill)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 112, maxHeight: .infinity, alignment: .topLeading)
        .card(tint: purple, horizontal: 14, vertical: 12)
    }

    private func partialSpendBadge(warning: SpendReadingWarning) -> some View {
        let message = SpendCopy.message(for: warning)
        return HStack(spacing: 3) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 8.5, weight: .semibold))
            Text(SpendCopy.partialBadge)
                .font(.system(size: 10, weight: .semibold))
        }
        .foregroundStyle(colorScheme == .dark
            ? Color(red: 0.98, green: 0.62, blue: 0.24)
            : Color(red: 0.78, green: 0.36, blue: 0.04))
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(
            Color.orange.opacity(colorScheme == .dark ? 0.16 : 0.12),
            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
        )
        .fixedSize()
        .help(message)
        .accessibilityLabel(message)
    }

    private func spendWarningCallout(_ warning: SpendReadingWarning) -> some View {
        let isAlert: Bool
        switch warning {
        case .pricingUnavailable, .partial, .unpricedEvents:
            isAlert = true
        case .catchingUp, .scanning, .noLogs:
            isAlert = false
        }
        return NoticeCallout(
            icon: isAlert ? "exclamationmark.triangle" : "info.circle",
            text: SpendCopy.message(for: warning),
            tint: isAlert ? .orange : .secondary
        )
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "gauge.with.dots.needle.33percent")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(.secondary)
            Text(L("No Accounts", "Ingen kontoer"))
                .font(.title3.weight(.semibold))
            Text(L("Connect a subscription or add an API key to see what you have left.",
                   "Koble til et abonnement eller legg til en API-nøkkel for å se hva du har igjen."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
            Button(L("Add Account…", "Legg til konto…"), action: onAddAccount)
                .buttonStyle(TidegaugePillButtonStyle(active: true))
                .disabled(model.isDemo)
                .padding(.top, 4)
        }
        .padding(.vertical, 28)
        .frame(maxWidth: .infinity)
        .card()
    }
}
#endif
