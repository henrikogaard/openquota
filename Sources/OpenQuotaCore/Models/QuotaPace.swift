import Foundation

/// Standard fixed-length quota period classifications inferred from window IDs/labels.
public enum UsageWindowPeriodKind: String, Sendable, Equatable {
    case session
    case daily
    case weekly
    case monthly

    public var durationSeconds: TimeInterval {
        switch self {
        case .session: 5 * 3_600
        case .daily: 86_400
        case .weekly: 7 * 86_400
        case .monthly: 30 * 86_400
        }
    }
}

public extension UsageWindow {
    /// Infers the standard period class from the window's ID or label when unambiguous.
    var periodKind: UsageWindowPeriodKind? {
        let tokens = [id, label]
            .joined(separator: " ")
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }

        if tokens.contains(where: { ["week", "weekly", "1w", "7d", "uke", "ukentlig"].contains($0) }) {
            return .weekly
        }
        if tokens.contains(where: { ["month", "monthly", "30d", "måned", "månedlig", "maned", "manedlig"].contains($0) }) {
            return .monthly
        }
        if tokens.contains(where: { ["5h", "session", "rolling", "økt", "okt"].contains($0) })
            || label.lowercased().contains("5 hour")
            || label.lowercased().contains("5 timer") {
            return .session
        }
        if tokens.contains(where: { ["day", "daily", "24h", "1d", "dag", "daglig"].contains($0) }) {
            return .daily
        }
        return nil
    }

    /// Standard length of this window in seconds, when inferable.
    var inferredPeriodSeconds: TimeInterval? {
        periodKind?.durationSeconds
    }
}

/// Tidegauge-style burn-rate assessment comparing consumed fraction against elapsed window time.
public enum QuotaPace: Equatable, Sendable {
    /// Current usage rate stays within the reset window.
    case onTrack
    /// At the current linear burn rate, quota hits 0% in this many seconds (before `resetsAt`).
    case runsOutBeforeReset(TimeInterval)
    /// Already at 0% remaining.
    case depleted

    /// Evaluates burn-rate pace conservatively. Returns `nil` when the period length or
    /// reset date is unknown, or when too little of the window has elapsed for a reliable signal.
    public static func evaluate(window: UsageWindow, now: Date = Date()) -> QuotaPace? {
        guard let used = window.fractionUsed, used.isFinite,
              let resetsAt = window.resetsAt,
              let period = window.inferredPeriodSeconds else {
            return nil
        }
        let timeUntilReset = resetsAt.timeIntervalSince(now)
        guard timeUntilReset > 60 else { return nil }
        if used >= 0.999 { return .depleted }

        let elapsed = period - timeUntilReset
        // Require at least 5% of the period and at least 10 minutes elapsed so a
        // small burst right after reset doesn't trigger a noisy projection.
        let minElapsed = max(period * 0.05, 600)
        guard elapsed >= minElapsed, elapsed < period else { return nil }

        if used <= 0.02 { return .onTrack }

        let burnRatePerSecond = used / elapsed
        guard burnRatePerSecond > 0 else { return .onTrack }

        let projectedSecondsToEmpty = (1.0 - used) / burnRatePerSecond
        // Require at least a 10% margin before warning so borderline pacing stays calm.
        if projectedSecondsToEmpty < timeUntilReset * 0.90 {
            return .runsOutBeforeReset(max(projectedSecondsToEmpty, 60))
        }
        return .onTrack
    }
}
