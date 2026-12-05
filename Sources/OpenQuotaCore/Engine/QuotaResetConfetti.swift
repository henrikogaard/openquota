import Foundation

/// Broad reset cadence used to group quota resets for celebration effects.
public enum QuotaResetCadence: String, CaseIterable, Sendable, Equatable {
    /// Short-cycle resets: 5-hour sessions, hourly / multi-hour windows, and daily windows.
    case hourlyOrDaily
    /// Weekly resets: 7-day / weekly quota windows.
    case weekly

    /// Classifies a usage window into a supported celebration cadence when unambiguous.
    ///
    /// - Parameters:
    ///   - window: The quota window to inspect.
    ///   - resetInterval: Optional observed advancement between consecutive `resetsAt`
    ///     timestamps (`newResetsAt - oldResetsAt`). Used only as a fallback for
    ///     unlabeled non-credit windows (such as per-model daily buckets).
    public static func classify(
        window: UsageWindow,
        resetInterval: TimeInterval? = nil
    ) -> QuotaResetCadence? {
        let combined = "\(window.id) \(window.label)".lowercased()
        let normalizedPhrases = combined
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        // Multi-word period phrases first so "7 day" / "30 day" are never misread as daily.
        if normalizedPhrases.contains("30 day")
            || normalizedPhrases.contains("30 days")
            || normalizedPhrases.contains("thirty day") {
            return nil
        }
        if normalizedPhrases.contains("7 day")
            || normalizedPhrases.contains("7 days")
            || normalizedPhrases.contains("seven day") {
            return .weekly
        }
        if normalizedPhrases.contains("5 hour")
            || normalizedPhrases.contains("5 hours")
            || normalizedPhrases.contains("five hour")
            || normalizedPhrases.contains("5 timer")
            || normalizedPhrases.contains("24 hour")
            || normalizedPhrases.contains("24 hours")
            || normalizedPhrases.contains("1 hour")
            || normalizedPhrases.contains("1 day") {
            return .hourlyOrDaily
        }

        let tokens = normalizedPhrases.split(separator: " ").map(String.init)

        // Monthly / billing-cycle labels do not belong to weekly or hourly/daily.
        if tokens.contains(where: {
            ["month", "monthly", "30d", "måned", "månedlig", "maned", "manedlig"].contains($0)
        }) {
            return nil
        }

        if tokens.contains(where: {
            ["week", "weekly", "1w", "7d", "7day", "7days", "sevenday", "uke", "ukentlig"].contains($0)
        }) {
            return .weekly
        }

        if tokens.contains(where: { Self.isHourlyOrDailyToken($0) }) {
            return .hourlyOrDaily
        }

        // Credit balances / spend budgets without an explicit reset period never use duration heuristics.
        guard window.kind != .credits else { return nil }

        if let interval = resetInterval, interval.isFinite {
            // 30 minutes ... 36 hours -> hourly or daily cycle (e.g. 1h, 5h, 24h)
            if (1_800...129_600).contains(interval) {
                return .hourlyOrDaily
            }
            // 5 days ... 9 days -> weekly cycle
            if (432_000...777_600).contains(interval) {
                return .weekly
            }
        }

        return nil
    }

    private static func isHourlyOrDailyToken(_ token: String) -> Bool {
        if [
            "session", "rolling", "økt", "okt",
            "hour", "hourly", "hours", "time", "timer", "timelig",
            "day", "daily", "1d", "dag", "daglig",
            "5h", "5hr", "5hours", "24h", "24hr", "24hours"
        ].contains(token) {
            return true
        }
        if let hours = numericPrefix(token, suffixes: ["h", "hr", "hrs", "hour", "hours"]),
           (1...24).contains(hours) {
            return true
        }
        if let minutes = numericPrefix(token, suffixes: ["m", "min", "mins"]),
           (1...720).contains(minutes) {
            return true
        }
        return false
    }

    private static func numericPrefix(_ token: String, suffixes: [String]) -> Int? {
        for suffix in suffixes where token.hasSuffix(suffix) && token.count > suffix.count {
            let prefix = token.dropLast(suffix.count)
            if prefix.allSatisfy(\.isASCII), prefix.allSatisfy(\.isNumber),
               let value = Int(prefix) {
                return value
            }
        }
        return nil
    }
}

/// User preference for which quota reset cadences trigger the confetti animation.
public enum QuotaResetConfettiScope: String, CaseIterable, Sendable, Equatable {
    /// Both weekly and hourly/daily quota resets.
    case both
    /// Only weekly quota resets.
    case weekly
    /// Only hourly, 5h session, and daily quota resets.
    case hourlyOrDaily

    public static func resolve(_ stored: String) -> Self {
        Self(rawValue: stored) ?? .both
    }

    public func matches(_ cadence: QuotaResetCadence) -> Bool {
        switch self {
        case .both: return true
        case .weekly: return cadence == .weekly
        case .hourlyOrDaily: return cadence == .hourlyOrDaily
        }
    }
}

/// Configuration for quota-reset confetti celebrations.
public struct QuotaResetConfettiConfig: Sendable, Equatable {
    public var enabled: Bool
    public var scope: QuotaResetConfettiScope

    public init(enabled: Bool = false, scope: QuotaResetConfettiScope = .both) {
        self.enabled = enabled
        self.scope = scope
    }
}

/// One quota-reset celebration event emitted when a tracked window resets.
public struct QuotaResetEvent: Sendable, Equatable {
    public var accountID: String
    public var providerID: String
    public var accountLabel: String?
    public var accountEmail: String?
    public var windowID: String
    public var windowLabel: String
    public var cadence: QuotaResetCadence
    public var percentRemaining: Int

    public init(
        accountID: String,
        providerID: String,
        accountLabel: String?,
        accountEmail: String? = nil,
        windowID: String,
        windowLabel: String,
        cadence: QuotaResetCadence,
        percentRemaining: Int
    ) {
        self.accountID = accountID
        self.providerID = providerID
        self.accountLabel = accountLabel
        self.accountEmail = accountEmail
        self.windowID = windowID
        self.windowLabel = windowLabel
        self.cadence = cadence
        self.percentRemaining = percentRemaining
    }
}

/// Stateful transition and scheduled-reset tracker that emits celebration events
/// when a weekly or hourly/daily quota window resets back to full.
///
/// - Never fires on initial app launch / first observation.
/// - Handles both fresh poll transitions (`resetsAt` advancing / percentage recovering)
///   and real-time `resetsAt` crossings for passive status-line providers (Claude, Antigravity),
///   deduplicating the follow-up reading so each reset celebrates at most once.
/// - Always updates internal state even while disabled so enabling the setting
///   later never retroactively fires for an already-completed reset.
public struct QuotaResetConfettiEvaluator: Sendable {
    private struct Key: Hashable, Sendable {
        var accountID: String
        var windowID: String
    }

    private struct WindowState: Sendable {
        var hasFreshBaseline: Bool
        var lastFreshPercent: Double
        var lastPercent: Double
        var lastResetsAt: Date?
        /// Set when a window with real usage (< 99% remaining) has a known future reset time.
        var armedResetsAt: Date?
        /// The `resetsAt` timestamp most recently celebrated via timer crossing, used to
        /// suppress duplicate firing when the post-reset reading later arrives.
        var celebratedResetsAt: Date?
    }

    /// Minimum forward jump in `resetsAt` (seconds) to treat as a genuine new window
    /// rather than server rounding / network-latency jitter.
    private static let minResetAdvanceSeconds: TimeInterval = 900
    /// Grace window (seconds) after an armed `resetsAt` passes in which timer firing is
    /// allowed; prevents stale timer bursts after hours of Mac sleep.
    private static let timerGraceSeconds: TimeInterval = 120
    /// Tolerance when matching an incoming `oldReset` to a timer-celebrated timestamp.
    private static let celebratedMatchToleranceSeconds: TimeInterval = 60
    /// Deduplication window for duplicate connections sharing one quota pool.
    private static let sharedPoolCooldownSeconds: TimeInterval = 120

    private var states: [Key: WindowState] = [:]
    private var recentSharedCelebrations: [String: Date] = [:]

    public init() {}

    public mutating func reset() {
        states.removeAll()
        recentSharedCelebrations.removeAll()
    }

    /// Evaluates current snapshots at `now` and returns any newly triggered reset events.
    public mutating func evaluate(
        snapshots: [UsageSnapshot],
        config: QuotaResetConfettiConfig,
        now: Date = Date()
    ) -> [QuotaResetEvent] {
        // Prune removed accounts/windows so deleted entries never fire phantom timers.
        var presentKeys = Set<Key>()
        for snapshot in snapshots {
            for window in snapshot.windows {
                presentKeys.insert(Key(accountID: snapshot.account.id, windowID: window.id))
            }
        }
        states = states.filter { presentKeys.contains($0.key) }
        recentSharedCelebrations = recentSharedCelebrations.filter {
            now.timeIntervalSince($0.value) < Self.sharedPoolCooldownSeconds
        }

        var events: [QuotaResetEvent] = []

        for snapshot in snapshots {
            let isFresh = !snapshot.isStale && snapshot.errorMessage == nil
            let hasError = snapshot.errorMessage != nil

            for window in snapshot.windows {
                guard [window.used, window.limit, window.remaining]
                        .compactMap({ $0 }).allSatisfy({ $0.isFinite }),
                      let pct = window.percentRemaining, pct.isFinite else {
                    continue
                }

                let key = Key(accountID: snapshot.account.id, windowID: window.id)
                let futureReset: Date? = window.resetsAt.flatMap { $0 > now ? $0 : nil }

                guard var state = states[key] else {
                    // First observation: record baseline silently, never celebrate on launch.
                    let armed = (!hasError && pct < 99.0) ? futureReset : nil
                    states[key] = WindowState(
                        hasFreshBaseline: isFresh,
                        lastFreshPercent: pct,
                        lastPercent: pct,
                        lastResetsAt: window.resetsAt,
                        armedResetsAt: armed,
                        celebratedResetsAt: nil
                    )
                    continue
                }

                var handledByFreshTransition = false

                // 1. Fresh reading transition (authoritative whenever a fresh reading arrives).
                if isFresh {
                    if !state.hasFreshBaseline {
                        // First fresh reading after a stale/cached startup reading:
                        // establish baseline silently, unless a previously armed future
                        // reset just reached its scheduled time right as this reading arrived.
                        if let armed = state.armedResetsAt,
                           now >= armed,
                           now.timeIntervalSince(armed) <= Self.timerGraceSeconds,
                           state.lastPercent < 99.0,
                           pct >= 90.0,
                           window.resetsAt == nil || window.resetsAt!.timeIntervalSince(armed) >= Self.minResetAdvanceSeconds {
                            let interval = window.resetsAt.map { $0.timeIntervalSince(armed) }
                            if let cadence = QuotaResetCadence.classify(window: window, resetInterval: interval) {
                                appendIfEligible(
                                    snapshot: snapshot,
                                    window: window,
                                    cadence: cadence,
                                    percentRemaining: Int(pct.rounded()),
                                    config: config,
                                    now: now,
                                    into: &events
                                )
                            }
                            state.celebratedResetsAt = nil
                            state.armedResetsAt = nil
                        }
                        state.hasFreshBaseline = true
                        state.lastFreshPercent = pct
                        state.lastPercent = pct
                        state.lastResetsAt = window.resetsAt
                        if let next = futureReset, pct < 99.0,
                           !Self.matchesTimestamp(next, state.celebratedResetsAt, tolerance: Self.celebratedMatchToleranceSeconds) {
                            state.armedResetsAt = next
                        } else if pct >= 99.0 {
                            state.armedResetsAt = nil
                        }
                        states[key] = state
                        continue
                    }

                    let oldReset = state.lastResetsAt
                    let newReset = window.resetsAt

                    let resetAdvance: TimeInterval? = {
                        guard let oldReset, let newReset else { return nil }
                        let delta = newReset.timeIntervalSince(oldReset)
                        return delta >= Self.minResetAdvanceSeconds ? delta : nil
                    }()

                    let resetsAtAdvanced = resetAdvance != nil
                        && state.lastFreshPercent < 99.0
                        && pct >= 90.0
                        && pct > state.lastFreshPercent + 1.0

                    let resetsAtClearedToFull = oldReset != nil
                        && newReset == nil
                        && state.lastFreshPercent < 99.0
                        && pct >= 99.0

                    let recoveredWithoutTimestamp = oldReset == nil
                        && newReset == nil
                        && state.lastFreshPercent <= 85.0
                        && pct >= 98.0

                    if resetsAtAdvanced || resetsAtClearedToFull || recoveredWithoutTimestamp {
                        handledByFreshTransition = true
                        let alreadyCelebrated = Self.matchesTimestamp(
                            oldReset, state.celebratedResetsAt,
                            tolerance: Self.celebratedMatchToleranceSeconds)

                        if !alreadyCelebrated,
                           let cadence = QuotaResetCadence.classify(
                               window: window,
                               resetInterval: resetAdvance
                           ) {
                            appendIfEligible(
                                snapshot: snapshot,
                                window: window,
                                cadence: cadence,
                                percentRemaining: Int(pct.rounded()),
                                config: config,
                                now: now,
                                into: &events
                            )
                        }
                        state.celebratedResetsAt = nil
                    } else if let oldReset, let celebrated = state.celebratedResetsAt,
                              !Self.matchesTimestamp(oldReset, celebrated, tolerance: Self.celebratedMatchToleranceSeconds) {
                        state.celebratedResetsAt = nil
                    }

                    state.lastFreshPercent = pct
                    state.lastPercent = pct
                    state.lastResetsAt = newReset

                    if let next = futureReset, pct < 99.0,
                       !Self.matchesTimestamp(next, state.celebratedResetsAt, tolerance: Self.celebratedMatchToleranceSeconds) {
                        state.armedResetsAt = next
                    } else if handledByFreshTransition || pct >= 99.0 {
                        state.armedResetsAt = nil
                    } else if let armed = state.armedResetsAt,
                              let newReset,
                              newReset.timeIntervalSince(armed) >= Self.minResetAdvanceSeconds {
                        state.armedResetsAt = nil
                    }
                } else if !hasError {
                    // Non-fresh, non-error reading (e.g. aged passive status-line snapshot):
                    // keep armed future reset up to date if the window still has usage.
                    if state.armedResetsAt == nil,
                       let next = futureReset,
                       pct < 99.0,
                       !Self.matchesTimestamp(next, state.celebratedResetsAt, tolerance: Self.celebratedMatchToleranceSeconds) {
                        state.armedResetsAt = next
                    }
                    state.lastPercent = pct
                }

                // 2. Scheduled reset-time crossing (catches passive status-line windows
                //    and delivers instant celebration right at `resetsAt`).
                if !handledByFreshTransition,
                   !hasError,
                   let armed = state.armedResetsAt,
                   now >= armed {
                    state.armedResetsAt = nil

                    let elapsed = now.timeIntervalSince(armed)
                    if elapsed <= Self.timerGraceSeconds {
                        state.celebratedResetsAt = armed
                        if state.lastPercent < 99.0,
                           let cadence = QuotaResetCadence.classify(window: window) {
                            appendIfEligible(
                                snapshot: snapshot,
                                window: window,
                                cadence: cadence,
                                percentRemaining: 100,
                                config: config,
                                now: now,
                                into: &events
                            )
                        }
                    }
                }

                states[key] = state
            }
        }

        return events
    }

    private mutating func appendIfEligible(
        snapshot: UsageSnapshot,
        window: UsageWindow,
        cadence: QuotaResetCadence,
        percentRemaining: Int,
        config: QuotaResetConfettiConfig,
        now: Date,
        into events: inout [QuotaResetEvent]
    ) {
        guard config.enabled, config.scope.matches(cadence) else { return }

        if let poolKey = Self.sharedPoolKey(for: snapshot, cadence: cadence) {
            if let previous = recentSharedCelebrations[poolKey],
               now.timeIntervalSince(previous) < Self.sharedPoolCooldownSeconds {
                return
            }
            recentSharedCelebrations[poolKey] = now
        }

        events.append(QuotaResetEvent(
            accountID: snapshot.account.id,
            providerID: snapshot.providerID,
            accountLabel: snapshot.account.label,
            accountEmail: snapshot.account.email,
            windowID: window.id,
            windowLabel: window.label,
            cadence: cadence,
            percentRemaining: percentRemaining
        ))
    }

    private static func matchesTimestamp(_ lhs: Date?, _ rhs: Date?, tolerance: TimeInterval) -> Bool {
        guard let lhs, let rhs else { return false }
        return abs(lhs.timeIntervalSince(rhs)) <= tolerance
    }

    /// Deduplication key for multiple connections reading the same underlying account quota pool.
    private static func sharedPoolKey(for snapshot: UsageSnapshot, cadence: QuotaResetCadence) -> String? {
        guard let email = snapshot.account.email?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
              !email.isEmpty else {
            return nil
        }
        switch snapshot.providerID {
        case "claude", "codex", "antigravity":
            return "\(snapshot.providerID)|\(email)|\(cadence.rawValue)"
        default:
            return nil
        }
    }
}
