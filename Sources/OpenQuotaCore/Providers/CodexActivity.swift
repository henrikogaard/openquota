import Foundation

/// Account aggregates have no request IDs, model, or machine provenance.
/// They form an independent series, never entries in the local spend ledger.
public struct CodexActivity: Codable, Sendable {
    public struct Summary: Codable, Sendable {
        public let lifetimeTokens, peakDailyTokens, longestRunningTurnSec, currentStreakDays, longestStreakDays: Int?
    }
    public let summary: Summary?
    public private(set) var days: [String: Int]
    public let updated: Date
    private let owner: String?

    static func decode(_ data: Data, owner: String? = nil) throws -> Self {
        struct Response: Decodable {
            struct Day: Decodable { let startDate: String; let tokens: Int }
            let summary: Summary?
            let dailyUsageBuckets: [Day]?
        }
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        var days = [String: Int]()
        let calendar = Calendar(identifier: .gregorian)
        for bucket in decoded.dailyUsageBuckets ?? [] {
            let day = bucket.startDate
            guard day.utf8.count == 10, bucket.tokens >= 0,
                  let date = SpendHistory.date(day, calendar: calendar),
                  SpendHistory.dayKey(date, calendar: calendar) == day else {
                throw CocoaError(.coderReadCorrupt)
            }
            days[day] = bucket.tokens
        }
        return Self(summary: decoded.summary, days: days, updated: Date(), owner: owner)
    }

    /// Preserve days outside a later response's window only for a known matching login.
    func incorporating(_ previous: Self?) -> Self {
        guard let owner, let previous, previous.owner == owner else { return self }
        var merged = self
        merged.days = previous.days.merging(days) { _, latest in latest }
        return merged
    }
}
