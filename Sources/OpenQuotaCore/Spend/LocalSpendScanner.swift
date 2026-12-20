import Foundation

/// Reads local usage logs (Claude, Codex, Copilot CLI, Mistral Vibe session
/// files, OpenCode's database and Antigravity's conversation databases) into
/// a small SQLite database:
/// which files were read (so unchanged files are normally reused), recent
/// per-request token counts (to drop duplicates across files), and daily
/// totals per source and model (the history). One worker, bounded passes, no
/// credential reads or network requests.
public actor LocalSpendScanner {
    struct Limits: Sendable {
        /// Files not read yet that one pass takes on per source folder; files
        /// already read don't count, so a large folder is worked through
        /// over several passes instead of being cut off for good.
        var files = 2_000
        var directoryEntries = 200_000
        /// Most a compressed log may decompress to, and most requests it may hold.
        var decompressedBytes = 4 * 1_024 * 1_024 * 1_024
        var compressedEvents = 1_000_000
        /// Sanity cap; files are read in pieces, so size alone rarely matters.
        var fileBytes = 8 * 1_024 * 1_024 * 1_024
        var scanBytes = 256 * 1_024 * 1_024
        var lineBytes = 1_048_576
        var events = 100_000
        var seconds: TimeInterval = 10
        /// Per-request rows are kept this many days; older days keep only totals.
        var eventDays = 92
    }

    private struct LogFile {
        var url: URL
        var provider: SpendProvider
        /// The CLI home the file belongs to (parent of projects/ or sessions/).
        var folder: String
        var size: Int
        var modified: Date
        var isImport = false
        var recovery = false
        var desktopClient: String?
        var key: String { "\(provider.rawValue):\(isImport ? "import:" : "")\(url.path)" }
        /// Codex compresses older rollouts to `.jsonl.zst`.
        var compressed: Bool { url.pathExtension == "zst" }
    }

    private struct Parsed {
        var events: [SpendEvent]
        /// Bytes read through the last complete line; for OpenCode, the
        /// `time_updated` of the last message read.
        var endOffset: Int
        /// Bytes this read used of the pass budget.
        var bytes: Int
        /// For a database: its size and time once everything written up to
        /// then was read. Saved in place of what discovery saw, so the side
        /// files SQLite creates while reading aren't taken for a change.
        var signature: (size: Int, modified: Date)?
        /// Lines read so far, for line-based request identities.
        var lines: Int
        /// The pass ran out of time, bytes or event budget before the end.
        var interrupted: Bool
        /// Some lines couldn't be used.
        var malformed: Bool
        /// Where the parser stopped, to read on next time (Codex).
        var parserState: SpendLogParser.State
    }

    private struct SavedFile {
        var id: Int
        var size: Int
        var modified: Double
        var state: String
        var offset: Int
        var lines: Int
        var parserState: SpendLogParser.State?
        /// A part already read had lines that couldn't be used.
        var hadUnreadable = false
    }

    /// What to read of a file: from the start, or on from a saved offset.
    private struct Work {
        var file: LogFile
        var offset = 0
        var firstLine = 0
        var parserState: SpendLogParser.State?
        /// The part read earlier had lines that couldn't be used.
        var hadUnreadable = false
        /// A replacement for a damaged file is staged separately until complete.
        var repairID: Int?
        var appends: Bool { offset > 0 }
    }

    private static let schemaVersion = 6

    private let limits: Limits
    private let databaseURL: URL?
    var pricing: ModelPricing?
    var lastSync: UsageSync?
    var syncCalendar: Calendar?
    var partitions: [Int: CachedPartition] = [:]
    private var database: SQLiteDatabase?
    /// A manual recheck can take several bounded passes. Each damaged file
    /// gets one attempt per press, even if it remains damaged.
    private var recheckKeys: Set<String> = []
    private var lastFailures: Set<String> = []
    private var recoveredFiles: Int?
    private var repairProgress: [String: Work] = [:]

    /// `databaseURL` nil keeps the database in memory (tests).
    public init(databaseURL: URL? = nil) {
        limits = Limits()
        self.databaseURL = databaseURL
    }

    init(limits: Limits, pricing: ModelPricing, databaseURL: URL? = nil) {
        self.limits = limits
        self.pricing = pricing
        self.databaseURL = databaseURL
    }

    /// Deletes everything read so far: files, requests and daily totals.
    public func deleteAll() {
        database = nil
        recheckKeys.removeAll()
        lastFailures.removeAll()
        recoveredFiles = nil
        repairProgress.removeAll()
        partitions.removeAll()
        if let databaseURL {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: URL(fileURLWithPath: databaseURL.path + suffix))
            }
        }
    }

    /// Daily totals saved so far, without reading any logs.
    public func savedDays(calendar: Calendar = .current) -> [SpendDay] {
        guard let database = try? open() else { return [] }
        return (try? Self.loadDays(database, calendar: calendar)) ?? []
    }

    public func preparePricing(_ preferences: UsagePrices) async {
        let updated = await preferences.resolvePricing()
        guard !Task.isCancelled else { return }
        if pricing?.revision != updated.revision { partitions.removeAll() }
        pricing = updated
    }

    /// One bounded pass: finds log files, reads new or changed ones (newest
    /// first, taking turns between providers) until the budget runs out, and
    /// updates the daily totals for the days they touch. Call again while
    /// `pendingFiles` is above zero to continue.
    public func scan(sources: [SpendLogSource], now: Date = Date(), calendar: Calendar = .current,
                     importFolder: URL? = nil, claude: ClaudeHistoryOptions = .init(),
                     retainHistory: Bool = false, recheckUnreadable: Bool = false) -> SpendSummary {
        let start = ContinuousClock.now
        var result = SpendSummary()
        result.scannedAt = now
        result.sourceCount = sources.count
        if pricing == nil { pricing = try? ModelPricing.bundled() }
        guard let pricing else {
            result.pricingUnavailable = true
            return result
        }
        let database: SQLiteDatabase
        do { database = try open() } catch {
            result.isPartial = true
            return result
        }
        let known: [String: SavedFile]
        do { known = try Self.loadFiles(database) }
        catch { result.isPartial = true; return result }
        if recheckUnreadable {
            recoveredFiles = 0
            recheckKeys = lastFailures.union(known.compactMap { key, file in
                file.state == "read" && file.hadUnreadable ? key : nil
            })
        }
        var deferred = 0
        // Set when part of the logs went unseen this pass (discovery cut
        // short, or a read cancelled). Old requests are then kept, because a
        // log read later must still find them to be counted once.
        var incomplete = false
        let homes = sources.filter { $0.provider == .claude }.map { $0.directory.deletingLastPathComponent() }
        let extra = ClaudeHistorySources.discover(homes: claude.includeDesktop ? homes : [], backups: claude.backups,
                                                  includeDesktop: claude.includeDesktop, home: claude.home)
        result.sourceCount += extra.logs.count
        result.claudeProblems = extra.problems
        result.isPartial = extra.problems > 0
        do { result.partialClaudeDays = try savedClaudePartialDays() }
        catch { result.isPartial = true; return result }
        do { try updateClaudeCaches(extra.caches, summary: &result) } catch { result.claudeProblems += 1 }
        var files = discover(sources + extra.logs, recovery: Set(extra.logs).subtracting(sources),
                             known: known, start: start, partial: &result.isPartial,
                             deferred: &deferred, cutShort: &incomplete)
        if result.isPartial, result.claudeProblems == 0, claude.enabled { result.claudeProblems += 1 }
        if let importFolder {
            do {
                let imported = try Self.importFiles(in: importFolder)
                files += imported
                result.sourceCount += imported.count
            } catch {
                result.importUnavailable = true
                result.isPartial = true
                incomplete = true
            }
        }
        var pending: [Work] = []
        for file in files {
            guard let saved = known[file.key] else { pending.append(Work(file: file)); continue }
            if let progress = repairProgress[file.key],
               progress.file.size == file.size, progress.file.modified == file.modified {
                pending.append(progress)
                continue
            }
            let manual = recheckKeys.contains(file.key) && saved.state == "read"
            if !manual, Self.alreadyRead(file, saved) { continue }
            let unchanged = saved.size == file.size && saved.modified == file.modified.timeIntervalSince1970
            // A grown or half-read file is read on from where the last pass
            // stopped, with the Codex parser's running totals restored. Any
            // other change (shrunk, or rewritten at the same size) is read
            // again from the start.
            let resumable = (unchanged && saved.state == "partial") || (!file.isImport && saved.size < file.size)
            if manual {
                pending.append(Work(file: file, repairID: saved.id))
            } else if !file.isImport, file.provider == .opencode, saved.offset > 0 {
                // Its database is read on from the last message seen, whatever its size did.
                pending.append(Work(file: file, offset: saved.offset, parserState: saved.parserState,
                                    hadUnreadable: saved.hadUnreadable))
            } else if resumable, saved.offset > 0, !file.compressed, saved.offset <= file.size,
               file.provider == .claude || saved.parserState != nil {
                // Codex and Copilot also need the parser's saved state to read on.
                pending.append(Work(file: file, offset: saved.offset, firstLine: saved.lines,
                                    parserState: saved.parserState,
                                    hadUnreadable: saved.hadUnreadable))
            } else {
                // Also protect a previous reading when a scheduled scan or a
                // new launch encounters a rewrite of the damaged file.
                let protect = saved.hadUnreadable || saved.state == "skipped"
                pending.append(Work(file: file, repairID: protect ? saved.id : nil))
            }
        }
        result.filesReused = files.count - pending.count
        let ordered = Self.takingTurns(pending)

        var remainingBytes = limits.scanBytes
        var affectedDays = Set<String>()
        var failedKeys = Set<String>()
        var processed = 0
        for work in ordered {
            var file = work.file
            guard !Task.isCancelled, start.duration(to: .now) < .seconds(limits.seconds), remainingBytes > 0 else { break }
            repairProgress[file.key] = nil
            let requested = recheckKeys.remove(file.key) != nil
            if file.size > limits.fileBytes {
                try? Self.saveFile(database, file, state: "skipped", offset: 0, lines: 0, parserState: nil)
                result.skippedFiles += 1
                processed += 1
                continue
            }
            let parsed: Parsed
            do {
                parsed = try parse(file, from: work.offset, firstLine: work.firstLine,
                                   parserState: work.parserState, byteBudget: remainingBytes, start: start)
            } catch {
                result.isPartial = true
                failedKeys.insert(file.key)
                incomplete = true
                processed += 1
                continue
            }
            // A conversation database is retried from the start. Never replace
            // a saved complete read with the prefix left by another file's budget.
            if !file.isImport, file.provider == .antigravity, parsed.interrupted {
                if requested { recheckKeys.insert(file.key) }
                break
            }
            remainingBytes -= parsed.bytes
            if let signature = parsed.signature {
                file.size = signature.size
                file.modified = signature.modified
            }
            result.isPartial = result.isPartial || parsed.malformed
            // A file is read once, so keep requests stamped slightly ahead of
            // this Mac's clock too; they count on their own day.
            var events = parsed.events
            for index in events.indices {
                let app = file.desktopClient ?? (file.provider == .claude ? events[index].client : "")
                events[index].source = SpendSource(provider: file.provider, folder: file.folder, app: app).key
            }
            do {
                let days = try database.transaction {
                    try Self.saveEvents(
                        database, file: file, events: events, replacing: !work.appends, repairID: work.repairID,
                        state: parsed.interrupted ? "partial" : "read",
                        unreadable: parsed.malformed || work.hadUnreadable,
                        offset: parsed.endOffset, lines: parsed.lines,
                        parserState: (!file.isImport && [.claude, .vibe, .antigravity].contains(file.provider)) || file.compressed
                            ? nil : parsed.parserState,
                        calendar: calendar, blocked: file.recovery ? result.partialClaudeDays : [])
                }
                affectedDays.formUnion(days)
                if parsed.interrupted {
                    if let id = work.repairID {
                        repairProgress[file.key] = Work(file: file, offset: parsed.endOffset,
                                                        firstLine: parsed.lines, parserState: parsed.parserState,
                                                        repairID: id)
                    }
                    if requested { recheckKeys.insert(file.key) }
                    break
                }
                result.filesRead += 1
                if requested, !parsed.malformed, !work.hadUnreadable { recoveredFiles? += 1 }
            } catch RepairError.invalidReplacement {
                // Remember a rejected rewrite, but keep the old requests.
                // Offset zero requires the next change to pass validation
                // from the beginning, even if it grows after truncation.
                if let saved = known[file.key] {
                    if requested, parsed.malformed, saved.hadUnreadable, saved.offset > 0,
                       file.size > saved.size, !file.isImport, !file.compressed,
                       file.provider == .claude || saved.parserState != nil {
                        // An old bad line need not hide new requests in a live log.
                        // Keep its append cursor and process the suffix next pass.
                        deferred += 1
                    } else if !Self.alreadyRead(file, saved) || saved.state == "skipped" {
                        try? Self.saveFile(database, file, state: "read", offset: 0, lines: 0,
                                           parserState: nil, unreadable: true)
                    }
                }
                failedKeys.insert(file.key)
                result.isPartial = true
            } catch {
                result.isPartial = true
                incomplete = true
                failedKeys.insert(file.key)
            }
            processed += 1
        }
        result.pendingFiles = ordered.count - processed + deferred
        if result.pendingFiles == 0 {
            recheckKeys.removeAll()
            repairProgress.removeAll()
            result.recoveredFiles = recoveredFiles
            recoveredFiles = nil
            try? database.execute("DROP TABLE IF EXISTS temp.repair_events")
        }
        do {
            try database.transaction {
                try database.prepare("SELECT day FROM dirty").forEach { affectedDays.insert($0.string(0)) }
                let revision = try database.prepare("SELECT value FROM price_revision LIMIT 1").first { $0.string(0) }
                if revision != pricing.revision {
                    try database.prepare("SELECT DISTINCT day FROM events").forEach { affectedDays.insert($0.string(0)) }
                    try database.execute("DELETE FROM price_revision")
                    try database.prepare("INSERT INTO price_revision VALUES (?1)").run([pricing.revision])
                }
                try Self.recompute(database, days: affectedDays, pricing: pricing, calendar: calendar)
                for key in affectedDays {
                    if let date = SpendHistory.date(key, calendar: calendar) {
                        let day = Int(floor(date.timeIntervalSince1970 / 86400))
                        for index in day...day + 2 { partitions[index] = nil }
                    }
                }
                try database.execute("DELETE FROM dirty")
                if result.pendingFiles == 0, !incomplete, !Task.isCancelled, !retainHistory {
                    try Self.prune(database, now: now, keepDays: limits.eventDays, calendar: calendar, keepClaude: claude.enabled)
                    if !claude.enabled { result.partialClaudeDays = try savedClaudePartialDays() }
                }
            }
        } catch {
            result.isPartial = true
        }
        let active = Set(files.map(\.key))
        result.skippedFiles = 0
        lastFailures = failedKeys
        do {
            try database.prepare("SELECT key, state, unreadable FROM files WHERE state = 'skipped' OR unreadable = 1")
                .forEach { row in
                    let key = row.string(0)
                    guard active.contains(key) else { return }
                    if row.string(1) == "skipped" { result.skippedFiles += 1 }
                    if row.int(2) == 1 { result.unreadableFiles += 1 }
                    failedKeys.insert(key)
                }
        } catch { result.isPartial = true }
        for file in files where failedKeys.remove(file.key) != nil {
            result.fileProblems[file.provider, default: 0] += 1
        }
        // Skipped files and unusable lines leave the totals short, until those files change.
        result.isPartial = result.isPartial || result.skippedFiles > 0 || result.unreadableFiles > 0
        result.days = (try? Self.loadDays(database, calendar: calendar)) ?? []
        result.claudeProblems += result.fileProblems[.claude] ?? 0
        result.hasLogs = !files.isEmpty || !result.days.isEmpty
        return result
    }

    public func codexProfile(_ id: UUID) throws -> CodexActivity? {
        let row = try open().prepare("SELECT payload FROM codex_profiles WHERE id = ?1")
        guard let data = try row.first([id.uuidString], { $0.data(0) }) else { return nil }
        return try JSONDecoder().decode(CodexActivity.self, from: data)
    }

    public func saveProfile(_ activity: CodexActivity, id: UUID) throws -> CodexActivity {
        try Task.checkCancellation()
        let merged = activity.incorporating(try codexProfile(id))
        let data = try JSONEncoder().encode(merged)
        try open().prepare("INSERT OR REPLACE INTO codex_profiles VALUES (?1, ?2)")
            .run([id.uuidString, String(decoding: data, as: UTF8.self)])
        return merged
    }

    public func forgetProfile(_ id: UUID) throws {
        try open().prepare("DELETE FROM codex_profiles WHERE id = ?1").run([id.uuidString])
    }

    // MARK: Database

    func open() throws -> SQLiteDatabase {
        if let database { return database }
        let database = try SQLiteDatabase(url: databaseURL)
        let version = database.userVersion
        guard [0, 4, 5, Self.schemaVersion].contains(version) else { throw CocoaError(.fileReadUnsupportedScheme) }
        if version == 0 {
            try database.execute("PRAGMA auto_vacuum = INCREMENTAL")
            try database.transaction {
                try database.execute("""
                    CREATE TABLE files(
                        id INTEGER PRIMARY KEY, key TEXT NOT NULL UNIQUE, size INTEGER NOT NULL,
                        mtime REAL NOT NULL, state TEXT NOT NULL, offset INTEGER NOT NULL,
                        lines INTEGER NOT NULL, parser TEXT, unreadable INTEGER NOT NULL);
                    CREATE TABLE events(
                        file INTEGER NOT NULL, day TEXT NOT NULL, ts REAL NOT NULL, provider TEXT NOT NULL,
                        source TEXT NOT NULL, model TEXT NOT NULL,
                        input INTEGER NOT NULL, cache_write_5m INTEGER NOT NULL, cache_write_1h INTEGER NOT NULL,
                        cache_read INTEGER NOT NULL, output INTEGER NOT NULL, token_fast INTEGER NOT NULL,
                        recorded REAL, identity INTEGER NOT NULL, request INTEGER,
                        sidechain INTEGER NOT NULL, has_speed INTEGER NOT NULL, fast INTEGER NOT NULL,
                        ultrafast INTEGER NOT NULL);
                    CREATE INDEX events_day ON events(day);
                    CREATE INDEX events_file ON events(file);
                    CREATE TABLE days(
                        day TEXT NOT NULL, provider TEXT NOT NULL, source TEXT NOT NULL, model TEXT NOT NULL,
                        estimated REAL NOT NULL, recorded REAL NOT NULL, priced INTEGER NOT NULL,
                        unpriced INTEGER NOT NULL, input INTEGER NOT NULL, cache_write INTEGER NOT NULL,
                        cache_read INTEGER NOT NULL, output INTEGER NOT NULL,
                        PRIMARY KEY(day, provider, source, model));
                    CREATE TABLE pruned(day TEXT NOT NULL, source TEXT NOT NULL, PRIMARY KEY(day, source));
                    """)
                try database.setUserVersion(4)
            }
        }
        if database.userVersion == 4 {
            try database.transaction {
                try database.execute("""
                    ALTER TABLE events ADD COLUMN session INTEGER;
                    CREATE INDEX events_timestamp ON events(ts);
                    ALTER TABLE days ADD COLUMN savings REAL NOT NULL DEFAULT 0;
                    ALTER TABLE days ADD COLUMN sessions TEXT NOT NULL DEFAULT '';
                    CREATE TABLE dirty(day TEXT PRIMARY KEY);
                    CREATE TABLE price_revision(value TEXT);
                    UPDATE files SET state = 'rescan', offset = 0, parser = NULL;
                    """)
                try database.setUserVersion(5)
            }
        }
        if database.userVersion == 5 {
            try database.transaction {
                try database.execute("""
                    ALTER TABLE days ADD COLUMN unpriced_tokens INTEGER;
                    INSERT OR IGNORE INTO dirty SELECT DISTINCT day FROM events;
                    CREATE TABLE peer_receipts(folder INTEGER, day INTEGER, id TEXT, signature TEXT, received REAL,
                                              PRIMARY KEY(folder, day, id));
                    """)
                try database.setUserVersion(Self.schemaVersion)
            }
        }
        try database.execute("CREATE TABLE IF NOT EXISTS codex_profiles(id TEXT PRIMARY KEY, payload TEXT NOT NULL)")
        if try database.prepare("SELECT 1 FROM sqlite_master WHERE name='claude_stats'").first([], { $0.int(0) }) == nil {
            try database.transaction {
                try database.execute("""
                    CREATE TABLE claude_stats(id INTEGER PRIMARY KEY, payload TEXT NOT NULL);
                    INSERT OR IGNORE INTO dirty SELECT DISTINCT day FROM events;
                    """)
            }
        }
        self.database = database
        return database
    }

    private static func loadFiles(_ database: SQLiteDatabase) throws -> [String: SavedFile] {
        var files: [String: SavedFile] = [:]
        try database.prepare("SELECT key, size, mtime, state, offset, lines, parser, unreadable, id FROM files").forEach { row in
            let state = row.isNull(6) ? nil
                : try? JSONDecoder().decode(SpendLogParser.State.self, from: Data(row.string(6).utf8))
            files[row.string(0)] = SavedFile(
                id: row.int(8), size: row.int(1), modified: row.double(2), state: row.string(3), offset: row.int(4),
                lines: row.int(5), parserState: state, hadUnreadable: row.int(7) != 0)
        }
        return files
    }

    /// Saves how far a file was read; returns its row id.
    @discardableResult
    private static func saveFile(
        _ database: SQLiteDatabase, _ file: LogFile, state: String, offset: Int, lines: Int,
        parserState: SpendLogParser.State?, unreadable: Bool = false
    ) throws -> Int {
        let parser = try parserState.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        try database.prepare("""
            INSERT INTO files(key, size, mtime, state, offset, lines, parser, unreadable)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
            ON CONFLICT(key) DO UPDATE SET size = ?2, mtime = ?3, state = ?4, offset = ?5, lines = ?6,
                parser = ?7, unreadable = ?8
            """).run([file.key, file.size, file.modified.timeIntervalSince1970, state, offset, lines, parser, unreadable])
        return try database.prepare("SELECT id FROM files WHERE key = ?1").first([file.key]) { $0.int(0) } ?? 0
    }

    /// Request identities are compared, never shown: a 64-bit FNV-1a hash
    /// keeps the table small.
    static func fingerprint(_ text: String) -> Int {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return Int(bitPattern: UInt(hash))
    }

    private enum RepairError: Error { case invalidReplacement }

    /// Saves a file's requests (replacing earlier ones, or appending to them)
    /// and how far it was read; returns the days touched.
    private static func saveEvents(
        _ database: SQLiteDatabase, file: LogFile, events: [SpendEvent], replacing: Bool, repairID: Int?,
        state: String, unreadable: Bool, offset: Int, lines: Int, parserState: SpendLogParser.State?,
        calendar: Calendar, blocked: Set<String>
    ) throws -> Set<String> {
        if let repairID {
            let lineBased = file.isImport || [.claude, .codex, .copilot].contains(file.provider)
            guard !unreadable, state == "partial" || !lineBased || offset == file.size else {
                throw RepairError.invalidReplacement
            }
            // Only sanitized usage rows go into this connection-local table.
            // A crash or cancellation leaves all published rows untouched.
            try database.execute("""
                CREATE TEMP TABLE IF NOT EXISTS repair_events AS SELECT * FROM events WHERE 0;
                CREATE INDEX IF NOT EXISTS temp.repair_file ON repair_events(file);
                """)
            if replacing {
                try database.prepare("DELETE FROM repair_events WHERE file = ?1").run([repairID])
            }
            _ = try insertEvents(database, id: repairID, events: events, staging: true,
                                 calendar: calendar, blocked: blocked)
            if state == "partial" { return [] }
            // Duplicates in the replacement must not mask lost requests.
            let missing = try database.prepare("""
                SELECT identity, request FROM events WHERE file = ?1
                EXCEPT SELECT identity, request FROM repair_events WHERE file = ?1 LIMIT 1
                """).first([repairID]) { _ in true }
            guard missing == nil else { throw RepairError.invalidReplacement }
        }
        let id = try saveFile(database, file, state: state, offset: offset, lines: lines,
                              parserState: parserState, unreadable: unreadable)
        var days = Set<String>()
        if replacing || repairID != nil {
            try database.prepare("SELECT DISTINCT day FROM events WHERE file = ?1").forEach([id]) {
                days.insert($0.string(0))
            }
            try database.prepare("DELETE FROM events WHERE file = ?1").run([id])
        }
        let matchCopies = file.provider == .claude && !file.isImport && (!events.isEmpty || repairID != nil)
        let priorRow = matchCopies ? try database.prepare("SELECT MAX(rowid) FROM events").first { $0.int(0) } : nil
        if let repairID {
            try database.prepare("SELECT DISTINCT day FROM repair_events WHERE file = ?1").forEach([repairID]) {
                days.insert($0.string(0))
            }
            try database.prepare("INSERT INTO events SELECT * FROM repair_events WHERE file = ?1").run([repairID])
            try database.prepare("DELETE FROM repair_events WHERE file = ?1").run([repairID])
        } else {
            days.formUnion(try insertEvents(database, id: id, events: events, staging: false,
                                           calendar: calendar, blocked: blocked))
        }
        if let priorRow {
            try alignClaudeCopies(database, after: priorRow, days: &days)
        }
        let mark = try database.prepare("INSERT OR IGNORE INTO dirty VALUES (?1)")
        for day in days { try mark.run([day]) }
        return days
    }

    private static func insertEvents(
        _ database: SQLiteDatabase, id: Int, events: [SpendEvent], staging: Bool,
        calendar: Calendar, blocked: Set<String>
    ) throws -> Set<String> {
        var days = Set<String>()
        let table = staging ? "repair_events" : "events"
        let insert = try database.prepare("""
            INSERT INTO \(table)(file, day, ts, provider, source, model, input, cache_write_5m, cache_write_1h,
                cache_read, output, token_fast, recorded, identity, request, sidechain, has_speed, fast, ultrafast, session)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18, ?19, ?20)
            """)
        for event in events {
            let day = SpendHistory.dayKey(event.timestamp, calendar: calendar)
            // A backup might contain the very requests that became a saved
            // daily total before matching IDs were retained. Keep one total.
            guard !blocked.contains(day) else { continue }
            days.insert(day)
            let t = event.tokens
            try insert.run([
                id, day, event.timestamp.timeIntervalSince1970, event.provider.rawValue, event.source,
                event.model, t.input, t.cacheWrite5m, t.cacheWrite1h, t.cacheRead, t.output, t.isFast,
                event.recordedUSD, fingerprint(event.identity), event.requestID.map(fingerprint),
                event.sidechain, event.hasSpeed, event.fast, event.ultrafast, event.sessionID.map(fingerprint),
            ])
        }
        return days
    }

    static func readEvents(_ database: SQLiteDatabase, predicate: String, arguments: [Any]) throws -> [SpendEvent] {
        let select = try database.prepare("""
            SELECT ts, provider, source, model, input, cache_write_5m, cache_write_1h, cache_read, output,
                token_fast, recorded, identity, request, sidechain, has_speed, fast, ultrafast, session
            FROM events WHERE \(predicate)
            """)
        var events: [SpendEvent] = []
        try select.forEach(arguments) { row in
            guard let provider = SpendProvider(rawValue: row.string(1)) else { return }
            var event = SpendEvent(
                timestamp: Date(timeIntervalSince1970: row.double(0)), provider: provider,
                model: row.string(3),
                tokens: TokenBreakdown(
                    input: row.int(4), cacheWrite5m: row.int(5), cacheWrite1h: row.int(6),
                    cacheRead: row.int(7), output: row.int(8), isFast: row.int(9) != 0),
                recordedUSD: row.isNull(10) ? nil : row.double(10), identity: String(row.int(11)),
                sidechain: row.int(13) != 0, hasSpeed: row.int(14) != 0,
                fast: row.int(15) != 0, ultrafast: row.int(16) != 0)
            event.requestID = row.isNull(12) ? nil : String(row.int(12))
            event.source = row.string(2)
            event.sessionID = row.isNull(17) ? nil : String(row.int(17))
            events.append(event)
        }
        return events
    }

    /// Rebuilds the daily totals for `days` from the requests in the database.
    /// A source whose requests for a day were already pruned keeps its totals
    /// for that day: new requests for it come from copied or resumed sessions
    /// and would double count. Other sources (a newly connected folder) are
    /// counted as usual.
    private static func recompute(
        _ database: SQLiteDatabase, days: Set<String>, pricing: ModelPricing, calendar: Calendar
    ) throws {
        guard !days.isEmpty else { return }
        let prunedSources = try database.prepare("SELECT source FROM pruned WHERE day = ?1")
        let savedSources = try database.prepare("SELECT DISTINCT source FROM days WHERE day = ?1")
        let deleteSourceEvents = try database.prepare("DELETE FROM events WHERE day = ?1 AND source = ?2")
        let deleteSourceDay = try database.prepare("DELETE FROM days WHERE day = ?1 AND source = ?2")
        let insert = try database.prepare("""
            INSERT OR REPLACE INTO days(day, provider, source, model, estimated, recorded, priced, unpriced,
                input, cache_write, cache_read, output, savings, sessions, unpriced_tokens)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15)
            """)
        for day in days {
            var pruned = Set<String>()
            try prunedSources.forEach([day]) { pruned.insert($0.string(0)) }
            for source in pruned { try deleteSourceEvents.run([day, source]) }
            let events = try readEvents(database, predicate: "day = ?1", arguments: [day])
            var stale = Set<String>()
            try savedSources.forEach([day]) { stale.insert($0.string(0)) }
            for source in stale.subtracting(pruned) { try deleteSourceDay.run([day, source]) }
            for total in aggregate(deduplicate(events), pricing: pricing, calendar: calendar) {
                let t = total.total
                try insert.run([
                    day, total.provider.rawValue, total.source, total.model, t.estimatedUSD, t.recordedUSD,
                    t.pricedEvents, t.unpricedEvents, t.inputTokens, t.cacheWriteTokens, t.cacheReadTokens,
                    t.outputTokens, t.savingsUSD, t.sessions.sorted().map(String.init).joined(separator: ","), t.unpricedTokens,
                ])
            }
        }
    }

    /// Drops per-request rows older than `keepDays`; their days keep their totals.
    private static func prune(_ database: SQLiteDatabase, now: Date, keepDays: Int, calendar: Calendar, keepClaude: Bool) throws {
        let cutoff = calendar.date(byAdding: .day, value: -keepDays, to: calendar.startOfDay(for: now))!
        let key = SpendHistory.dayKey(cutoff, calendar: calendar)
        let filter = keepClaude ? "day < ?1 AND provider != 'claude'" : "day < ?1"
        try database.prepare("INSERT OR IGNORE INTO pruned(day, source) SELECT DISTINCT day, source FROM events WHERE " + filter)
            .run([key])
        try database.prepare("DELETE FROM events WHERE " + filter).run([key])
        try database.execute("PRAGMA incremental_vacuum")
    }

    static func loadDays(_ database: SQLiteDatabase, calendar: Calendar) throws -> [SpendDay] {
        var days: [SpendDay] = []
        try database.prepare("""
            SELECT day, provider, source, model, estimated, recorded, priced, unpriced, input, cache_write,
                cache_read, output, savings, sessions, unpriced_tokens FROM days ORDER BY day
            """).forEach { row in
            guard let date = SpendHistory.date(row.string(0), calendar: calendar),
                  let provider = SpendProvider(rawValue: row.string(1)) else { return }
            var total = SpendTotal()
            total.estimatedUSD = row.double(4)
            total.recordedUSD = row.double(5)
            total.pricedEvents = row.int(6)
            total.unpricedEvents = row.int(7)
            total.inputTokens = row.int(8)
            total.cacheWriteTokens = row.int(9)
            total.cacheReadTokens = row.int(10)
            total.outputTokens = row.int(11)
            total.savingsUSD = row.double(12)
            total.restoreCoverage(row.isNull(14) ? nil : row.int(14))
            total.sessions = Set(row.string(13).split(separator: ",").compactMap { Int($0) })
            days.append(SpendDay(date: date, provider: provider, source: row.string(2), model: row.string(3), total: total))
        }
        return days
    }

    // MARK: Files

    /// Newest first within each provider, alternating between providers so
    /// one provider's many files can't use up the pass.
    private static func takingTurns(_ files: [Work]) -> [Work] {
        var queues = SpendProvider.allCases.map { provider in
            files.filter { $0.file.provider == provider }.sorted { $0.file.modified > $1.file.modified }[...]
        }
        var ordered: [Work] = []
        while queues.contains(where: { !$0.isEmpty }) {
            for index in queues.indices {
                if let next = queues[index].popFirst() { ordered.append(next) }
            }
        }
        return ordered
    }

    /// Size and modification time of a tool's database together with its
    /// write-ahead log, where recent writes sit until the tool folds them in.
    private static func openCodeStat(_ url: URL) -> (size: Int, modified: Date)? {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        // Fresh values each time: a URL caches the ones it was asked for before.
        func values(_ path: String) -> URLResourceValues? {
            try? URL(fileURLWithPath: path).resourceValues(forKeys: keys)
        }
        guard let main = values(url.path), main.isRegularFile == true,
              let size = main.fileSize, let modified = main.contentModificationDate else { return nil }
        let wal = values(url.path + "-wal")
        return (size + (wal?.fileSize ?? 0), max(modified, wal?.contentModificationDate ?? modified))
    }

    /// Read to the end already, and unchanged since.
    private static func alreadyRead(_ file: LogFile, _ saved: SavedFile) -> Bool {
        saved.size == file.size && saved.modified == file.modified.timeIntervalSince1970
            && (saved.state == "read" || saved.state == "skipped")
    }

    /// Read only the named exports in the folder the user selected. Never
    /// follow symlinks, descend into subdirectories or parse unrelated files.
    private static func importFiles(in folder: URL) throws -> [LogFile] {
        guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let names = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        var files = [LogFile]()
        for provider in SpendProvider.allCases {
            let name = provider.rawValue + ".jsonl"
            guard names.contains(name) else { continue }
            let url = folder.appendingPathComponent(name)
            let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
            guard values.isSymbolicLink == false, values.isRegularFile == true,
                  let size = values.fileSize, let modified = values.contentModificationDate else { continue }
            files.append(LogFile(url: url, provider: provider, folder: "import", size: size, modified: modified, isImport: true))
        }
        return files
    }

    private func discover(
        _ sources: [SpendLogSource], recovery: Set<SpendLogSource>, known: [String: SavedFile], start: ContinuousClock.Instant,
        partial: inout Bool, deferred: inout Int, cutShort: inout Bool
    ) -> [LogFile] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        var files: [LogFile] = []
        var paths = Set<String>()
        var readError = false
        // Each source gets its own entry and file budget, so a large Claude
        // folder can't hide the Codex one.
        for source in sources {
            guard fm.fileExists(atPath: source.directory.path) else { continue }
            if source.provider == .opencode {
                // One database, found by name: its folder holds far too much to walk.
                let url = source.directory.appendingPathComponent(OpenCodeUsage.databaseName)
                guard let stat = Self.openCodeStat(url) else { continue }
                let file = LogFile(url: url, provider: .opencode, folder: source.folder,
                                   size: stat.size, modified: stat.modified)
                if paths.insert(file.key).inserted { files.append(file) }
                continue
            }
            let client: String? = switch source.directory.lastPathComponent {
            case "local-agent-mode-sessions" where source.provider == .claude: "cowork"
            case "claude-code-sessions" where source.provider == .claude: "claude-desktop"
            default: nil
            }
            guard let enumerator = fm.enumerator(
                at: source.directory, includingPropertiesForKeys: keys,
                options: client == nil ? [.skipsHiddenFiles, .skipsPackageDescendants] : [.skipsPackageDescendants],
                errorHandler: { _, _ in readError = true; return true }
            ) else { partial = true; continue }
            let folder = client == nil ? source.folder : source.directory.path
            var visited = 0
            var found = 0
            for case let url as URL in enumerator {
                visited += 1
                guard visited <= limits.directoryEntries, !Task.isCancelled,
                      start.duration(to: .now) < .seconds(limits.seconds) else {
                    partial = true
                    cutShort = true
                    break
                }
                guard let values = try? url.resourceValues(forKeys: Set(keys)) else {
                    partial = true
                    continue
                }
                if values.isSymbolicLink == true || (url.lastPathComponent.hasPrefix(".") && !url.lastPathComponent.hasPrefix(".claude")) {
                    enumerator.skipDescendants()
                    continue
                }
                let wanted = switch source.provider {
                case .claude: url.pathExtension == "jsonl"
                case .codex: url.pathExtension == "jsonl" || url.lastPathComponent.hasSuffix(".jsonl.zst")
                case .copilot: url.lastPathComponent == "events.jsonl"
                case .vibe: url.lastPathComponent == "meta.json"
                case .antigravity: url.pathExtension == "db"
                default: false
                }
                guard values.isRegularFile == true, wanted,
                      var size = values.fileSize, var modified = values.contentModificationDate else { continue }
                // A conversation still open keeps its newest rows in the write-ahead log.
                if source.provider == .antigravity, let stat = Self.openCodeStat(url) { (size, modified) = stat }
                let file = LogFile(url: url, provider: source.provider, folder: folder, size: size, modified: modified,
                                   recovery: recovery.contains(source), desktopClient: client)
                guard paths.insert(file.key).inserted else { continue }
                // Files already read cost nothing and don't use up the pass.
                if !recheckKeys.contains(file.key), repairProgress[file.key] == nil,
                   let saved = known[file.key], Self.alreadyRead(file, saved) {
                    files.append(file)
                } else if found < limits.files {
                    files.append(file)
                    found += 1
                } else {
                    // Left for a later pass, once these have been read.
                    deferred += 1
                }
            }
        }
        partial = partial || readError
        return files
    }

    /// Reads complete lines from `offset` until the end of the file or the
    /// pass budget, and stops at the last complete line so a line still being
    /// written is read next time.
    private func parse(
        _ file: LogFile, from offset: Int, firstLine: Int, parserState: SpendLogParser.State?,
        byteBudget: Int, start: ContinuousClock.Instant
    ) throws -> Parsed {
        switch file.provider {
        case _ where file.isImport: break
        case .opencode:
            // A database that can't be read right now (busy, locked, damaged)
            // throws: nothing is saved, the total is marked partial, and it
            // is tried again next pass.
            let page = try OpenCodeUsage.read(
                databaseURL: file.url, after: offset, afterID: parserState?.cursorID ?? "",
                limit: limits.events)
            var state = SpendLogParser.State()
            state.cursorID = page.cursorID
            var parsed = Parsed(events: page.events, endOffset: page.cursor, bytes: page.events.count * 256,
                                lines: 0, interrupted: page.more, malformed: false, parserState: state)
            // The size and time taken now cover a write that landed during the
            // read above, which that read may not have seen. Only when a second
            // look finds nothing more are they safe to save as "read".
            if !page.more, let stat = Self.openCodeStat(file.url),
               let probe = try? OpenCodeUsage.read(
                   databaseURL: file.url, after: page.cursor, afterID: page.cursorID, limit: 1),
               probe.cursor == page.cursor, probe.cursorID == page.cursorID {
                parsed.signature = stat
            }
            return parsed
        case .vibe:
            // One small JSON document per session, read whole each time it changes.
            guard file.size <= 16 * 1_048_576 else {
                return Parsed(events: [], endOffset: 0, bytes: 0, lines: 0, interrupted: false,
                              malformed: true, parserState: SpendLogParser.State())
            }
            let data = try Data(contentsOf: file.url)
            return Parsed(events: VibeUsage.event(from: data).map { [$0] } ?? [], endOffset: 0,
                          bytes: data.count, lines: 0, interrupted: false, malformed: false,
                          parserState: SpendLogParser.State())
        case .antigravity:
            // One conversation per database, read whole each time it changes.
            // A database that is busy throws: what was read before is kept,
            // and it is tried again next pass.
            let seconds = limits.seconds
            let usage = try AntigravityUsage.read(
                databaseURL: file.url, limit: limits.events, byteBudget: byteBudget,
                shouldStop: { Task.isCancelled || start.duration(to: .now) >= .seconds(seconds) })
            // Cut short by what other files used of this pass: read again
            // next pass. Too large even for a whole pass: a partial total.
            let again = usage.exhausted && byteBudget < limits.scanBytes
            return Parsed(events: usage.events, endOffset: 0, bytes: usage.bytes, lines: 0, interrupted: again,
                          malformed: usage.truncated || (usage.exhausted && !again),
                          parserState: SpendLogParser.State())
        case .claude, .codex, .copilot:
            break
        default: throw CocoaError(.fileReadUnsupportedScheme)
        }
        if file.compressed { return try parseCompressed(file) }
        let handle = try FileHandle(forReadingFrom: file.url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        var parser = SpendLogParser(provider: file.provider, fileIdentity: file.url.path)
        if let parserState { parser.state = parserState }
        var buffer = Data()
        var bufferStart = offset
        var events: [SpendEvent] = []
        var bytes = offset
        var lineNumber = firstLine
        var oversized = false
        var malformed = false
        var interrupted = false
        reading: while true {
            // Always finish at least one line, so a pass can't stall on a file.
            let progressed = bufferStart > offset
            guard !Task.isCancelled, start.duration(to: .now) < .seconds(limits.seconds) || !progressed,
                  events.count < limits.events, bytes - offset < byteBudget || !progressed else {
                interrupted = true
                break
            }
            // Snapshot size bounds a file that keeps growing while it is being read.
            let budgetLeft = progressed ? max(1, byteBudget - (bytes - offset)) : 65_536
            let chunk = try handle.read(upToCount: min(65_536, budgetLeft, max(0, file.size - bytes))) ?? Data()
            bytes += chunk.count
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                lineNumber += 1
                let length = buffer.distance(from: buffer.startIndex, to: newline)
                if !oversized && length <= limits.lineBytes {
                    let line = Data(buffer[..<newline])
                    if file.isImport {
                        do {
                            if let row = try UsageImport.event(line, provider: file.provider) { events.append(row) }
                        } catch { malformed = true }
                    } else {
                        events.append(contentsOf: parser.parse(line, lineNumber: lineNumber))
                    }
                } else if !oversized && (file.isImport || Self.oversizedLineMatters(file.provider, head: buffer)) {
                    malformed = true
                }
                buffer.removeSubrange(...newline)
                bufferStart += length + 1
                oversized = false
                if bufferStart - offset >= byteBudget || events.count >= limits.events {
                    interrupted = bufferStart < file.size
                    break reading
                }
            }
            if buffer.count > limits.lineBytes {
                // Judged once, by how the line starts; the rest is skipped.
                if !oversized && (file.isImport || Self.oversizedLineMatters(file.provider, head: buffer)) { malformed = true }
                bufferStart += buffer.count
                buffer.removeAll(keepingCapacity: false)
                oversized = true
            }
            if chunk.isEmpty {
                // Extracted JSONL need not end in a newline. Live transcripts
                // may still be writing their final object; keep its offset.
                if file.recovery, !oversized, !buffer.isEmpty, bytes == file.size {
                    let tail = parser.parse(buffer, lineNumber: lineNumber + 1)
                    if !tail.isEmpty {
                        events += tail
                        bufferStart = bytes
                        lineNumber += 1
                    }
                }
                break
            }
        }
        return Parsed(events: events, endOffset: bufferStart, bytes: bufferStart - offset, lines: lineNumber, interrupted: interrupted,
                      malformed: malformed || parser.incomplete, parserState: parser.state)
    }

    /// Whether a line too long to read could have held usage. Codex writes
    /// whole tool outputs as `response_item` lines, which never carry token
    /// counts, so skipping one loses nothing; any other long line is unknown.
    static func oversizedLineMatters(_ provider: SpendProvider, head: Data) -> Bool {
        guard provider == .codex else { return true }
        let prefix = String(decoding: head.prefix(512), as: UTF8.self)
        let header = prefix.components(separatedBy: #""payload""#)[0]
        return !header.contains(#""type":"response_item""#) && !header.contains(#""type":"compacted""#)
    }

    /// Reads a compressed log from start to end in one go: a compressed
    /// stream can't be picked up half-way, and these archives don't change.
    /// A file that is damaged or cut off keeps what was read and is marked
    /// as having unusable lines.
    private func parseCompressed(_ file: LogFile) throws -> Parsed {
        // The same identity as the plain log it was compressed from.
        var parser = SpendLogParser(provider: file.provider, fileIdentity: file.url.deletingPathExtension().path)
        var buffer = Data()
        var events: [SpendEvent] = []
        var lineNumber = 0
        var malformed = false
        var oversized = false
        let lineBytes = limits.lineBytes
        let eventLimit = limits.compressedEvents
        do {
            try ZstdFile.read(file.url, maxOutput: limits.decompressedBytes) { chunk in
                try Task.checkCancellation()
                buffer.append(chunk)
                while let newline = buffer.firstIndex(of: 0x0A) {
                    lineNumber += 1
                    let length = buffer.distance(from: buffer.startIndex, to: newline)
                    if !oversized && length <= lineBytes {
                        events.append(contentsOf: parser.parse(Data(buffer[..<newline]), lineNumber: lineNumber))
                        guard events.count <= eventLimit else { throw ZstdFile.Failure(description: "too many requests") }
                    } else if !oversized && Self.oversizedLineMatters(file.provider, head: buffer) {
                        malformed = true
                    }
                    buffer.removeSubrange(...newline)
                    oversized = false
                }
                if buffer.count > lineBytes {
                    if !oversized && Self.oversizedLineMatters(file.provider, head: buffer) { malformed = true }
                    buffer.removeAll(keepingCapacity: false)
                    oversized = true
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch is ZstdFile.Failure {
            malformed = true
        }
        return Parsed(events: events, endOffset: file.size, bytes: file.size, lines: lineNumber, interrupted: false,
                      malformed: malformed || parser.incomplete, parserState: parser.state)
    }

    // MARK: Totals

    static func deduplicate(_ events: [SpendEvent]) -> [SpendEvent] {
        var output: [SpendEvent] = []
        var exact: [String: Int] = [:]
        var messages: [String: Int] = [:]
        func add(_ event: SpendEvent, replay: Bool) {
            let message = "\(event.provider.rawValue):\(event.identity)"
            let key = "\(message):\(event.requestID ?? "")"
            let collision = exact[key] ?? messages[message].flatMap {
                replay || event.sidechain || output[$0].sidechain ? $0 : nil
            }
            if let index = collision {
                let old = output[index]
                let replace: Bool
                if old.sidechain != event.sidechain { replace = old.sidechain }
                else if old.tokens.totalTokens != event.tokens.totalTokens {
                    replace = event.tokens.totalTokens > old.tokens.totalTokens
                } else if event.provider == .claude && old.hasSpeed != event.hasSpeed {
                    replace = event.hasSpeed
                } else { replace = (event.hasSpeed && !old.hasSpeed) || (event.recordedUSD != nil && old.recordedUSD == nil) }
                var kept = replace ? event : old
                if event.provider == .claude, kept.sessionID == nil { kept.sessionID = old.sessionID ?? event.sessionID }
                if replay && !event.sidechain && !old.sidechain {
                    kept.requestID = old.requestID
                }
                if kept.recordedUSD == nil, old.sidechain == event.sidechain,
                   old.tokens.totalTokens == event.tokens.totalTokens {
                    kept.recordedUSD = old.recordedUSD ?? event.recordedUSD
                }
                if old.device != event.device {
                    kept.device = UsageSync.shared
                    kept.source = "\(event.provider.rawValue):shared:"
                }
                output[index] = kept
                exact[key] = index
            } else {
                exact[key] = output.count
                // Keep one stable fallback for an unlabelled Claude copy,
                // without aliasing the distinct request IDs to each other.
                if let previous = messages[message] {
                    if event.provider == .claude, let request = event.requestID,
                       request < (output[previous].requestID ?? "") {
                        messages[message] = output.count
                    }
                } else {
                    messages[message] = output.count
                }
                output.append(event)
            }
        }
        // Establish every real Claude request before a transcript copy or
        // sidechain can alias its key. Only retain indices into the input.
        var replays: [Int] = []
        for (index, event) in events.enumerated() {
            if event.provider == .claude && (event.sidechain || (event.requestID ?? "").isEmpty) {
                replays.append(index)
            } else {
                add(event, replay: false)
            }
        }
        for index in replays { add(events[index], replay: true) }
        return output
    }

    static func aggregate(_ events: [SpendEvent], pricing: ModelPricing, calendar: Calendar, hourly: Bool = false) -> [SpendDay] {
        struct Key: Hashable { let day: Date; let source: String; let model: String; let device: UUID? }
        var days: [SpendProvider: [Key: SpendTotal]] = [:]
        var rates: [String: ModelRates?] = [:]
        var codexRates: [String: CodexUsagePricing.RateResolution] = [:]
        for event in events {
            let date = hourly ? calendar.dateInterval(of: .hour, for: event.timestamp)!.start : calendar.startOfDay(for: event.timestamp)
            let day = Key(day: date, source: event.source, model: event.model, device: event.device)
            var total = SpendTotal()
            total.add(event.tokens)
            total.savingsUSD = pricing.cacheSavings(for: event)
            if let id = event.sessionID { total.sessions.insert(fingerprint(event.provider.rawValue + ":" + id)) }
            let cost: Double?
            if let recorded = event.recordedUSD {
                cost = recorded
                total.recordedUSD += recorded
            } else {
                if event.provider == .codex {
                    let resolution = codexRates[event.model] ?? CodexUsagePricing.resolveRates(pricing: pricing, model: event.model)
                    if codexRates.count < 2_000 { codexRates[event.model] = resolution }
                    cost = resolution.rates.map {
                        CodexUsagePricing.cost(
                            rates: $0, tokens: event.tokens, model: resolution.rateModel,
                            fastTier: resolution.isFastAlias ? resolution.hasBaseRates : event.fast,
                            ultrafastTier: event.ultrafast && (!resolution.isFastAlias || resolution.hasBaseRates),
                            at: event.timestamp)
                    }
                } else {
                    let resolved: ModelRates?
                    if let cached = rates[event.model] { resolved = cached }
                    else {
                        // Other tools write "claude-sonnet-4.6" where price lists say "4-6".
                        resolved = pricing.resolve(model: event.model)
                            ?? (event.provider == .claude ? nil
                                : pricing.resolve(model: event.model.replacingOccurrences(of: ".", with: "-")))
                        if rates.count < 2_000 { rates[event.model] = .some(resolved) }
                    }
                    cost = resolved?.costDollars(for: event.tokens)
                }
                if let cost { total.estimatedUSD += cost }
            }
            if cost != nil { total.pricedEvents += 1 }
            else {
                total.unpricedEvents += 1
                total.unpricedTokens = total.tokens
            }
            days[event.provider, default: [:]][day, default: SpendTotal()].add(total)
        }
        return SpendProvider.allCases.flatMap { provider in
            (days[provider] ?? [:]).map {
                SpendDay(date: $0.key.day, provider: provider, source: $0.key.source, model: $0.key.model, total: $0.value, device: $0.key.device)
            }
            .sorted { ($0.date, $0.source, $0.model) < ($1.date, $1.source, $1.model) }
        }
    }
}
