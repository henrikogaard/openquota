import Foundation

/// Calendar-month API value for the supplied scope. A priced zero is distinct from missing data.
public struct MonthlyUsage: Sendable {
    public let valueUSD: Double?
    public let forecastUSD: Double?
    public let incomplete: Bool
    public let hasUnpriced: Bool
    fileprivate let month: String

    public init(history: SpendHistory, partial: Bool, now: Date = Date(), calendar: Calendar = .current) {
        let today = SpendHistory.dayKey(now, calendar: calendar)
        month = String(today.dropLast(3))
        let start = month + "-01"
        var value = 0.0, completed = 0.0
        var priced = false, pricedBeforeToday = false, unpriced = false
        for row in history.rows where row.day >= start && row.day <= today {
            if row.total.unpricedEvents > 0 { unpriced = true }
            guard row.total.pricedEvents > 0 else { continue }
            priced = true
            value += row.total.dollars
            if row.day < today {
                pricedBeforeToday = true
                completed += row.total.dollars
            }
        }
        valueUSD = priced ? value : nil
        hasUnpriced = unpriced
        incomplete = partial || unpriced
        // Count quiet days too, without treating today's unfinished day as a full one.
        let elapsed = calendar.component(.day, from: now) - 1
        if !incomplete, pricedBeforeToday, elapsed > 0,
           let days = calendar.range(of: .day, in: .month, for: now)?.count {
            forecastUSD = max(value, completed / Double(elapsed) * Double(days))
        } else {
            forecastUSD = nil
        }
    }

    public func differenceUSD(subscriptionCents: Int?) -> Double? {
        guard !incomplete, let valueUSD, let subscriptionCents else { return nil }
        return ((valueUSD * 100).rounded() - Double(subscriptionCents)) / 100
    }

    /// Store exact cents. Reject grouping separators and fractions of a cent.
    public static func cents(_ text: String) -> Int? {
        let amount = text.trimmingCharacters(in: .whitespaces)
        guard let match = amount.wholeMatch(of: /([0-9]+)(?:[.,]([0-9]{1,2}))?/) else { return nil }
        let fraction = String(match.2 ?? "") + "00"
        return Int(String(match.1) + String(fraction.prefix(2)))
    }
}

public enum MonthlySpendAlert {
    public static let thresholdKey = "monthlySpendAlertCents" // Missing or zero means off.
    private static let sentKey = "monthlySpendAlertsSent"

    /// The main actor reserves before scheduling so overlapping scans and restarts cannot repeat a notice.
    public static func reserve(_ usage: MonthlyUsage, in defaults: UserDefaults = .standard) -> String? {
        let cents = defaults.integer(forKey: thresholdKey)
        // Allow one floating-point step for sums such as 0.7 + 0.1, without rounding usage up to cents.
        guard cents > 0, !usage.incomplete, let value = usage.valueUSD,
              value.nextUp >= Double(cents) / 100 else { return nil }
        let prefix = "openquota.spend.\(usage.month)."
        let id = prefix + String(cents)
        let sent = (defaults.stringArray(forKey: sentKey) ?? []).filter { $0.hasPrefix(prefix) }
        guard !sent.contains(id) else { return nil }
        defaults.set(sent + [id], forKey: sentKey)
        return id
    }

    public static func release(_ id: String, in defaults: UserDefaults = .standard) {
        defaults.set(defaults.stringArray(forKey: sentKey)?.filter { $0 != id }, forKey: sentKey)
    }
}
