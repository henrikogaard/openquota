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
    @AppStorage("overviewQuota") private var quota = true
    @AppStorage("overviewToday") private var today = true
    @AppStorage("overviewThirty") private var thirty = true
    @AppStorage("overviewMonthly") private var monthly = true

    private func openCost(_ period: SpendHistoryRange) {
        model.requestedCost = period
        onOpenHistory()
    }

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
                if quota || today || thirty { heroTiles }
                if monthly && model.spendEnabled {
                    MonthlyUsageCard(model: model, history: model.usageHistory, partial: model.usageIncomplete)
                }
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
                              : model.refreshing || model.accountWarning != nil
                              ? Tokens.healthColor(fractionUsed: 0.6, colorScheme: colorScheme)
                              : Tokens.healthColor(fractionUsed: 0.1, colorScheme: colorScheme))
                        .frame(width: 6, height: 6)
                    if !model.isDemo, !model.refreshing, let warning = model.accountWarning {
                        Button(warning) {
                            model.requestedAccountID = AppModel.healthSelection
                            onOpenAccounts()
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 11.5))
                        .help(L("Open account health", "Vis kontostatus"))
                    } else {
                        Text(freshnessText)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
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
            if !model.usageDevices.isEmpty { UsageDevicePicker(model: model) }
            Menu {
                Toggle(L("Tightest Quota", "Strammeste kvote"), isOn: $quota)
                Toggle(L("Spend Today", "Forbruk i dag"), isOn: $today)
                Toggle(L("30-Day Spend", "Forbruk 30 dager"), isOn: $thirty)
                Toggle(L("This month", "Denne måneden"), isOn: $monthly)
            } label: {
                Label(L("Dashboard cards", "Kort i oversikten"), systemImage: "slider.horizontal.3")
            }.menuIndicator(.hidden).labelStyle(.iconOnly).fixedSize()
                .help(L("Dashboard cards", "Kort i oversikten"))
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
        let spend = model.overviewSpend
        return HStack(alignment: .top, spacing: 12) {
            if quota { quotaHealthTile }
            if today { todaySpendTile(spend) }
            if thirty { thirtyDaySpendTile(spend) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var quotaHealthTile: some View {
        let lowestReading = MenuBarReading.select(from: model.snapshots)
        let fraction = lowestReading?.window.fractionUsed ?? 0
        let tint = lowestReading == nil
            ? (colorScheme == .dark ? Color(red: 0.42, green: 0.67, blue: 0.98) : Color(red: 0.14, green: 0.44, blue: 0.86))
            : Tokens.healthColor(fractionUsed: fraction, colorScheme: colorScheme)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                Text(L("Tightest Quota", "Strammeste kvote")).fixedSize()
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint)
                Spacer()
                Button {
                    if let id = lowestReading?.snapshot.account.id,
                       model.subscriptionConnections.contains(where: { $0.accountID == id }) {
                        model.requestedAccountID = id
                    }
                    onOpenAccounts()
                } label: {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10, weight: .semibold))
                        .modifier(InlineIconHover())
                }
                .buttonStyle(.plain)
                .help(L("Manage Accounts", "Administrer kontoer"))
            }
            .frame(height: 22)

            if let reading = lowestReading {
                let snapshot = reading.snapshot
                let provider = model.providerName(snapshot.providerID)
                let label = snapshot.account.label?.trimmingCharacters(in: .whitespacesAndNewlines)
                let source = if let label, !label.isEmpty, label.caseInsensitiveCompare(provider) != .orderedSame {
                    "\(label) · \(provider)"
                } else {
                    provider
                }
                let window = Localized.windowLabel(reading.window.label)
                HStack(alignment: .center, spacing: 10) {
                    Ring(fractionUsed: reading.window.fractionUsed ?? 0, lineWidth: 3.2)
                        .frame(width: 26, height: 26)
                    Text("\(Int(reading.percentRemaining.rounded()))%")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(snapshot.isStale ? Color.secondary : Color.primary)
                    Text(window)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(window)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(source).help(source)
                    if snapshot.isStale {
                        TimelineView(.everyMinute) { _ in
                            let age = snapshot.fetchedAt.formatted(.relative(presentation: .numeric).locale(Localized.appLocale))
                            Label(L("Saved \(age)", "Lagret \(age)"), systemImage: "clock")
                                .foregroundStyle(.orange)
                        }
                    } else if let reset = Format.reset(reading.window) {
                        Text(reset == Format.resetting ? L("Resetting", "Nullstilles")
                             : L("Resets in \(reset)", "Nullstilles om \(reset)"))
                    }
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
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

    private func todaySpendTile(_ spend: SpendSummary) -> some View {
        let total = spend.total(period: .today, now: spend.scannedAt ?? Date())
        let hasReading = model.spendEnabled && spend.hasReading
        let showTotal = model.spendEnabled && spend.showsDollarTotal(for: total)
        let warning = model.spendEnabled ? spend.warning(for: total) : nil
        let isIncomplete = showTotal && (warning?.indicatesIncompleteTotal == true)
        let amber = colorScheme == .dark
            ? Color(red: 0.96, green: 0.68, blue: 0.25)
            : Color(red: 0.82, green: 0.44, blue: 0.04)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                Text(L("Spend Today", "Forbruk i dag")).fixedSize()
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(amber)
                Spacer()
                ViewThatFits(in: .horizontal) {
                    Text(model.usageDevices.isEmpty ? SpendCopy.thisMac : L("API value", "API-verdi"))
                        .fixedSize().font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Color.clear.frame(width: 0, height: 0)
                }
                Button { openCost(.today) } label: {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10, weight: .semibold))
                        .modifier(InlineIconHover())
                }
                .buttonStyle(.plain)
                .help(L("Open Usage", "Åpne Bruk"))
            }
            .frame(height: 22)

            if model.spendEnabled {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(showTotal ? total.dollars.formatted(.currency(code: "USD").locale(Localized.appLocale)) : "—")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                    if isIncomplete, let warning {
                        partialSpendBadge(warning: warning)
                    }
                }

                if hasReading {
                    todaySplitBar(spend, hasWarning: warning != nil)
                }
                if let warning {
                    spendWarningCallout(warning, total: total)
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
        .contentShape(Rectangle()).onTapGesture { if model.spendEnabled { openCost(.today) } }
    }

    @ViewBuilder private func todaySplitBar(_ spend: SpendSummary, hasWarning: Bool) -> some View {
        let totals = spend.providerTotals(period: .today, now: spend.scannedAt ?? Date())
        let providers = totals.keys.sorted { (totals[$0]?.dollars ?? 0) > (totals[$1]?.dollars ?? 0) }
        let shares = providers.map { ($0, totals[$0]?.dollars ?? 0) }.filter { $0.1 > 0 }
        if !shares.isEmpty { SpendSplitBar(shares: shares) }
        if providers.isEmpty && !hasWarning {
            Text(SpendCopy.notBill).font(.caption).foregroundStyle(.secondary)
        } else {
            VStack(spacing: 4) {
                ForEach(providers.prefix(3), id: \.self) { provider in
                    if let value = totals[provider] {
                        HStack(spacing: 5) {
                            Circle().fill(SpendPanel.tileAccent(provider, colorScheme: colorScheme)).frame(width: 6, height: 6)
                            Text(HistoryPane.name(provider)).foregroundStyle(.secondary)
                            Spacer(minLength: 2)
                            Text(value.pricedEvents == 0 && value.unpricedEvents > 0 ? "—" : value.dollars.formatted(.currency(code: "USD").locale(Localized.appLocale)))
                                .monospacedDigit().fontWeight(.medium)
                        }.lineLimit(1)
                    }
                }
                if providers.count > 3 {
                    Button(L("Show all \(providers.count) in Usage", "Vis alle \(providers.count) under Bruk"), action: { openCost(.today) })
                        .buttonStyle(.link)
                }
            }.font(.system(size: 11))
        }
    }

    private func thirtyDaySpendTile(_ spend: SpendSummary) -> some View {
        let total = spend.total(period: .thirtyDays, now: spend.scannedAt ?? Date())
        let hasReading = model.spendEnabled && spend.hasReading
        let showTotal = model.spendEnabled && spend.showsDollarTotal(for: total)
        let warning = model.spendEnabled ? spend.warning(for: total) : nil
        let isIncomplete = showTotal && (warning?.indicatesIncompleteTotal == true)
        let series = hasReading ? SpendPanel.dailySeries(from: spend.days, dayCount: 30) : nil
        let purple = colorScheme == .dark
            ? Color(red: 0.70, green: 0.56, blue: 0.98)
            : Color(red: 0.48, green: 0.28, blue: 0.84)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                Text(L("30-Day Spend", "Forbruk 30 dager")).fixedSize()
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(purple)
                Spacer()
                ViewThatFits(in: .horizontal) {
                    Text(L("API value", "API-verdi"))
                        .fixedSize().font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Color.clear.frame(width: 0, height: 0)
                }
                Button { openCost(.days30) } label: {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10, weight: .semibold))
                        .modifier(InlineIconHover())
                }
                .buttonStyle(.plain)
                .help(L("Open Usage", "Åpne Bruk"))
            }
            .frame(height: 22)

            if model.spendEnabled {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(showTotal ? total.dollars.formatted(.currency(code: "USD").locale(Localized.appLocale)) : "—")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                    if isIncomplete, let warning {
                        partialSpendBadge(warning: warning)
                    }
                }

                if let series {
                    SpendSparkline(values: series, tint: purple)
                        .frame(height: 28)
                }
                if let warning {
                    spendWarningCallout(warning, total: total)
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
        .contentShape(Rectangle()).onTapGesture { if model.spendEnabled { openCost(.days30) } }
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

    private func spendWarningCallout(_ warning: SpendReadingWarning, total: SpendTotal) -> some View {
        let isAlert: Bool
        switch warning {
        case .pricingUnavailable, .partial, .unpricedEvents:
            isAlert = true
        case .catchingUp, .scanning, .noLogs:
            isAlert = false
        }
        return NoticeCallout(
            icon: isAlert ? "exclamationmark.triangle" : "info.circle",
            text: warning == .partial && model.syncProblems > 0
                ? L("Sync incomplete. Check Sources & sync in Usage.", "Ufullstendig synkronisering. Sjekk Kilder og synkronisering i Bruk.")
                : SpendCopy.diagnostic(warning, summary: model.spend, total: total),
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

struct UsageDevicePicker: View {
    @Bindable var model: AppModel
    var body: some View {
        Picker("Mac", selection: $model.usageDevice) {
            Text(L("All Macs", "Alle Macer")).tag(UUID?.none)
            ForEach(model.usageDevices.keys.sorted { model.usageDeviceLabel($0) < model.usageDeviceLabel($1) }, id: \.self) { id in
                Text(model.usageDeviceLabel(id)).tag(Optional(id))
            }
        }.labelsHidden().frame(maxWidth: 180).lineLimit(1)
    }
}
#endif
