import Foundation

/// A single request from a user-selected JSONL export. Discovery chooses the
/// provider and source. Never take a path, provider or account from the row.
enum UsageImport {
    static func event(_ line: Data, provider: SpendProvider) throws -> SpendEvent? {
        guard line.count <= 16 * 1_024 else { throw CocoaError(.fileReadTooLarge) }
        if line.allSatisfy({ $0 == 32 || $0 == 9 || $0 == 10 || $0 == 13 }) { return nil }
        guard let row = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let date = SpendLogParser.date(row["timestamp"]) else {
            throw CocoaError(.fileReadCorruptFile)
        }

        func identifier(_ key: String) throws -> String {
            guard let value = SpendLogParser.text(row[key]),
                  !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  value.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return value
        }

        func count(_ key: String) throws -> Int {
            guard let value = SpendLogParser.integer(row[key] ?? 0), value <= 1_000_000_000 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return value
        }

        let tokens = try TokenBreakdown(
            input: count("inputTokens"), cacheWrite5m: count("cacheWrite5mTokens"),
            cacheWrite1h: count("cacheWrite1hTokens"), cacheRead: count("cacheReadTokens"),
            output: count("outputTokens"))
        let cost = SpendLogParser.number(row["costUSD"])
        guard tokens.totalTokens > 0, row["costUSD"] == nil || cost != nil else {
            throw CocoaError(.fileReadCorruptFile)
        }

        // Stable across folders and machines, separate from native log identities.
        let prefix = "import:\(provider.rawValue):"
        var event = try SpendEvent(
            timestamp: date, provider: provider, model: identifier("model"),
            tokens: tokens, recordedUSD: cost, identity: prefix + identifier("id"))
        if row["sessionID"] != nil {
            event.sessionID = prefix + (try identifier("sessionID"))
        }
        return event
    }
}
