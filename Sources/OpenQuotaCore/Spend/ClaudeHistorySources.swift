import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Walk from the root without following links, including links in a backup's
/// intermediate directories. Only a named stats cache may be opened as a file.
private func historyItem(_ url: URL, cache: Bool) throws -> FileHandle? {
    var parts = url.pathComponents
    guard url.isFileURL, (url.host ?? "").isEmpty, parts.first == "/", (2...128).contains(parts.count),
          !parts.contains(".."), !url.path.utf8.contains(0), !parts.dropFirst().contains(where: { $0.contains("/") }),
          !cache || parts.last == "stats-cache.json" else { throw CocoaError(.fileReadInvalidFileName) }
    #if os(macOS)
    // System aliases used by FileManager.temporaryDirectory.
    if ["tmp", "var"].contains(parts[1]) { parts.insert("private", at: 1) }
    #endif
    var fd = open("/", O_RDONLY | O_CLOEXEC | O_DIRECTORY)
    guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
    for index in parts.indices.dropFirst() {
        let file = cache && index == parts.count - 1
        let next = openat(fd, parts[index], O_RDONLY | O_CLOEXEC | O_NOFOLLOW | (file ? O_NONBLOCK : O_DIRECTORY))
        let failure = errno
        close(fd)
        if next < 0, failure == ENOENT { return nil }
        guard next >= 0 else { throw CocoaError(.fileReadUnknown) }
        fd = next
    }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    if cache {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadUnknown) }
    }
    return handle
}

/// Additional Claude log roots for the regular scanner, plus independent
/// aggregate caches. Discovery never enumerates or reads session files.
public struct ClaudeHistorySources: Sendable {
    public let logs: [SpendLogSource]
    public let caches: [URL]
    public let problems: Int

    public static func discover(
        homes: [URL], backups: [URL], includeDesktop: Bool,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> ClaudeHistorySources {
        let sessions = ["local-agent-mode-sessions", "claude-code-sessions"]
        let support = "Library/Application Support/Claude"
        var logs = [SpendLogSource](), caches = [URL]()
        var known = Set(homes.prefix(64).map { $0.appendingPathComponent("projects", isDirectory: true).path })
        var problems = homes.count > 64 || backups.count > 64 ? 1 : 0
        var entries = 2_048
        var profiles = 64

        func exists(_ url: URL, cache: Bool = false) -> Bool {
            do {
                guard let handle = try historyItem(url, cache: cache) else { return false }
                try handle.close()
                return true
            } catch { problems += 1; return false }
        }
        var matches = 0
        func add(_ url: URL, cache: Bool = false) {
            guard exists(url, cache: cache) else { return }
            matches += 1
            if cache {
                if !caches.contains(url) { caches.append(url) }
            } else if known.insert(url.path).inserted {
                logs.append(SpendLogSource(provider: .claude, directory: url))
            }
        }
        func addDesktop(_ folder: URL) {
            for name in sessions { add(folder.appendingPathComponent(name, isDirectory: true)) }
        }
        func addCache(_ folder: URL) {
            add(folder.appendingPathComponent("stats-cache.json", isDirectory: false), cache: true)
        }
        func addProfile(_ folder: URL) {
            add(folder.appendingPathComponent("projects", isDirectory: true))
            addCache(folder)
        }
        for folder in homes.prefix(64) { addCache(folder) }
        if includeDesktop { addDesktop(home.appendingPathComponent(support, isDirectory: true)) }
        for backup in backups.prefix(64) {
            let before = matches + problems
            defer { if matches + problems == before { problems += 1 } }
            let name = backup.lastPathComponent
            if name == "stats-cache.json" { add(backup, cache: true); continue }
            if name == "projects" || sessions.contains(name) { add(backup); continue }
            guard exists(backup) else { continue }
            if name.hasPrefix(".claude") { addProfile(backup); continue }
            addDesktop(backup)
            addDesktop(backup.appendingPathComponent(support, isDirectory: true))
            // Only list immediate children of an explicitly chosen backup.
            // A Mac home can have an unrelated top-level projects directory.
            guard let children = FileManager.default.enumerator(
                at: backup, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsSubdirectoryDescendants,
                errorHandler: { _, _ in problems += 1; return false }
            ) else { continue }
            var macHome = false
            for case let child as URL in children {
                guard entries > 0 else { problems += 1; break }
                entries -= 1
                if child.lastPathComponent == "Library" { macHome = true }
                guard child.lastPathComponent.hasPrefix(".claude"),
                      (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                macHome = true
                guard profiles > 0 else { problems += 1; break }
                profiles -= 1
                // FileManager can rewrite /var as /private/var while enumerating.
                // Retain the same URL as an explicit selection of this cache.
                addProfile(backup.appendingPathComponent(child.lastPathComponent, isDirectory: true))
            }
            if !macHome, matches + problems == before { addProfile(backup) }
        }
        return ClaudeHistorySources(logs: logs, caches: caches, problems: problems)
    }
}

/// Aggregate evidence only. Daily model counts and lifetime cache-inclusive
/// usage measure different things and must never be added to request totals.
public struct ClaudeStatsCache: Codable, Equatable, Sendable {
    public let dailyTokens: [String: Int]
    public let activeDays: Set<String>
    public let lifetimeTokens: Int?

    public static func read(_ url: URL) throws -> ClaudeStatsCache {
        guard let handle = try historyItem(url, cache: true) else { throw CocoaError(.fileReadNoSuchFile) }
        defer { try? handle.close() }
        let limit = 4 * 1_024 * 1_024
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw CocoaError(.fileReadTooLarge) }
        typealias Row = [String: Any]
        let invalid = CocoaError(.fileReadCorruptFile)
        guard let cache = (try? JSONSerialization.jsonObject(with: data)) as? Row,
              cache["dailyModelTokens"] != nil || cache["dailyActivity"] != nil || cache["modelUsage"] != nil,
              let days = (cache["dailyModelTokens"] ?? []) as? [Row],
              let activity = (cache["dailyActivity"] ?? []) as? [Row],
              let models = (cache["modelUsage"] ?? [:]) as? [String: Row] else { throw invalid }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        func date(_ row: Row) throws -> String {
            guard let key = row["date"] as? String, key.utf8.count == 10,
                  let value = SpendHistory.date(key, calendar: calendar),
                  SpendHistory.dayKey(value, calendar: calendar) == key else { throw invalid }
            return key
        }
        func add(_ value: Any, to sum: Int) throws -> Int {
            guard let count = SpendLogParser.integer(value), count <= Int.max - sum else { throw invalid }
            return sum + count
        }
        var daily = [String: Int]()
        for row in days {
            let key = try date(row)
            guard daily[key] == nil, let tokens = row["tokensByModel"] as? Row else { throw invalid }
            daily[key] = try tokens.values.reduce(0) { try add($1, to: $0) }
        }
        var active = Set<String>()
        for row in activity {
            let day = try date(row)
            let counts = ["messageCount", "sessionCount", "toolCallCount"].compactMap { row[$0] }
            let total = try counts.reduce(0) { try add($1, to: $0) }
            if counts.isEmpty || total > 0 { active.insert(day) }
        }
        var lifetime: Int?
        for usage in models.values {
            for field in ["inputTokens", "outputTokens", "cacheCreationInputTokens", "cacheReadInputTokens"] {
                if let value = usage[field] { lifetime = try add(value, to: lifetime ?? 0) }
            }
        }
        return ClaudeStatsCache(dailyTokens: daily, activeDays: active, lifetimeTokens: lifetime)
    }
}
