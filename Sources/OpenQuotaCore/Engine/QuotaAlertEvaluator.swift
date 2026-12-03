import Foundation

/// User configuration for local low-quota and reset notifications.
public struct QuotaAlertConfig: Sendable, Equatable {
    public var notifyOnLow: Bool
    public var lowThresholdPercent: Int
    public var notifyOnReset: Bool

    public init(notifyOnLow: Bool = false, lowThresholdPercent: Int = 15, notifyOnReset: Bool = false) {
        self.notifyOnLow = notifyOnLow
        self.lowThresholdPercent = min(max(lowThresholdPercent, 1), 50)
        self.notifyOnReset = notifyOnReset
    }
}

/// One notification event emitted by `QuotaAlertEvaluator` on a fresh reading transition.
public struct QuotaAlertEvent: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case lowQuota(percentRemaining: Int, thresholdPercent: Int)
        case windowReset(percentRemaining: Int)
    }

    public var accountID: String
    public var providerID: String
    public var accountLabel: String?
    public var windowID: String
    public var windowLabel: String
    public var kind: Kind

    public init(
        accountID: String,
        providerID: String,
        accountLabel: String?,
        windowID: String,
        windowLabel: String,
        kind: Kind
    ) {
        self.accountID = accountID
        self.providerID = providerID
        self.accountLabel = accountLabel
        self.windowID = windowID
        self.windowLabel = windowLabel
        self.kind = kind
    }
}

/// Stateful transition tracker that emits notifications only when fresh readings
/// cross a low-quota threshold or recover back to full after being low.
/// First observations are recorded silently so app launch never spams alerts.
public struct QuotaAlertEvaluator: Sendable {
    private struct Key: Hashable, Sendable {
        var accountID: String
        var windowID: String
    }

    private struct WindowState: Sendable {
        var lastPercent: Double
        var notifiedLow: Bool
        var wasLowForReset: Bool
    }

    private var states: [Key: WindowState] = [:]

    public init() {}

    public mutating func reset() {
        states.removeAll()
    }

    /// Processes the latest snapshots and returns any new notification events.
    public mutating func evaluate(
        snapshots: [UsageSnapshot],
        config: QuotaAlertConfig
    ) -> [QuotaAlertEvent] {
        var events: [QuotaAlertEvent] = []
        let threshold = Double(config.lowThresholdPercent)
        let rearmThreshold = min(threshold + 5.0, 90.0)
        // A window counts as eligible for a "reset back to full" notification once
        // it dropped to or below 25% remaining (or the configured low threshold).
        let resetEligibleCeiling = max(threshold, 25.0)

        for snapshot in snapshots where !snapshot.isStale && snapshot.errorMessage == nil {
            for window in snapshot.windows {
                guard [window.used, window.limit, window.remaining]
                        .compactMap({ $0 }).allSatisfy({ $0.isFinite }),
                      let pct = window.percentRemaining, pct.isFinite else {
                    continue
                }

                let key = Key(accountID: snapshot.account.id, windowID: window.id)
                guard var previous = states[key] else {
                    // Baseline on first sighting — never alert on initial load.
                    states[key] = WindowState(
                        lastPercent: pct,
                        notifiedLow: pct <= threshold,
                        wasLowForReset: pct <= resetEligibleCeiling
                    )
                    continue
                }

                if config.notifyOnLow,
                   !previous.notifiedLow,
                   previous.lastPercent > threshold,
                   pct <= threshold {
                    previous.notifiedLow = true
                    events.append(QuotaAlertEvent(
                        accountID: snapshot.account.id,
                        providerID: snapshot.providerID,
                        accountLabel: snapshot.account.label,
                        windowID: window.id,
                        windowLabel: window.label,
                        kind: .lowQuota(percentRemaining: Int(pct.rounded()), thresholdPercent: config.lowThresholdPercent)
                    ))
                } else if pct >= rearmThreshold {
                    previous.notifiedLow = false
                }

                if config.notifyOnReset,
                   previous.wasLowForReset,
                   pct >= 95.0,
                   previous.lastPercent < 95.0 {
                    previous.wasLowForReset = false
                    events.append(QuotaAlertEvent(
                        accountID: snapshot.account.id,
                        providerID: snapshot.providerID,
                        accountLabel: snapshot.account.label,
                        windowID: window.id,
                        windowLabel: window.label,
                        kind: .windowReset(percentRemaining: Int(pct.rounded()))
                    ))
                }

                if pct <= resetEligibleCeiling {
                    previous.wasLowForReset = true
                }
                previous.lastPercent = pct
                states[key] = previous
            }
        }
        return events
    }
}
