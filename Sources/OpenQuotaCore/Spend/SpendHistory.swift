import Foundation

/// Daily token and cost totals per source and model, as saved by
/// `LocalSpendScanner`, with the queries the History tab needs.
public struct SpendHistory: Sendable, Equatable {
    public struct Row: Sendable, Equatable {
        /// Local calendar day, "yyyy-MM-dd".
        public var date: Date
        public var device: UUID?
        public var day: String
        public var provider: SpendProvider
        /// `SpendSource.key`.
        public var source: String
        public var model: String
        public var total: SpendTotal
    }

    public private(set) var rows: [Row] = []

    public private(set) var hours: [Row] = []

    private var previousHours: [Row] = []
    public init() {}

    public init(days: [SpendDay], calendar: Calendar = .current, hours: [SpendDay] = [],
                previousHours: [SpendDay] = []) {
        func row(_ item: SpendDay) -> Row {
            Row(date: item.date, device: item.device, day: Self.dayKey(item.date, calendar: calendar),
                provider: item.provider, source: item.source, model: item.model, total: item.total)
        }
        rows = days.map(row)
        self.hours = hours.map(row)
        self.previousHours = previousHours.map(row)
    }

    public func filtered(device: UUID? = nil, provider: SpendProvider? = nil, source: String? = nil) -> Self {
        func matches(_ row: Row) -> Bool {
            (device == nil || device == row.device) && (provider == nil || row.provider == provider)
                && (source == nil || row.source == source)
        }
        var result = Self()
        result.rows = rows.filter(matches)
        result.hours = hours.filter(matches)
        result.previousHours = previousHours.filter(matches)
        return result
    }

    public var isEmpty: Bool { rows.isEmpty }
    public var firstDay: String? { rows.map(\.day).min() }

    public func total(
        _ range: SpendHistoryRange, provider: SpendProvider? = nil, source: String? = nil,
        now: Date = Date(), calendar: Calendar = .current
    ) -> SpendTotal {
        rows(in: range, now: now, calendar: calendar)
            .filter { (provider == nil || $0.provider == provider) && (source == nil || $0.source == source) }
            .reduce(into: SpendTotal()) { $0.add($1.total) }
    }

    /// Compare with the preceding full calendar period. Avoid extrapolating
    /// backwards from a partial first period or comparing with an empty window.
    public func previousTotal(_ range: SpendHistoryRange, now: Date = Date(), calendar: Calendar = .current) -> SpendTotal? {
        if range == .hours24 {
            return previousHours.isEmpty ? nil : previousHours.reduce(into: SpendTotal()) { $0.add($1.total) }
        }
        guard range != .all, let end = range.start(now: now, firstDay: firstDay, calendar: calendar) else { return nil }
        let count = range == .yesterday ? 1 : 1 + (calendar.dateComponents([.day], from: end, to: calendar.startOfDay(for: now)).day ?? 0)
        guard let start = calendar.date(byAdding: .day, value: -count, to: end),
              rows.contains(where: { $0.date <= start }) else { return nil }
        return rows.lazy.filter { $0.date >= start && $0.date < end }.reduce(into: SpendTotal()) { $0.add($1.total) }
    }

    /// Sources with usage in the range, largest cost (then tokens) first.
    public func sources(
        _ range: SpendHistoryRange, now: Date = Date(), calendar: Calendar = .current
    ) -> [SpendSourceTotal] {
        var sums: [String: SpendSourceTotal] = [:]
        for row in rows(in: range, now: now, calendar: calendar) {
            sums[row.source, default: SpendSourceTotal(source: row.source, provider: row.provider, total: SpendTotal())]
                .total.add(row.total)
        }
        return sums.values.filter { $0.total.tokens > 0 || $0.total.dollars > 0 }.sorted {
            if $0.total.dollars != $1.total.dollars { return $0.total.dollars > $1.total.dollars }
            if $0.total.tokens != $1.total.tokens { return $0.total.tokens > $1.total.tokens }
            return $0.source < $1.source
        }
    }

    /// Totals per source per bucket (day, week or month, by range).
    public func buckets(
        _ range: SpendHistoryRange, now: Date = Date(), calendar: Calendar = .current
    ) -> [SpendBucket] {
        var sums: [SpendBucket.ID: SpendBucket] = [:]
        for row in rows(in: range, now: now, calendar: calendar) {
            guard let start = calendar.dateInterval(of: range.granularity, for: row.date)?.start else { continue }
            let id = SpendBucket.ID(start: start, source: row.source)
            sums[id, default: SpendBucket(start: start, source: row.source, provider: row.provider, total: SpendTotal())]
                .total.add(row.total)
        }
        return sums.values.sorted { ($0.start, $0.source) < ($1.start, $1.source) }
    }

    /// Models by cost (then tokens) within the range.
    public func topModels(
        _ range: SpendHistoryRange, limit: Int = 8, now: Date = Date(), calendar: Calendar = .current
    ) -> [SpendModelTotal] {
        var sums: [String: SpendModelTotal] = [:]
        for row in rows(in: range, now: now, calendar: calendar) {
            let id = "\(row.provider.rawValue)|\(row.model)"
            sums[id, default: SpendModelTotal(provider: row.provider, model: row.model, total: SpendTotal())]
                .total.add(row.total)
        }
        // Rows with no tokens (e.g. Claude's synthetic error messages) say nothing.
        return Array(sums.values.filter { $0.total.tokens > 0 || $0.total.dollars > 0 }.sorted {
            ($0.total.dollars, $0.total.tokens) > ($1.total.dollars, $1.total.tokens)
        }.prefix(limit))
    }

    func rows(in range: SpendHistoryRange, now: Date, calendar: Calendar) -> [Row] {
        if range == .hours24 { return hours }
        guard let start = range.start(now: now, firstDay: firstDay, calendar: calendar) else { return [] }
        let first = Self.dayKey(start, calendar: calendar)
        let end = range == .yesterday ? calendar.date(byAdding: .day, value: -1, to: now)! : now
        let last = Self.dayKey(end, calendar: calendar)
        return rows.filter { $0.day >= first && $0.day <= last }
    }

    // MARK: Day keys

    static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func date(_ key: String, calendar: Calendar) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}

public enum SpendHistoryRange: String, CaseIterable, Sendable, Codable {
    case hours24, today, yesterday, days7, days30, days90, year, all

    /// Bars are days for ranges up to 90 days, weeks for a year, months for all.
    public var granularity: Calendar.Component {
        switch self {
        case .hours24: .hour
        case .today, .yesterday, .days7, .days30, .days90: .day
        case .year: .weekOfYear
        case .all: .month
        }
    }

    /// First day included; nil for "all" with no history.
    func start(now: Date, firstDay: String?, calendar: Calendar) -> Date? {
        let today = calendar.startOfDay(for: now)
        switch self {
        case .hours24: return now.addingTimeInterval(-86_400)
        case .today: return today
        case .yesterday: return calendar.date(byAdding: .day, value: -1, to: today)
        case .days7: return calendar.date(byAdding: .day, value: -6, to: today)
        case .days30: return calendar.date(byAdding: .day, value: -29, to: today)
        case .days90: return calendar.date(byAdding: .day, value: -89, to: today)
        case .year: return calendar.date(byAdding: .day, value: -364, to: today)
        case .all: return firstDay.flatMap { SpendHistory.date($0, calendar: calendar) }
        }
    }
}

public struct SpendBucket: Sendable, Identifiable {
    public struct ID: Hashable, Sendable {
        public let start: Date
        public let source: String
    }
    public let start: Date
    public let source: String
    public let provider: SpendProvider
    public var total: SpendTotal
    public var id: ID { ID(start: start, source: source) }
}

public struct SpendSourceTotal: Sendable, Identifiable {
    public let source: String
    public let provider: SpendProvider
    public var total: SpendTotal
    public var id: String { source }
}

public struct SpendModelTotal: Sendable, Identifiable {
    public let provider: SpendProvider
    public let model: String
    public var total: SpendTotal
    public var id: String { "\(provider.rawValue)|\(model)" }
}

/// The chart and the two breakdowns share the same filtered requests and clock.
public struct UsageBreakdown: Sendable {
    public fileprivate(set) var total = SpendTotal()
    public fileprivate(set) var providers: [SpendProvider: SpendTotal] = [:]
    public fileprivate(set) var times: [Date: SpendTotal] = [:]
    public fileprivate(set) var series: [SpendBucket] = []
    public fileprivate(set) var models: [SpendModelTotal] = []
}

extension SpendHistory {
    public func breakdown(
        _ range: SpendHistoryRange, now: Date = Date(), calendar: Calendar = .current, focus: Date? = nil
    ) -> UsageBreakdown {
        if let focus, let interval = calendar.dateInterval(of: range.granularity, for: focus) {
            var selected = SpendHistory()
            let points = rows(in: range, now: now, calendar: calendar).filter {
                $0.date >= interval.start && $0.date < interval.end
            }
            if range == .hours24 { selected.hours = points } else { selected.rows = points }
            return selected.breakdown(range, now: now, calendar: calendar)
        }
        var result = UsageBreakdown()
        var sums: [SpendProvider: [Date: SpendTotal]] = [:]
        for item in buckets(range, now: now, calendar: calendar) {
            result.total.add(item.total)
            result.providers[item.provider, default: SpendTotal()].add(item.total)
            result.times[item.start, default: SpendTotal()].add(item.total)
            sums[item.provider, default: [:]][item.start, default: SpendTotal()].add(item.total)
        }
        result.models = topModels(range, limit: .max, now: now, calendar: calendar)
        // Include quiet periods so a line never implies activity across a gap.
        // Bound expansion for arbitrary dates in all-time imports.
        if !sums.isEmpty, let start = range.start(now: now, firstDay: firstDay, calendar: calendar),
           var date = calendar.dateInterval(of: range.granularity, for: start)?.start {
            let end = range == .yesterday ? start : now
            for _ in 0..<600 {
                guard date <= end else { break }
                if result.times[date] == nil { result.times[date] = SpendTotal() }
                guard let next = calendar.date(byAdding: range.granularity, value: 1, to: date) else { break }
                date = next
            }
        }
        let dates = result.times.keys.sorted()
        for provider in SpendProvider.allCases {
            guard let values = sums[provider] else { continue }
            result.series += dates.map { date in
                SpendBucket(start: date, source: provider.rawValue, provider: provider, total: values[date] ?? SpendTotal())
            }
        }
        return result
    }
}
