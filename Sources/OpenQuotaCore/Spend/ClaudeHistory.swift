import Foundation

public struct ClaudeHistoryOptions: Sendable {
    let includeDesktop: Bool
    let backups: [URL]
    let home: URL
    var enabled: Bool { includeDesktop || !backups.isEmpty }

    public init(includeDesktop: Bool = false, backups: [URL] = [],
                home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.includeDesktop = includeDesktop
        self.backups = backups
        self.home = home
    }
}

/// A gap means there is no evidence for the date. It is not a claim that the
/// account was inactive. Never feed estimates back into measured usage.
public struct ClaudeCoverage: Sendable {
    public enum Status: Sendable { case complete, partial, missing }
    public struct Day: Sendable {
        public let date: Date
        public let status: Status
        public let tokens: Int
        public let cachedTokens: Int?
        public let hasActivity: Bool
        public let hasRequests: Bool
    }
    public let days: [Day]
    public let cacheTotals: [Int]
    public let problems: Int

    public init(history: SpendHistory = SpendHistory(), caches: [ClaudeStatsCache] = [],
                problems: Int = 0, partialDays: Set<String> = [], incomplete: Bool = false,
                now: Date = Date(), calendar: Calendar = .current) {
        self.problems = problems
        cacheTotals = caches.compactMap(\.lifetimeTokens)
        var measured: [String: Int] = [:]
        for row in history.rows where row.provider == .claude && row.total.events > 0 {
            measured[row.day, default: 0] += row.total.tokens
        }
        var evidence = Set(measured.keys)
        var estimates: [String: Int] = [:]
        for cache in caches {
            evidence.formUnion(cache.activeDays)
            for (key, value) in cache.dailyTokens {
                estimates[key] = max(value, estimates[key] ?? 0)
                evidence.insert(key)
            }
        }
        let today = calendar.startOfDay(for: now)
        var result = [Day]()
        if let first = evidence.filter({ $0 >= "2000-01-01" }).min(),
           var date = SpendHistory.date(first, calendar: calendar) {
            while date <= today {
                let key = SpendHistory.dayKey(date, calendar: calendar)
                let count = measured[key] ?? 0
                let partial = incomplete || problems > 0 || date == today || partialDays.contains(key)
                    || measured[key] == nil || (estimates[key] ?? 0) > count
                result.append(Day(date: date, status: !evidence.contains(key) ? .missing : partial ? .partial : .complete,
                                  tokens: count, cachedTokens: estimates[key], hasActivity: evidence.contains(key),
                                  hasRequests: measured[key] != nil))
                guard let next = calendar.date(byAdding: .day, value: 1, to: date), next > date else { break }
                date = next
            }
        }
        days = result
    }
}

extension LocalSpendScanner {
    /// Copies replayed later can cross both local and UTC day boundaries.
    /// Move only matching copies onto the earliest date before grouping them.
    /// Keep the original rows so a richer copy still wins during reconciliation.
    static func alignClaudeCopies(_ db: SQLiteDatabase, after priorRow: Int, days: inout Set<String>) throws {
        try db.execute("CREATE INDEX IF NOT EXISTS claude_messages ON events(identity) WHERE provider = 'claude'")
        let copies = try db.prepare("""
            SELECT DISTINCT a.identity
            FROM events a WHERE a.rowid > ?1 AND a.provider = 'claude' AND EXISTS (
                SELECT 1 FROM events b WHERE b.provider = 'claude' AND b.identity = a.identity
                AND (a.day != b.day OR CAST(a.ts / 86400 AS INTEGER) != CAST(b.ts / 86400 AS INTEGER))
            )
            """)
        var ids = [Int]()
        try copies.forEach([priorRow]) { ids.append($0.int(0)) }
        guard !ids.isEmpty else { return }
        let rows = try db.prepare("""
            SELECT rowid, day, ts, request FROM events WHERE provider = 'claude' AND identity = ?1 ORDER BY ts
            """)
        let move = try db.prepare("UPDATE events SET day = ?1, ts = ?2 WHERE rowid = ?3")
        for id in ids {
            var matches = [(row: Int, day: String, time: Double, request: Int?)]()
            try rows.forEach([id]) {
                matches.append(($0.int(0), $0.string(1), $0.double(2), $0.isNull(3) ? nil : $0.int(3)))
            }
            let fallback = matches.compactMap(\.request).min { String($0) < String($1) }
            for group in Dictionary(grouping: matches, by: { $0.request ?? fallback }).values {
                guard let first = group.first else { continue }
                for copy in group.dropFirst() where copy.day != first.day || Int(copy.time / 86400) != Int(first.time / 86400) {
                    try move.run([first.day, first.time, copy.row])
                    days.insert(first.day)
                    days.insert(copy.day)
                }
            }
        }
    }

    public func savedClaudePartialDays() throws -> Set<String> {
        var days = Set<String>()
        try open().prepare("SELECT DISTINCT day FROM pruned WHERE source LIKE 'claude:%'").forEach {
            days.insert($0.string(0))
        }
        return days
    }

    public func savedClaudeCaches() throws -> [ClaudeStatsCache] {
        var caches = [ClaudeStatsCache]()
        try open().prepare("SELECT payload FROM claude_stats ORDER BY id").forEach { row in
            let cache = try JSONDecoder().decode(ClaudeStatsCache.self, from: row.data(0))
            if !caches.contains(cache) { caches.append(cache) }
        }
        return caches
    }

    /// Persist aggregate fields only. A bad or missing replacement must leave
    /// the previous readable snapshot available when a backup is disconnected.
    func updateClaudeCaches(_ files: [URL], summary: inout SpendSummary) throws {
        let previous = try open().prepare("SELECT payload FROM claude_stats WHERE id = ?1")
        let save = try open().prepare("INSERT OR REPLACE INTO claude_stats VALUES (?1, ?2)")
        for url in files {
            try Task.checkCancellation()
            do {
                let id = Self.fingerprint(url.path)
                let snapshot = try ClaudeStatsCache.read(url)
                var cache = snapshot
                if let data = try previous.first([id], { $0.data(0) }),
                   let old = try? JSONDecoder().decode(ClaudeStatsCache.self, from: data) {
                    cache = ClaudeStatsCache(
                        dailyTokens: old.dailyTokens.merging(snapshot.dailyTokens) { _, current in current },
                        activeDays: old.activeDays.union(snapshot.activeDays),
                        lifetimeTokens: snapshot.lifetimeTokens ?? old.lifetimeTokens)
                    if old == cache { continue }
                }
                let json = String(decoding: try JSONEncoder().encode(cache), as: UTF8.self)
                try save.run([id, json])
            } catch { summary.claudeProblems += 1 }
        }
        summary.claudeCaches = try savedClaudeCaches()
    }
}
