import Foundation

/// Saved daily rows already reconcile requests across Macs. Hourly rows describe
/// the same requests and are used only to rank the most recent hours.
public struct UsageActivity: Sendable {
    public private(set) var total = SpendTotal()
    public private(set) var days: [Date: SpendTotal] = [:]
    public private(set) var currentStreak = 0
    public private(set) var longestStreak = 0
    public private(set) var tokenRecord: Date?
    public private(set) var requestRecord: Date?
    public let models: [SpendModelTotal]
    public let devices: [(key: UUID?, value: Int)]
    public let hours: [(key: Date, value: Int)]
    public let weeks: [[Date?]]
    public let today: Date

    public init(history: SpendHistory, now: Date = Date(), calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        self.today = today
        // A 365-day window always spans 53 weeks. Leave out-of-range cells blank.
        let first = calendar.date(byAdding: .day, value: -364, to: today)!
        let start = calendar.dateInterval(of: .weekOfYear, for: first)!.start
        weeks = (0..<53).map { week in
            (0..<7).map { weekday in
                let date = calendar.date(byAdding: .day, value: week * 7 + weekday, to: start)!
                return (first...today).contains(date) ? date : nil
            }
        }

        var byDevice = [UUID?: Int]()
        var byModel = [String: SpendModelTotal]()
        for row in history.rows where row.date <= now && (row.total.tokens > 0 || row.total.dollars > 0) {
            let date = calendar.startOfDay(for: row.date)
            days[date, default: SpendTotal()].add(row.total)
            total.add(row.total)
            byDevice[row.device, default: 0] += row.total.tokens
            if !row.model.isEmpty && row.total.tokens > 0 {
                let model = SpendModelTotal(provider: row.provider, model: row.model, total: SpendTotal())
                byModel[model.id, default: model].total.add(row.total)
            }
        }
        devices = byDevice.sorted {
            if $0.value != $1.value { return $0.value > $1.value }
            return ($0.key?.uuidString ?? "") < ($1.key?.uuidString ?? "")
        }
        models = byModel.values.sorted {
            $0.total.tokens == $1.total.tokens ? $0.id < $1.id : $0.total.tokens > $1.total.tokens
        }
        var byHour = [Date: Int]()
        let cutoff = calendar.dateInterval(of: .hour, for: now.addingTimeInterval(-86_400))!.start
        for row in history.hours where (cutoff...now).contains(row.date) && row.total.tokens > 0 {
            byHour[row.date, default: 0] += row.total.tokens
        }
        hours = byHour.sorted { ($0.value, $0.key) > ($1.value, $1.key) }

        var nextDay: Date?
        var run = 0
        for date in days.keys.sorted() {
            run = date == nextDay ? run + 1 : 1
            longestStreak = max(longestStreak, run)
            nextDay = calendar.date(byAdding: .day, value: 1, to: date)
            // A streak through yesterday is still live until today ends.
            if date == today || nextDay == today { currentStreak = run }
            let day = days[date]!
            if day.tokens > 0 && day.tokens >= (tokenRecord.flatMap { days[$0]?.tokens } ?? 0) { tokenRecord = date }
            if day.events > 0 && day.events >= (requestRecord.flatMap { days[$0]?.events } ?? 0) { requestRecord = date }
        }
    }
}
