import Foundation

/// Mistral Vibe keeps one `meta.json` per session with running totals, so a
/// session is one usage event on the day it started. The day never moves, so
/// a session resumed later replaces its own entry instead of adding a second.
enum VibeUsage {
    static func event(from data: Data) -> SpendEvent? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let stats = object["stats"] as? [String: Any],
              let sessionID = SpendLogParser.text(object["session_id"]),
              let timestamp = SpendLogParser.date(object["start_time"]) ?? SpendLogParser.date(object["end_time"])
        else { return nil }
        let prompt = SpendLogParser.integer(stats["session_prompt_tokens"]) ?? 0
        let completion = SpendLogParser.integer(stats["session_completion_tokens"]) ?? 0
        // Prompt tokens include the cached ones.
        let cached = min(SpendLogParser.integer(stats["session_cached_tokens"]) ?? 0, prompt)
        guard prompt + completion > 0 else { return nil }
        let model = SpendLogParser.text((object["config"] as? [String: Any])?["active_model"]) ?? ""
        let cost = SpendLogParser.number(stats["session_cost"]) ?? 0
        return SpendEvent(
            timestamp: timestamp, provider: .vibe, model: model,
            tokens: TokenBreakdown(input: prompt - cached, cacheRead: cached, output: completion),
            recordedUSD: cost > 0 ? cost : nil, identity: sessionID, sessionID: sessionID)
    }
}

/// OpenCode keeps messages in a SQLite database; each assistant message
/// carries its own token counts and cost. Opened read-only, never changed.
enum OpenCodeUsage {
    struct Page {
        var events: [SpendEvent]
        /// `time_updated` and id of the last row read; pass them back to read on.
        var cursor: Int
        var cursorID: String
        /// The row limit was reached; more rows are waiting.
        var more: Bool
    }

    static let databaseName = "opencode.db"

    /// Assistant messages after the cursor, in `(time_updated, id)` order, so
    /// any number of messages sharing one timestamp page through without a
    /// gap. A message updated again later is returned again; the scanner
    /// keeps the larger.
    static func read(databaseURL: URL, after cursor: Int, afterID: String = "", limit: Int) throws -> Page {
        let database = try SQLiteDatabase(readOnly: databaseURL)
        // A database without the table (an OpenCode version that keeps messages
        // elsewhere) has nothing to read; that is not a failure.
        let hasMessages = try database.prepare(
            "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'message'").first { $0.int(0) } != nil
        guard hasMessages else { return Page(events: [], cursor: cursor, cursorID: afterID, more: false) }
        let hasSession = try database.prepare(
            "SELECT 1 FROM pragma_table_info('message') WHERE name = 'session_id'").first { $0.int(0) } != nil
        let statement = try database.prepare("""
            SELECT id, time_updated,
                json_extract(data, '$.time.created'), json_extract(data, '$.modelID'),
                json_extract(data, '$.cost'),
                json_extract(data, '$.tokens.input'), json_extract(data, '$.tokens.output'),
                json_extract(data, '$.tokens.reasoning'),
                json_extract(data, '$.tokens.cache.read'), json_extract(data, '$.tokens.cache.write'),
                json_extract(data, '$.role') = 'assistant', session
            FROM (
                -- A row whose data isn't valid JSON is passed over, not an error.
                SELECT id, time_updated, CASE WHEN json_valid(data) THEN data END AS data,
                    \(hasSession ? "session_id" : "NULL") AS session
                FROM message
                WHERE time_updated > ?1 OR (time_updated = ?1 AND id > ?2)
                ORDER BY time_updated, id LIMIT ?3
            )
            ORDER BY time_updated, id
            """)
        var page = Page(events: [], cursor: cursor, cursorID: afterID, more: false)
        var rows = 0
        try statement.forEach([cursor, afterID, limit]) { row in
            rows += 1
            page.cursor = row.int(1)
            page.cursorID = row.string(0)
            // Every row moves the cursor; only assistant messages are usage.
            guard row.int(10) != 0 else { return }
            func count(_ column: Int32) -> Int { max(0, row.int(column)) }
            let tokens = TokenBreakdown(
                input: count(5), cacheWrite5m: count(9), cacheRead: count(8),
                // Reasoning is billed as output.
                output: count(6) + count(7))
            // The creation time never changes, so a message read again lands on the same day.
            let created = row.double(2)
            guard tokens.totalTokens > 0, created > 0 else { return }
            let cost = row.isNull(4) ? 0 : row.double(4)
            page.events.append(SpendEvent(
                timestamp: Date(timeIntervalSince1970: created / 1_000), provider: .opencode,
                model: row.isNull(3) ? "" : String(row.string(3).prefix(512)), tokens: tokens,
                recordedUSD: cost > 0 && cost.isFinite ? cost : nil, identity: row.string(0),
                sessionID: SpendLogParser.text(row.string(11))))
        }
        page.more = rows >= limit
        return page
    }
}

/// Reads fields out of protobuf wire data without a schema: varints,
/// length-delimited values and fixed-width numbers, by field number. Data that
/// doesn't parse yields nil; nothing here traps on garbage.
struct ProtobufMessage {
    private let data: Data

    init(_ data: Data) { self.data = data }

    private enum Value {
        case varint(UInt64)
        case bytes(Range<Data.Index>)
    }

    /// The first varint field with this number.
    func varint(_ number: Int) -> UInt64? {
        if case .varint(let value)? = first(number) { return value }
        return nil
    }

    /// A copy of the first length-delimited field with this number.
    func bytes(_ number: Int, limit: Int = .max) -> Data? {
        if case .bytes(let range)? = first(number), range.count <= limit { return Data(data[range]) }
        return nil
    }

    /// The first length-delimited field with this number, as a nested message.
    func message(_ number: Int) -> ProtobufMessage? {
        if case .bytes(let range)? = first(number) { return ProtobufMessage(data[range]) }
        return nil
    }

    private func first(_ number: Int) -> Value? {
        var index = data.startIndex
        return next(number, &index)
    }

    /// Walk repeated fields without keeping the containing blob or collecting a
    /// potentially large array of retry messages.
    func forEachMessage(_ number: Int, _ body: (ProtobufMessage) throws -> Void) rethrows {
        var index = data.startIndex
        while let value = next(number, &index) {
            if case .bytes(let range) = value { try body(ProtobufMessage(data[range])) }
        }
    }

    private func next(_ number: Int, _ index: inout Data.Index) -> Value? {
        while index < data.endIndex {
            guard let key = nextVarint(&index), key >> 3 > 0 else { return nil }
            let found = key >> 3 == UInt64(number)
            switch key & 7 {
            case 0:
                guard let value = nextVarint(&index) else { return nil }
                if found { return .varint(value) }
            case 1, 5:
                let width = key & 7 == 1 ? 8 : 4
                guard data.endIndex - index >= width else { return nil }
                index += width
            case 2:
                guard let length = nextVarint(&index), length <= UInt64(data.endIndex - index) else { return nil }
                let range = index..<(index + Int(length))
                index = range.upperBound
                if found { return .bytes(range) }
            default:
                // Groups and unknown wire types: not something to guess at.
                return nil
            }
        }
        return nil
    }

    private func nextVarint(_ index: inout Data.Index) -> UInt64? {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        while index < data.endIndex, shift < 64 {
            let byte = data[index]
            index += 1
            if shift == 63, byte > 1 { return nil }
            value |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return value }
            shift += 7
        }
        return nil
    }
}

/// Google Antigravity keeps each conversation in its own SQLite database, with
/// one protobuf record per model generation. There is no published schema:
/// the field numbers below were worked out from the numbers in real databases
/// (see docs/estimated-spend.md), so this reader is a best guess. Opened
/// read-only, never changed. A conversation that is closed has no write-ahead
/// log and is read as a plain file, so SQLite leaves no side files next to it.
enum AntigravityUsage {
    struct Usage {
        var events: [SpendEvent]
        /// Bytes of records read, for the pass budget.
        var bytes: Int
        /// The row limit was reached; later generations were left out.
        var truncated: Bool
        /// The byte or time budget ran out; later generations were left out.
        var exhausted = false
    }

    private struct OutOfBudget: Error {}

    /// Steps carry the time; a conversation with more than this is cut short.
    private static let stepLimit = 200_000
    private static let tokenLimit: UInt64 = 1_000_000_000

    /// Stops once more than `byteBudget` bytes of records were read or
    /// `shouldStop` says so. Out of budget among the steps throws, since
    /// generations without their times can't be placed on a day; among the
    /// generations it returns the ones read so far, marked `exhausted`.
    static func read(
        databaseURL: URL, limit: Int, byteBudget: Int = .max, shouldStop: () -> Bool = { false }
    ) throws -> Usage {
        let live = FileManager.default.fileExists(atPath: databaseURL.path + "-wal")
        let database = try SQLiteDatabase(readOnly: databaseURL, immutable: !live)
        var usage = Usage(events: [], bytes: 0, truncated: false)
        // Keep steps and generations in one snapshot. Either table can be absent.
        try database.execute("BEGIN")
        var tables = Set<String>()
        try database.prepare("""
            SELECT name FROM sqlite_master WHERE type = 'table'
                AND name IN ('gen_metadata', 'steps', 'trajectory_metadata_blob')
            """).forEach { tables.insert($0.string(0)) }
        guard tables.contains("steps") || tables.contains("gen_metadata") else { return usage }
        let session = databaseURL.deletingPathExtension().lastPathComponent
        let modified = try? databaseURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        var trajectory: Date?
        if tables.contains("trajectory_metadata_blob"),
           let data = try database.prepare("SELECT data FROM trajectory_metadata_blob LIMIT 1").first([], { $0.data(0) }) {
            usage.bytes += data.count
            guard usage.bytes <= byteBudget, !shouldStop() else { throw OutOfBudget() }
            trajectory = timestamp(ProtobufMessage(data).message(2))
        }

        let limit = min(max(0, limit), 100_000)
        var index = Index(session: session, groupLimit: stepLimit + limit)
        var steps = 0
        var rows = 0
        do {
            if tables.contains("steps") {
                try database.prepare("SELECT idx, metadata FROM steps WHERE metadata IS NOT NULL ORDER BY idx LIMIT ?1")
                    .forEach([stepLimit]) { row in
                        steps += 1
                        let data = row.data(1)
                        usage.bytes += data.count
                        guard usage.bytes <= byteBudget, !shouldStop() else { throw OutOfBudget() }
                        try index.consume(ProtobufMessage(data), step: true, row: row.int(0), shouldStop: shouldStop)
                    }
            }
            if tables.contains("gen_metadata") {
                let generations = try database.prepare(
                    "SELECT idx, data FROM gen_metadata WHERE data IS NOT NULL ORDER BY idx LIMIT ?1")
                do {
                    try generations.forEach([limit + 1]) { row in
                        rows += 1
                        guard rows <= limit else { return }
                        guard usage.bytes < byteBudget, !shouldStop() else { throw OutOfBudget() }
                        let data = row.data(1)
                        usage.bytes += data.count
                        guard let generation = ProtobufMessage(data).message(1) else { return }
                        try index.consume(generation, step: false, row: row.int(0), shouldStop: shouldStop)
                    }
                } catch is OutOfBudget {
                    usage.exhausted = true
                }
            }
        } catch is TooManyRecords {
            usage.truncated = true
        }
        usage.truncated = usage.truncated || rows > limit || steps >= stepLimit
        for (offset, group) in index.groups.enumerated() where group.parent == offset {
            if offset > 0, offset.isMultiple(of: 256), shouldStop() { usage.exhausted = true; break }
            // When generations are interrupted, unmatched steps may still be
            // duplicates of later generations. Leave those for the next pass.
            guard !usage.exhausted || group.hasGeneration, group.tokens.totalTokens > 0 else { continue }
            guard usage.events.count < limit else { usage.truncated = true; break }
            guard let time = group.time ?? trajectory ?? group.previousTime ?? modified else { continue }
            usage.events.append(SpendEvent(
                timestamp: time, provider: .antigravity, model: index.resolve(group), tokens: group.tokens,
                recordedUSD: nil, identity: group.identity, sessionID: session))
        }
        return usage
    }

    private static func timestamp(_ message: ProtobufMessage?) -> Date? {
        guard let seconds = message?.varint(1), (1_000_000_000...4_102_444_800).contains(seconds) else { return nil }
        let nanos = min(message?.varint(2) ?? 0, 999_999_999)
        return Date(timeIntervalSince1970: Double(seconds) + Double(nanos) / 1_000_000_000)
    }

    private struct TooManyRecords: Error {}

    private struct Model {
        var id: UInt64
        var name: String
    }

    /// One response may have different, overlapping sets of ids in generation,
    /// step and retry metadata. Keep only scalar usage, never the parent blobs.
    private struct Group {
        var parent: Int
        var identity: String
        var model: Model
        var time: Date?
        var previousTime: Date?
        var step: Int?
        var hasGeneration: Bool
        var tokens: TokenBreakdown

        mutating func merge(_ other: Group) {
            if let date = other.time { time = min(time ?? date, date) }
            if model.name.isEmpty && (!other.model.name.isEmpty || model.id == 0)
                || !isConcrete(model.name) && isConcrete(other.model.name) { model = other.model }
            hasGeneration = hasGeneration || other.hasGeneration
            previousTime = previousTime ?? other.previousTime
            tokens.input = max(tokens.input, other.tokens.input)
            tokens.cacheRead = max(tokens.cacheRead, other.tokens.cacheRead)
            tokens.cacheWrite5m = max(tokens.cacheWrite5m, other.tokens.cacheWrite5m)
            tokens.output = max(tokens.output, other.tokens.output)
        }
    }

    private struct Index {
        let session: String
        let groupLimit: Int
        var groups: [Group] = []
        var aliases: [String: Int] = [:]
        var names: [UInt64: String] = [:]
        var generationModels: [Int: Model] = [:]
        var previousTime: Date?
        var retries = 0

        mutating func consume(_ data: ProtobufMessage, step: Bool, row: Int, shouldStop: () -> Bool) throws {
            let primary = data.message(step ? 9 : 4)
            let model = step ? data.message(24) : data
            let modelID = model?.varint(step ? 1 : 3) ?? 0
            let id = modelID == 0 ? (primary?.varint(1) ?? 0) : modelID
            let first = modelName(model?.bytes(step ? 12 : 19, limit: 128))
            let second = modelName(model?.bytes(step ? 8 : 21, limit: 128))
            let name = first.isEmpty || isConcrete(second) && !isConcrete(first) ? second : first
            let declared = Model(id: id, name: name)
            if !step && !name.isEmpty { generationModels[row] = declared }
            if id > 0 && !name.isEmpty {
                // Do not infer an id whose labels disagree or are opaque.
                names[id] = isConcrete(name) && (names[id] ?? name) == name ? name : ""
            }
            let time = step ? timestamp(data.message(8)) ?? timestamp(data.message(1))
                : timestamp(data.message(9)?.message(4))
            if let primary {
                try include(primary, model: declared, time: time, step: step, row: row, attempt: 0)
            }
            var attempt = 0
            try data.forEachMessage(step ? 28 : 17) { retry in
                retries += 1
                guard retries <= stepLimit else { throw TooManyRecords() }
                if retries.isMultiple(of: 128), shouldStop() { throw OutOfBudget() }
                attempt += 1
                if let counts = retry.message(2) {
                    try include(counts, model: declared, time: time, step: step, row: row, attempt: attempt)
                }
            }
        }

        mutating func include(_ counts: ProtobufMessage, model: Model, time: Date?, step: Bool,
                              row: Int, attempt: Int) throws {
            func count(_ field: Int) -> Int? {
                let n = counts.varint(field) ?? 0
                return n <= tokenLimit ? Int(n) : nil
            }
            guard let input = count(2), let output = count(3), let written = count(4), let cached = count(5),
                  let thinking = count(9), let reply = count(10), thinking + reply <= Int(tokenLimit) else { return }
            let tokens = TokenBreakdown(input: input, cacheWrite5m: written, cacheRead: cached,
                                        output: max(output, thinking + reply))
            let keys = [11, 12, 7].compactMap { field -> String? in
                guard let id = counts.bytes(field, limit: 512), !id.isEmpty else { return nil }
                if field == 7 { return id.map { String($0, radix: 16) }.joined(separator: ".") }
                return "\(field):\(id.base64EncodedString())"
            }
            guard tokens.totalTokens > 0 || !keys.isEmpty else { return }
            let id = counts.varint(1) ?? 0
            let actual = id == 0 || id == model.id ? model : Model(id: id, name: "")
            let identity = keys.first ?? "\(session):\(step ? "step" : "generation"):\(row):\(attempt)"
            let group = Group(parent: groups.count, identity: identity, model: actual, time: time,
                              previousTime: step ? nil : previousTime, step: step ? row : nil,
                              hasGeneration: !step, tokens: tokens)
            var owner: Int?
            for key in keys {
                guard let existing = aliases[key] else { continue }
                let root = find(existing)
                if let current = owner, current != root {
                    let first = min(current, root), other = max(current, root)
                    let old = groups[other]
                    groups[first].merge(old)
                    groups[other].parent = first
                    owner = first
                } else { owner = root }
            }
            let index = owner ?? groups.count
            if owner != nil { groups[index].merge(group) }
            else {
                guard groups.count < groupLimit else { throw TooManyRecords() }
                groups.append(group)
            }
            for key in keys { aliases[key] = index }
            if !step { previousTime = groups[index].time ?? previousTime }
        }

        mutating func find(_ index: Int) -> Int {
            var root = index
            while groups[root].parent != root { root = groups[root].parent }
            groups[index].parent = root
            return root
        }

        func resolve(_ group: Group) -> String {
            let model = group.model
            if !model.name.isEmpty { return model.name }
            if let row = group.step, let generation = generationModels[row],
               model.id == 0 || model.id == generation.id { return generation.name }
            return names[model.id] ?? fallback[model.id] ?? ""
        }
    }

    private static func isConcrete(_ name: String) -> Bool {
        name.hasPrefix("gemini-") || name.hasPrefix("claude-") || name.hasPrefix("gpt-")
    }

    /// Accept compact model ids and recognizable provider display labels only.
    private static func modelName(_ data: Data?) -> String {
        guard let data, var name = String(data: data, encoding: .utf8)?.lowercased(),
              !name.hasPrefix("model_"), !name.hasPrefix("model-") else { return "" }
        if name.contains(" ") {
            guard name.hasPrefix("gemini ") || name.hasPrefix("claude ") || name.hasPrefix("gpt ") else { return "" }
            name = name.replacingOccurrences(of: " (", with: "-").replacingOccurrences(of: ")", with: "")
                .replacingOccurrences(of: " ", with: "-")
        }
        guard name.unicodeScalars.allSatisfy({ scalar in
            scalar.isASCII && (scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) || "-._:/".unicodeScalars.contains(scalar))
        }) else { return "" }
        if name.hasPrefix("claude-") {
            name = name.replacingOccurrences(of: #"^claude-(\d+(?:\.\d+)?)-(sonnet|opus|haiku)"#,
                                              with: "claude-$2-$1", options: .regularExpression)
                .replacingOccurrences(of: ".", with: "-")
        }
        return name
    }

    /// Numeric ids observed by T3 Code v0.1.15. Explicit metadata takes
    /// precedence, and an unknown or conflicting id remains unpriced.
    private static let fallback: [UInt64: String] = [
        246: "gemini-2.5-pro", 312: "gemini-2.5-flash", 313: "gemini-2.5-flash-thinking",
        329: "gemini-2.5-flash-thinking", 330: "gemini-2.5-flash-lite",
        281: "claude-sonnet-4", 282: "claude-sonnet-4", 290: "claude-opus-4", 291: "claude-opus-4",
        333: "claude-sonnet-4-5", 334: "claude-sonnet-4-5", 340: "claude-haiku-4-5", 341: "claude-haiku-4-5",
        342: "gpt-oss-120b-medium", 1026: "claude-opus-4-6", 1035: "claude-sonnet-4-6",
        1016: "gemini-3.1-pro", 1036: "gemini-3.1-pro", 1037: "gemini-3.1-pro",
        1018: "gemini-3-flash-preview", 1084: "gemini-3-flash-preview", 1047: "gemini-3-flash-preview",
        1020: "gemini-3.5-flash-medium", 1021: "gemini-3.1-flash-image", 1050: "gemini-3.1-flash-lite",
        1071: "gemini-3.6-flash-high", 1072: "gemini-3.6-flash-medium", 1073: "gemini-3.6-flash-low",
        1132: "gemini-3.5-flash-high", 1133: "gemini-3.5-flash-high", 1187: "gemini-3.5-flash-extra-low",
        1196: "gemini-3.6-flash", 1266: "gemini-3.6-flash",
        1298: "gemini-3.7-flash-high", 1299: "gemini-3.7-flash-medium", 1300: "gemini-3.7-flash-low",
        1301: "gemini-3.7-flash-tiered", 1318: "gemini-3.8-flash-high", 1319: "gemini-3.8-flash-medium",
        1320: "gemini-3.8-flash-low", 1322: "gemini-3.8-flash-tiered", 1402: "claude-opus-5-5",
        1417: "gemini-4-argon", 1418: "gemini-4-argon", 1419: "gemini-4-argon",
        1427: "gemini-4-carbon", 1437: "gemini-4-carbon", 1525: "gemini-4-hydrogen",
        1526: "gemini-4-hydrogen", 1527: "gemini-4-hydrogen", 1532: "gemini-4-neon", 1533: "gemini-4-neon",
        1537: "gemini-pro-orchestrator-neon", 1667: "gemini-pro-orchestrator",
        1669: "gemini-4-hydrogen-orchestrator", 1681: "gemini-pro-orchestrator-argon",
    ]
}
