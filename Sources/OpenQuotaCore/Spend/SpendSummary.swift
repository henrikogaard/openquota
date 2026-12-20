import Foundation

public enum SpendProvider: String, CaseIterable, Sendable, Codable {
    case claude, codex, opencode, vibe, copilot, antigravity
    case gemini, grok, devin, cursor, mistral
    case mistralVibeCLI = "mistral-vibe-cli"
    case opencodeConsole = "opencode-console"
    case opencodeGo = "opencode-go"
    case amp, kiro, augment
    case openrouter, requesty, deepseek, moonshot, zai, elevenlabs, minimax, synthetic
    case kilo, venice, openai, anthropic, warp, perplexity, clinepass
    case vercelAIGateway = "vercel-ai-gateway"
    case atlascloud, poe, zenmux, devpass, v0, codebuff
    case custom

    /// Group by provider only. Neither a CLI log nor a shared import identifies a paying account.
    public var coverageProviderID: String? {
        switch self {
        case .vibe: Self.mistralVibeCLI.rawValue // Preserve the existing database key for Vibe sessions.
        case .custom: nil
        default: rawValue
        }
    }

    public var hasLocalReader: Bool {
        switch self {
        case .claude, .codex, .opencode, .vibe, .copilot, .antigravity: true
        default: false
        }
    }
}

public enum SpendPeriod: String, CaseIterable, Sendable {
    case today, yesterday, sevenDays, thirtyDays

    public func interval(now: Date, calendar: Calendar = .current) -> DateInterval {
        let today = calendar.startOfDay(for: now)
        let start: Date
        let end: Date
        switch self {
        case .today:
            start = today
            end = now
        case .yesterday:
            start = calendar.date(byAdding: .day, value: -1, to: today)!
            end = today
        case .sevenDays:
            start = calendar.date(byAdding: .day, value: -6, to: today)!
            end = now
        case .thirtyDays:
            start = calendar.date(byAdding: .day, value: -29, to: today)!
            end = now
        }
        return DateInterval(start: start, end: end)
    }
}

public struct SpendTotal: Codable, Sendable, Equatable {
    public var savingsUSD: Double = 0
    public var sessions = Set<Int>()
    public var estimatedUSD: Double = 0
    public var recordedUSD: Double = 0
    public var pricedEvents = 0
    public var unpricedEvents = 0
    /// Mixed, pre-migration days without individual requests have no exact split.
    var unpricedTokens: Int? = 0
    public var pricingCoverage: Double? {
        guard tokens > 0, let unpricedTokens else { return nil }
        return Double(tokens - unpricedTokens) / Double(tokens)
    }

    mutating func restoreCoverage(_ unpriced: Int?) {
        if unpricedEvents == 0 { unpricedTokens = 0 }
        else if pricedEvents == 0 { unpricedTokens = tokens }
        else { unpricedTokens = unpriced }
    }
    /// Plain input, cache writes (5 min + 1 h), cache reads and output.
    public var inputTokens = 0
    public var cacheWriteTokens = 0
    public var cacheReadTokens = 0
    public var outputTokens = 0
    public var dollars: Double { estimatedUSD + recordedUSD }
    public var events: Int { pricedEvents + unpricedEvents }
    public var tokens: Int { inputTokens + cacheWriteTokens + cacheReadTokens + outputTokens }
    public init() {}

    public mutating func add(_ other: SpendTotal) {
        savingsUSD += other.savingsUSD
        sessions.formUnion(other.sessions)
        estimatedUSD += other.estimatedUSD
        recordedUSD += other.recordedUSD
        pricedEvents += other.pricedEvents
        unpricedEvents += other.unpricedEvents
        if let current = unpricedTokens, let extra = other.unpricedTokens { unpricedTokens = current + extra }
        else { unpricedTokens = nil }
        inputTokens += other.inputTokens
        cacheWriteTokens += other.cacheWriteTokens
        cacheReadTokens += other.cacheReadTokens
        outputTokens += other.outputTokens
    }

    mutating func add(_ tokens: TokenBreakdown) {
        inputTokens += tokens.input
        cacheWriteTokens += tokens.cacheWrite5m + tokens.cacheWrite1h
        cacheReadTokens += tokens.cacheRead
        outputTokens += tokens.output
    }

    // Older saved totals have no token fields.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        savingsUSD = try c.decodeIfPresent(Double.self, forKey: .savingsUSD) ?? 0
        sessions = try c.decodeIfPresent(Set<Int>.self, forKey: .sessions) ?? []
        estimatedUSD = try c.decodeIfPresent(Double.self, forKey: .estimatedUSD) ?? 0
        recordedUSD = try c.decodeIfPresent(Double.self, forKey: .recordedUSD) ?? 0
        pricedEvents = try c.decodeIfPresent(Int.self, forKey: .pricedEvents) ?? 0
        unpricedEvents = try c.decodeIfPresent(Int.self, forKey: .unpricedEvents) ?? 0
        inputTokens = try c.decodeIfPresent(Int.self, forKey: .inputTokens) ?? 0
        cacheWriteTokens = try c.decodeIfPresent(Int.self, forKey: .cacheWriteTokens) ?? 0
        cacheReadTokens = try c.decodeIfPresent(Int.self, forKey: .cacheReadTokens) ?? 0
        outputTokens = try c.decodeIfPresent(Int.self, forKey: .outputTokens) ?? 0
        // Saved peer totals may need the sum below before per-file validation.
        guard [inputTokens, cacheWriteTokens, cacheReadTokens, outputTokens].allSatisfy({ (0...Int.max / 4).contains($0) })
        else { throw CocoaError(.coderReadCorrupt) }
        restoreCoverage(try c.decodeIfPresent(Int.self, forKey: .unpricedTokens))
    }
}

/// One source's usage of one model on one local calendar day.
public struct SpendDay: Sendable {
    public let date: Date
    public let provider: SpendProvider
    /// Where the usage came from: provider, log folder and (for Claude) the
    /// app that wrote it, as `provider:folder:app`. See `SpendSource`.
    public let source: String
    public let model: String
    public var total: SpendTotal
    public var device: UUID?
    public init(date: Date, provider: SpendProvider, source: String = "", model: String = "", total: SpendTotal, device: UUID? = nil) {
        self.device = device
        self.date = date
        self.provider = provider
        self.source = source
        self.model = model
        self.total = total
    }
}

/// A usage source key, `provider:folder:app`, split back into its parts.
public struct SpendSource: Hashable, Sendable {
    public let provider: SpendProvider
    /// The CLI home the logs came from, e.g. `/Users/me/.claude`.
    public let folder: String
    /// Claude's entrypoint ("claude-desktop", "cli", "sdk-ts", …); empty for the others.
    public let app: String

    public init(provider: SpendProvider, folder: String, app: String) {
        self.provider = provider
        self.folder = folder
        self.app = app
    }

    public init?(key: String) {
        let parts = key.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let provider = SpendProvider(rawValue: String(parts[0])) else { return nil }
        let rest = String(parts[1])
        guard let split = rest.lastIndex(of: ":") else { return nil }
        self.init(provider: provider, folder: String(rest[..<split]), app: String(rest[rest.index(after: split)...]))
    }

    public var key: String { "\(provider.rawValue):\(folder):\(app)" }
}

public enum SpendReadingWarning: Equatable, Sendable {
    case pricingUnavailable
    case catchingUp(pendingFiles: Int)
    case partial
    case unpricedEvents(Int)
    case scanning
    case noLogs

    /// True when a displayed dollar subtotal may omit some local activity.
    public var indicatesIncompleteTotal: Bool {
        switch self {
        case .catchingUp, .partial, .unpricedEvents: return true
        case .pricingUnavailable, .scanning, .noLogs: return false
        }
    }
}

public struct SpendSummary: Sendable {
    public var claudeCaches: [ClaudeStatsCache] = []
    public var claudeProblems = 0
    public var partialClaudeDays = Set<String>()
    public var importUnavailable = false
    public var days: [SpendDay] = []
    public var scannedAt: Date?
    public var isPartial = false
    public var pricingUnavailable = false
    public var fileProblems: [SpendProvider: Int] = [:]
    public var filesRead = 0
    public var filesReused = 0
    /// Log files not read yet; later scans continue with them.
    public var pendingFiles = 0
    /// Files too large to read, skipped until they change.
    public var skippedFiles = 0
    /// Files with lines that couldn't be used, until they change.
    public var unreadableFiles = 0
    /// Reported on completion of a manual recheck, including a clean result.
    public var recoveredFiles: Int?
    public var retryableFiles: Int { max(0, fileProblems.values.reduce(0, +) - skippedFiles) }
    public var sourceCount = 0
    public var hasLogs = false
    public init() {}

    /// True once a scan completed with bundled pricing and at least one readable log.
    public var hasReading: Bool {
        scannedAt != nil && !pricingUnavailable && hasLogs
    }

    /// True when the period's dollar total can be displayed — either priced usage exists
    /// or the scan completed cleanly with no unpriced events so `$0.00` is accurate.
    public func showsDollarTotal(for total: SpendTotal) -> Bool {
        hasReading && (total.pricedEvents > 0 || (total.unpricedEvents == 0 && !isPartial))
    }

    /// Highest-priority warning or status qualification for `total`.
    public func warning(for total: SpendTotal) -> SpendReadingWarning? {
        if pricingUnavailable { return .pricingUnavailable }
        if pendingFiles > 0 { return .catchingUp(pendingFiles: pendingFiles) }
        if isPartial { return .partial }
        if total.unpricedEvents > 0 { return .unpricedEvents(total.unpricedEvents) }
        if scannedAt == nil { return .scanning }
        if !hasLogs { return .noLogs }
        return nil
    }

    public func total(
        provider: SpendProvider? = nil, period: SpendPeriod, now: Date = Date(),
        calendar: Calendar = .current
    ) -> SpendTotal {
        let interval = period.interval(now: now, calendar: calendar)
        return days.filter {
            $0.date >= interval.start && $0.date < interval.end
                && (provider == nil || $0.provider == provider)
        }.reduce(into: SpendTotal()) { sum, day in sum.add(day.total) }
    }

    /// Build the chart and legend in one pass, regardless of how many tools support import.
    public func providerTotals(
        period: SpendPeriod, now: Date = Date(), calendar: Calendar = .current
    ) -> [SpendProvider: SpendTotal] {
        let interval = period.interval(now: now, calendar: calendar)
        var totals: [SpendProvider: SpendTotal] = [:]
        for day in days where day.date >= interval.start && day.date < interval.end {
            totals[day.provider, default: SpendTotal()].add(day.total)
        }
        return totals
    }
}

/// A directory is a local source, never proof of which subscription paid for its history.
public struct SpendLogSource: Sendable, Hashable {
    public let provider: SpendProvider
    public let directory: URL

    public init(provider: SpendProvider, directory: URL) {
        self.provider = provider
        self.directory = directory.standardizedFileURL.resolvingSymlinksInPath()
    }

    /// The tool's home folder, used to name the source.
    var folder: String {
        switch provider {
        case .claude, .codex, .copilot, .antigravity: directory.deletingLastPathComponent().path
        case .vibe: directory.deletingLastPathComponent().deletingLastPathComponent().path
        default: directory.path
        }
    }

    public static func localSources(
        connections: [SubscriptionConnection], home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [SpendLogSource] {
        func homeFor(_ key: String, fallback: String) -> URL {
            if let path = environment[key], path.hasPrefix("/") { return URL(fileURLWithPath: path) }
            return home.appendingPathComponent(fallback)
        }
        var homes: [(SpendProvider, URL)] = [
            (.claude, homeFor("CLAUDE_CONFIG_DIR", fallback: ".claude")),
            (.codex, homeFor("CODEX_HOME", fallback: ".codex")),
        ]
        var antigravityFolders: [URL] = []
        for connection in connections {
            let directory = URL(fileURLWithPath: connection.directory)
            switch connection.kind {
            case .claudeStatusLine:
                homes.append((.claude, directory))
            case .codexAppServer:
                homes.append((.codex, directory))
            case .antigravityStatusLine:
                antigravityFolders.append(directory.appendingPathComponent("conversations"))
            }
        }
        if let custom = environment["ANTIGRAVITY_DATA_DIR"], custom.hasPrefix("/") {
            let root = URL(fileURLWithPath: custom)
            antigravityFolders.append(root.lastPathComponent == "conversations" ? root : root.appendingPathComponent("conversations"))
        }
        let profiles = homeFor("T3CODE_HOME", fallback: ".t3")
            .appendingPathComponent("userdata/providers/antigravity")
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        if let entries = try? FileManager.default.contentsOfDirectory(
            at: profiles, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles) {
            for profile in entries.prefix(100) {
                let dir = profile.appendingPathComponent("antigravity-acp/conversations")
                guard [profile, dir.deletingLastPathComponent(), dir].allSatisfy({ url in
                    let values = try? url.resourceValues(forKeys: keys)
                    return values?.isDirectory == true && values?.isSymbolicLink != true
                }) else { continue }
                antigravityFolders.append(dir)
            }
        }
        var seen = Set<SpendLogSource>()
        let logs = homes.flatMap { provider, directory in
            (provider == .claude ? ["projects"] : ["sessions", "archived_sessions"]).map {
                SpendLogSource(provider: provider, directory: directory.appendingPathComponent($0))
            }
        }
        // Other tools keep usage in one fixed place each.
        let dataHome = homeFor("XDG_DATA_HOME", fallback: ".local/share")
        let tools = [
            SpendLogSource(provider: .opencode, directory: dataHome.appendingPathComponent("opencode")),
            SpendLogSource(provider: .vibe, directory: homeFor("VIBE_HOME", fallback: ".vibe").appendingPathComponent("logs/session")),
            SpendLogSource(provider: .copilot, directory: homeFor("COPILOT_HOME", fallback: ".copilot").appendingPathComponent("session-state")),
            SpendLogSource(provider: .antigravity, directory: home.appendingPathComponent(".gemini/antigravity/conversations")),
            // The agy CLI keeps the same conversation databases in its own folder.
            SpendLogSource(provider: .antigravity, directory: home.appendingPathComponent(".gemini/antigravity-cli/conversations")),
        ] + antigravityFolders.map { SpendLogSource(provider: .antigravity, directory: $0) }
        return (logs + tools).filter { seen.insert($0).inserted }
    }
}

struct SpendEvent: Sendable {
    var timestamp: Date
    var provider: SpendProvider
    var model: String
    var tokens: TokenBreakdown
    var recordedUSD: Double?
    var identity: String
    var requestID: String?
    var sidechain = false
    var hasSpeed = false
    var fast = false
    var ultrafast = false
    /// Claude's entrypoint (which app wrote it); empty for Codex.
    var client = ""
    /// `SpendSource.key`, set by the scanner from the file's folder and `client`.
    var source = ""
    var sessionID: String? = nil
    var device: UUID? = nil
}

extension ModelPricing {
    static func bundled() throws -> ModelPricing {
        func data(_ name: String) throws -> Data {
            let packaged = Bundle.main.resourceURL?.appendingPathComponent("openquota_OpenQuotaCore.bundle")
            let bundle = packaged.flatMap(Bundle.init(url:)) ?? Bundle.module
            guard let url = bundle.url(forResource: name, withExtension: "json") else {
                throw CocoaError(.fileNoSuchFile)
            }
            return try Data(contentsOf: url)
        }
        return try ModelPricing(
            supplement: PricingSupplement.decode(from: data("pricing_supplement")),
            primary: PricingCatalogCodecs.catalogFromCompact(data("pricing_litellm_snapshot")),
            secondary: PricingCatalogCodecs.catalogFromCompact(data("pricing_models_dev_snapshot"))
        )
    }
}
