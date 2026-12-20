#if os(macOS)
import SwiftUI
import AppKit
import OpenQuotaCore

/// The popover: a title, Tidegauge-style spend controls and hero tile, then one
/// elevated flat card per provider with semantic health rings and a tactile footer bar.
struct PopoverView: View {
    var model: AppModel
    var maxHeightOverride: CGFloat? = nil
    @Environment(\.openSettings) private var openSettings
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(PopoverPreferences.compactModeKey) private var compactMode = false
    @State private var contentHeight: CGFloat = 240
    @State private var expandedAccountIDs: Set<String> = []

    /// Grouped by display name so one product (e.g. OpenCode Go from a local
    /// file and from pasted keys) reads as a single section.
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

    var body: some View {
        VStack(spacing: Tokens.moduleSpacing) {
            header
            if model.snapshots.isEmpty {
                SpendPanel(model: model, onOpenHistory: { showSettings(tab: .history) })
                emptyState
            } else {
                ScrollView {
                    VStack(spacing: Tokens.moduleSpacing) {
                        SpendPanel(model: model, onOpenHistory: { showSettings(tab: .history) })
                        SectionHeader(title: L("Plans", "Abonnementer"))
                        if compactMode {
                            CompactPlansCard(
                                model: model,
                                groups: groups,
                                expandedAccountIDs: $expandedAccountIDs
                            )
                        } else {
                            ForEach(groups, id: \.providerID) { group in
                                ProviderSection(
                                    model: model,
                                    providerID: group.providerID,
                                    name: model.providerName(group.providerID),
                                    dashboardURL: model.dashboardURL(group.providerID),
                                    snapshots: group.snapshots,
                                    isExperimental: group.snapshots.contains {
                                        model.isExperimentalProvider($0.providerID)
                                    })
                            }
                        }
                    }
                    .padding(.vertical, 1)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                }
                .scrollIndicators(.never)
                .scrollEdgeEffectStyle(.soft, for: .vertical)
                .scrollBounceBehavior(.basedOnSize)
                // A window-style MenuBarExtra can't size a scroll view itself;
                // follow the measured content up to most of the screen.
                .frame(height: min(contentHeight, maxContentHeight))
                .clipped()
            }
            if let status = model.statusMessage {
                NoticeCallout(icon: "info.circle", text: status, tint: .secondary)
            }
            footer
        }
        .padding(Tokens.inset)
        .frame(width: Tokens.popoverWidth)
    }

    /// Grow with the screen so scrolling is rare; never below the token.
    private var maxContentHeight: CGFloat {
        if let maxHeightOverride { return maxHeightOverride }
        let screen = NSScreen.main?.visibleFrame.height ?? Tokens.popoverMaxContentHeight
        return max(Tokens.popoverMaxContentHeight, screen - 140)
    }

    private func showSettings(tab: AppModel.SettingsTab? = nil, addingAccount: Bool = false) {
        model.requestedSettingsTab = tab
        model.requestsAddAccount = addingAccount
        openSettings()
        NSApp.activate()
    }

    private var lastUpdated: Date? {
        model.snapshots.compactMap(\.lastSuccessfulAt).max()
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 6) {
            Text("OpenQuota")
                .font(.system(size: 15, weight: .semibold))
            Spacer()
            if !model.snapshots.isEmpty {
                let count = model.snapshots.count
                Text(count == 1 ? L("1 account", "1 konto") : L("\(count) accounts", "\(count) kontoer"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        compactMode.toggle()
                        if !compactMode { expandedAccountIDs.removeAll() }
                    }
                } label: {
                    Image(systemName: compactMode ? "rectangle.expand.vertical" : "rectangle.compress.vertical")
                        .font(.system(size: 11, weight: .medium))
                        .modifier(InlineIconHover())
                }
                .buttonStyle(.plain)
                .help(compactMode
                      ? L("Switch to detailed cards", "Bytt til detaljerte kort")
                      : L("Switch to compact Tidegauge list", "Bytt til kompakt Tidegauge-liste"))
                .accessibilityLabel(compactMode
                                    ? L("Detailed view", "Detaljert visning")
                                    : L("Compact view", "Kompakt visning"))
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }

    private var freshnessText: String? {
        if model.isDemo { return L("Demo Data", "Demodata") }
        if model.refreshing { return L("Refreshing…", "Oppdaterer…") }
        if let warning = model.accountWarning { return warning }
        if let lastUpdated {
            return L("Updated", "Oppdatert") + " " + lastUpdated.formatted(.relative(presentation: .named).locale(Localized.appLocale))
        }
        return nil
    }

    private var footer: some View {
        VStack(spacing: 8) {
            if let freshnessText {
                HStack(spacing: 5) {
                    Circle()
                        .fill(model.isDemo
                              ? Color.secondary.opacity(0.6)
                              : model.refreshing || model.accountWarning != nil
                              ? Tokens.healthColor(fractionUsed: 0.6, colorScheme: colorScheme)
                              : Tokens.healthColor(fractionUsed: 0.1, colorScheme: colorScheme))
                        .frame(width: 5, height: 5)
                    if model.accountWarning != nil, !model.refreshing, !model.isDemo {
                        Button {
                            model.requestedAccountID = AppModel.healthSelection
                            showSettings(tab: .accounts)
                        } label: {
                            HStack(spacing: 4) {
                                Text(freshnessText)
                                Image(systemName: "chevron.right").font(.system(size: 9))
                            }
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 11))
                        .help(L("Account health", "Kontostatus"))
                    } else {
                        Text(freshnessText)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 4)
            }
            HStack(spacing: 7) {
                Button { showSettings(tab: .overview) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "square.grid.2x2")
                            .font(.system(size: 11.5, weight: .medium))
                        Text(L("Open OpenQuota", "Åpne OpenQuota"))
                            .lineLimit(1)
                    }
                }
                .buttonStyle(TidegaugePillButtonStyle())
                .help(L("Open OpenQuota window", "Åpne OpenQuota-vinduet"))

                Spacer(minLength: 4)

                Button { showSettings(tab: .accounts, addingAccount: true) } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(TidegaugeCircleButtonStyle())
                .disabled(model.isDemo)
                .help(L("Add Account…", "Legg til konto…"))
                .accessibilityLabel(L("Add Account", "Legg til konto"))

                Button { model.refreshNow() } label: {
                    Image(systemName: "arrow.clockwise")
                        .symbolEffect(.rotate, isActive: model.refreshing)
                }
                .buttonStyle(TidegaugeCircleButtonStyle())
                .keyboardShortcut("r")
                .disabled(model.refreshing || model.isDemo)
                .help(L("Refresh", "Oppdater"))
                .accessibilityLabel(L("Refresh", "Oppdater"))

                Button { showSettings(tab: .general) } label: {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(TidegaugeCircleButtonStyle())
                .keyboardShortcut(",")
                .help(L("Settings…", "Innstillinger…"))
                .accessibilityLabel(L("Settings", "Innstillinger"))
                .contextMenu {
                    Button(L("Check for Updates…", "Se etter oppdateringer…")) {
                        UpdateController.shared.checkForUpdates()
                    }
                    .disabled(!UpdateController.shared.canCheckForUpdates)
                }

                Button { NSApp.terminate(nil) } label: {
                    Image(systemName: "power")
                }
                .buttonStyle(TidegaugeCircleButtonStyle())
                .keyboardShortcut("q")
                .help(L("Quit OpenQuota", "Avslutt OpenQuota"))
                .accessibilityLabel(L("Quit OpenQuota", "Avslutt OpenQuota"))
            }
        }
        .padding(.top, 2)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "gauge.with.dots.needle.33percent")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.secondary)
            Text(L("No Accounts", "Ingen kontoer"))
                .font(.headline)
            Text(L("Connect a subscription or add an API key to see what you have left.",
                   "Koble til et abonnement eller legg til en API-nøkkel for å se hva du har igjen."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 250)
            Button(L("Add Account…", "Legg til konto…")) { showSettings(tab: .accounts, addingAccount: true) }
                .buttonStyle(TidegaugePillButtonStyle(active: true))
                .padding(.top, 4)
        }
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity)
        .card()
    }
}

/// One provider: header (glyph, name, plan, usage page), then each account's
/// windows, balance, freshness and errors — nothing hidden behind a click.
struct ProviderSection: View {
    var model: AppModel
    var providerID: String
    var name: String
    var dashboardURL: URL?
    var snapshots: [UsageSnapshot]
    var isExperimental = false

    private var single: UsageSnapshot? { snapshots.count == 1 ? snapshots[0] : nil }

    /// For a single account, show its label and plan beside the provider name.
    private var subtitle: String? {
        guard let single else { return nil }
        let label = single.account.label.flatMap { $0 == name ? nil : $0 }
        let parts = [single.account.plan.map(Format.planName), label, single.account.email].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                ProviderGlyph(providerID: providerID, name: name, size: 20)
                Text(name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
                if isExperimental { ExperimentalBadge() }
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(subtitle)
                }
                Spacer(minLength: 4)
                if providerID == "antigravity", !model.isDemo,
                   model.subscriptionConnections.contains(where: { $0.kind == .antigravityStatusLine && $0.cliUsageCheck != true }) {
                    Button {
                        model.openAntigravityTerminal()
                    } label: {
                        Image(systemName: "terminal")
                            .font(.system(size: 10.5, weight: .semibold))
                            .modifier(InlineIconHover())
                    }
                    .buttonStyle(.plain)
                    .help(L("Open agy in Terminal to refresh quota", "Åpne agy i Terminal for å oppdatere kvote"))
                    .accessibilityLabel(L("Open agy in Terminal", "Åpne agy i Terminal"))
                }
                if let dashboardURL {
                    Link(destination: dashboardURL) {
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 10.5, weight: .semibold))
                            .modifier(InlineIconHover())
                    }
                    .help(L("Open Usage Page", "Åpne bruksside"))
                    .accessibilityLabel(L("Open \(name) Usage Page", "Åpne bruksside for \(name)"))
                }
            }
            if let single {
                accountUsage(single)
            } else {
                MultiAccountRows(snapshots: snapshots, details: { accountUsage($0, showsMeterWindows: false) })
            }
        }
        .card(horizontal: 13, vertical: 11)
    }

    private func accountUsage(_ snapshot: UsageSnapshot, showsMeterWindows: Bool = true) -> AccountUsage {
        let antigravityConnection = snapshot.providerID == "antigravity"
            ? model.subscriptionConnections.first { $0.accountID == snapshot.account.id }
            : nil
        return AccountUsage(
            model: model,
            snapshot: snapshot,
            showsMeterWindows: showsMeterWindows,
            sameAccountLabels: snapshot.sameAccount(in: snapshots).map {
                $0.account.label ?? L("Default", "Standard")
            },
            credentialSourceName: snapshot.credentialSource.map {
                model.credentialSourceName($0)
            },
            onOpenAntigravityTerminal: snapshot.providerID == "antigravity"
                && !model.isDemo
                && antigravityConnection?.cliUsageCheck != true
                ? { model.openAntigravityTerminal(for: antigravityConnection) }
                : nil)
    }
}

/// Several accounts under one provider: one aligned line per meter window with
/// the account name leading its first line, plan and email in help text.
/// Balances, notes and errors follow beneath, indented under the name.
struct MultiAccountRows: View {
    var snapshots: [UsageSnapshot]
    var details: (UsageSnapshot) -> AccountUsage
    @State private var nameWidth: CGFloat?

    static func name(_ account: AccountIdentity) -> String {
        account.label ?? account.email ?? L("Default", "Standard")
    }

    static func detail(_ account: AccountIdentity) -> String {
        let name = name(account)
        let email = account.email.flatMap { $0 == name ? nil : $0 }
        return [name, account.plan.map(Format.planName), email].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(snapshots.enumerated()), id: \.element.account.id) { index, snapshot in
                if index > 0 {
                    CardDivider()
                        .padding(.vertical, 1)
                }
                accountRows(snapshot)
            }
        }
        // Size the name column to the widest name so window labels line up.
        .background(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(snapshots.enumerated()), id: \.offset) { _, snapshot in
                    Text(Self.name(snapshot.account)).font(AccountColumn.font)
                }
            }
            .fixedSize()
            .hidden()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { nameWidth = $0.rounded(.up) }
        }
    }

    @ViewBuilder private func accountRows(_ snapshot: UsageSnapshot) -> some View {
        let meters = snapshot.windows.filter { AccountUsage.isMeterRow($0, providerID: snapshot.providerID) }
        let usage = details(snapshot)
        let dimmed = snapshot.isStale
        VStack(alignment: .leading, spacing: 6) {
            if meters.isEmpty {
                HStack(spacing: 9) {
                    if snapshot.errorMessage != nil {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                            .frame(width: 15, height: 15)
                    } else {
                        Circle()
                            .stroke(.primary.opacity(0.12), lineWidth: 2.5)
                            .frame(width: 15, height: 15)
                    }
                    AccountNameCell(column: column(snapshot, first: true))
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 1)
                .help(Self.detail(snapshot.account))
                .opacity(dimmed ? 0.72 : 1)
            } else {
                ForEach(Array(meters.enumerated()), id: \.element.id) { index, window in
                    CompactQuotaRow(window: window, account: column(snapshot, first: index == 0),
                                    isStale: snapshot.isStale)
                        .opacity(dimmed ? 0.72 : 1)
                }
            }
            if usage.hasVisibleContent {
                usage.padding(.leading, 24)
            }
        }
    }

    private func column(_ snapshot: UsageSnapshot, first: Bool) -> AccountColumn {
        AccountColumn(name: Self.name(snapshot.account), showsName: first,
                      width: nameWidth, detail: Self.detail(snapshot.account))
    }
}

/// Two connections signed in to one account show the same quota twice.
struct SameAccountWarning: View {
    var labels: [String]
    var compact = false

    var body: some View {
        let names = labels.joined(separator: ", ")
        let full = L("Same account as \(names). These numbers are shared, not extra.",
                     "Samme konto som \(names). Tallene deles, de kommer ikke i tillegg.")
        Label(compact ? L("Shared with \(names)", "Delt med \(names)") : full,
              systemImage: "person.2.fill")
            .font(.system(size: compact ? 10 : 11))
            .foregroundStyle(.orange)
            .lineLimit(compact ? 1 : nil)
            .fixedSize(horizontal: false, vertical: !compact)
            .help(full)
    }
}

/// Every window of one account, plus balance, freshness and errors.
/// With `showsMeterWindows` off, only what a multi-account row can't show.
struct AccountUsage: View {
    @Environment(\.openSettings) private var openSettings
    var model: AppModel
    var snapshot: UsageSnapshot
    var showsMeterWindows = true
    var sameAccountLabels: [String] = []
    var credentialSourceName: String?
    var onOpenAntigravityTerminal: (() -> Void)?

    /// Windows a one-line ring row can show; OpenRouter key usage has its own view.
    static func isMeterRow(_ window: UsageWindow, providerID: String) -> Bool {
        !(providerID == "openrouter" && window.kind == .credits) && CompactQuotaRow.fits(window)
    }

    private var visibleWindows: [UsageWindow] {
        showsMeterWindows
            ? snapshot.windows
            : snapshot.windows.filter { !Self.isMeterRow($0, providerID: snapshot.providerID) }
    }

    /// False when the body would render nothing, so a caller can skip its spacing.
    var hasVisibleContent: Bool {
        !visibleWindows.isEmpty || !sameAccountLabels.isEmpty
            || (snapshot.providerID == "openrouter" && snapshot.creditsRemaining != nil)
            || snapshot.openRouter?.balanceIssue != nil || snapshot.openRouter?.keyIssue != nil
            || balance != nil || snapshot.windows.isEmpty || snapshot.errorMessage != nil
            || (snapshot.isStale && snapshot.lastSuccessfulAt != nil)
    }

    private var balance: String? {
        // Key usage and workspace budgets are separate from prepaid wallet funds.
        guard let credits = snapshot.creditsRemaining,
              (snapshot.providerID == "openrouter" || snapshot.providerID == "opencode-console"
               || !snapshot.windows.contains(where: { $0.kind == .credits })) else { return nil }
        if snapshot.providerID == "opencode-console" {
            return credits.formatted(.currency(code: "USD").precision(.fractionLength(2)))
        }
        return Format.amount(credits, unit: snapshot.creditsUnit)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(visibleWindows) { window in
                if snapshot.providerID == "openrouter", window.kind == .credits {
                    OpenRouterKeyUsage(window: window, totalSpend: snapshot.openRouter?.totalSpend)
                } else if CompactQuotaRow.fits(window) {
                    CompactQuotaRow(window: window, isStale: snapshot.isStale)
                        .opacity(snapshot.isStale && snapshot.errorMessage != nil ? 0.72 : 1)
                } else {
                    QuotaRow(window: window)
                }
            }
            if !sameAccountLabels.isEmpty {
                SameAccountWarning(labels: sameAccountLabels, compact: true)
            }
            if snapshot.providerID == "openrouter" {
                if !visibleWindows.isEmpty { CardDivider().padding(.vertical, 1) }
                OpenRouterAccountReadings(snapshot: snapshot)
            } else if let balance {
                if !visibleWindows.isEmpty { CardDivider().padding(.vertical, 1) }
                MetricLine(
                    label: L("Balance", "Saldo"),
                    value: balance, detail: nil)
            }
            if snapshot.windows.isEmpty && balance == nil && snapshot.errorMessage == nil {
                VStack(alignment: .leading, spacing: 5) {
                    Text(snapshot.providerID == "claude"
                         ? L("Usage appears after your next Claude Code reply.",
                             "Bruken vises etter neste svar i Claude Code.")
                         : snapshot.providerID == "antigravity"
                         ? L("Updates automatically when you open Antigravity CLI (agy) in Terminal.",
                             "Oppdateres automatisk når du åpner Antigravity CLI (agy) i Terminal.")
                         : ProviderError.awaitingReading.userMessage)
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                    if let onOpenAntigravityTerminal {
                        Button {
                            onOpenAntigravityTerminal()
                        } label: {
                            Label(L("Open agy in Terminal", "Åpne agy i Terminal"), systemImage: "terminal")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .buttonStyle(.link)
                    }
                }
            }
            if let error = snapshot.errorMessage {
                NoticeCallout(
                    icon: "exclamationmark.triangle.fill",
                    text: providerError(error, providerID: snapshot.providerID),
                    tint: .orange,
                    selectable: true
                )
            }
            // Fresh readings say nothing extra; the footer has the time.
            if snapshot.isStale || snapshot.errorMessage != nil, let lastSuccessfulAt = snapshot.lastSuccessfulAt {
                HStack(spacing: 5) {
                    Image(systemName: "clock")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                    Text(
                        (snapshot.isStale
                            ? L("Saved reading · last successful", "Lagret måling · sist vellykket")
                            : L("Last successful", "Sist vellykket"))
                            + " " + lastSuccessfulAt.formatted(
                                .relative(presentation: .named).locale(Localized.appLocale)))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    if snapshot.isStale, !snapshot.windows.isEmpty, let onOpenAntigravityTerminal {
                        Spacer(minLength: 4)
                        Button(L("Check in Terminal", "Sjekk i Terminal")) {
                            onOpenAntigravityTerminal()
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 10, weight: .medium))
                    }
                }
            }
            if snapshot.errorMessage != nil, let attemptedAt = snapshot.lastAttemptedAt {
                Text(L("Last attempt", "Siste forsøk") + " " + attemptedAt.formatted(
                    .relative(presentation: .named).locale(Localized.appLocale)))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            if snapshot.errorMessage != nil, !model.isDemo,
               let connection = model.subscriptionConnections.first(where: { $0.accountID == snapshot.account.id }) {
                HStack(spacing: 12) {
                    SubscriptionRetryButton(model: model, connection: connection)
                    Button {
                        model.requestedAccountID = connection.accountID
                        model.requestedSettingsTab = .accounts
                        openSettings()
                        NSApp.activate()
                    } label: {
                        Label(L("Account details", "Kontodetaljer"), systemImage: "arrow.up.right")
                    }
                }
                .buttonStyle(.link)
                .font(.system(size: 11, weight: .medium))
            } else if snapshot.errorMessage != nil, let credentialSourceName {
                Text(credentialSourceName)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
        .opacity(snapshot.isStale && snapshot.errorMessage == nil ? 0.72 : 1)
    }
}

/// Tidegauge-style single unified Plans card: one crisp row per account with semantic
/// health ring, pace/reset status, and percentage. Click any row to expand full details inline.
struct CompactPlansCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(PopoverPreferences.showPacingKey) private var showPacing = true
    var model: AppModel
    var groups: [(providerID: String, snapshots: [UsageSnapshot])]
    @Binding var expandedAccountIDs: Set<String>

    private struct RowItem: Identifiable {
        var snapshot: UsageSnapshot
        var providerName: String
        var dashboardURL: URL?
        var siblingSnapshots: [UsageSnapshot]
        var isMultiAccount: Bool
        var id: String { snapshot.account.id }
    }

    private var rows: [RowItem] {
        groups.flatMap { group in
            let name = model.providerName(group.providerID)
            let url = model.dashboardURL(group.providerID)
            let multi = group.snapshots.count > 1
            return group.snapshots.map {
                RowItem(
                    snapshot: $0,
                    providerName: name,
                    dashboardURL: url,
                    siblingSnapshots: group.snapshots,
                    isMultiAccount: multi
                )
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                if index > 0 {
                    CardDivider()
                        .padding(.vertical, 3)
                }
                CompactPlanRow(
                    model: model,
                    snapshot: row.snapshot,
                    providerName: row.providerName,
                    dashboardURL: row.dashboardURL,
                    siblingSnapshots: row.siblingSnapshots,
                    isMultiAccount: row.isMultiAccount,
                    showPacing: showPacing,
                    isExpanded: expandedAccountIDs.contains(row.id),
                    onToggle: {
                        withAnimation(.snappy(duration: 0.22)) {
                            if expandedAccountIDs.contains(row.id) {
                                expandedAccountIDs.remove(row.id)
                            } else {
                                expandedAccountIDs.insert(row.id)
                            }
                        }
                    }
                )
            }
        }
        .card(horizontal: 13, vertical: 9)
    }
}

private struct CompactPlanRow: View {
    @Environment(\.colorScheme) private var colorScheme
    var model: AppModel
    var snapshot: UsageSnapshot
    var providerName: String
    var dashboardURL: URL?
    var siblingSnapshots: [UsageSnapshot]
    var isMultiAccount: Bool
    var showPacing: Bool
    var isExpanded: Bool
    var onToggle: () -> Void
    @State private var hovered = false

    private var primaryReading: MenuBarReading? {
        MenuBarReading.select(from: [snapshot])
    }

    private var primaryPace: QuotaPace? {
        guard showPacing, !snapshot.isStale, let window = primaryReading?.window else { return nil }
        return QuotaPace.evaluate(window: window)
    }

    private var shortName: String {
        let base: String = switch snapshot.providerID {
        case "claude": "Claude"
        case "codex": "Codex"
        case "opencode", "opencode-go": "OpenCode Go"
        case "opencode-console": "OpenCode"
        default: providerName
        }
        if isMultiAccount,
           let label = snapshot.account.label?.trimmingCharacters(in: .whitespacesAndNewlines),
           !label.isEmpty,
           label.caseInsensitiveCompare(base) != .orderedSame,
           label.caseInsensitiveCompare(providerName) != .orderedSame {
            return "\(base) · \(label)"
        }
        return base
    }

    private var balanceText: String? {
        guard let credits = snapshot.creditsRemaining else { return nil }
        if snapshot.providerID == "opencode-console" || snapshot.providerID == "openrouter" {
            return credits.formatted(.currency(code: "USD").precision(.fractionLength(2)))
        }
        return Format.amount(credits, unit: snapshot.creditsUnit)
    }

    private var statusText: (text: String, tint: Color?)? {
        if snapshot.errorMessage != nil {
            return (L("Check failed", "Sjekk mislyktes"), .orange)
        }
        guard let reading = primaryReading else {
            if balanceText != nil {
                return (L("Balance", "Saldo"), nil)
            }
            return (L("Awaiting", "Venter"), nil)
        }
        switch primaryPace {
        case .runsOutBeforeReset(let eta):
            let short = Format.countdown(seconds: eta)
            let health = Tokens.healthColor(fractionUsed: reading.window.fractionUsed ?? 0, pace: primaryPace, colorScheme: colorScheme)
            return (L("empty in \(short)", "tom om \(short)"), health)
        case .onTrack:
            return (L("on track", "i rute"), nil)
        case .depleted:
            let health = Tokens.healthColor(fractionUsed: 1, pace: .depleted, colorScheme: colorScheme)
            return (L("depleted", "oppbrukt"), health)
        case nil:
            if let reset = Format.reset(reading.window) {
                let text = reset == Format.resetting ? L("now", "nå") : (Format.resetDay(reading.window).map { "\(reset) · \($0)" } ?? reset)
                let fraction = reading.window.fractionUsed ?? 0
                let tint = fraction >= Tokens.warnThreshold ? Tokens.healthColor(fractionUsed: fraction, colorScheme: colorScheme) : nil
                return (text, tint)
            }
            return (Localized.windowLabel(reading.window.label), nil)
        }
    }

    var body: some View {
        let isDark = colorScheme == .dark
        VStack(alignment: .leading, spacing: 8) {
            Button(action: onToggle) {
                HStack(spacing: 9) {
                    leadingIndicator
                    Text(shortName)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 8)
                    if let status = statusText {
                        Text(status.text)
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(status.tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
                            .lineLimit(1)
                            .fixedSize()
                    }
                    trailingValue
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill((isDark ? Color.white : Color.black).opacity(hovered || isExpanded ? 0.06 : 0))
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .opacity(snapshot.isStale && snapshot.errorMessage == nil ? 0.72 : 1)
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.12), value: hovered)

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    let antigravityConnection = snapshot.providerID == "antigravity"
                        ? model.subscriptionConnections.first { $0.accountID == snapshot.account.id }
                        : nil
                    AccountUsage(
                        model: model,
                        snapshot: snapshot,
                        sameAccountLabels: snapshot.sameAccount(in: siblingSnapshots).map {
                            $0.account.label ?? L("Default", "Standard")
                        },
                        credentialSourceName: snapshot.credentialSource.map {
                            model.credentialSourceName($0)
                        },
                        onOpenAntigravityTerminal: snapshot.providerID == "antigravity"
                            && !model.isDemo
                            && antigravityConnection?.cliUsageCheck != true
                            ? { model.openAntigravityTerminal(for: antigravityConnection) }
                            : nil
                    )
                    if let dashboardURL {
                        HStack {
                            Spacer()
                            Link(destination: dashboardURL) {
                                HStack(spacing: 4) {
                                    Text(L("Open Usage Page", "Åpne bruksside"))
                                    Image(systemName: "arrow.up.right")
                                        .font(.system(size: 9.5, weight: .semibold))
                                }
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill((isDark ? Color.white : Color.black).opacity(isDark ? 0.04 : 0.03))
                )
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    @ViewBuilder private var leadingIndicator: some View {
        if snapshot.errorMessage != nil {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(.orange)
                .frame(width: 15, height: 15)
        } else if let reading = primaryReading {
            Ring(fractionUsed: reading.window.fractionUsed ?? 0, pace: primaryPace, lineWidth: 2.5)
                .frame(width: 15, height: 15)
        } else {
            ProviderGlyph(providerID: snapshot.providerID, name: providerName, size: 16)
        }
    }

    @ViewBuilder private var trailingValue: some View {
        if let reading = primaryReading {
            let fraction = reading.window.fractionUsed ?? 0
            let health = Tokens.healthColor(fractionUsed: fraction, pace: primaryPace, colorScheme: colorScheme)
            Text("\(Int(reading.percentRemaining.rounded()))%")
                .font(.system(size: 12.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(health)
                .frame(width: Tokens.quotaValueWidth, alignment: .trailing)
        } else if let balanceText {
            Text(balanceText)
                .font(.system(size: 11.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(1)
        } else {
            Text("—")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.tertiary)
                .frame(width: Tokens.quotaValueWidth, alignment: .trailing)
        }
    }
}
#endif
