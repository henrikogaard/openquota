#if os(macOS)
import SwiftUI
import AppKit
import OpenQuotaCore

/// Main OpenQuota window: Tidegauge-aligned Overview dashboard plus Accounts,
/// Usage, Activity and General toolbar tabs.
struct SettingsView: View {
    typealias Tab = AppModel.SettingsTab

    var model: AppModel
    @State private var tab = Tab.overview
    @State private var adding = false
    /// Read here so tab titles follow a language change at once; each pane
    /// is re-made (`.id`) for the same reason.
    @AppStorage(Localized.languageKey) private var language = ""

    var body: some View {
        TabView(selection: $tab) {
            SwiftUI.Tab(L("Overview", "Oversikt"), systemImage: "square.grid.2x2", value: Tab.overview) {
                OverviewPane(
                    model: model,
                    onAddAccount: {
                        tab = .accounts
                        if !model.isDemo { adding = true }
                    },
                    onOpenAccounts: { tab = .accounts },
                    onOpenHistory: { tab = .history }
                )
                .settingsPane()
                .id(language)
            }
            SwiftUI.Tab(L("Accounts", "Kontoer"), systemImage: "person.crop.circle", value: Tab.accounts) {
                AccountsPane(model: model, adding: $adding)
                    .settingsPane()
                    .id(language)
            }
            SwiftUI.Tab(L("Usage", "Bruk"), systemImage: "chart.bar.xaxis", value: Tab.history) {
                HistoryPane(model: model)
                    .settingsPane()
                    .id(language)
            }
            SwiftUI.Tab(L("Activity", "Aktivitet"), systemImage: "calendar", value: Tab.activity) {
                ActivityPane(model: model)
                    .settingsPane()
                    .id(language)
            }
            SwiftUI.Tab(L("General", "Generelt"), systemImage: "gearshape", value: Tab.general) {
                GeneralPane(model: model)
                    .settingsPane()
            }
        }
        .background(SettingsWindowSizing())
        .background(SettingsDockPresence())
        .onAppear(perform: consumeNavigationRequests)
        .onChange(of: model.requestsAddAccount) { _, _ in consumeNavigationRequests() }
        .onChange(of: model.requestedSettingsTab) { _, _ in consumeNavigationRequests() }
    }

    private func consumeNavigationRequests() {
        if let requested = model.requestedSettingsTab {
            model.requestedSettingsTab = nil
            tab = requested
        }
        if model.requestsAddAccount {
            model.requestsAddAccount = false
            tab = .accounts
            if !model.isDemo { adding = true }
        }
    }
}

/// Makes the Settings window resizable and remembers the size the user picks.
/// SwiftUI's Settings scene gives a fixed-size window and only restores its
/// position, so this is done on the NSWindow.
struct SettingsWindowSizing: NSViewRepresentable {
    static let sizeKey = "settingsWindowSize"
    /// Window size (with title bar) until the user picks one.
    static let defaultSize = NSSize(width: 900, height: 760)
    /// Smallest content size; every pane uses it as its minimum.
    static let minContentSize = NSSize(width: 680, height: 520)

    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ view: NSView, context: Context) {}

    final class Probe: NSView {
        private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard let window else { return }
            // After SwiftUI's own first layout, which clears the resizable flag
            // and would undo an earlier resize.
            DispatchQueue.main.async { [weak window] in
                guard let window else { return }
                window.styleMask.insert(.resizable)
                // A saved size that is unreadable or below the minimum is ignored.
                let minimum = window.frameRect(
                    forContentRect: NSRect(origin: .zero, size: SettingsWindowSizing.minContentSize)).size
                var size = SettingsWindowSizing.defaultSize
                if let saved = UserDefaults.standard.string(forKey: SettingsWindowSizing.sizeKey).map(NSSizeFromString),
                   saved.width.isFinite, saved.height.isFinite,
                   saved.width >= minimum.width, saved.height >= minimum.height {
                    size = saved
                }
                // Never larger than the screen it is on (e.g. saved on a bigger display).
                if let visible = window.screen?.visibleFrame.size {
                    size.width = min(size.width, visible.width)
                    size.height = min(size.height, visible.height)
                }
                // Keep the top-left corner where it is, then keep it on screen.
                var frame = window.frame
                frame.origin.y += frame.height - size.height
                frame.size = size
                frame = window.constrainFrameRect(frame, to: window.screen)
                window.setFrame(frame, display: true)
            }
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didEndLiveResizeNotification, object: window, queue: .main
            ) { note in
                guard let window = note.object as? NSWindow else { return }
                MainActor.assumeIsolated {
                    UserDefaults.standard.set(NSStringFromSize(window.frame.size), forKey: SettingsWindowSizing.sizeKey)
                }
            }
        }
    }
}

extension View {
    /// Every tab shares one flexible size, so switching tabs never resizes
    /// the window; `SettingsWindowSizing` sets and remembers the window size.
    func settingsPane() -> some View {
        frame(minWidth: SettingsWindowSizing.minContentSize.width, maxWidth: .infinity,
              minHeight: SettingsWindowSizing.minContentSize.height, maxHeight: .infinity)
    }
}

struct AccountsPane: View {
    @Environment(\.colorScheme) private var colorScheme
    var model: AppModel
    @Binding var adding: Bool
    @State private var saved: [AccountDescriptor] = []
    @State private var detected: [(id: String, accountIDs: [String])] = []
    @State private var selection: String?
    @State private var focusedAccountID: String?
    @State private var errorText: String?
    @State private var removalTarget: AccountItem?
    /// Row whose label field should take focus (context menu → Rename).
    @State private var renameRequest: String?

    private static var sections: [String] { AccountItem.sectionTitles }

    private var items: [AccountItem] {
        var out: [AccountItem] = []
        out += model.subscriptionConnections.map {
            AccountItem(id: "sub:\($0.id)", providerID: $0.kind.providerID,
                        title: $0.label, kind: .subscription($0))
        }
        out += saved.map {
            AccountItem(id: "key:\($0.id)", providerID: $0.account.providerID,
                        title: $0.account.label ?? model.providerName($0.account.providerID), kind: .saved($0))
        }
        out += model.profiles.map {
            AccountItem(id: "profile:\($0.id)", providerID: $0.providerID, title: $0.label, kind: .profile($0))
        }
        out += detected.filter { !$0.accountIDs.isEmpty }.map {
            AccountItem(id: "local:\($0.id)", providerID: $0.id, title: L("Signed-in CLI", "Pålogget CLI"),
                        kind: .detected(accountIDs: $0.accountIDs))
        }
        out += model.hiddenProviderIDs.sorted().map {
            AccountItem(id: "hidden:\($0)", providerID: $0, title: L("Hidden", "Skjult"), kind: .hidden)
        }
        return AccountOrder.apply(model.accountOrder, to: out) { $0.orderKey.map { [$0] } ?? [] }
    }

    private func rows(in section: String) -> [AccountItem] {
        items.filter { $0.section == section }
    }

    /// Saves every orderable row in display order with one section's move
    /// applied, so the popover and Overview follow the whole list.
    private func move(in section: String, fromOffsets offsets: IndexSet, toOffset destination: Int) {
        let shown = Self.sections.flatMap { current -> [String] in
            let keys = rows(in: current).compactMap(\.orderKey)
            return current == section
                ? AccountOrder.moving(keys, fromOffsets: offsets, toOffset: destination)
                : keys
        }
        withAnimation(.snappy(duration: 0.2)) {
            model.setAccountOrder(AccountOrder.merged(shown: shown, previous: model.accountOrder))
        }
    }

    @ViewBuilder private func rowMenu(_ item: AccountItem, in rows: [AccountItem]) -> some View {
        if item.isRenamable {
            Button(L("Rename", "Gi nytt navn")) {
                selection = item.id
                renameRequest = item.id
            }
            .disabled(model.isDemo)
        }
        if item.orderKey != nil, let index = rows.firstIndex(where: { $0.id == item.id }) {
            if item.isRenamable { Divider() }
            Button(L("Move Up", "Flytt opp")) {
                move(in: item.section, fromOffsets: [index], toOffset: index - 1)
            }
            .disabled(model.isDemo || index == 0)
            Button(L("Move Down", "Flytt ned")) {
                move(in: item.section, fromOffsets: [index], toOffset: index + 2)
            }
            .disabled(model.isDemo || index == rows.count - 1)
        }
    }

    private var selected: AccountItem? { items.first { $0.id == selection } }

    var body: some View {
        let sidebarShape = RoundedRectangle(cornerRadius: Tokens.moduleRadius, style: .continuous)
        let isDark = colorScheme == .dark
        HStack(alignment: .top, spacing: 16) {
            VStack(spacing: 0) {
                List(selection: $selection) {
                    if !model.snapshots.isEmpty {
                        Label(L("Account health", "Kontostatus"), systemImage: "heart.text.square")
                            .font(.system(size: 13, weight: .medium))
                            .badge(model.snapshots.filter { $0.healthIssue != nil }.count)
                            .tag(AppModel.healthSelection)
                            .padding(.vertical, 4)
                    }
                    ForEach(Self.sections, id: \.self) { section in
                        let rows = rows(in: section)
                        if !rows.isEmpty {
                            Section(section) {
                                ForEach(rows) { item in
                                    AccountListRow(
                                        providerID: item.providerID,
                                        name: model.providerName(item.providerID),
                                        title: item.title,
                                        snapshot: item.snapshot(in: model, preferredID: focusedAccountID),
                                        isExperimental: model.isExperimentalProvider(item.providerID))
                                        .tag(item.id)
                                        .contextMenu { rowMenu(item, in: rows) }
                                        .moveDisabled(item.orderKey == nil || model.isDemo)
                                }
                                // Drag within a section; the popover follows this order.
                                .onMove(perform: rows.contains { $0.orderKey == nil } ? nil : { offsets, destination in
                                    move(in: section, fromOffsets: offsets, toOffset: destination)
                                })
                            }
                        }
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                CardDivider()
                HStack(spacing: 6) {
                    Button { adding = true } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .buttonStyle(TidegaugeCircleButtonStyle(size: 26))
                    .disabled(model.isDemo)
                    .help(L("Add Account", "Legg til konto"))
                    Button { removalTarget = selected } label: {
                        Image(systemName: "minus")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .buttonStyle(TidegaugeCircleButtonStyle(size: 26))
                    .disabled(model.isDemo || selected?.isRemovable != true)
                    .help(selected?.hidesInsteadOfRemoving == true
                          ? L("Hide Provider", "Skjul leverandør") : L("Remove Account", "Fjern konto"))
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .background(isDark ? Color.white.opacity(0.05) : Color.black.opacity(0.032), in: sidebarShape)
            .overlay {
                sidebarShape.strokeBorder(
                    LinearGradient(
                        colors: isDark
                            ? [Color.white.opacity(0.13), Color.white.opacity(0.055)]
                            : [Color.black.opacity(0.09), Color.black.opacity(0.045)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
            }
            .frame(width: 248)

            Group {
                if selection == AppModel.healthSelection {
                    AccountHealthView(model: model, items: items) { itemID, accountID in
                        focusedAccountID = accountID
                        selection = itemID
                    }
                } else if let selected {
                    AccountDetail(model: model, item: selected, renameRequest: $renameRequest,
                                  onChange: reloadSoon, focusedAccountID: focusedAccountID)
                        .id(selected.id)
                } else {
                    ContentUnavailableView {
                        Label(model.isDemo ? L("Demo Data", "Demodata") : L("No Accounts", "Ingen kontoer"), systemImage: "person.crop.circle")
                    } description: {
                        Text(model.isDemo ? L("Accounts can't be edited while demo data is shown.", "Kontoer kan ikke endres mens demodata vises.")
                             : L("Add a subscription or API key to track what you have left.", "Legg til et abonnement eller en API-nøkkel for å følge med på hva du har igjen."))
                    } actions: {
                        if !model.isDemo {
                            Button(L("Add Account…", "Legg til konto…")) { adding = true }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(20)
        .overlay(alignment: .bottomTrailing) {
            if let errorText {
                Text(errorText).font(.caption).foregroundStyle(.red).padding(8)
            }
        }
        .onChange(of: model.requestedAccountID, initial: true) { _, id in
            guard let id else { return }
            if id == AppModel.healthSelection {
                selection = id
            } else if let item = items.first(where: { $0.orderKey == id }) {
                selection = item.id
            }
            model.requestedAccountID = nil
        }
        .task(id: Set(model.snapshots.map(\.account.id))) { await reload() }
        .sheet(isPresented: $adding, onDismiss: reloadSoon) {
            AddAccountSheet(model: model) { adding = false }
        }
        .alert(removalTitle, isPresented: Binding(
            get: { removalTarget != nil },
            set: { if !$0 { removalTarget = nil } }
        ), presenting: removalTarget) { target in
            Button(L("Cancel", "Avbryt"), role: .cancel) {}
            if target.hidesInsteadOfRemoving {
                Button(L("Hide", "Skjul")) { remove(target) }
            } else {
                Button(L("Remove", "Fjern"), role: .destructive) { remove(target) }
            }
        } message: { target in
            if target.hidesInsteadOfRemoving {
                let name = model.providerName(target.providerID)
                Text(L("OpenQuota stops checking \(name) and hides it. Your \(name) sign-in is not changed. Show it again from Hidden in this list.",
                       "OpenQuota slutter å sjekke \(name) og skjuler den. Påloggingen i \(name) endres ikke. Vis den igjen fra Skjult i denne listen."))
            } else {
                Text(target.removalMessage)
            }
        }
    }

    private var removalTitle: String {
        guard let target = removalTarget else { return "" }
        if target.hidesInsteadOfRemoving {
            let name = model.providerName(target.providerID)
            return L("Hide \(name)?", "Skjule \(name)?")
        }
        return L("Remove “\(target.title)”?", "Fjerne «\(target.title)»?")
    }

    private func remove(_ target: AccountItem) {
        guard let item = items.first(where: { $0.id == target.id }), item.isRemovable else { return }
        do {
            switch item.kind {
            case .subscription(let connection): try model.removeSubscriptionConnection(connection)
            case .saved(let account): try model.removeAccount(account)
            case .profile(let profile): try model.removeProfile(id: profile.id)
            case .detected: model.setProviderHidden(true, id: item.providerID)
            case .hidden: return
            }
            errorText = nil
            if selection == target.id { selection = nil }
            reloadSoon()
        } catch {
            errorText = (error as? ProviderError)?.userMessage ?? L("The account could not be removed.", "Kontoen kunne ikke fjernes.")
        }
    }

    private func reloadSoon() { Task { await reload() } }

    private func reload() async {
        guard !model.isDemo else { return }
        do {
            let accounts = try await model.savedAccounts()
            guard !Task.isCancelled else { return }
            saved = accounts
        } catch {
            guard !Task.isCancelled else { return }
            errorText = (error as? ProviderError)?.userMessage ?? error.localizedDescription
        }
        let local = await model.detectedLocalProviders()
        guard !Task.isCancelled else { return }
        detected = local
        if selected == nil, selection != AppModel.healthSelection { selection = items.first?.id }
    }
}

/// Everything OpenQuota tracks, flattened for the sidebar.
struct AccountItem: Identifiable {
    enum Kind {
        case subscription(SubscriptionConnection)
        case saved(AccountDescriptor)
        case profile(LocalAccountProfile)
        case detected(accountIDs: [String])
        case hidden
    }

    var id: String
    var providerID: String
    var title: String
    var kind: Kind

    /// A local profile or CLI can report multiple accounts with identical labels.
    @MainActor func matches(_ snapshot: UsageSnapshot, in model: AppModel) -> Bool {
        guard providerID == snapshot.providerID else { return false }
        let id = snapshot.account.id
        switch kind {
        case .subscription, .saved: return orderKey == id
        case .profile: return model.profileKeyByAccountID[id] == orderKey
        case .detected(let ids): return ids.contains(id) && model.profileKeyByAccountID[id] == nil
        case .hidden: return false
        }
    }

    @MainActor func snapshot(in model: AppModel, preferredID: String?) -> UsageSnapshot? {
        let candidates = model.snapshots.filter { matches($0, in: model) }
        return candidates.first { $0.account.id == preferredID }
            ?? candidates.first { $0.healthIssue != nil } ?? candidates.first
    }

    static var sectionTitles: [String] {
        [L("Subscriptions", "Abonnementer"), L("API Keys & Sessions", "API-nøkler og økter"),
         L("Local Profiles", "Lokale profiler"), L("Detected on This Mac", "Funnet på denne Macen"),
         L("Hidden", "Skjult")]
    }

    var section: String {
        switch kind {
        case .subscription: Self.sectionTitles[0]
        case .saved: Self.sectionTitles[1]
        case .profile: Self.sectionTitles[2]
        case .detected: Self.sectionTitles[3]
        case .hidden: Self.sectionTitles[4]
        }
    }

    var isRemovable: Bool {
        if case .hidden = kind { return false }
        return true
    }

    /// This row's key in the user's order (`AccountOrder`); hidden providers
    /// have none and stay alphabetical.
    var orderKey: String? {
        switch kind {
        case .subscription(let connection): connection.accountID
        case .saved(let account): account.id
        case .profile(let profile): AccountOrder.profileKey(profile.id)
        case .detected: AccountOrder.providerKey(providerID)
        case .hidden: nil
        }
    }

    /// Accounts the user added keep a label of their own; detected CLIs don't.
    var isRenamable: Bool {
        switch kind {
        case .subscription, .saved, .profile: true
        case .detected, .hidden: false
        }
    }

    /// Detected providers can't be removed (their sign-in isn't ours), only hidden.
    var hidesInsteadOfRemoving: Bool {
        if case .detected = kind { return true }
        return false
    }

    var removalMessage: String {
        switch kind {
        case .subscription(let connection) where connection.kind == .codexAppServer:
            L("Codex keeps its sign-in files in the account's private home.", "Codex beholder påloggingsfilene i kontoens private mappe.")
        case .subscription(let connection) where connection.kind == .antigravityStatusLine:
            L("Your Antigravity CLI status line is restored if it hasn't changed since connecting.", "Antigravity CLI-statuslinjen gjenopprettes hvis den ikke er endret siden tilkoblingen.")
        case .subscription:
            L("Your Claude status line is restored if it hasn't changed since connecting.", "Claude-statuslinjen gjenopprettes hvis den ikke er endret siden tilkoblingen.")
        case .profile:
            L("The credential file stays where it is.", "Påloggingsfilen blir liggende der den er.")
        default:
            L("The key is deleted from OpenQuota. Your provider account is unaffected.", "Nøkkelen slettes fra OpenQuota. Kontoen hos leverandøren påvirkes ikke.")
        }
    }
}

struct AccountListRow: View {
    @Environment(\.colorScheme) private var colorScheme
    var providerID: String
    var name: String
    var title: String
    var snapshot: UsageSnapshot?
    var isExperimental = false

    private var lowestFractionUsed: Double? {
        snapshot?.windows.compactMap(\.fractionUsed).max()
    }

    var body: some View {
        HStack(spacing: 9) {
            ProviderGlyph(providerID: providerID, name: name, size: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                    .help(name)
                HStack(spacing: 5) {
                    Text(title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(title)
                    if isExperimental { ExperimentalBadge() }
                }
            }
            Spacer(minLength: 4)
            if snapshot?.healthIssue != nil {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
            } else if let fraction = lowestFractionUsed {
                HStack(spacing: 4) {
                    Ring(fractionUsed: fraction, lineWidth: 2)
                        .frame(width: 12, height: 12)
                    Text("\(Int(((1 - fraction) * 100).rounded()))%")
                        .font(.system(size: 11, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Tokens.healthColor(fractionUsed: fraction, colorScheme: colorScheme))
                }
            }
        }
        .padding(.vertical, 3)
    }
}

struct ExperimentalBadge: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Text(L("Experimental", "Eksperimentell"))
            .font(.system(size: 9.5, weight: .medium))
            .fixedSize()
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
            .background(
                shape.fill(colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.05))
            )
            .overlay {
                shape.strokeBorder(
                    colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.08),
                    lineWidth: 0.75
                )
            }
    }
}

struct SubscriptionRetryButton: View {
    var model: AppModel
    var connection: SubscriptionConnection
    var refresh = false

    private var retryDate: Date? {
        var retry = model.refreshSchedule?.manual[connection.accountID]
        if connection.kind == .claudeStatusLine, connection.cliUsageCheck == true,
           let snapshot = model.snapshots.first(where: { $0.account.id == connection.accountID }),
           let date = snapshot.errorMessage == nil ? snapshot.lastSuccessfulAt : snapshot.lastAttemptedAt {
            retry = max(retry ?? .distantPast, date.addingTimeInterval(ClaudeCLIUsageCheck.manualFloor))
        }
        return retry
    }

    var body: some View {
        if let available = retryDate, available > Date() {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                button(wait: max(0, Int(ceil(available.timeIntervalSince(context.date)))))
            }
        } else {
            button(wait: 0)
        }
    }

    private func button(wait: Int) -> some View {
        let busy = model.retryingAccounts.contains(connection.accountID)
        let title = refresh ? L("Refresh", "Oppdater") : L("Retry", "Prøv igjen")
        let retry = wait > 0 ? L("Retry in \(wait)s", "Prøv om \(wait) s") : title
        return Button { model.retry(connection) } label: {
            Label(busy ? L("Checking…", "Sjekker…") : retry, systemImage: "arrow.clockwise")
        }
        .disabled(model.isDemo || model.signingIn(connection.id) || busy || wait > 0)
        .help(connection.kind == .claudeStatusLine && connection.cliUsageCheck == true
              ? L("Check this profile only. A CLI check counts toward your subscription.",
                  "Sjekk bare denne profilen. En CLI-sjekk teller mot abonnementet.")
              : L("Refresh this account only", "Oppdater bare denne kontoen"))
    }
}

struct AccountDetail: View {
    var model: AppModel
    var item: AccountItem
    @Binding var renameRequest: String?
    var onChange: () -> Void
    var focusedAccountID: String? = nil
    @State private var label = ""
    @FocusState private var labelFocused: Bool
    @State private var errorText: String?
    @State private var replacingAccount: AccountDescriptor?
    @State private var copiedCommand = false

    private var snapshot: UsageSnapshot? {
        item.snapshot(in: model, preferredID: focusedAccountID)
    }

    private var isExperimental: Bool {
        model.isExperimentalProvider(item.providerID)
    }

    private var localRecoveryNote: String? {
        let name = model.providerName(item.providerID)
        let rejected = snapshot?.recoveryAction == .signIn || snapshot?.errorMessage == ProviderError.unauthorized.userMessage
        switch item.kind {
        case .profile(let profile):
            let expandedPath = (profile.credentialPath as NSString).expandingTildeInPath
            if !FileManager.default.fileExists(atPath: expandedPath) {
                return L(
                    "Credential file is missing. Sign in again in the \(name) CLI, then Refresh.",
                    "Påloggingsfilen mangler. Logg inn på nytt i \(name)-CLI-en, og oppdater deretter.")
            }
            if rejected {
                return L(
                    "The provider rejected this saved sign-in. Sign in again in the \(name) CLI, then Refresh.",
                    "Leverandøren avviste denne påloggingen. Logg inn på nytt i \(name)-CLI-en, og oppdater deretter.")
            }
            return L(
                "Sign in again in the \(name) CLI if needed, then Refresh. Credential file: \(profile.credentialPath)",
                "Logg inn på nytt i \(name)-CLI-en ved behov, og oppdater deretter. Påloggingsfil: \(profile.credentialPath)")
        case .detected:
            if rejected {
                return L(
                    "The provider rejected this local sign-in. Sign in again in the \(name) CLI, then Refresh.",
                    "Leverandøren avviste denne lokale påloggingen. Logg inn på nytt i \(name)-CLI-en, og oppdater deretter.")
            }
            return L(
                "If this local sign-in is rejected, sign in again in the \(name) CLI, then Refresh.",
                "Hvis denne lokale påloggingen avvises, logg inn på nytt i \(name)-CLI-en, og oppdater deretter.")
        default:
            return nil
        }
    }

    @Environment(\.colorScheme) private var colorScheme

    private var heroTint: Color? {
        if snapshot?.healthIssue != nil { return .orange }
        guard let worst = snapshot?.windows.compactMap(\.fractionUsed).max() else { return nil }
        return Tokens.healthColor(fractionUsed: worst, colorScheme: colorScheme)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ProviderGlyph(providerID: item.providerID, name: model.providerName(item.providerID), size: 36)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(model.providerName(item.providerID))
                            .font(.system(size: 16, weight: .semibold))
                        if isExperimental { ExperimentalBadge() }
                    }
                    let subtitle = [
                        item.title == model.providerName(item.providerID) ? nil : item.title,
                        snapshot?.account.plan.map(Format.planName),
                        snapshot?.account.email
                    ].compactMap { $0 }.joined(separator: " · ")
                    Text(subtitle.isEmpty ? source : subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                if let url = model.dashboardURL(item.providerID) {
                    Link(destination: url) {
                        HStack(spacing: 5) {
                            Text(L("Usage Page", "Bruksside"))
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .fill((colorScheme == .dark ? Color.white : Color.black).opacity(0.06))
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder((colorScheme == .dark ? Color.white : Color.black).opacity(0.11), lineWidth: 1)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .card(tint: heroTint, horizontal: 14, vertical: 12)

            Form {
            Section {
                LabeledContent(L("Provider", "Leverandør")) {
                    HStack(spacing: 6) {
                        ProviderGlyph(providerID: item.providerID, name: model.providerName(item.providerID), size: 20)
                        Text(model.providerName(item.providerID))
                        if isExperimental { ExperimentalBadge() }
                    }
                }
                if item.isRenamable {
                    TextField(L("Label", "Navn"), text: $label)
                        .focused($labelFocused)
                        .onSubmit(commitLabel)
                        .onChange(of: labelFocused) { _, focused in
                            if !focused { commitLabel() }
                        }
                        .disabled(model.isDemo || model.codexLoginBusy)
                } else {
                    LabeledContent(L("Label", "Navn"), value: item.title)
                }
                LabeledContent(L("Source", "Kilde"), value: source)
                if let plan = snapshot?.account.plan {
                    LabeledContent(L("Plan", "Plan"), value: Format.planName(plan))
                }
                if let email = snapshot?.account.email {
                    LabeledContent(L("Account", "Konto"), value: email)
                }
                if let snapshot, case let same = snapshot.sameAccount(in: model.snapshots), !same.isEmpty {
                    SameAccountWarning(labels: same.map { $0.account.label ?? L("Default", "Standard") })
                }
            }
            if let snapshot, !snapshot.windows.isEmpty || snapshot.healthIssue != nil
                || (["openrouter", "opencode-console"].contains(snapshot.providerID) && snapshot.creditsRemaining != nil) {
                Section(snapshot.isStale && snapshot.lastSuccessfulAt != nil
                        ? L("Usage · Saved reading", "Bruk · Lagret måling") : L("Usage", "Bruk")) {
                    ForEach(snapshot.windows) { window in
                        if snapshot.providerID == "openrouter", window.kind == .credits {
                            OpenRouterKeyUsage(window: window, totalSpend: snapshot.openRouter?.totalSpend)
                        } else {
                            WindowRow(window: window).font(.callout)
                        }
                    }
                    if snapshot.providerID == "openrouter" {
                        OpenRouterAccountReadings(snapshot: snapshot, showsPeriodSpend: true)
                    }
                    if snapshot.providerID == "opencode-console", let credits = snapshot.creditsRemaining {
                        MetricLine(label: L("Balance", "Saldo"),
                                   value: credits.formatted(.currency(code: "USD").precision(.fractionLength(2))),
                                   detail: nil)
                    }
                    if let error = snapshot.errorMessage {
                        if case .subscription(let connection) = item.kind {
                            recovery(connection, snapshot: snapshot, error: error)
                        } else {
                            Text(providerError(error, providerID: snapshot.providerID)).foregroundStyle(.orange)
                        }
                    }
                }
            }
            if case .saved(let account) = item.kind, account.account.providerID == "openrouter" {
                Section(L("Balance warning", "Saldovarsel")) {
                    OpenRouterBalancePreference(accountID: account.id)
                        .disabled(model.isDemo)
                }
            }
            if let snapshot {
                Section(L("Freshness", "Oppdatering")) {
                    if let successfulAt = snapshot.lastSuccessfulAt {
                        LabeledContent(L("Last successful reading", "Siste vellykkede måling")) {
                            Text(timestamp(successfulAt))
                        }
                    } else {
                        LabeledContent(L("Last successful reading", "Siste vellykkede måling")) {
                            Text(L("No successful reading yet", "Ingen vellykket måling ennå"))
                                .foregroundStyle(.secondary)
                        }
                    }
                    if snapshot.healthIssue != nil, let attemptedAt = snapshot.lastAttemptedAt {
                        LabeledContent(L("Last attempt", "Siste forsøk")) {
                            Text(timestamp(attemptedAt))
                        }
                    }
                    if let next = model.automaticRetry(for: snapshot) {
                        LabeledContent(L("Next automatic retry (approx.)", "Neste automatiske forsøk (ca.)")) {
                            Text(timestamp(next))
                        }
                    }
                }
            }
            if let note {
                Section { Text(note).foregroundStyle(.secondary) }
            }
            if let sourceNote = model.sourceNote(item.providerID) {
                Section(L("Data source", "Datakilde")) {
                    Text(sourceNote).foregroundStyle(.secondary)
                }
            }
            if let recovery = localRecoveryNote {
                Section(L("Sign-in", "Pålogging")) {
                    Text(recovery).foregroundStyle(.secondary)
                    if let key = item.orderKey {
                        let busy = model.retryingAccounts.contains(key)
                        Button(busy ? L("Checking…", "Sjekker…") : L("Refresh", "Oppdater")) {
                            let id = snapshot?.account.id
                            Task {
                                do {
                                    try await model.retryLocal(providerID: item.providerID, key: key, accountID: id)
                                    errorText = nil
                                    onChange()
                                } catch {
                                    errorText = (error as? ProviderError)?.userMessage
                                        ?? L("Could not check the local sign-in.", "Kunne ikke sjekke den lokale påloggingen.")
                                }
                            }
                        }
                        .disabled(busy || model.isDemo)
                    }
                }
            }
            if case .saved(let account) = item.kind, account.account.providerID != "opencode-console" {
                Section(L("Credential", "Påloggingsinformasjon")) {
                    Button(L("Replace Credential…", "Bytt påloggingsinformasjon…")) {
                        replacingAccount = account
                    }
                    .disabled(model.isDemo || model.codexLoginBusy)
                }
            }
            if case .subscription(let connection) = item.kind {
                switch connection.kind {
                case .codexAppServer:
                    let status = model.codexStatus(for: connection.id)
                    let busy = model.signingIn(connection.id)
                    if snapshot?.errorMessage == nil || status != nil {
                        Section(L("Codex sign-in", "Codex-pålogging")) {
                            if let status {
                                Text(status).foregroundStyle(busy ? Color.secondary : .orange)
                            }
                            if busy {
                                HStack {
                                    ProgressView().controlSize(.small)
                                    Spacer()
                                    Button(L("Cancel", "Avbryt")) { model.cancelCodexLogin(for: connection.id) }
                                }
                            } else if snapshot?.errorMessage == nil {
                                reconnectButton(connection)
                            }
                        }
                    }
                case .claudeStatusLine:
                    Section(L("Claude Code", "Claude Code")) {
                        Text(L(
                            "OpenQuota reads the installed status line after Claude Code writes a new reading. Use Claude Code, then Refresh; no separate token can be reconnected here.",
                            "OpenQuota leser den installerte statuslinjen etter at Claude Code skriver en ny måling. Bruk Claude Code, og oppdater deretter; ingen separat nøkkel kan kobles til på nytt her."))
                            .foregroundStyle(.secondary)
                        Toggle(L("Check with Claude CLI", "Sjekk med Claude CLI"), isOn: Binding(
                            get: { connection.cliUsageCheck == true },
                            set: { enabled in
                                do {
                                    try model.setClaudeCLIUsageCheck(enabled, for: connection)
                                    errorText = nil
                                } catch {
                                    errorText = error.localizedDescription
                                }
                            }))
                            .disabled(model.isDemo)
                        Text(L(
                            "Runs your Claude CLI with this folder's login every 30 minutes and when you press Refresh, so the card stays current even when you don't use this login in the terminal. Each check sends one tiny request that counts toward this subscription. For Claude Desktop's account, sign that account in to its own folder and connect it.",
                            "Kjører Claude CLI med påloggingen i denne mappen hvert 30. minutt og når du trykker Oppdater, slik at kortet holdes oppdatert selv om du ikke bruker påloggingen i terminalen. Hver sjekk sender én liten forespørsel som teller mot abonnementet. For kontoen i Claude Desktop: logg den inn i en egen mappe og koble til den."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if snapshot?.errorMessage == nil {
                            SubscriptionRetryButton(model: model, connection: connection, refresh: true)
                        }
                    }
                case .antigravityStatusLine:
                    Section("Antigravity") {
                        Text(L(
                            "OpenQuota reads Antigravity’s documented status line automatically whenever you use agy, showing your shared Google AI quota (covering agy, ACP clients, and the Antigravity app).",
                            "OpenQuota leser den dokumenterte statuslinjen til Antigravity automatisk når du bruker agy, og viser den delte Google AI-kvoten (som gjelder agy, ACP-klienter og Antigravity-appen)."))
                            .foregroundStyle(.secondary)
                        Toggle(L("Check automatically every hour with agy CLI", "Sjekk automatisk hver time med agy CLI"), isOn: Binding(
                            get: { connection.cliUsageCheck == true },
                            set: { enabled in
                                do {
                                    try model.setAntigravityCLIUsageCheck(enabled, for: connection)
                                    errorText = nil
                                } catch {
                                    errorText = error.localizedDescription
                                }
                            }))
                            .disabled(model.isDemo)
                        Text(L(
                            "Runs `agy usage --json` silently in the background once an hour and when you press Refresh (falling back to statusLine on older agy builds) — no Terminal window opens and no prompt or model tokens are sent. OpenQuota reads no Google OAuth tokens.",
                            "Kjører `agy usage --json` stille i bakgrunnen én gang i timen og når du trykker Oppdater (med statusLine som reserve på eldre agy-versjoner) – ingen Terminal-vinduer åpnes, og ingen prompt eller modelltokens sendes. OpenQuota leser ingen Google OAuth-nøkler."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            if snapshot?.errorMessage == nil {
                                SubscriptionRetryButton(model: model, connection: connection, refresh: true)
                            }
                            Button(L("Open agy in Terminal", "Åpne agy i Terminal")) {
                                model.openAntigravityTerminal(for: connection)
                            }
                            .disabled(model.isDemo)
                        }
                    }
                }
            }
            if case .detected = item.kind {
                Section {
                    Button(L("Hide from OpenQuota", "Skjul i OpenQuota")) {
                        model.setProviderHidden(true, id: item.providerID)
                        onChange()
                    }
                    .disabled(model.isDemo)
                } footer: {
                    Text(L("Stops checking this provider and removes it from the menu. Your sign-in is not changed.",
                           "Slutter å sjekke denne leverandøren og fjerner den fra menyen. Påloggingen endres ikke."))
                }
            }
            if case .hidden = item.kind {
                Section {
                    Button(L("Show Again", "Vis igjen")) {
                        model.setProviderHidden(false, id: item.providerID)
                        onChange()
                    }
                    .disabled(model.isDemo)
                } footer: {
                    Text(L("OpenQuota doesn't check hidden providers.",
                           "OpenQuota sjekker ikke skjulte leverandører."))
                }
            }
            if let url = model.dashboardURL(item.providerID) {
                Section {
                    Link(L("Open Usage Page", "Åpne bruksside"), destination: url)
                }
            }
            if let errorText {
                Text(errorText).foregroundStyle(.red)
            }
        }
        .formStyle(.grouped)
        }
        .onAppear { label = item.title }
        // Leaving for another row or tab while typing still saves.
        .onDisappear(perform: commitLabel)
        .onChange(of: item.title) { _, title in
            if !labelFocused { label = title }
        }
        .onChange(of: renameRequest, initial: true) { _, request in
            guard request == item.id else { return }
            renameRequest = nil
            DispatchQueue.main.async { labelFocused = true }
        }
        .sheet(item: $replacingAccount) { account in
            ReplaceCredentialSheet(model: model, account: account) {
                replacingAccount = nil
                onChange()
            }
        }
    }

    private func recovery(_ connection: SubscriptionConnection, snapshot: UsageSnapshot, error: String) -> some View {
        let action = snapshot.recoveryAction ?? .retry
        let showCommand = connection.kind == .claudeStatusLine
            && (action == .signIn || action == .awaitReading || (action == .retry && connection.cliUsageCheck != true))
        return VStack(alignment: .leading, spacing: 8) {
            Label(providerError(error, providerID: item.providerID), systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            if showCommand {
                Text(action == .signIn
                     ? L("Open this profile in Terminal, use /login if prompted, then retry.",
                         "Åpne profilen i Terminal, bruk /login om du blir bedt om det, og prøv igjen.")
                     : L("Use this profile in Terminal to generate a new reading.",
                         "Bruk denne profilen i Terminal for å få en ny måling."))
                    .foregroundStyle(.secondary)
                Text(ClaudeProfileStatus.signInCommand(configDirectory: connection.directory))
                    .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else if action == .checkCLI, connection.kind != .codexAppServer {
                Text(L("Check that the CLI is installed and runs in Terminal, then retry.",
                       "Sjekk at CLI-en er installert og kan kjøres i Terminal. Prøv så igjen."))
                    .foregroundStyle(.secondary)
            } else if action == .rateLimited {
                Text(L("Wait for the provider’s limit to reset. OpenQuota will retry automatically.",
                       "Vent til leverandøren nullstiller grensen. OpenQuota prøver igjen automatisk."))
                    .foregroundStyle(.secondary)
            }
            if connection.kind == .claudeStatusLine, connection.cliUsageCheck == true {
                Text(L("A CLI check counts toward this subscription. Allow a minute between checks.",
                       "En CLI-sjekk teller mot abonnementet. Vent ett minutt mellom sjekkene."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack { recoveryButtons(connection, action: action, showCommand: showCommand) }
                VStack(alignment: .leading) { recoveryButtons(connection, action: action, showCommand: showCommand) }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private func recoveryButtons(
        _ connection: SubscriptionConnection, action: RecoveryAction, showCommand: Bool
    ) -> some View {
        SubscriptionRetryButton(model: model, connection: connection)
        if showCommand {
            Button {
                NSPasteboard.general.clearContents()
                copiedCommand = NSPasteboard.general.setString(
                    ClaudeProfileStatus.signInCommand(configDirectory: connection.directory), forType: .string)
            } label: {
                Label(copiedCommand ? L("Copied", "Kopiert") : L("Copy command", "Kopier kommando"),
                      systemImage: copiedCommand ? "checkmark" : "doc.on.doc")
            }
        } else if connection.kind == .codexAppServer {
            if action == .signIn {
                reconnectButton(connection)
            } else if action == .checkCLI {
                Button(L("Choose Codex CLI…", "Velg Codex CLI…")) {
                    chooseCodexExecutable(connection)
                }
                .disabled(model.isDemo || model.signingIn(connection.id) || model.retryingAccounts.contains(connection.accountID))
            }
        }
    }

    private func chooseCodexExecutable(_ connection: SubscriptionConnection) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.message = L("Choose the Codex executable for this account. OpenQuota will run it to retry.",
                          "Velg Codex-programfilen for denne kontoen. OpenQuota kjører den for å prøve igjen.")
        guard panel.runModal() == .OK, let url = panel.url,
              model.subscriptionConnections.contains(connection), !model.isDemo else { return }
        do {
            try model.subscriptionStore.setCodexExecutable(url, for: connection)
            errorText = nil
            model.retry(connection)
        } catch {
            errorText = L("Could not save the executable. Choose a runnable Codex CLI file.",
                          "Kunne ikke lagre programfilen. Velg en kjørbar Codex CLI-fil.")
        }
    }

    private func reconnectButton(_ connection: SubscriptionConnection) -> some View {
        Button(L("Reconnect with ChatGPT…", "Koble til ChatGPT på nytt…")) {
            model.startCodexLogin(
                label: connection.label,
                executablePath: nil,
                existingConnection: connection,
                openAuthURL: { url in NSWorkspace.shared.open(url) })
        }
        .disabled(model.isDemo || model.codexLoginBusy || model.retryingAccounts.contains(connection.accountID))
    }

    private var source: String {
        switch item.kind {
        case .subscription(let connection):
            return switch connection.kind {
            case .claudeStatusLine:
                connection.cliUsageCheck == true
                    ? L("Claude Code status line and CLI", "Claude Code-statuslinje og CLI")
                    : L("Claude Code status line", "Claude Code-statuslinje")
            case .codexAppServer: L("Codex sign-in", "Codex-pålogging")
            case .antigravityStatusLine: L("Antigravity CLI status line", "Antigravity CLI-statuslinje")
            }
        case .saved(let account):
            if let credentialSource = snapshot?.credentialSource {
                return model.credentialSourceName(credentialSource)
            }
            return account.account.providerID == "cursor"
                ? L("Session token in Keychain", "Øktnøkkel i nøkkelringen")
                : account.account.providerID == "opencode-console"
                ? L("Sign-in session in Keychain", "Påloggingsøkt i nøkkelringen")
                : account.account.providerID == "mistral"
                    ? L("Session cookie in Keychain", "Øktcookie i nøkkelringen")
                    : L("API key in Keychain", "API-nøkkel i nøkkelringen")
        case .profile: return L("Local provider file", "Lokal leverandørfil")
        case .detected: return L("Detected local credential", "Funnet lokal pålogging")
        case .hidden: return L("Hidden by you", "Skjult av deg")
        }
    }

    private var note: String? {
        return switch item.kind {
        case .saved(let account) where account.account.providerID == "cursor":
            L("Experimental: unofficial endpoints and a sensitive session token. Replacement must be for the same Cursor account. No automatic renewal or browser import.",
              "Eksperimentell: uoffisielle endepunkter og en sensitiv øktnøkkel. Erstatningen må tilhøre samme Cursor-konto. Ingen automatisk fornyelse eller nettleserimport.")
        case .subscription(let connection) where connection.kind == .claudeStatusLine:
            L("Updates while you use Claude Code. \(connection.directory)", "Oppdateres mens du bruker Claude Code. \(connection.directory)")
        case .subscription(let connection) where connection.kind == .antigravityStatusLine:
            L("Updates while you use Antigravity CLI (agy). \(connection.directory)", "Oppdateres mens du bruker Antigravity CLI (agy). \(connection.directory)")
        case .profile(let profile) where profile.providerID == "claude" || profile.providerID == "codex":
            L("This older profile is no longer used. Remove it and connect the account again.", "Denne eldre profilen brukes ikke lenger. Fjern den og koble til kontoen på nytt.")
        case .profile(let profile): profile.credentialPath
        case .saved(let account) where account.account.providerID == "mistral":
            L("Experimental: the web console's unofficial endpoints. Shows the included monthly usage and separate Vibe allowance as used percentages, plus any pay-as-you-go credits. Sessions expire roughly monthly — paste a fresh Cookie header then.",
              "Eksperimentell: nettkonsollens uoffisielle endepunkter. Viser inkludert månedlig bruk og separat Vibe-kvote som brukt prosent, pluss eventuelle pay-as-you-go-kreditter. Økter utløper omtrent månedlig — lim inn en fersk Cookie-overskrift da.")
        case .saved(let account) where account.account.providerID == "opencode-console":
            L("Experimental: OpenQuota's own OpenCode console sign-in, separate from the OpenCode CLI's. Shows this workspace's Go limits, spend budgets and prepaid balance when permitted. If the card shows a sign-in error, sign in again under Add Account → OpenCode Go. Removing the last workspace of a sign-in deletes its saved session.",
              "Eksperimentell: OpenQuotas egen pålogging til OpenCode-konsollen, atskilt fra OpenCode CLI. Viser Go-grensene, forbruksbudsjettene og forhåndsbetalt saldo for dette arbeidsområdet når tilgangen tillater det. Hvis kortet viser en påloggingsfeil, logg inn på nytt under Legg til konto → OpenCode Go. Når du fjerner det siste arbeidsområdet i en pålogging, slettes den lagrede økten.")
        case .saved(let account) where account.account.providerID == "requesty":
            L("Balance is shared by every key in the organization.", "Saldoen deles av alle nøklene i organisasjonen.")
        case .saved(let account) where model.isExperimentalProvider(account.account.providerID):
            L("Experimental integration. Provider-specific readings have not been independently verified.",
              "Eksperimentell integrasjon. Leverandørspesifikke målinger er ikke bekreftet uavhengig.")
        default: nil
        }
    }

    private func timestamp(_ date: Date) -> String {
        date.formatted(
            .dateTime.year().month(.abbreviated).day().hour().minute()
                .locale(Localized.appLocale))
    }

    /// Saves the label field if it changed. An API key may clear its label
    /// (the provider name shows instead); subscriptions and profiles need one.
    private func commitLabel() {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != item.title, !model.isDemo else { return }
        do {
            switch item.kind {
            case .subscription(let connection):
                try model.renameSubscriptionConnection(connection, label: trimmed)
            case .saved(let account):
                try model.renameAccount(account, label: trimmed)
            case .profile(let profile):
                try model.renameProfile(id: profile.id, label: trimmed)
            case .detected, .hidden:
                return
            }
            // Only an API key can clear its label; its row then shows the provider name.
            label = trimmed.isEmpty ? model.providerName(item.providerID) : trimmed
            errorText = nil
            onChange()
        } catch AppModel.RenameError.invalidLabel {
            label = item.title
            errorText = L("Enter a label of up to 128 characters.", "Skriv et navn på opptil 128 tegn.")
        } catch {
            errorText = (error as? ProviderError)?.userMessage ?? L("The label could not be saved.", "Navnet kunne ikke lagres.")
        }
    }
}

private struct ReplaceCredentialSheet: View {
    @Environment(\.dismiss) private var dismiss
    var model: AppModel
    var account: AccountDescriptor
    var onSaved: () -> Void
    @State private var secret = ""
    @State private var sessionConsent = false
    @State private var saving = false
    @State private var errorText: String?

    private var isCursor: Bool { account.account.providerID == "cursor" }
    private var isMistral: Bool { account.account.providerID == "mistral" }
    private var isSession: Bool { isCursor || isMistral }
    private var canSave: Bool {
        !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (!isSession || sessionConsent)
            && !saving
            && !model.codexLoginBusy
            && !model.isDemo
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("Replace credential", "Bytt påloggingsinformasjon"))
                .font(.title2.weight(.semibold))
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    Text(L("Provider", "Leverandør")).foregroundStyle(.secondary)
                    Text(model.providerName(account.account.providerID))
                }
                GridRow {
                    Text(L("Account", "Konto")).foregroundStyle(.secondary)
                    Text(account.account.label ?? L("Default", "Standard"))
                }
                GridRow {
                    Text(L("New credential", "Ny påloggingsinformasjon")).foregroundStyle(.secondary)
                    SecureField(
                        isCursor ? "userID::token"
                            : isMistral ? "ory_session_…; csrftoken=…"
                            : L("Paste a new API key", "Lim inn en ny API-nøkkel"),
                        text: $secret)
                        .textFieldStyle(.roundedBorder)
                        .disabled(saving || model.codexLoginBusy)
                }
            }
            Text(isCursor
                 ? L("The new session must resolve to the same Cursor account. The existing session is checked locally; no browser import or automatic renewal is used.",
                     "Den nye økten må tilhøre samme Cursor-konto. Den eksisterende økten kontrolleres lokalt; ingen nettleserimport eller automatisk fornyelse brukes.")
                 : isMistral
                 ? L("Mistral sessions cannot be matched to an account offline, so use a header from the same Mistral account. No browser import or automatic renewal is used.",
                     "Mistral-økter kan ikke knyttes til en konto uten nettforbindelse, så bruk en overskrift fra samme Mistral-konto. Ingen nettleserimport eller automatisk fornyelse brukes.")
                 : L("Use a key from the same account or workspace. Generic provider keys cannot be matched to an account offline.",
                     "Bruk en nøkkel fra samme konto eller arbeidsområde. Generiske leverandørnøkler kan ikke knyttes til en konto uten nettforbindelse."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if isSession {
                Toggle(
                    isCursor
                    ? L("I understand this uses an unofficial Cursor session endpoint.",
                        "Jeg forstår at dette bruker et uoffisielt Cursor-øktendepunkt.")
                    : L("I understand this uses an unofficial Mistral web session endpoint.",
                        "Jeg forstår at dette bruker et uoffisielt øktendepunkt for Mistral på nettet."),
                    isOn: $sessionConsent)
                    .disabled(saving || model.codexLoginBusy)
                Text(L("Experimental integration. Keep this session private; credentials are never shown again.",
                       "Eksperimentell integrasjon. Hold denne økten privat; påloggingsinformasjonen vises ikke igjen."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let errorText {
                Text(errorText)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(L("Cancel", "Avbryt")) { dismiss() }
                    .disabled(saving)
                Button(L("Save", "Lagre"), action: save)
                    .buttonStyle(.glassProminent)
                    .disabled(!canSave)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 480)
        .interactiveDismissDisabled(saving)
    }

    private func save() {
        guard canSave else { return }
        saving = true
        errorText = nil
        Task {
            do {
                try await model.replaceCredential(secret, for: account)
                secret = ""
                saving = false
                onSaved()
            } catch {
                errorText = replacementError(error)
                saving = false
            }
        }
    }

    private func replacementError(_ error: Error) -> String {
        guard let error = error as? ProviderError else {
            return L("The credential could not be saved. Check it and try again.",
                     "Påloggingsinformasjonen kunne ikke lagres. Kontroller den og prøv igjen.")
        }
        switch error {
        case .badResponse(_):
            return error.userMessage
        case .notLoggedIn:
            return isCursor
                ? L("The existing session could not be verified. Remove this entry and add the account again.",
                    "Den eksisterende økten kunne ikke bekreftes. Fjern oppføringen og legg til kontoen på nytt.")
                : L("This saved account could not be found. Refresh Settings and try again.",
                    "Fant ikke denne lagrede kontoen. Oppdater Innstillinger og prøv igjen.")
        default:
            return L("The credential could not be saved. Check it and try again.",
                     "Påloggingsinformasjonen kunne ikke lagres. Kontroller den og prøv igjen.")
        }
    }
}

struct GeneralPane: View {
    @Environment(\.colorScheme) private var colorScheme
    var model: AppModel
    private let loginItem = LoginItemController.shared
    private let notifications = NotificationController.shared
    private let confetti = ConfettiController.shared
    @State private var automaticallyChecks = UpdateController.shared.automaticallyChecks
    @AppStorage(MenuBarPreferences.legacyShowsPercentKey) private var menuBarShowsPercent = true
    @AppStorage(MenuBarPreferences.displayStyleKey) private var storedStyle = ""
    @AppStorage(MenuBarPreferences.scopeKey) private var storedScope = ""
    @AppStorage(MenuBarPreferences.multiAccountStrategyKey) private var storedStrategy = ""
    @AppStorage(MenuBarPreferences.windowFilterKey) private var storedWindowFilter = ""
    @AppStorage(MenuBarPreferences.showsTodaySpendKey) private var showsTodaySpend = false
    @AppStorage(MenuBarPreferences.accountIDKey) private var accountID = ""
    @AppStorage(MenuBarPreferences.windowIDKey) private var windowID = ""
    @AppStorage(MenuBarPreferences.selectedProvidersKey) private var storedSelectedProviders = ""
    @AppStorage(MenuBarPreferences.selectedAccountsKey) private var storedSelectedAccounts = ""
    @AppStorage(PopoverPreferences.compactModeKey) private var popoverCompactMode = false
    @AppStorage(PopoverPreferences.showPacingKey) private var showQuotaPacing = true
    @AppStorage(NotificationPreferences.notifyLowKey) private var notifyLowQuota = false
    @AppStorage(NotificationPreferences.lowThresholdKey) private var notifyLowThreshold = 15
    @AppStorage(NotificationPreferences.notifyResetKey) private var notifyQuotaReset = false
    @AppStorage(ConfettiPreferences.enabledKey) private var confettiOnQuotaReset = false
    @AppStorage(ConfettiPreferences.scopeKey) private var storedConfettiScope = ""
    @AppStorage(Localized.languageKey) private var language = ""

    private var selectedSnapshot: UsageSnapshot? {
        model.snapshots.first { $0.account.id == accountID }
    }

    private var resolvedStyle: MenuBarDisplayStyle {
        .resolve(storedStyle, legacyShowsPercent: menuBarShowsPercent)
    }

    private var resolvedScope: MenuBarScope {
        .resolve(storedScope, legacyAccountID: accountID)
    }

    private var resolvedStrategy: MenuBarMultiAccountStrategy {
        .resolve(storedStrategy)
    }

    private var resolvedWindowFilter: MenuBarWindowFilter {
        .resolve(storedWindowFilter)
    }

    private var resolvedConfettiScope: QuotaResetConfettiScope {
        .resolve(storedConfettiScope)
    }

    private var confettiScopeBinding: Binding<String> {
        Binding(
            get: { resolvedConfettiScope.rawValue },
            set: { storedConfettiScope = $0 })
    }

    private var displayStyle: Binding<String> {
        Binding(
            get: { resolvedStyle.rawValue },
            set: { storedStyle = $0 })
    }

    private var windowFilterBinding: Binding<String> {
        Binding(
            get: { resolvedWindowFilter.rawValue },
            set: { storedWindowFilter = $0 })
    }

    private var scopeBinding: Binding<String> {
        Binding(
            get: { resolvedScope.rawValue },
            set: { newValue in
                storedScope = newValue
                guard let nextScope = MenuBarScope(rawValue: newValue) else { return }
                switch nextScope {
                case .lowest:
                    break
                case .singleAccount:
                    if accountID.isEmpty, let first = model.snapshots.first {
                        accountID = first.account.id
                    }
                case .allProviders:
                    break
                case .selected:
                    ensureInitialSelection(for: resolvedStrategy)
                }
            })
    }

    private var strategyBinding: Binding<String> {
        Binding(
            get: { resolvedStrategy.rawValue },
            set: { newValue in
                let oldStrategy = resolvedStrategy
                storedStrategy = newValue
                guard let nextStrategy = MenuBarMultiAccountStrategy(rawValue: newValue) else { return }
                if resolvedScope == .selected, oldStrategy.mergesByProvider != nextStrategy.mergesByProvider {
                    syncSelectionAcrossStrategyChange(to: nextStrategy)
                }
            })
    }

    private var selectedProviderOrder: [String] {
        MenuBarSelectionCodec.decode(storedSelectedProviders)
    }

    private var selectedAccountOrder: [String] {
        MenuBarSelectionCodec.decode(storedSelectedAccounts)
    }

    private var selectedProviderSet: Set<String> {
        Set(selectedProviderOrder)
    }

    private var selectedAccountSet: Set<String> {
        Set(selectedAccountOrder)
    }

    private struct ProviderGroupOption: Identifiable {
        var key: String
        var providerID: String
        var name: String
        var snapshots: [UsageSnapshot]
        var id: String { key }
    }

    private var providerGroups: [ProviderGroupOption] {
        var order: [String] = []
        var grouped: [String: [UsageSnapshot]] = [:]
        for snapshot in model.snapshots {
            let key = MenuBarReading.canonicalProviderKey(snapshot.providerID)
            if grouped[key] == nil { order.append(key) }
            grouped[key, default: []].append(snapshot)
        }
        return order.compactMap { key in
            guard let group = grouped[key], let first = group.first else { return nil }
            return ProviderGroupOption(
                key: key,
                providerID: first.providerID,
                name: model.providerName(first.providerID),
                snapshots: group
            )
        }
    }

    var body: some View {
        Form {
            Section {
                Toggle(L("Open at login", "Åpne ved pålogging"), isOn: Binding(
                    get: { loginItem.isEnabled }, set: { loginItem.setEnabled($0) }))
            } footer: {
                loginItemFooter
            }
            Section {
                Picker(L("Display", "Visning"), selection: displayStyle) {
                    ForEach(MenuBarDisplayStyle.allCases, id: \.rawValue) { style in
                        Text(style.title).tag(style.rawValue)
                    }
                }
                Picker(L("Show", "Vis"), selection: scopeBinding) {
                    ForEach(MenuBarScope.allCases, id: \.rawValue) { scope in
                        Text(scope.title).tag(scope.rawValue)
                    }
                }
                if resolvedScope != .singleAccount {
                    Picker(L("Window", "Periode"), selection: windowFilterBinding) {
                        ForEach(MenuBarWindowFilter.allCases, id: \.rawValue) { filter in
                            Text(filter.title).tag(filter.rawValue)
                        }
                    }
                }
                if resolvedScope == .singleAccount {
                    Picker(L("Account", "Konto"), selection: $accountID) {
                        ForEach(model.snapshots, id: \.account.id) { snapshot in
                            Text(accountTitle(snapshot)).tag(snapshot.account.id)
                        }
                        if !accountID.isEmpty && selectedSnapshot == nil {
                            Text(L("Selected account unavailable", "Valgt konto er utilgjengelig")).tag(accountID)
                        }
                    }
                    .onChange(of: accountID) { _, _ in windowID = "" }
                    if !accountID.isEmpty {
                        Picker(L("Window", "Periode"), selection: $windowID) {
                            Text(L("Lowest for this account", "Lavest for denne kontoen")).tag("")
                            ForEach(selectedSnapshot?.windows ?? []) { window in
                                Text(Localized.windowLabel(window.label)).tag(window.id)
                            }
                            if !windowID.isEmpty && selectedSnapshot?.windows.contains(where: { $0.id == windowID }) != true {
                                Text(L("Selected window unavailable", "Valgt periode er utilgjengelig")).tag(windowID)
                            }
                        }
                    }
                }
                if resolvedScope == .allProviders || resolvedScope == .selected {
                    Picker(L("Multiple accounts", "Flere kontoer"), selection: strategyBinding) {
                        ForEach(MenuBarMultiAccountStrategy.allCases, id: \.rawValue) { strategy in
                            Text(strategy.title).tag(strategy.rawValue)
                        }
                    }
                    if resolvedStyle == .iconOnly {
                        HStack(spacing: 8) {
                            Text(L("Icon-only display hides provider percentages in the menu bar.",
                                   "Visning med kun ikon skjuler leverandørprosenter i menylinjen."))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 4)
                            Button(L("Show provider icons", "Vis leverandørikoner")) {
                                storedStyle = MenuBarDisplayStyle.stackedIconAndPercentage.rawValue
                            }
                            .buttonStyle(TidegaugePillButtonStyle(active: true, compact: true))
                        }
                    }
                }
                if resolvedScope == .selected {
                    menuBarSelectionChecklist
                }
                Toggle(L("Show today's estimated spend", "Vis dagens estimerte forbruk"), isOn: $showsTodaySpend)
                    .disabled(!model.spendEnabled)
                LabeledContent(L("Preview", "Forhåndsvisning")) {
                    MenuBarLabel(model: model)
                        .font(.system(size: 12.5, weight: .medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
                        }
                }
            } header: {
                Text(L("Menu Bar", "Menylinje"))
            } footer: {
                Text(L("Percentages show remaining allowance. Use ↑/↓ in Selected mode to order items in the tray. When merging multiple accounts per provider, duplicate connections to the same email are counted once. Hover over the menu-bar item for a full breakdown.",
                       "Prosent viser gjenværende kvote. Bruk ↑/↓ i valgt modus for å endre rekkefølgen i menylinjen. Når flere kontoer per leverandør slås sammen, telles dupliserte tilkoblinger til samme e-post bare én gang. Hold pekeren over menylinjeikonet for full oversikt."))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Toggle(L("Compact single-card plans list", "Kompakt abonnementsliste i ett kort"), isOn: $popoverCompactMode)
                Toggle(L("Show burn-rate pacing (“on track” / “empty in …”)", "Vis forbrukstempo («i rute» / «tom om …»)"), isOn: $showQuotaPacing)
            } header: {
                Text(L("Popover", "Menypanel"))
            } footer: {
                Text(L("Compact mode groups plans into one Tidegauge-style card (click any row to expand). Pacing compares usage against elapsed time for fixed 5h, weekly, and monthly windows.",
                       "Kompakt visning samler abonnementene i ett Tidegauge-kort (klikk på en rad for å utvide). Tempo sammenligner forbruk mot medgått tid for faste 5t-, ukes- og månedsperioder."))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Toggle(L("Notify when quota is low", "Varsle ved lav kvote"), isOn: $notifyLowQuota)
                    .disabled(model.isDemo)
                    .onChange(of: notifyLowQuota) { _, enabled in
                        if enabled { notifications.requestAuthorizationIfNeeded() }
                    }
                if notifyLowQuota {
                    Picker(L("Threshold", "Grense"), selection: $notifyLowThreshold) {
                        ForEach(NotificationPreferences.thresholdOptions, id: \.self) { value in
                            Text(L("\(value)% remaining", "\(value)% igjen")).tag(value)
                        }
                    }
                }
                Toggle(L("Notify when a low window resets", "Varsle når en lav periode nullstilles"), isOn: $notifyQuotaReset)
                    .disabled(model.isDemo)
                    .onChange(of: notifyQuotaReset) { _, enabled in
                        if enabled { notifications.requestAuthorizationIfNeeded() }
                    }
            } header: {
                Text(L("Notifications", "Varslinger"))
            } footer: {
                notificationsFooter
            }
            Section {
                Toggle(L("Confetti when a quota resets", "Konfetti når en kvote nullstilles"), isOn: $confettiOnQuotaReset)
                if confettiOnQuotaReset {
                    Picker(L("Reset windows", "Nullstillingsperioder"), selection: confettiScopeBinding) {
                        ForEach(QuotaResetConfettiScope.allCases, id: \.rawValue) { scope in
                            Text(scope.title).tag(scope.rawValue)
                        }
                    }
                    LabeledContent(L("Preview", "Forhåndsvisning")) {
                        HStack(spacing: 6) {
                            if resolvedConfettiScope != .weekly {
                                Button(resolvedConfettiScope == .both
                                       ? L("Hourly / Daily", "Time / dag")
                                       : L("Test Confetti", "Test konfetti")) {
                                    confetti.preview(cadence: .hourlyOrDaily)
                                }
                                .buttonStyle(TidegaugePillButtonStyle(compact: true))
                            }
                            if resolvedConfettiScope != .hourlyOrDaily {
                                Button(resolvedConfettiScope == .both
                                       ? L("Weekly", "Ukentlig")
                                       : L("Test Confetti", "Test konfetti")) {
                                    confetti.preview(cadence: .weekly)
                                }
                                .buttonStyle(TidegaugePillButtonStyle(compact: true))
                            }
                        }
                    }
                }
            } header: {
                Text(L("Celebrations", "Feiringer"))
            } footer: {
                Text(L("Plays a brief click-through confetti animation on screen when a weekly, 5-hour session, hourly, or daily quota resets.",
                       "Spiller av en kort klikkgjennomtrengelig konfettianimasjon på skjermen når en ukentlig, 5-timers økt-, time- eller daglig kvote nullstilles."))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Toggle(SpendCopy.settingsToggle, isOn: Binding(
                    get: { model.spendEnabled }, set: { model.setSpendEnabled($0) }))
                    .disabled(model.isDemo)
            } header: {
                Text(SpendCopy.title)
            } footer: {
                Text(SpendCopy.settingsFooter)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Picker(L("Language", "Språk"), selection: $language) {
                    Text(L("Same as system", "Samme som systemet")).tag("")
                    Text(verbatim: "English").tag("en")
                    Text(verbatim: "Norsk bokmål").tag("nb")
                }
            } footer: {
                Text(L("System dialogs, such as the update window, keep the system language.",
                       "Systemdialoger, som oppdateringsvinduet, beholder systemspråket."))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section(L("Updates", "Oppdateringer")) {
                Toggle(L("Check for updates automatically", "Se etter oppdateringer automatisk"), isOn: $automaticallyChecks)
                    .onChange(of: automaticallyChecks) { _, value in
                        UpdateController.shared.automaticallyChecks = value
                    }
                LabeledContent(L("Version", "Versjon") + " " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? L("Development", "Utvikling"))) {
                    Button(L("Check Now", "Se etter nå")) { UpdateController.shared.checkForUpdates() }
                        .disabled(!UpdateController.shared.canCheckForUpdates)
                }
            }
        }
        .formStyle(.grouped)
        .scrollBounceBehavior(.basedOnSize)
        .onAppear {
            loginItem.refresh()
            notifications.refreshStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginItem.refresh()
            notifications.refreshStatus()
        }
    }

    @ViewBuilder private var notificationsFooter: some View {
        Group {
            switch notifications.permissionState {
            case .denied:
                HStack(spacing: 4) {
                    Text(L("Notifications are turned off for OpenQuota in System Settings.",
                           "Varslinger er slått av for OpenQuota i Systeminnstillinger."))
                    Button(L("Open System Settings", "Åpne Systeminnstillinger")) { notifications.openSystemSettings() }
                        .buttonStyle(.link)
                }
            case .unbundled:
                Text(L("Local notifications activate when running the bundled OpenQuota.app.",
                       "Lokale varslinger aktiveres når du kjører den pakkede OpenQuota.app."))
            default:
                Text(L("Sends quiet local alerts only when a fresh reading crosses below the threshold or resets back to full.",
                       "Sender lokale varslinger bare når en fersk måling faller under grensen eller nullstilles tilbake til full."))
            }
        }
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var loginItemFooter: some View {
        Group {
            if let error = loginItem.errorText {
                Text(error)
            } else if loginItem.requiresApproval {
                HStack(spacing: 4) {
                    Text(L("Needs your approval in Login Items.", "Må godkjennes under Påloggingsobjekter."))
                    Button(L("Open System Settings", "Åpne Systeminnstillinger")) { loginItem.openSystemSettings() }
                        .buttonStyle(.link)
                }
            } else {
                Text(L("Starts OpenQuota in the menu bar when you log in.",
                       "Starter OpenQuota i menylinjen når du logger på."))
            }
        }
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var menuBarSelectionChecklist: some View {
        let merges = resolvedStrategy.mergesByProvider
        let activeCount = merges ? selectedProviderSet.count : selectedAccountSet.count
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(merges
                     ? L("Providers to show", "Leverandører å vise")
                     : L("Accounts to show", "Kontoer å vise"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(L("\(activeCount) selected", "\(activeCount) valgt"))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                Spacer()
                Button(L("Select All", "Velg alle")) { selectAllPercentageSources() }
                    .buttonStyle(TidegaugePillButtonStyle(compact: true))
                Button(L("Clear", "Fjern alle")) { clearCurrentSelection() }
                    .buttonStyle(TidegaugePillButtonStyle(compact: true))
                    .disabled(activeCount == 0)
            }

            if model.snapshots.isEmpty && activeCount == 0 {
                Text(L("Add an account to choose what appears in the menu bar.",
                       "Legg til en konto for å velge hva som vises i menylinjen."))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 4)
            } else if merges {
                let groupsByKey = Dictionary(uniqueKeysWithValues: providerGroups.map { ($0.key, $0) })
                let selectedKeys = selectedProviderOrder
                let unselectedGroups = providerGroups.filter { !selectedProviderSet.contains($0.key) }
                VStack(spacing: 0) {
                    ForEach(Array(selectedKeys.enumerated()), id: \.element) { index, key in
                        if index > 0 { CardDivider() }
                        if let group = groupsByKey[key] {
                            providerSelectionRow(
                                group,
                                canMoveUp: index > 0,
                                canMoveDown: index < selectedKeys.count - 1,
                                onMoveUp: { moveProvider(at: index, by: -1) },
                                onMoveDown: { moveProvider(at: index, by: 1) }
                            )
                        } else {
                            unavailableSelectionRow(
                                title: model.providerName(key),
                                isOn: Binding(
                                    get: { selectedProviderSet.contains(key) },
                                    set: { setProviderSelected(key, selected: $0) }
                                )
                            )
                        }
                    }
                    ForEach(Array(unselectedGroups.enumerated()), id: \.element.id) { index, group in
                        if !selectedKeys.isEmpty || index > 0 { CardDivider() }
                        providerSelectionRow(group, canMoveUp: false, canMoveDown: false, onMoveUp: nil, onMoveDown: nil)
                    }
                }
                .card(horizontal: 10, vertical: 4)
            } else {
                let snapshotsByID = Dictionary(uniqueKeysWithValues: model.snapshots.map { ($0.account.id, $0) })
                let selectedIDs = selectedAccountOrder
                let unselectedSnapshots = model.snapshots.filter { !selectedAccountSet.contains($0.account.id) }
                VStack(spacing: 0) {
                    ForEach(Array(selectedIDs.enumerated()), id: \.element) { index, id in
                        if index > 0 { CardDivider() }
                        if let snapshot = snapshotsByID[id] {
                            accountSelectionRow(
                                snapshot,
                                canMoveUp: index > 0,
                                canMoveDown: index < selectedIDs.count - 1,
                                onMoveUp: { moveAccount(at: index, by: -1) },
                                onMoveDown: { moveAccount(at: index, by: 1) }
                            )
                        } else {
                            unavailableSelectionRow(
                                title: id,
                                isOn: Binding(
                                    get: { selectedAccountSet.contains(id) },
                                    set: { setAccountSelected(id, selected: $0) }
                                )
                            )
                        }
                    }
                    ForEach(Array(unselectedSnapshots.enumerated()), id: \.element.account.id) { index, snapshot in
                        if !selectedIDs.isEmpty || index > 0 { CardDivider() }
                        accountSelectionRow(snapshot, canMoveUp: false, canMoveDown: false, onMoveUp: nil, onMoveDown: nil)
                    }
                }
                .card(horizontal: 10, vertical: 4)
            }
        }
        .padding(.vertical, 4)
    }

    private func providerSelectionRow(
        _ group: ProviderGroupOption,
        canMoveUp: Bool,
        canMoveDown: Bool,
        onMoveUp: (() -> Void)?,
        onMoveDown: (() -> Void)?
    ) -> some View {
        let previewItem = MenuBarReading.selectItems(
            from: group.snapshots,
            scope: .allProviders,
            strategy: resolvedStrategy,
            windowFilter: resolvedWindowFilter
        ).first
        let isOn = Binding(
            get: { selectedProviderSet.contains(group.key) },
            set: { setProviderSelected(group.key, selected: $0) }
        )
        return HStack(spacing: 8) {
            Toggle(isOn: isOn) {
                HStack(spacing: 8) {
                    ProviderGlyph(providerID: group.providerID, name: group.name, size: 18)
                    Text(group.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                    if group.snapshots.count > 1 {
                        Text(L("\(group.snapshots.count) accounts", "\(group.snapshots.count) kontoer"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 6)
                }
            }
            .toggleStyle(.checkbox)
            if onMoveUp != nil || onMoveDown != nil {
                reorderControls(canMoveUp: canMoveUp, canMoveDown: canMoveDown, onMoveUp: onMoveUp, onMoveDown: onMoveDown)
            }
            selectionReadingBadge(percentRemaining: previewItem?.percentRemaining, isStale: previewItem?.isStale == true,
                                  mixed: previewItem?.hasMixedFreshness == true)
        }
        .padding(.vertical, 6)
    }

    private func accountSelectionRow(
        _ snapshot: UsageSnapshot,
        canMoveUp: Bool,
        canMoveDown: Bool,
        onMoveUp: (() -> Void)?,
        onMoveDown: (() -> Void)?
    ) -> some View {
        let reading = MenuBarReading.select(from: [snapshot], windowFilter: resolvedWindowFilter)
        let isOn = Binding(
            get: { selectedAccountSet.contains(snapshot.account.id) },
            set: { setAccountSelected(snapshot.account.id, selected: $0) }
        )
        return HStack(spacing: 8) {
            Toggle(isOn: isOn) {
                HStack(spacing: 8) {
                    ProviderGlyph(providerID: snapshot.providerID, name: model.providerName(snapshot.providerID), size: 18)
                    Text(accountTitle(snapshot))
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let email = snapshot.account.email,
                       email.caseInsensitiveCompare(snapshot.account.label ?? "") != .orderedSame {
                        Text(email)
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 6)
                }
            }
            .toggleStyle(.checkbox)
            if onMoveUp != nil || onMoveDown != nil {
                reorderControls(canMoveUp: canMoveUp, canMoveDown: canMoveDown, onMoveUp: onMoveUp, onMoveDown: onMoveDown)
            }
            selectionReadingBadge(percentRemaining: reading?.percentRemaining, isStale: snapshot.isStale)
        }
        .padding(.vertical, 6)
    }

    private func reorderControls(
        canMoveUp: Bool,
        canMoveDown: Bool,
        onMoveUp: (() -> Void)?,
        onMoveDown: (() -> Void)?
    ) -> some View {
        HStack(spacing: 2) {
            Button { onMoveUp?() } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 9.5, weight: .semibold))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(canMoveUp ? .secondary : .quaternary)
            .disabled(!canMoveUp)
            .help(L("Move left in menu bar", "Flytt til venstre i menylinjen"))

            Button { onMoveDown?() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(canMoveDown ? .secondary : .quaternary)
            .disabled(!canMoveDown)
            .help(L("Move right in menu bar", "Flytt til høyre i menylinjen"))
        }
    }

    private func unavailableSelectionRow(title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(L("Unavailable", "Utilgjengelig"))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
        }
        .toggleStyle(.checkbox)
        .padding(.vertical, 6)
    }

    @ViewBuilder private func selectionReadingBadge(percentRemaining: Double?, isStale: Bool, mixed: Bool = false) -> some View {
        if let pct = percentRemaining {
            let fractionUsed = min(max(1 - pct / 100, 0), 1)
            HStack(spacing: 5) {
                Ring(fractionUsed: fractionUsed, lineWidth: 2)
                    .frame(width: 12, height: 12)
                Text("\(Int(pct.rounded()))%" + (mixed ? "*" : ""))
                    .font(.system(size: 11.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Tokens.healthColor(fractionUsed: fractionUsed, colorScheme: colorScheme))
                    .frame(width: 42, alignment: .trailing)
            }
            .opacity(isStale ? 0.65 : 1)
            .help(mixed ? L("Includes saved and current readings", "Inkluderer lagrede og ferske målinger")
                        : isStale ? L("Saved reading", "Lagret måling") : L("Current reading", "Fersk måling"))
        } else {
            Text(L("No %", "Ingen %"))
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .frame(width: 53, alignment: .trailing)
        }
    }

    private func moveProvider(at index: Int, by delta: Int) {
        var list = selectedProviderOrder
        let target = index + delta
        guard list.indices.contains(index), list.indices.contains(target) else { return }
        list.swapAt(index, target)
        storedSelectedProviders = MenuBarSelectionCodec.encode(list)
    }

    private func moveAccount(at index: Int, by delta: Int) {
        var list = selectedAccountOrder
        let target = index + delta
        guard list.indices.contains(index), list.indices.contains(target) else { return }
        list.swapAt(index, target)
        storedSelectedAccounts = MenuBarSelectionCodec.encode(list)
    }

    private func setProviderSelected(_ key: String, selected: Bool) {
        var list = selectedProviderOrder
        if selected {
            if !list.contains(key) { list.append(key) }
        } else {
            list.removeAll { $0 == key }
        }
        storedSelectedProviders = MenuBarSelectionCodec.encode(list)
    }

    private func setAccountSelected(_ id: String, selected: Bool) {
        var list = selectedAccountOrder
        if selected {
            if !list.contains(id) { list.append(id) }
        } else {
            list.removeAll { $0 == id }
        }
        storedSelectedAccounts = MenuBarSelectionCodec.encode(list)
    }

    private func selectAllPercentageSources() {
        if resolvedStrategy.mergesByProvider {
            let keys = providerGroups
                .filter { $0.snapshots.contains { MenuBarReading.select(from: [$0], windowFilter: resolvedWindowFilter) != nil } }
                .map(\.key)
            storedSelectedProviders = MenuBarSelectionCodec.encode(keys)
        } else {
            let ids = model.snapshots
                .filter { MenuBarReading.select(from: [$0], windowFilter: resolvedWindowFilter) != nil }
                .map(\.account.id)
            storedSelectedAccounts = MenuBarSelectionCodec.encode(ids)
        }
    }

    private func clearCurrentSelection() {
        if resolvedStrategy.mergesByProvider {
            storedSelectedProviders = MenuBarSelectionCodec.encode([])
        } else {
            storedSelectedAccounts = MenuBarSelectionCodec.encode([])
        }
    }

    private func ensureInitialSelection(for strategy: MenuBarMultiAccountStrategy) {
        if strategy.mergesByProvider {
            guard selectedProviderOrder.isEmpty else { return }
            let keys = providerGroups
                .filter { $0.snapshots.contains { MenuBarReading.select(from: [$0], windowFilter: resolvedWindowFilter) != nil } }
                .map(\.key)
            storedSelectedProviders = MenuBarSelectionCodec.encode(keys)
        } else {
            guard selectedAccountOrder.isEmpty else { return }
            let ids = model.snapshots
                .filter { MenuBarReading.select(from: [$0], windowFilter: resolvedWindowFilter) != nil }
                .map(\.account.id)
            storedSelectedAccounts = MenuBarSelectionCodec.encode(ids)
        }
    }

    private func syncSelectionAcrossStrategyChange(to next: MenuBarMultiAccountStrategy) {
        if next.mergesByProvider {
            guard selectedProviderOrder.isEmpty else { return }
            var derived: [String] = []
            let byID = Dictionary(uniqueKeysWithValues: model.snapshots.map { ($0.account.id, $0) })
            for id in selectedAccountOrder {
                guard let snapshot = byID[id] else { continue }
                let key = MenuBarReading.canonicalProviderKey(snapshot.providerID)
                if !derived.contains(key) { derived.append(key) }
            }
            if derived.isEmpty {
                ensureInitialSelection(for: next)
            } else {
                storedSelectedProviders = MenuBarSelectionCodec.encode(derived)
            }
        } else {
            guard selectedAccountOrder.isEmpty else { return }
            var derived: [String] = []
            for key in selectedProviderOrder {
                let matching = model.snapshots.filter {
                    MenuBarReading.canonicalProviderKey($0.providerID) == key
                        && MenuBarReading.select(from: [$0], windowFilter: resolvedWindowFilter) != nil
                }
                for snapshot in matching where !derived.contains(snapshot.account.id) {
                    derived.append(snapshot.account.id)
                }
            }
            if derived.isEmpty {
                ensureInitialSelection(for: next)
            } else {
                storedSelectedAccounts = MenuBarSelectionCodec.encode(derived)
            }
        }
    }

    private func accountTitle(_ snapshot: UsageSnapshot) -> String {
        let provider = model.providerName(snapshot.providerID)
        let label = snapshot.account.label ?? L("Default", "Standard")
        let duplicates = model.snapshots.filter {
            $0.providerID == snapshot.providerID && $0.account.label == snapshot.account.label
        }.count > 1
        return "\(provider) · \(label)" + (duplicates ? " · \(snapshot.account.id.suffix(8))" : "")
    }
}
#endif
