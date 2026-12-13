import Foundation

/// One writer per Mac and UTC date. No SQLite database, profile, local path,
/// raw session/request identifier or conversation content crosses this boundary.
public struct UsageSync: Sendable, Hashable {
    /// Origin cannot be inferred when two machines supply the same record.
    public static let shared = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
    public let folder: URL
    public let id: UUID
    public let name: String
    public let includeHistory: Bool

    public init(folder: URL, id: UUID, name: String, includeHistory: Bool = false) {
        self.includeHistory = includeHistory
        self.folder = folder
        self.id = id
        self.name = String(name.prefix(64))
    }

    func file(day: Int) -> URL {
        folder.appendingPathComponent(fileName(day: day, id: id))
    }

    struct Record: Codable {
        let provider: SpendProvider
        let model: String
        let timestamp: Date
        let tokens: TokenBreakdown
        let identity: Int
        let source: Int
        let session, request: Int?
        let recorded: Double?
        let sidechain, hasSpeed, fast, ultrafast: Bool

        init(_ event: SpendEvent) throws {
            guard let key = Int(event.identity) else { throw CocoaError(.coderInvalidValue) }
            provider = event.provider
            model = Self.validModel(event.model) ? event.model : ""
            timestamp = event.timestamp
            tokens = event.tokens
            identity = key
            request = event.requestID.flatMap(Int.init)
            session = event.sessionID.flatMap(Int.init)
            source = LocalSpendScanner.fingerprint(event.source)
            recorded = event.recordedUSD
            sidechain = event.sidechain
            hasSpeed = event.hasSpeed
            fast = event.fast
            ultrafast = event.ultrafast
        }

        static func validModel(_ model: String) -> Bool {
            model.utf8.count <= 160 && model.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                    || "-._:/[]+ ()".utf8.contains($0)
            }
        }

        func event(device: UUID, day: Int) throws -> SpendEvent {
            let components = [tokens.input, tokens.output, tokens.cacheRead, tokens.cacheWrite5m, tokens.cacheWrite1h]
            guard components.allSatisfy({ (0...1_000_000_000).contains($0) }),
                  (0...1_000_000_000_000).contains(recorded ?? 0),
                  floor(timestamp.timeIntervalSince1970 / 86_400) == Double(day), Self.validModel(model)
            else { throw CocoaError(.coderReadCorrupt) }
            return SpendEvent(timestamp: timestamp, provider: provider, model: model, tokens: tokens,
                              recordedUSD: recorded, identity: String(identity), requestID: request.map(String.init),
                              sidechain: sidechain, hasSpeed: hasSpeed, fast: fast, ultrafast: ultrafast,
                              source: "\(provider.rawValue):peer-\(device.uuidString)-\(source):",
                              sessionID: session.map(String.init), device: device)
        }
    }

    /// Totals predating request retention have no matchable IDs. Keep their
    /// original local date and report them separately for reconciliation.
    struct Saved: Codable {
        let provider: SpendProvider
        let source: Int
        let model: String
        let total: SpendTotal
        let sessions: [Int]

        init(_ row: SpendDay) {
            provider = row.provider
            model = Record.validModel(row.model) ? row.model : ""
            source = LocalSpendScanner.fingerprint(row.source)
            // Stable serialization prevents a fresh receipt on every restart.
            sessions = row.total.sessions.sorted()
            var counts = row.total
            counts.sessions.removeAll()
            total = counts
        }

        func row(device: UUID, date: Date) throws -> SpendDay {
            let tokens = [total.inputTokens, total.cacheReadTokens, total.cacheWriteTokens, total.outputTokens]
            guard Record.validModel(model), tokens.allSatisfy({ (0...1_000_000_000_000).contains($0) }),
                  [total.pricedEvents, total.unpricedEvents].allSatisfy({ (0...100_000_000).contains($0) }),
                  (0...total.tokens).contains(total.unpricedTokens ?? 0),
                  [total.savingsUSD, total.estimatedUSD, total.recordedUSD].allSatisfy({ (0...1e12).contains($0) })
            else { throw CocoaError(.coderReadCorrupt) }
            var counts = total
            counts.sessions = Set(sessions)
            return SpendDay(date: date, provider: provider, source: "\(provider.rawValue):peer-\(device.uuidString)-\(source):",
                            model: model, total: counts, device: device)
        }
    }

    struct Partition: Codable {
        var version = 1
        let id: UUID
        let name: String
        let records: [Record]
        var saved: [Saved]?
    }

    static let maxBytes = 64 * 1024 * 1024

    func publish(_ events: [SpendEvent], day: Int, saved: [SpendDay] = []) throws {
        let url = file(day: day)
        // A corrected log can move the last request out of a previously
        // published day. Replace that batch without creating unused files.
        guard !events.isEmpty || !saved.isEmpty || FileManager.default.fileExists(atPath: url.path) else { return }
        guard events.count <= 250_000, saved.count <= 10_000, includeHistory || saved.isEmpty else { throw CocoaError(.fileWriteOutOfSpace) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(Partition(id: id, name: name, records: events.map { try Record($0) },
                                                saved: saved.isEmpty ? nil : saved.map(Saved.init)))
        guard data.count <= Self.maxBytes else { throw CocoaError(.fileWriteOutOfSpace) }
        try Task.checkCancellation()
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey]),
           size.isSymbolicLink != true, size.fileSize == data.count, (try? Data(contentsOf: url)) == data { return }
        try data.write(to: url, options: .atomic)
    }

    func read(_ url: URL, day: Int) throws -> (UUID, String, [SpendEvent], [Saved]) {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink == false,
              let size = values.fileSize, size <= Self.maxBytes else { throw CocoaError(.fileReadCorruptFile) }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: Self.maxBytes + 1) ?? Data()
        guard data.count == size else { throw CocoaError(.fileReadCorruptFile) }
        let batch = try JSONDecoder().decode(Partition.self, from: data)
        guard batch.version == 1, batch.id != id, batch.id != Self.shared, batch.name.count <= 64,
              fileName(day: day, id: batch.id) == url.lastPathComponent,
              batch.records.count <= 250_000, (batch.saved?.count ?? 0) <= 10_000 else { throw CocoaError(.fileReadCorruptFile) }
        return (batch.id, batch.name, try batch.records.map { try $0.event(device: batch.id, day: day) }, includeHistory ? batch.saved ?? [] : [])
    }

    fileprivate func fileName(day: Int, id: UUID) -> String { "openquota-\(day)-\(id.uuidString).json" }
}

public struct UsageTimeline: Sendable {
    public var history = SpendHistory()
    /// Per-computer views include requests also seen elsewhere. Only history
    /// can be used to calculate a combined total.
    public var byDevice: [UUID: SpendHistory] = [:]
    public var received: [UUID: Date] = [:]
    public var missing: [UUID: Int] = [:]
    public var duplicates = 0
    public var devices: [UUID: String] = [:]
    public var unavailableFiles = 0
    public var localOnlyDays = 0
    public var partialClaudeDays = Set<String>()
    public var overlappingDays = 0
    public init() {}
}

extension LocalSpendScanner {
    /// Bound memory to a day at a time. Only recompute prior UTC days if a
    /// file changed. The trailing 24 hours always use exact request times.
    struct Signature: Equatable {
        let modified: Date
        let bytes: Int
        let inode: Int?
    }

    struct CachedPartition {
        var signatures: [URL: Signature]
        var devices: [UUID: String]
        var rows: [SpendDay]
        var reported: [SpendDay]
        var saved: [SpendDay]
        var duplicates: Int
    }

    public func timeline(sync: UsageSync?, now: Date = Date(), calendar: Calendar = .current) throws -> UsageTimeline {
        let db = try open()
        let rates = try pricing ?? ModelPricing.bundled()
        var report = UsageTimeline()
        let cutoff = now.addingTimeInterval(-86400)
        let prior = cutoff.addingTimeInterval(-86400)
        func hourly(_ events: [SpendEvent], previous: Bool) -> [SpendDay] {
            let window = events.filter { previous ? ($0.timestamp >= prior && $0.timestamp < cutoff) : $0.timestamp >= cutoff }
            return Self.aggregate(window, pricing: rates, calendar: calendar, hourly: true)
        }
        var local = try Self.loadDays(db, calendar: calendar)
        if sync != lastSync || calendar != syncCalendar {
            partitions.removeAll()
            lastSync = sync
            syncCalendar = calendar
        }
        guard let sync else {
            let recent = try Self.readEvents(db, predicate: "ts >= ?1 AND ts <= ?2",
                                             arguments: [prior.timeIntervalSince1970, now.timeIntervalSince1970])
            let unique = Self.deduplicate(recent)
            report.history = SpendHistory(days: local, calendar: calendar, hours: hourly(unique, previous: false),
                                          previousHours: hourly(unique, previous: true))
            return report
        }
        let start = calendar.date(byAdding: .day, value: -89, to: calendar.startOfDay(for: now))!
        let recentFirst = Int(floor(start.timeIntervalSince1970 / 86400))
        let first = sync.includeHistory ? min(10_957, recentFirst) : recentFirst // 2000-01-01
        let last = Int(floor(now.timeIntervalSince1970 / 86400))
        var days = Set(recentFirst...last)
        if sync.includeHistory {
            // Derive UTC partitions from the saved day index instead of
            // walking every historical request on each background refresh.
            for date in Set(local.lazy.map(\.date)) where date < start {
                guard let interval = calendar.dateInterval(of: .day, for: date) else { continue }
                let lower = Int(floor(interval.start.timeIntervalSince1970 / 86400))
                let upper = Int(floor((interval.end.timeIntervalSince1970 - 1) / 86400))
                for day in lower...upper where (first...last).contains(day) { days.insert(day) }
            }
        }
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isSymbolicLinkKey, .isRegularFileKey]
        guard try sync.folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let urls = try fm.contentsOfDirectory(at: sync.folder, includingPropertiesForKeys: Array(keys))
        var files: [Int: [URL: Signature]] = [:]
        for file in urls {
            let placeholder = file.lastPathComponent.hasPrefix(".openquota-") && file.pathExtension == "icloud"
            let name = placeholder ? String(file.deletingPathExtension().lastPathComponent.dropFirst()) : file.lastPathComponent
            let parts = name.split(separator: "-", maxSplits: 2)
            guard name.hasPrefix("openquota-"), name.hasSuffix(".json"), parts.count == 3,
                  let day = Int(parts[1]), (first...last).contains(day) else { continue }
            days.insert(day)
            if name == sync.file(day: day).lastPathComponent { continue }
            #if os(macOS)
            if placeholder {
                try? fm.startDownloadingUbiquitousItem(at: sync.folder.appendingPathComponent(name))
                report.unavailableFiles += 1
                continue
            }
            if let status = try? file.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]),
               status.ubiquitousItemDownloadingStatus == .notDownloaded {
                try? fm.startDownloadingUbiquitousItem(at: file)
                report.unavailableFiles += 1
                continue
            }
            #endif
            guard let values = try? file.resourceValues(forKeys: keys), values.isSymbolicLink == false,
                  values.isRegularFile == true, let date = values.contentModificationDate else {
                report.unavailableFiles += 1
                continue
            }
            let inode = (try? fm.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber)?.intValue
            files[day, default: [:]][file] = Signature(modified: date, bytes: values.fileSize ?? 0, inode: inode)
        }
        partitions = partitions.filter { $0.key >= first && $0.key <= last }
        // Save the original subtotal for every provider/day without IDs.
        // Only the explicit history option allows publishing these totals.
        var frozenKeys = Set<String>()
        try db.prepare("SELECT day,source FROM pruned WHERE day >= ?1")
            .forEach([sync.includeHistory ? "2000-01-01" : SpendHistory.dayKey(start, calendar: calendar)]) { row in
                frozenKeys.insert(row.string(0) + ":" + row.string(1).prefix { $0 != ":" })
            }
        let frozen = frozenKeys
        func isFrozen(_ date: Date, _ provider: SpendProvider) -> Bool {
            !frozen.isEmpty && frozen.contains(SpendHistory.dayKey(date, calendar: calendar) + ":" + provider.rawValue)
        }
        report.localOnlyDays = sync.includeHistory ? 0 : frozen.count
        local = local.filter { (!sync.includeHistory && $0.date < start) || isFrozen($0.date, $0.provider) }
        for i in local.indices { local[i].device = sync.id }
        report.devices[sync.id] = sync.name
        var utc = calendar
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        var saved = [SpendDay]()
        var archives: [Int: [SpendDay]] = [:]
        if sync.includeHistory {
            saved = local
            local.removeAll()
            for row in saved {
                let key = SpendHistory.dayKey(row.date, calendar: calendar)
                guard let date = SpendHistory.date(key, calendar: utc) else { continue }
                let day = Int(date.timeIntervalSince1970 / 86400)
                archives[day, default: []].append(row)
                days.insert(day)
            }
        }
        var reported = local
        var hours = [SpendDay](), previous = [SpendDay]()
        var deviceHours = [SpendDay](), devicePrevious = [SpendDay]()
        var receipts: [UUID: [Int: Signature]] = [:]
        func observe(_ signatures: [URL: Signature], day: Int, devices: [UUID: String]) {
            for (url, value) in signatures {
                let file = url.deletingPathExtension().lastPathComponent
                if let id = UUID(uuidString: String(file.suffix(36))), devices[id] != nil,
                   url.lastPathComponent == sync.fileName(day: day, id: id) {
                    receipts[id, default: [:]][day] = value
                }
            }
        }
        for day in days.sorted() {
            try Task.checkCancellation()
            let signatures = files[day] ?? [:]
            if day != first, day < last - 2, let cached = partitions[day], cached.signatures == signatures {
                local += cached.rows
                reported += cached.reported
                saved += cached.saved
                report.duplicates += cached.duplicates
                observe(signatures, day: day, devices: cached.devices)
                report.devices.merge(cached.devices) { _, new in new }
                continue
            }
            let lower = Double(day) * 86400
            var events = Self.deduplicate(try Self.readEvents(db, predicate: "ts >= ?1 AND ts < ?2",
                                                             arguments: [lower, lower + 86400]))
            if !sync.includeHistory, day == recentFirst { events.removeAll { $0.timestamp < start } }
            if sync.includeHistory, !frozen.isEmpty { events.removeAll { isFrozen($0.timestamp, $0.provider) } }
            let before = report.unavailableFiles
            var peerSaved = [SpendDay]()
            do { try sync.publish(events, day: day, saved: archives[day] ?? []) } catch { report.unavailableFiles += 1 }
            for index in events.indices { events[index].device = sync.id }
            var devices = [UUID: String]()
            var batches = [sync.id: events]
            var count = events.count
            for file in signatures.keys.sorted(by: { $0.path < $1.path }) {
                try Task.checkCancellation()
                do {
                    let (id, name, peer, old) = try sync.read(file, day: day)
                    let key = SpendHistory.dayKey(Date(timeIntervalSince1970: lower), calendar: utc)
                    guard let date = SpendHistory.date(key, calendar: calendar),
                          old.isEmpty || date < start, peerSaved.count + old.count <= 20_000
                    else { throw CocoaError(.fileReadCorruptFile) }
                    guard count + peer.count <= 500_000 else { throw CocoaError(.fileReadTooLarge) }
                    peerSaved += try old.map { try $0.row(device: id, date: date) }
                    devices[id] = name
                    batches[id] = peer
                    count += peer.count
                } catch { report.unavailableFiles += 1 }
            }
            // The same winner on each computer, regardless of delivery order.
            let ordered = batches.keys.sorted { $0.uuidString < $1.uuidString }
            events = ordered.flatMap { batches[$0] ?? [] }
            func active(_ event: SpendEvent) -> Bool {
                event.timestamp <= now && (sync.includeHistory || (event.timestamp >= start && !isFrozen(event.timestamp, event.provider)))
            }
            let merged = Self.deduplicate(events).filter(active)
            let duplicates = merged.count { $0.device == UsageSync.shared }
            if duplicates > 0 { devices[UsageSync.shared] = "" }
            let rows = Self.aggregate(merged, pricing: rates, calendar: calendar)
            let copies = duplicates == 0 ? merged : ordered.flatMap { Self.deduplicate(batches[$0] ?? []).filter(active) }
            let perMac = duplicates == 0 ? rows : Self.aggregate(copies, pricing: rates, calendar: calendar)
            local += rows
            reported += perMac
            saved += peerSaved
            report.duplicates += duplicates
            observe(signatures, day: day, devices: devices)
            report.devices.merge(devices) { _, new in new }
            if day >= last - 2 {
                let current = hourly(merged, previous: false)
                let earlier = hourly(merged, previous: true)
                hours += current
                previous += earlier
                deviceHours += duplicates == 0 ? current : hourly(copies, previous: false)
                devicePrevious += duplicates == 0 ? earlier : hourly(copies, previous: true)
            } else if before == report.unavailableFiles {
                partitions[day] = CachedPartition(signatures: signatures, devices: devices, rows: rows,
                                                  reported: perMac, saved: peerSaved, duplicates: duplicates)
            }
        }
        if !saved.isEmpty {
            Self.reconcileSaved(saved, combined: &local, reported: &reported, report: &report, calendar: calendar)
        }
        report.history = SpendHistory(days: local, calendar: calendar, hours: hours, previousHours: previous)
        let groups = Dictionary(grouping: reported, by: \.device)
        for id in report.devices.keys where id != UsageSync.shared {
            report.byDevice[id] = SpendHistory(days: groups[id] ?? [], calendar: calendar,
                hours: deviceHours.filter { $0.device == id }, previousHours: devicePrevious.filter { $0.device == id })
        }
        // Record only successful reads. Reopening the app, a missing file or
        // an old date aging out must never look like a new contribution.
        let folder = Self.fingerprint(sync.folder.standardizedFileURL.path)
        let names = Set(urls.map(\.lastPathComponent))
        let lookup = try db.prepare("SELECT day,id,signature,received FROM peer_receipts WHERE folder = ?1 AND day BETWEEN ?2 AND ?3")
        let save = try db.prepare("INSERT OR REPLACE INTO peer_receipts VALUES (?1, ?2, ?3, ?4, ?5)")
        func signature(_ value: Signature) -> String {
            "\(value.modified.timeIntervalSince1970):\(value.bytes):\(value.inode ?? 0)"
        }
        try db.transaction {
            try db.prepare("DELETE FROM peer_receipts WHERE folder = ?1 AND day < ?2").run([folder, first])
            try lookup.forEach([folder, first, last]) { row in
                let day = row.int(0)
                guard let id = UUID(uuidString: row.string(1)) else { return }
                let file = sync.fileName(day: day, id: id)
                if !names.contains(file), !names.contains(".\(file).icloud") {
                    report.unavailableFiles += 1
                    report.missing[id, default: 0] += 1
                }
                report.received[id] = max(Date(timeIntervalSince1970: row.double(3)), report.received[id] ?? .distantPast)
                if let read = receipts[id]?[day], signature(read) == row.string(2) { receipts[id]?[day] = nil }
            }
            for (id, days) in receipts where !days.isEmpty {
                for (day, metadata) in days {
                    try save.run([folder, day, id.uuidString, signature(metadata), now.timeIntervalSince1970])
                }
                report.received[id] = now
            }
        }
        return report
    }

    /// With no request IDs there is no way to prove two sources are disjoint.
    /// Prefer detailed records on ties. Otherwise keep the largest single
    /// subtotal for this provider and date, while preserving each Mac's view.
    private static func reconcileSaved(_ saved: [SpendDay], combined: inout [SpendDay], reported: inout [SpendDay],
                                       report: inout UsageTimeline, calendar: Calendar) {
        struct Key: Hashable {
            let date: Date
            let provider: SpendProvider
            init(_ row: SpendDay) { date = row.date; provider = row.provider }
        }
        func tokens(_ rows: [SpendDay]) -> Int { rows.reduce(0) { $0 + $1.total.tokens } }
        let candidates = Dictionary(grouping: saved, by: Key.init)
        let details = Dictionary(grouping: combined.filter { candidates[Key($0)] != nil }, by: Key.init)
        var replace = Set<Key>()
        var winners = [SpendDay]()
        for (key, rows) in candidates {
            let origins = Dictionary(grouping: rows, by: { $0.device ?? UsageSync.shared })
            if key.provider == .claude { report.partialClaudeDays.insert(SpendHistory.dayKey(key.date, calendar: calendar)) }
            if origins.count > 1 || details[key] != nil { report.overlappingDays += 1 }
            let requests = details[key] ?? []
            var best = tokens(requests)
            var winner: [SpendDay]?
            for id in origins.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
                let batch = origins[id] ?? []
                let count = tokens(batch)
                if count > best || (requests.isEmpty && winner == nil) { winner = batch; best = count }
            }
            if let winner { replace.insert(key); winners += winner }
        }
        combined.removeAll { replace.contains(Key($0)) }
        combined += winners
        reported += saved
    }
}
