#if os(macOS)
import AppKit
import Foundation
import Observation
import OpenQuotaCore

@MainActor @Observable
final class AppModel {
    private(set) var snapshots: [UsageSnapshot] = []
    private(set) var refreshing = false
    private(set) var retryingAccounts: Set<String> = []
    private(set) var refreshSchedule: RefreshSchedule?
    static let healthSelection = "account-health"
    var requestedAccountID: String?
    private(set) var providers: [any UsageProvider] = []
    var accountWarning: String? {
        let count = snapshots.filter { $0.healthIssue != nil }.count
        guard count > 0 else { return nil }
        return count == 1 ? L("1 account needs attention", "1 konto trenger tilsyn")
            : L("\(count) accounts need attention", "\(count) kontoer trenger tilsyn")
    }

    func automaticRetry(for snapshot: UsageSnapshot) -> Date? {
        let connection = subscriptionConnections.first { $0.accountID == snapshot.account.id }
        return refreshSchedule?.nextRetry(for: snapshot, connection: connection)
    }

    private(set) var profiles: [LocalAccountProfile] = []
    private(set) var subscriptionConnections: [SubscriptionConnection] = []
    private(set) var statusMessage: String?
    /// Auto-detected local providers the user chose not to see.
    private(set) var hiddenProviderIDs = Set(UserDefaults.standard.stringArray(forKey: AppModel.hiddenProvidersKey) ?? [])
    /// Display names of hidden providers that are still installed.
    private(set) var hiddenProviderNames: [String: String] = [:]
    /// The user's account order from Settings → Accounts (`AccountOrder` keys).
    /// Empty until they first reorder; then the popover and Overview follow it.
    private(set) var accountOrder = UserDefaults.standard.stringArray(forKey: AppModel.accountOrderKey) ?? []
    /// Local profiles' account ids are hashed from what the profile finds;
    /// this maps them back to their sidebar row for ordering.
    private(set) var profileKeyByAccountID: [String: String] = [:]
    private var orderedAccountIDs: Set<String> = []
    // A nil owner belongs to Add Account, never to an existing connection.
    private var codexLoginOwner: UUID?
    private var codexLoginStatus: String?
    private(set) var codexLoginBusy = false

    func codexStatus(for owner: UUID?) -> String? {
        codexLoginOwner == owner ? codexLoginStatus : nil
    }

    func signingIn(_ owner: UUID?) -> Bool {
        codexLoginBusy && codexLoginOwner == owner
    }
    enum SettingsTab: Hashable { case overview, accounts, history, activity, general }

    let isDemo: Bool
    /// Set by the popover so Settings opens straight into the Add Account sheet.
    var requestsAddAccount = false
    /// Set by the popover so Settings switches directly to a requested tab.
    var requestedSettingsTab: SettingsTab?
    private(set) var spendEnabled = UserDefaults.standard.bool(forKey: "localSpendEnabled")
    private(set) var spend = SpendSummary()
    private(set) var spendScanning = false
    private(set) var usageImportFolder = UserDefaults.standard.url(forKey: "usageImportFolder")
    private(set) var usageSyncFolder = UserDefaults.standard.url(forKey: "usageSyncFolder")
    private(set) var syncHistory = UserDefaults.standard.bool(forKey: "usageSyncHistory")
    private(set) var overlappingDays = 0
    private(set) var claudeDesktopHistory = UserDefaults.standard.bool(forKey: "claudeDesktopHistory")
    private(set) var claudeBackupURLs = (UserDefaults.standard.stringArray(forKey: "claudeBackupPaths") ?? [])
        .map { URL(fileURLWithPath: $0) }
    private(set) var claudeCoverage = ClaudeCoverage()
    private(set) var usageDeviceName = UserDefaults.standard.string(forKey: "usageDeviceName") ?? ""
    private(set) var usageDevices: [UUID: String] = [:]
    private(set) var syncProblems = 0
    private(set) var syncReceived: [UUID: Date] = [:]
    private(set) var syncMissing: [UUID: Int] = [:]
    private(set) var syncDuplicates = 0
    private var byDevice: [UUID: SpendHistory] = [:]
    var usageDevice: UUID?
    var requestedCost: SpendHistoryRange?
    var localDevice: UUID? { UserDefaults.standard.string(forKey: "usageDeviceID").flatMap(UUID.init(uuidString:)) }
    var usageHistory: SpendHistory { history(for: usageDevice) }
    func history(for usageDevice: UUID?) -> SpendHistory {
        guard let usageDevice else { return spendHistory }
        return byDevice[usageDevice] ?? spendHistory.filtered(device: usageDevice)
    }
    var usageIncomplete: Bool {
        spend.isPartial || spend.pendingFiles > 0 || spend.pricingUnavailable || spend.importUnavailable
            || syncProblems > 0 || localOnlyDays > 0 || (usageSyncFolder != nil && usageDevices.isEmpty)
    }
    var overviewSpend: SpendSummary {
        var result = spend
        if !usageDevices.isEmpty {
            result.days = usageHistory.rows.map {
                SpendDay(date: $0.date, provider: $0.provider, source: $0.source, model: $0.model, total: $0.total)
            }
            result.hasLogs = !result.days.isEmpty || (spend.hasLogs && (usageDevice == nil || usageDevice == localDevice))
        }
        result.isPartial = usageIncomplete
        return result
    }
    private(set) var localOnlyDays = 0
    /// Combined history lives only in memory. Overview always uses the local summary.
    private(set) var spendHistory = SpendHistory()
    /// Reads logs into usage.sqlite: files already read, recent requests, daily totals.
    let spendScanner = LocalSpendScanner(
        databaseURL: AppModel.appSupportDir.appendingPathComponent("usage.sqlite"))
    private nonisolated let spendTask = TaskBox()
    private var spendGeneration: UInt64 = 0

    private let store = SnapshotStore()
    private var scheduler: RefreshScheduler?
    // `nonisolated let` survives deinit; @Observable bars it on `var`, so the
    // task lives in a Sendable box deinit can cancel from any context.
    private nonisolated let observeTask = TaskBox()
    private let cache = SnapshotCache(url: AppModel.appSupportDir.appendingPathComponent("snapshots.json"))
    private let settings = AppSettings()
    private let http = URLSessionHTTPClient()
    private let credentials = KeychainCredentialStore()
    private let profileStore = LocalAccountProfileStore(
        url: AppModel.appSupportDir.appendingPathComponent("profiles.json"))
    let subscriptionStore = SubscriptionConnectionStore(
        url: AppModel.appSupportDir.appendingPathComponent("connections.json"))
    private let claudeCLIRefreshRequests = ClaudeCLIRefreshRequests()
    private let antigravityCLIRefreshRequests = AntigravityCLIRefreshRequests()
    private var statusLineReadingDates: [String: Date] = [:]
    private var codexLoginTask: Task<Void, Never>?
    private var codexLoginGeneration: UInt64 = 0

    init() {
        isDemo = ProcessInfo.processInfo.arguments.contains("--demo")
        if isDemo {
            snapshots = DemoSnapshots.all
            spendEnabled = true
            let sample = Self.demoSpend()
            spend = sample.summary
            spendHistory = SpendHistory(days: spend.days, hours: sample.hours)
            claudeCoverage = ClaudeCoverage(history: spendHistory)
            return
        }
        // 0.2.0 kept history in a JSON file; the database replaces it and
        // rebuilds from the logs.
        try? FileManager.default.removeItem(at: Self.appSupportDir.appendingPathComponent("spend-history.json"))
        let scanner = spendScanner
        spendTask.task = Task { [weak self] in
            let days = await scanner.savedDays()
            let caches = (try? await scanner.savedClaudeCaches()) ?? []
            let partialDays = (try? await scanner.savedClaudePartialDays()) ?? []
            guard !Task.isCancelled, let self, self.spendHistory.isEmpty else { return }
            self.spendHistory = SpendHistory(days: days)
            self.claudeCoverage = ClaudeCoverage(history: self.spendHistory, caches: caches, partialDays: partialDays)
        }
        let cached = cache.load().mapValues { snapshot in
            var stale = snapshot
            stale.isStale = true
            return stale
        }
        snapshots = ordered(cached.values)
        rebuildProviders()
        claudeCLIRefreshRequests.restoreFailures(from: cached, connections: subscriptionConnections)
        let scheduler = RefreshScheduler(providers: providers, store: store)
        self.scheduler = scheduler
        observeTask.task = Task { [weak self, store] in
            await store.restore(cached)
            await scheduler.start()
            while !Task.isCancelled {
                await self?.pullFromStore()
                do { try await Task.sleep(for: .seconds(2)) }
                catch { break }
            }
            await scheduler.stop()
        }
    }

    deinit {
        observeTask.task?.cancel()
        spendTask.task?.cancel()
    }

    nonisolated static var appSupportDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!.appendingPathComponent("openquota", isDirectory: true)
    }

    /// Provider, label and id, then the user's own order on top. An account
    /// without a place of its own (e.g. a Claude Desktop card) follows its
    /// profile or provider row, else goes last.
    private func ordered(_ values: some Sequence<UsageSnapshot>) -> [UsageSnapshot] {
        let natural = values.sorted {
            ($0.providerID, $0.account.label ?? "", $0.account.id)
                < ($1.providerID, $1.account.label ?? "", $1.account.id)
        }
        return AccountOrder.apply(accountOrder, to: natural) {
            [$0.account.id, profileKeyByAccountID[$0.account.id], AccountOrder.providerKey($0.providerID)]
                .compactMap { $0 }
        }
    }

    /// Asks each local profile which accounts it reports. Runs only when the
    /// set of accounts changes, and reads only local credential files.
    private func refreshProfileKeys(for accountIDs: Set<String>) async {
        guard accountIDs != orderedAccountIDs else { return }
        orderedAccountIDs = accountIDs
        var map: [String: String] = [:]
        for case let provider as ProfiledProvider in providers {
            for account in (try? await provider.accounts()) ?? [] {
                map[account.account.id] = AccountOrder.profileKey(provider.profile.id)
            }
        }
        profileKeyByAccountID = map
    }

    static let accountOrderKey = "accountOrder"

    func setAccountOrder(_ keys: [String]) {
        guard !isDemo, keys != accountOrder else { return }
        accountOrder = keys
        UserDefaults.standard.set(keys, forKey: Self.accountOrderKey)
        snapshots = ordered(snapshots)
    }

    private func pullFromStore() async {
        refreshSpend()
        await refreshChangedStatusLineReadings()
        await store.markStale(olderThan: 300)
        let state = await store.state()
        let schedule = await scheduler?.schedule
        if refreshSchedule != schedule { refreshSchedule = schedule }
        await refreshProfileKeys(for: Set(state.snapshots.keys))
        let updated = ordered(state.snapshots.values)
        refreshing = state.isRefreshing
        if !isDemo {
            ConfettiController.shared.evaluate(snapshots: updated, providerName: providerName(_:))
        }
        guard snapshots != updated else { return }
        snapshots = updated
        if !isDemo {
            NotificationController.shared.evaluate(snapshots: updated, providerName: providerName(_:))
        }
        do { try cache.save(state.snapshots) }
        catch { statusMessage = L("Couldn't save usage cache: \(error.localizedDescription)", "Kunne ikke lagre bruksbufferen: \(error.localizedDescription)") }
    }

    /// Collects modification dates for every local status-line reading file
    /// (both `reading.json` and any tagged Claude reading files).
    private func currentStatusLineReadingDates() -> [String: Date] {
        var dates: [String: Date] = [:]
        for connection in subscriptionConnections
        where connection.kind == .antigravityStatusLine || connection.kind == .claudeStatusLine {
            guard let dir = try? subscriptionStore.appOwnedDirectory(for: connection.id),
                  let files = try? FileManager.default.contentsOfDirectory(
                      at: dir, includingPropertiesForKeys: [.contentModificationDateKey],
                      options: [.skipsHiddenFiles]) else { continue }
            for file in files
            where file.pathExtension == "json"
                && file.lastPathComponent != "bridge-metadata.json"
                && file.lastPathComponent != "cli-reading.json" {
                if let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
                   let modified = attrs[.modificationDate] as? Date {
                    dates[file.path] = modified
                }
            }
        }
        return dates
    }

    /// Picks up newly written local status-line readings within seconds instead
    /// of waiting for the 5-minute scheduled refresh pass. Never invokes CLIs
    /// or makes network requests — only re-reads the specific changed local
    /// reading file using the status-line provider's own discovered account
    /// descriptor so untouched connections are never refreshed.
    private func refreshChangedStatusLineReadings() async {
        guard !isDemo, let scheduler else { return }
        let current = currentStatusLineReadingDates()
        let changedPaths = current.compactMap { path, modified in
            statusLineReadingDates[path] != modified ? path : nil
        }
        statusLineReadingDates = current
        guard !changedPaths.isEmpty else { return }

        var targetAccountIDsByKind: [SubscriptionConnectionKind: Set<String>] = [:]
        for path in changedPaths {
            let fileURL = URL(fileURLWithPath: path)
            let dirPath = fileURL.deletingLastPathComponent().path
            let fileName = fileURL.lastPathComponent
            guard let connection = subscriptionConnections.first(where: {
                ($0.kind == .antigravityStatusLine || $0.kind == .claudeStatusLine)
                    && (try? subscriptionStore.appOwnedDirectory(for: $0.id).path) == dirPath
            }) else { continue }
            let accountID = fileName == "reading.json"
                ? connection.accountID
                : AccountIdentity.makeID(
                    providerID: connection.kind.providerID,
                    identityKey: "\(connection.id.uuidString.lowercased())#\(fileName)")
            targetAccountIDsByKind[connection.kind, default: []].insert(accountID)
        }

        for (kind, targetIDs) in targetAccountIDsByKind {
            let provider: (any UsageProvider)? = switch kind {
            case .antigravityStatusLine:
                providers.first { $0 is AntigravityStatusLineProvider }
            case .claudeStatusLine:
                providers.first { $0 is ClaudeStatusLineProvider }
            case .codexAppServer:
                nil
            }
            guard let provider, let accounts = try? await provider.accounts() else { continue }
            for account in accounts where targetIDs.contains(account.account.id) {
                await scheduler.refresh(provider: provider, account: account)
            }
        }
    }

    /// Launches interactive `agy` in macOS Terminal so its official `statusLine`
    /// hook emits a fresh quota reading. Never runs `agy -p` headless mode.
    func openAntigravityTerminal(for connection: SubscriptionConnection? = nil) {
        guard !isDemo else { return }
        let targetConnection = connection
            ?? subscriptionConnections.first { $0.kind == .antigravityStatusLine }
        let executable = AntigravityCLIStatus.resolveExecutable()?.path
        let script = AntigravityCLIStatus.interactiveLaunchScript(
            executablePath: executable,
            configurationDirectory: targetConnection?.directory)
        let terminalURL = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("openquota-agy-\(UUID().uuidString).command")
        do {
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: scriptURL.path)
            NSWorkspace.shared.open(
                [scriptURL],
                withApplicationAt: terminalURL,
                configuration: NSWorkspace.OpenConfiguration())
        } catch {
            NSWorkspace.shared.open(terminalURL)
        }
    }

    private func rebuildProviders() {
        do { profiles = try profileStore.profiles() }
        catch { statusMessage = L("Couldn't load account profiles: \(error.localizedDescription)", "Kunne ikke laste kontoprofiler: \(error.localizedDescription)") }
        do { subscriptionConnections = try subscriptionStore.connections() }
        catch { statusMessage = L("Couldn't load subscription connections", "Kunne ikke laste abonnementstilkoblinger") }
        var customSpecs: [ProviderSpec] = []
        do { customSpecs = try settings.userSpecs() }
        catch { statusMessage = L("Couldn't load custom providers: \(error.localizedDescription)", "Kunne ikke laste egne leverandører: \(error.localizedDescription)") }
        let registry = ProviderRegistry(
            http: http, credentials: credentials, extraSpecs: customSpecs)
        providers = registry.providers
        if subscriptionConnections.contains(where: { $0.kind == .claudeStatusLine }) {
            providers.append(ClaudeStatusLineProvider(
                connections: subscriptionConnections,
                store: subscriptionStore,
                refreshRequests: claudeCLIRefreshRequests))
        }
        if subscriptionConnections.contains(where: { $0.kind == .codexAppServer }) {
            providers.append(CodexUsageProvider(
                connections: subscriptionConnections,
                store: subscriptionStore))
        }
        if subscriptionConnections.contains(where: { $0.kind == .antigravityStatusLine }) {
            providers.append(AntigravityStatusLineProvider(
                connections: subscriptionConnections,
                store: subscriptionStore,
                refreshRequests: antigravityCLIRefreshRequests))
        }
        // Seed known reading mtimes so startup doesn't double-refresh already-loaded files,
        // while any new status-line write immediately triggers a local reload.
        statusLineReadingDates = currentStatusLineReadingDates()
        for profile in profiles {
            guard let path = Self.credentialPaths[profile.providerID] else { continue }
            let files = LocalCredentialFiles(
                overridePaths: [path: URL(fileURLWithPath: profile.credentialPath)])
            if let base = Adapters.all(http: http, credentials: credentials, files: files)
                .first(where: { $0.id == profile.providerID }) {
                providers.append(ProfiledProvider(profile: profile, base: base))
            }
        }
            // Hidden detected providers are dropped before refresh, so they are
        // never queried and their cards disappear on the next pass.
        let hidden = providers.filter { Self.isDetectedLocal($0) && hiddenProviderIDs.contains($0.id) }
        hiddenProviderNames = Dictionary(hidden.map { ($0.id, $0.displayName) }) { first, _ in first }
        providers.removeAll { Self.isDetectedLocal($0) && hiddenProviderIDs.contains($0.id) }
    }

    static var codexConnectedStatus: String { L("Codex account connected.", "Codex-kontoen er koblet til.") }

    static let credentialPaths: [String: String] = [
        "grok": ".grok/auth.json", "opencode": ".local/share/opencode/auth.json",
        "devin": ".local/share/devin/credentials.toml",
    ]

    /// A retry in Accounts must not trigger paid CLI probes on other logins.
    func retry(_ connection: SubscriptionConnection) {
        let id = connection.accountID
        guard !isDemo, let scheduler, subscriptionConnections.contains(connection),
              !signingIn(connection.id), retryingAccounts.insert(id).inserted else { return }
        if codexLoginOwner == connection.id { codexLoginStatus = nil }
        Task {
            defer { retryingAccounts.remove(id) }
            if connection.kind == .codexAppServer {
                await scheduler.waitForRefresh(accountID: id)
            }
            let provider: (any UsageProvider)? = switch connection.kind {
            case .codexAppServer: providers.first { $0 is CodexUsageProvider }
            case .claudeStatusLine: providers.first { $0 is ClaudeStatusLineProvider }
            case .antigravityStatusLine: providers.first { $0 is AntigravityStatusLineProvider }
            }
            guard let provider, let accounts = try? await provider.accounts(),
                  let account = accounts.first(where: { $0.id == id }),
                  subscriptionConnections.contains(connection) else { return }
            if connection.kind == .claudeStatusLine, connection.cliUsageCheck == true {
                claudeCLIRefreshRequests.request(accountID: id)
            }
            if connection.kind == .antigravityStatusLine, connection.cliUsageCheck == true {
                antigravityCLIRefreshRequests.request(accountID: id)
            }
            await scheduler.refresh(provider: provider, account: account)
            await pullFromStore()
        }
    }

    func retryLocal(providerID: String, key: String, accountID: String?) async throws {
        guard !isDemo, let scheduler, retryingAccounts.insert(key).inserted else { return }
        defer { retryingAccounts.remove(key) }
        if let accountID { await scheduler.waitForRefresh(accountID: accountID) }
        func matches(_ provider: any UsageProvider) -> Bool {
            guard provider.id == providerID else { return false }
            if let profile = provider as? ProfiledProvider {
                return AccountOrder.profileKey(profile.profile.id) == key
            }
            return Self.isDetectedLocal(provider) && AccountOrder.providerKey(providerID) == key
        }
        guard let provider = providers.first(where: { matches($0) }) else { return }
        guard let account = try await provider.localAccountForRetry(id: accountID) else {
            throw ProviderError.badResponse(L(
                "This local account is unavailable. Check the selected sign-in and try again.",
                "Den lokale kontoen er utilgjengelig. Sjekk den valgte påloggingen og prøv igjen."))
        }
        guard providers.contains(where: { matches($0) }) else { return }
        if let accountID, accountID != account.id {
            await store.remove(accountID: accountID)
        }
        await scheduler.refresh(provider: provider, account: account)
        await pullFromStore()
    }

    func refreshNow() {
        guard !isDemo else { return }
        claudeCLIRefreshRequests.request()
        antigravityCLIRefreshRequests.request()
        refreshSpend(force: true)
        Task {
            await scheduler?.refreshAll(force: true)
            await pullFromStore()
        }
    }

    private func configurationChanged() {
        rebuildProviders()
        spendGeneration &+= 1
        spendTask.task?.cancel()
        spendScanning = false
        refreshSpend(force: true)
        let updated = providers
        Task {
            await scheduler?.setProviders(updated)
            await scheduler?.refreshAll(force: true)
            await pullFromStore()
        }
    }

    func setSpendEnabled(_ enabled: Bool) {
        guard !isDemo else { return }
        spendGeneration &+= 1
        spendTask.task?.cancel()
        if !enabled { clearUsageDevices() }
        spendEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "localSpendEnabled")
        spend = SpendSummary()
        spendScanning = false
        // Turning off stops reading logs; saved history stays until deleted.
        refreshSpend(force: true)
    }

    private func clearUsageDevices() {
        if !usageDevices.isEmpty {
            spendHistory = SpendHistory(days: spend.days)
            claudeCoverage = ClaudeCoverage(history: spendHistory, caches: spend.claudeCaches,
                                            problems: spend.claudeProblems, partialDays: spend.partialClaudeDays)
        }
        overlappingDays = 0
        usageDevices = [:]
        byDevice = [:]
        usageDevice = nil
        syncReceived = [:]
        syncMissing = [:]
        syncDuplicates = 0
        syncProblems = 0
        localOnlyDays = 0
    }

    func configureClaudeHistory(includeDesktop: Bool, backups: [URL]) {
        guard !isDemo, spendEnabled else { return }
        claudeDesktopHistory = includeDesktop
        claudeBackupURLs = backups
        UserDefaults.standard.set(includeDesktop, forKey: "claudeDesktopHistory")
        UserDefaults.standard.set(backups.map(\.path), forKey: "claudeBackupPaths")
        refreshUsage()
    }

    func configureUsage(imports: URL?, sync: URL?, name: String, includeHistory: Bool) {
        guard !isDemo else { return }
        let defaults = UserDefaults.standard
        let id = defaults.string(forKey: "usageDeviceID").flatMap(UUID.init(uuidString:)) ?? UUID()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        usageDeviceName = trimmed.isEmpty ? "Mac \(id.uuidString.prefix(5))" : String(trimmed.prefix(64))
        usageSyncFolder = sync
        syncHistory = sync != nil && includeHistory
        defaults.set(syncHistory, forKey: "usageSyncHistory")
        usageImportFolder = imports
        defaults.set(id.uuidString, forKey: "usageDeviceID")
        defaults.set(usageDeviceName, forKey: "usageDeviceName")
        defaults.set(sync, forKey: "usageSyncFolder")
        defaults.set(imports, forKey: "usageImportFolder")
        clearUsageDevices()
        refreshUsage()
    }

    func refreshUsage() {
        spendGeneration &+= 1
        spendTask.task?.cancel()
        spendScanning = false
        refreshSpend(force: true)
    }

    func usageDeviceLabel(_ id: UUID) -> String {
        if id == UsageSync.shared { return L("Multiple Macs", "Flere Macer") }
        if id == localDevice { return SpendCopy.thisMac }
        let name = usageDevices[id] ?? "Mac"
        return "\(name) · \(id.uuidString.prefix(5))"
    }

    func recheckLogs() {
        refreshSpend(force: true, recheckUnreadable: true)
    }

    private func refreshSpend(force: Bool = false, recheckUnreadable: Bool = false) {
        guard spendEnabled, !isDemo, !spendScanning else { return }
        if !force, let updated = spend.scannedAt, Date().timeIntervalSince(updated) < 300 { return }
        spendScanning = true
        let generation = spendGeneration
        let sources = SpendLogSource.localSources(connections: subscriptionConnections)
        let recovery = ClaudeHistoryOptions(includeDesktop: claudeDesktopHistory, backups: claudeBackupURLs)
        let scanner = spendScanner
        spendTask.task = Task { [weak self] in
            let imports = self?.usageImportFolder
            let sync = self?.usageSyncFolder.flatMap { folder -> UsageSync? in
                guard let id = UserDefaults.standard.string(forKey: "usageDeviceID").flatMap(UUID.init(uuidString:))
                else { return nil }
                return UsageSync(folder: folder, id: id, name: self?.usageDeviceName ?? "",
                                 includeHistory: self?.syncHistory == true)
            }
            await scanner.preparePricing(.current())
            guard !Task.isCancelled else { return }
            let summary = await scanner.scan(sources: sources, importFolder: imports, claude: recovery,
                                             retainHistory: sync?.includeHistory == true,
                                             recheckUnreadable: recheckUnreadable)
            guard !Task.isCancelled else { return }
            let ready = summary.pendingFiles == 0 && !summary.pricingUnavailable
            let report = try? await scanner.timeline(sync: ready ? sync : nil)
            let fallback = report == nil && sync != nil ? try? await scanner.timeline(sync: nil) : nil
            guard !Task.isCancelled, let self, self.spendEnabled, self.spendGeneration == generation else { return }
            self.spend = summary
            self.spendHistory = report?.history ?? fallback?.history ?? SpendHistory(days: summary.days)
            self.usageDevices = report?.devices ?? [:]
            self.byDevice = report?.byDevice ?? [:]
            self.syncReceived = report?.received ?? [:]
            self.syncMissing = report?.missing ?? [:]
            self.syncDuplicates = report?.duplicates ?? 0
            if let id = self.usageDevice, self.usageDevices[id] == nil { self.usageDevice = nil }
            self.syncProblems = report?.unavailableFiles ?? (sync == nil ? 0 : 1)
            self.localOnlyDays = report?.localOnlyDays ?? 0
            self.overlappingDays = report?.overlappingDays ?? 0
            self.claudeCoverage = ClaudeCoverage(history: self.spendHistory, caches: summary.claudeCaches,
                problems: summary.claudeProblems, partialDays: summary.partialClaudeDays.union(report?.partialClaudeDays ?? []),
                incomplete: summary.pendingFiles > 0 || self.syncProblems > 0 || summary.pricingUnavailable || report == nil)
            self.spendScanning = false
            UsageSpendingAlerts.evaluate(history: self.spendHistory, partial: self.usageIncomplete || report == nil)
            // Catching up on older logs: keep going in short passes.
            if summary.pendingFiles > 0 {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, self.spendGeneration == generation else { return }
                self.refreshSpend(force: true)
            }
        }
    }

    /// Deletes the saved daily totals. The next scan rebuilds what the logs
    /// still hold.
    func deleteSpendHistory() {
        guard !isDemo else { return }
        clearUsageDevices()
        spendHistory = SpendHistory()
        claudeCoverage = ClaudeCoverage()
        spendGeneration &+= 1
        spendTask.task?.cancel()
        spend = SpendSummary()
        spendScanning = false
        let scanner = spendScanner
        spendTask.task = Task { [weak self] in
            await scanner.deleteAll()
            guard !Task.isCancelled else { return }
            self?.refreshSpend(force: true)
        }
    }

    /// A readable name for a usage source, plus the account email when known.
    func spendSourceName(_ key: String) -> (name: String, email: String?) {
        guard let source = SpendSource(key: key) else { return (key, nil) }
        let title = HistoryPane.name(source.provider)
        if source.folder == "import" { return ("\(title) · Import", nil) }
        if source.folder == "shared" { return ("\(title) · \(usageDeviceLabel(UsageSync.shared))", nil) }
        if source.folder.hasPrefix("peer-"),
           let id = UUID(uuidString: String(source.folder.dropFirst(5).prefix(36))) {
            return ("\(title) · \(usageDeviceLabel(id)) · \(source.folder.suffix(4))", nil)
        }
        if source.folder.contains("/.t3/") {
            return ("\(title) · T3 · \((source.folder as NSString).deletingLastPathComponent.components(separatedBy: "/").last ?? "")", nil)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let connection = subscriptionConnections.first {
            URL(fileURLWithPath: $0.directory).standardizedFileURL.path == source.folder
        }
        let email = connection.flatMap { connection in
            snapshots.first { $0.account.id == connection.accountID }?.account.email
        }
        switch source.provider {
        case .claude:
            if source.app == "cowork" { return ("Claude Cowork", nil) }
            if source.app == "claude-desktop", source.folder.hasSuffix("/claude-code-sessions") {
                return ("Claude Desktop", nil)
            }
            let app: String = switch source.app {
            case "claude-desktop": "Claude Desktop"
            case "cli", "": "Claude CLI"
            case "claude-vscode": "Claude · VS Code"
            case let other where other.hasPrefix("sdk"): "Claude · Agent SDK"
            case let other: "Claude · \(other)"
            }
            if source.folder == home + "/.claude" {
                // Desktop signs in on its own; only the CLI uses this folder's login.
                guard source.app != "claude-desktop" else { return (app, nil) }
                if case .signedIn(let folderEmail) = ClaudeProfileStatus.check(configDirectory: source.folder) {
                    return (app, folderEmail ?? email)
                }
                return (app, email)
            }
            let label = connection?.label ?? (source.folder as NSString).lastPathComponent
            return ("\(app) · \(label)", email)
        case .codex:
            if source.folder == home + "/.codex" { return ("Codex", nil) }
            return ("Codex · \(connection?.label ?? (source.folder as NSString).lastPathComponent)", email)
        case .opencode: return ("OpenCode", nil)
        case .vibe: return ("Mistral Vibe", nil)
        case .copilot: return ("Copilot CLI", nil)
        case .antigravity:
            if let connection, connection.kind == .antigravityStatusLine {
                let base = L("Antigravity CLI (experimental)", "Antigravity CLI (eksperimentell)")
                if (source.folder as NSString).lastPathComponent == "antigravity-cli" {
                    return (base, email)
                }
                return ("\(base) · \(connection.label)", email)
            }
            if (source.folder as NSString).lastPathComponent == "antigravity-cli" {
                return (L("Antigravity CLI (experimental)", "Antigravity CLI (eksperimentell)"), nil)
            }
            return (L("Antigravity app (experimental)", "Antigravity-appen (eksperimentell)"), nil)
        default: return (title, nil)
        }
    }

    private static func demoSpend() -> (summary: SpendSummary, hours: [SpendDay]) {
        var summary = SpendSummary()
        let now = Date()
        summary.scannedAt = now
        summary.hasLogs = true
        let tools: [(SpendProvider, String, Int)] = [
            (.claude, "claude-opus-5-5", 1), (.codex, "gpt-6.3-astra", 3), (.antigravity, "gemini-4-neon", 4)
        ]
        var hours: [SpendDay] = []
        for hour in 0..<72 {
            let date = now.addingTimeInterval(-3600 * Double(hour))
            for (provider, model, weight) in tools {
                let units = (hour * (weight + 1) % 11 + 1) * weight
                var total = SpendTotal()
                total.inputTokens = 1_200 * units
                total.cacheReadTokens = 27_000 * units
                total.cacheWriteTokens = 355 * units
                total.outputTokens = 680 * units
                total.estimatedUSD = Double(units) * 0.029
                total.savingsUSD = Double(units) * 0.11
                total.pricedEvents = units
                total.sessions.insert(weight * 100 + hour / 3)
                let source = SpendSource(provider: provider, folder: "Demo", app: "").key
                if hour < 24 {
                    let start = Calendar.current.dateInterval(of: .hour, for: date)!.start
                    hours.append(SpendDay(date: start, provider: provider, source: source, model: model, total: total))
                }
                let day = Calendar.current.startOfDay(for: date)
                if let i = summary.days.firstIndex(where: { $0.date == day && $0.provider == provider }) {
                    summary.days[i].total.add(total)
                } else {
                    summary.days.append(SpendDay(date: day, provider: provider, source: source, model: model, total: total))
                }
            }
        }
        return (summary, hours)
    }

    func addProfile(providerID: String, label: String, path: String) throws {
        guard !isDemo else { return }
        try profileStore.add(providerID: providerID, label: label, credentialPath: path)
        configurationChanged()
    }

    func removeProfile(id: String) throws {
        guard !isDemo else { return }
        try profileStore.remove(id: id)
        configurationChanged()
    }

    func setClaudeCLIUsageCheck(_ enabled: Bool, for connection: SubscriptionConnection) throws {
        guard !isDemo else { return }
        try subscriptionStore.setCLIUsageCheck(enabled, for: connection.id)
        if enabled { claudeCLIRefreshRequests.request(accountID: connection.accountID) }
        configurationChanged()
    }

    func installClaudeStatusLine(
        label: String, configurationDirectory: String, helper: URL, cliUsageCheck: Bool = false
    ) throws {
        guard !isDemo else { return }
        let directory = (configurationDirectory as NSString).expandingTildeInPath
        let installer = ClaudeStatusLineInstaller(store: subscriptionStore)
        let connection = try installer.install(
            label: label,
            configurationDirectory: directory,
            helperExecutable: helper)
        if cliUsageCheck {
            try subscriptionStore.setCLIUsageCheck(true, for: connection.id)
            claudeCLIRefreshRequests.request(accountID: connection.accountID)
        }
        configurationChanged()
    }

    func setAntigravityCLIUsageCheck(_ enabled: Bool, for connection: SubscriptionConnection) throws {
        guard !isDemo else { return }
        try subscriptionStore.setCLIUsageCheck(enabled, for: connection.id)
        if enabled { antigravityCLIRefreshRequests.request(accountID: connection.accountID) }
        configurationChanged()
    }

    func installAntigravityStatusLine(
        label: String,
        configurationDirectory: String,
        helper: URL,
        createDirectoryIfMissing: Bool = false,
        cliUsageCheck: Bool = false
    ) throws {
        guard !isDemo else { return }
        let directory = (configurationDirectory as NSString).expandingTildeInPath
        let installer = AntigravityStatusLineInstaller(store: subscriptionStore)
        let connection = try installer.install(
            label: label,
            configurationDirectory: directory,
            helperExecutable: helper,
            createDirectoryIfMissing: createDirectoryIfMissing)
        if cliUsageCheck {
            try subscriptionStore.setCLIUsageCheck(true, for: connection.id)
            antigravityCLIRefreshRequests.request(accountID: connection.accountID)
        }
        configurationChanged()
    }

    func startCodexLogin(
        label: String,
        executablePath: String?,
        existingConnection: SubscriptionConnection? = nil,
        openAuthURL: @escaping @MainActor @Sendable (URL) -> Void
    ) {
        guard !isDemo, !codexLoginBusy else { return }
        if let existingConnection {
            guard subscriptionConnections.contains(existingConnection),
                  !retryingAccounts.contains(existingConnection.accountID) else { return }
        }
        codexLoginOwner = existingConnection?.id
        if let existingConnection, existingConnection.kind != .codexAppServer {
            codexLoginStatus = L("This connection can't sign in with Codex.", "Denne tilkoblingen kan ikke logge inn med Codex.")
            return
        }
        let normalizedLabel = existingConnection?.label
            ?? label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedLabel.isEmpty else {
            codexLoginStatus = L("Enter an account label.", "Skriv inn et kontonavn.")
            return
        }
        let expandedPath = executablePath.map { ($0 as NSString).expandingTildeInPath }
        if let expandedPath, !expandedPath.hasPrefix("/") {
            codexLoginStatus = L("Choose an absolute Codex executable path.", "Velg en absolutt sti til Codex.")
            return
        }
        let connection: SubscriptionConnection
        if let existingConnection {
            connection = existingConnection
        } else {
            let id = UUID()
            connection = SubscriptionConnection(
                id: id,
                kind: .codexAppServer,
                label: normalizedLabel,
                directory: subscriptionStore.appOwnedConnectionsDirectory
                    .appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
                    .appendingPathComponent("codex-home", isDirectory: true).path)
        }
        let home: URL
        do {
            home = try subscriptionStore.codexHome(for: connection)
        } catch {
            codexLoginStatus = L("Couldn't prepare a private Codex account home.", "Kunne ikke klargjøre en privat Codex-kontomappe.")
            return
        }
        let savedExecutablePath = existingConnection.flatMap {
            try? subscriptionStore.codexExecutable(for: $0)?.path
        }
        let preferredPath = expandedPath ?? savedExecutablePath
        guard let executable = CodexExecutableResolver.resolve(
            preferredPath: preferredPath) else {
            codexLoginStatus = L("Codex CLI was not found. Install it or choose its executable.", "Fant ikke Codex CLI. Installer den eller velg filen.")
            return
        }

        codexLoginGeneration &+= 1
        let generation = codexLoginGeneration
        codexLoginBusy = true
        codexLoginStatus = L("Starting Codex sign-in…", "Starter Codex-pålogging…")
        codexLoginTask = Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await CodexAppServerClient.login(
                    executable: executable,
                    codexHome: home,
                    openAuthURL: { [weak self] url in
                        Task { @MainActor [weak self] in
                            guard let self, self.codexLoginGeneration == generation else { return }
                            self.codexLoginStatus = L("Complete sign-in in your browser…", "Fullfør påloggingen i nettleseren…")
                            openAuthURL(url)
                        }
                    })
                try Task.checkCancellation()
                guard self.codexLoginGeneration == generation else { return }
                if expandedPath != nil {
                    try self.subscriptionStore.setCodexExecutable(
                        executable, for: connection)
                }
                if existingConnection == nil {
                    _ = try self.subscriptionStore.addCodex(
                        id: connection.id, label: normalizedLabel)
                }
                self.codexLoginBusy = false
                self.codexLoginTask = nil
                if let existingConnection {
                    self.codexLoginStatus = nil
                    if let account = self.subscriptionConnections.first(where: { $0.id == existingConnection.id }) {
                        self.retry(account)
                    }
                } else {
                    self.codexLoginStatus = Self.codexConnectedStatus
                    self.configurationChanged()
                }
            } catch is CancellationError {
                guard self.codexLoginGeneration == generation else { return }
                self.codexLoginBusy = false
                self.codexLoginTask = nil
                self.codexLoginStatus = L("Codex sign-in cancelled.", "Codex-påloggingen ble avbrutt.")
            } catch {
                guard self.codexLoginGeneration == generation else { return }
                self.codexLoginBusy = false
                self.codexLoginTask = nil
                self.codexLoginStatus = (error as? ProviderError)?.userMessage
                    ?? L("Codex sign-in failed. Try again.", "Codex-påloggingen mislyktes. Prøv igjen.")
            }
        }
    }

    func cancelCodexLogin(for owner: UUID? = nil) {
        guard signingIn(owner) else { return }
        codexLoginGeneration &+= 1
        codexLoginTask?.cancel()
        codexLoginTask = nil
        codexLoginBusy = false
        codexLoginStatus = L("Codex sign-in cancelled.", "Codex-påloggingen ble avbrutt.")
    }

    func removeSubscriptionConnection(_ connection: SubscriptionConnection) throws {
        guard !isDemo else { return }
        cancelCodexLogin(for: connection.id)
        switch connection.kind {
        case .claudeStatusLine:
            let restored = try ClaudeStatusLineInstaller(store: subscriptionStore)
                .disconnect(connection)
            if !restored {
                statusMessage = L("Claude settings changed; their status-line command was kept.", "Claude-innstillingene er endret; statuslinjekommandoen ble beholdt.")
            }
        case .antigravityStatusLine:
            let restored = try AntigravityStatusLineInstaller(store: subscriptionStore)
                .disconnect(connection)
            if !restored {
                statusMessage = L("Antigravity CLI settings changed; their status-line command was kept.", "Innstillingene til Antigravity CLI er endret; statuslinjekommandoen ble beholdt.")
            }
        case .codexAppServer:
            break
        }
        try subscriptionStore.remove(id: connection.id)
        if connection.kind == .codexAppServer {
            Task {
                do { try await spendScanner.forgetProfile(connection.id) }
                catch {
                    statusMessage = L("Could not delete saved profile statistics.", "Kunne ikke slette lagret profilstatistikk.")
                }
            }
        }
        configurationChanged()
    }

    func addAPIKey(_ secret: String, provider: GenericProvider, label: String?) throws {
        guard !isDemo else { return }
        _ = try provider.addKey(secret, label: label)
        refreshNow()
    }

    func addSessionToken(_ raw: String, label: String?) throws {
        guard !isDemo, let cursor = providers.compactMap({ $0 as? CursorProvider }).first else { return }
        _ = try cursor.addSessionToken(raw, label: label)
        refreshNow()
    }

    func addMistralSession(_ raw: String, label: String?) throws {
        guard !isDemo, let mistral = providers.compactMap({ $0 as? MistralProvider }).first else { return }
        _ = try mistral.addCookieHeader(raw, label: label)
        refreshNow()
    }

    /// Wizard step: verify a pasted Mistral Cookie header against Mistral's
    /// own endpoints without saving anything.
    func previewMistralSession(_ raw: String) async throws -> UsageSnapshot {
        guard !isDemo, let mistral = providers.compactMap({ $0 as? MistralProvider }).first else {
            throw ProviderError.notLoggedIn
        }
        return try await mistral.preview(raw)
    }

    private var openCodeConsole: OpenCodeConsoleProvider? {
        providers.compactMap { $0 as? OpenCodeConsoleProvider }.first
    }

    /// Asks OpenCode for a sign-in code to show; nothing is saved yet.
    func beginOpenCodeSignIn() async throws -> OpenCodeConsoleProvider.DeviceLogin {
        guard !isDemo, let console = openCodeConsole else { throw ProviderError.notLoggedIn }
        return try await console.beginSignIn()
    }

    /// Waits for the code to be approved in the browser, then saves the
    /// sign-in. Returns the workspaces it added.
    func completeOpenCodeSignIn(_ login: OpenCodeConsoleProvider.DeviceLogin) async throws -> [AccountIdentity] {
        guard !isDemo, let console = openCodeConsole else { throw ProviderError.notLoggedIn }
        let accounts = try await console.completeSignIn(login)
        refreshNow()
        return accounts
    }

    func replaceCredential(_ secret: String, for account: AccountDescriptor) async throws {
        guard !isDemo else { return }
        if let generic = specProviders().first(where: { $0.id == account.account.providerID }) {
            _ = try generic.replaceKey(secret, accountID: account.id)
        } else if account.account.providerID == "cursor",
                  let cursor = providers.compactMap({ $0 as? CursorProvider }).first {
            try cursor.replaceSessionToken(secret, accountID: account.id)
        } else if account.account.providerID == "mistral",
                  let mistral = providers.compactMap({ $0 as? MistralProvider }).first {
            try mistral.replaceCookieHeader(secret, accountID: account.id)
        } else {
            throw ProviderError.notLoggedIn
        }
        await store.remove(accountID: account.id)
        await pullFromStore()
        configurationChanged()
    }

    func removeAccount(_ account: AccountDescriptor) throws {
        guard !isDemo else { return }
        if let generic = specProviders().first(where: { $0.id == account.account.providerID }) {
            try generic.removeKey(accountID: account.id)
        } else if let cursor = providers.compactMap({ $0 as? CursorProvider }).first,
                  account.account.providerID == "cursor" {
            try cursor.removeSessionToken(accountID: account.id)
        } else if let mistral = providers.compactMap({ $0 as? MistralProvider }).first,
                  account.account.providerID == "mistral" {
            try mistral.removeCookieHeader(accountID: account.id)
        } else if account.account.providerID == "opencode-console" {
            try openCodeConsole?.remove(accountID: account.id)
        }
        Task {
            await store.remove(accountID: account.id)
            await pullFromStore()
            await scheduler?.refreshAll(force: true)
        }
    }

    /// An empty label clears it, so the provider name shows instead.
    func renameAccount(_ account: AccountDescriptor, label rawLabel: String) throws {
        guard !isDemo else { return }
        let trimmed = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let label: String? = trimmed.isEmpty ? nil : trimmed
        if let generic = specProviders().first(where: { $0.id == account.account.providerID }) {
            try generic.renameKey(accountID: account.id, label: label)
        } else if let cursor = providers.compactMap({ $0 as? CursorProvider }).first,
                  account.account.providerID == "cursor" {
            try cursor.renameSessionToken(accountID: account.id, label: label)
        } else if let mistral = providers.compactMap({ $0 as? MistralProvider }).first,
                  account.account.providerID == "mistral" {
            try mistral.renameCookieHeader(accountID: account.id, label: label)
        } else if account.account.providerID == "opencode-console" {
            try openCodeConsole?.rename(accountID: account.id, label: label)
        }
        labelsChanged()
    }

    func renameSubscriptionConnection(_ connection: SubscriptionConnection, label: String) throws {
        guard !isDemo else { return }
        do { try subscriptionStore.rename(id: connection.id, label: label) }
        catch SubscriptionConnectionStoreError.invalidLabel {
            throw RenameError.invalidLabel
        }
        labelsChanged()
    }

    func renameProfile(id: String, label: String) throws {
        guard !isDemo else { return }
        do { try profileStore.rename(id: id, label: label) }
        catch LocalAccountProfileError.invalidLabel {
            throw RenameError.invalidLabel
        }
        labelsChanged()
    }

    enum RenameError: Error { case invalidLabel }

    /// Providers carry labels from their stores; reload them and re-register
    /// accounts so cards show the new name now. Fetches no usage and runs no
    /// CLI usage checks.
    private func labelsChanged() {
        rebuildProviders()
        let updated = providers
        Task {
            await scheduler?.setProviders(updated)
            await scheduler?.registerAccounts()
            await pullFromStore()
        }
    }

    func savedAccounts() async throws -> [AccountDescriptor] {
        var accounts: [AccountDescriptor] = []
        for provider in providers where provider is GenericProvider || provider is CursorProvider
            || provider is MistralProvider || provider is OpenCodeConsoleProvider {
            accounts += try await provider.accounts()
        }
        return accounts.sorted { ($0.account.providerID, $0.account.label ?? "") < ($1.account.providerID, $1.account.label ?? "") }
    }

    func specProviders() -> [GenericProvider] {
        providers.compactMap { $0 as? GenericProvider }
    }

    static let hiddenProvidersKey = "hiddenProviderIDs"

    func detectVibeCLI() async throws -> Bool {
        guard let provider = Adapters.all(http: http, credentials: credentials).first(where: { $0.id == "mistral-vibe-cli" }),
              try await !provider.accounts().isEmpty else { return false }
        setProviderHidden(false, id: provider.id)
        return true
    }

    /// Providers found from a local CLI sign-in, as opposed to ones the user added.
    static func isDetectedLocal(_ provider: any UsageProvider) -> Bool {
        !(provider is GenericProvider) && !(provider is ProfiledProvider) && !(provider is CursorProvider)
            && !(provider is MistralProvider) && !(provider is OpenCodeConsoleProvider)
            && provider.id != "claude" && provider.id != "codex" && provider.id != "antigravity"
    }

    /// Hide or show an auto-detected provider. Its sign-in is not touched.
    func setProviderHidden(_ hidden: Bool, id: String) {
        guard !isDemo else { return }
        if hidden { hiddenProviderIDs.insert(id) } else { hiddenProviderIDs.remove(id) }
        UserDefaults.standard.set(hiddenProviderIDs.sorted(), forKey: Self.hiddenProvidersKey)
        configurationChanged()
    }

    func detectedLocalProviders() async -> [(id: String, accountIDs: [String])] {
        var out: [(String, [String])] = []
        for provider in providers where Self.isDetectedLocal(provider) {
            out.append((provider.id, (try? await provider.accounts())?.map(\.id) ?? []))
        }
        return out
    }

    func providerName(_ id: String) -> String {
        providers.first(where: { $0.id == id })?.displayName
            ?? hiddenProviderNames[id]
            ?? ["opencode": "OpenCode Go", "opencode-go": "OpenCode Go", "opencode-console": "OpenCode", "openrouter": "OpenRouter",
                "claude": "Claude Code", "codex": "Codex / ChatGPT", "antigravity": "Antigravity",
                "mistral": "Mistral"][id] ?? id.capitalized
    }

    func dashboardURL(_ id: String) -> URL? {
        providers.first(where: { $0.id == id })?.dashboardURL
    }

    func sourceNote(_ id: String) -> String? {
        switch id {
        case "claude":
            L("Claude Code status line · updates while you use Claude Code",
              "Claude Code-statuslinje · oppdateres mens du bruker Claude Code")
        case "codex":
            L("Codex app-server · subscription data returned by ChatGPT",
              "Codex-appserver · abonnementsdata fra ChatGPT")
        case "antigravity":
            L("Antigravity CLI status line · updates while you use agy",
              "Antigravity CLI-statuslinje · oppdateres mens du bruker agy")
        case "cursor":
            L("Cursor's unofficial dashboard endpoint; not an official subscription API",
              "Uoffisielt Cursor-kontrollpanelendepunkt; ikke et offisielt abonnements-API")
        case "mistral":
            L("Mistral's web console session (admin.mistral.ai); unofficial endpoints, not a public API",
              "Nettkonsolløkten til Mistral (admin.mistral.ai); uoffisielle endepunkter, ikke et offentlig API")
        case "mistral-vibe-cli":
            L("Monthly Vibe Code allowance from Mistral billing, using the CLI’s saved key.",
              "Månedskvote for Vibe Code fra Mistral, hentet med CLI-ens lagrede nøkkel.")
        case "opencode-console":
            L("OpenCode console sign-in · Console endpoints, not a documented public API",
              "OpenCode-konsollpålogging · konsollendepunkter, ikke et dokumentert offentlig API")
        case "opencode", "opencode-go":
            L("OpenCode Go workspace usage endpoint · one key per workspace subscription",
              "Bruksendepunkt for OpenCode Go-arbeidsområde · én nøkkel per arbeidsområdeabonnement")
        default:
            L("Usage as reported by \(providerName(id)); OpenQuota does not independently verify provider figures.",
              "Bruk rapportert av \(providerName(id)); OpenQuota bekrefter ikke leverandørtall uavhengig.")
        }
    }

    func isExperimentalProvider(_ providerID: String) -> Bool {
        if providerID == "cursor" || providerID == "mistral" || providerID == "opencode-console" { return true }
        let canonicalID = providerID == "opencode" ? "opencode-go" : providerID
        return specProviders().contains { $0.id == canonicalID && $0.unverified }
    }

    func credentialSourceName(_ source: CredentialSource) -> String {
        switch source {
        case .userSuppliedKey: L("Keychain · added in OpenQuota", "Nøkkelring · lagt til i OpenQuota")
        case .configFile: L("Local provider file", "Lokal leverandørfil")
        case .keychainItem: L("Provider Keychain item", "Nøkkelringoppføring fra leverandøren")
        case .environment: L("Environment variable", "Miljøvariabel")
        }
    }
}
/// Sendable box for the store-observer task — lets a nonisolated `deinit`
/// cancel the polling loop (see `observeTask`).
final class TaskBox: @unchecked Sendable {
    var task: Task<Void, Never>?
}
#endif
