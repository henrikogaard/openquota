import Foundation

/// One writer per Mac and UTC date. No SQLite database, profile, local path,
/// raw session/request identifier or conversation content crosses this boundary.
public struct UsageSync: Sendable, Hashable {
    /// Origin cannot be inferred when two machines supply the same record.
    public static let shared = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
    public let folder: URL
    public let id: UUID
    public let name: String

    public init(folder: URL, id: UUID, name: String) {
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

        private static func validModel(_ model: String) -> Bool {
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

    struct Partition: Codable {
        var version = 1
        let id: UUID
        let name: String
        let records: [Record]
    }

    static let maxBytes = 64 * 1024 * 1024

    func publish(_ events: [SpendEvent], day: Int) throws {
        let url = file(day: day)
        // A corrected log can move the last request out of a previously
        // published day. Replace that batch without creating unused files.
        guard !events.isEmpty || FileManager.default.fileExists(atPath: url.path) else { return }
        guard events.count <= 250_000 else { throw CocoaError(.fileWriteOutOfSpace) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(Partition(id: id, name: name, records: events.map { try Record($0) }))
        guard data.count <= Self.maxBytes else { throw CocoaError(.fileWriteOutOfSpace) }
        try Task.checkCancellation()
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey]),
           size.isSymbolicLink != true, size.fileSize == data.count, (try? Data(contentsOf: url)) == data { return }
        try data.write(to: url, options: .atomic)
    }

    func read(_ url: URL, day: Int) throws -> (UUID, String, [SpendEvent]) {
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
              batch.records.count <= 250_000 else { throw CocoaError(.fileReadCorruptFile) }
        return (batch.id, batch.name, try batch.records.map { try $0.event(device: batch.id, day: day) })
    }

    private func fileName(day: Int, id: UUID) -> String { "openquota-\(day)-\(id.uuidString).json" }
}

public struct UsageTimeline: Sendable {
    public var history = SpendHistory()
    public var devices: [UUID: String] = [:]
    public var unavailableFiles = 0
    public var localOnlyDays = 0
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
    }

    public func timeline(sync: UsageSync?, now: Date = Date(), calendar: Calendar = .current) throws -> UsageTimeline {
        let db = try open()
        let rates = try pricing ?? ModelPricing.bundled()
        var report = UsageTimeline()
        let cutoff = now.addingTimeInterval(-86400)
        var local = try Self.loadDays(db, calendar: calendar)
        if sync != lastSync || calendar != syncCalendar {
            partitions.removeAll()
            lastSync = sync
            syncCalendar = calendar
        }
        guard let sync else {
            let recent = try Self.readEvents(db, predicate: "ts >= ?1 AND ts <= ?2",
                                             arguments: [cutoff.timeIntervalSince1970, now.timeIntervalSince1970])
            let hours = Self.aggregate(Self.deduplicate(recent), pricing: rates, calendar: calendar, hourly: true)
            report.history = SpendHistory(days: local, calendar: calendar, hours: hours)
            return report
        }
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isSymbolicLinkKey, .isRegularFileKey]
        guard try sync.folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let urls = try fm.contentsOfDirectory(at: sync.folder, includingPropertiesForKeys: Array(keys))
        var files: [Int: [URL: Signature]] = [:]
        for file in urls {
            #if os(macOS)
            if file.lastPathComponent.hasPrefix(".openquota-"), file.pathExtension == "icloud" {
                let actual = String(file.deletingPathExtension().lastPathComponent.dropFirst())
                try? fm.startDownloadingUbiquitousItem(at: sync.folder.appendingPathComponent(actual))
                report.unavailableFiles += 1
                continue
            }
            #endif
            guard file.lastPathComponent.hasPrefix("openquota-"), file.pathExtension == "json" else { continue }
            let parts = file.lastPathComponent.split(separator: "-", maxSplits: 2)
            guard parts.count == 3, let day = Int(parts[1]),
                  file.lastPathComponent != sync.file(day: day).lastPathComponent else { continue }
            #if os(macOS)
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
        let start = calendar.date(byAdding: .day, value: -89, to: calendar.startOfDay(for: now))!
        let first = Int(floor(start.timeIntervalSince1970 / 86400))
        let last = Int(floor(now.timeIntervalSince1970 / 86400))
        partitions = partitions.filter { $0.key >= first && $0.key <= last }
        // A pre-upgrade frozen provider/day cannot be reconciled with incoming
        // requests. Preserve that Mac's original subtotal and flag incomplete coverage.
        var frozenKeys = Set<String>()
        try db.prepare("SELECT day,source FROM pruned WHERE day >= ?1")
            .forEach([SpendHistory.dayKey(start, calendar: calendar)]) { row in
                frozenKeys.insert(row.string(0) + ":" + row.string(1).prefix { $0 != ":" })
            }
        let frozen = frozenKeys
        func isFrozen(_ date: Date, _ provider: SpendProvider) -> Bool {
            !frozen.isEmpty && frozen.contains(SpendHistory.dayKey(date, calendar: calendar) + ":" + provider.rawValue)
        }
        report.localOnlyDays = frozen.count
        local = local.filter { $0.date < start || isFrozen($0.date, $0.provider) }
        for i in local.indices { local[i].device = sync.id }
        report.devices[sync.id] = sync.name
        var hours = [SpendDay]()
        for day in first...last {
            try Task.checkCancellation()
            let signatures = files[day] ?? [:]
            if day > first, day < last - 1, let cached = partitions[day], cached.signatures == signatures {
                local += cached.rows
                report.devices.merge(cached.devices) { _, new in new }
                continue
            }
            let lower = Double(day) * 86400
            var events = Self.deduplicate(try Self.readEvents(db, predicate: "ts >= ?1 AND ts < ?2",
                                                             arguments: [lower, lower + 86400]))
            let before = report.unavailableFiles
            do { try sync.publish(events, day: day) } catch { report.unavailableFiles += 1 }
            for index in events.indices { events[index].device = sync.id }
            var devices = [UUID: String]()
            var batches = [sync.id: events]
            var count = events.count
            for file in signatures.keys.sorted(by: { $0.path < $1.path }) {
                try Task.checkCancellation()
                do {
                    let (id, name, peer) = try sync.read(file, day: day)
                    guard count + peer.count <= 500_000 else { throw CocoaError(.fileReadTooLarge) }
                    devices[id] = name
                    batches[id] = peer
                    count += peer.count
                } catch { report.unavailableFiles += 1 }
            }
            // The same winner on each computer, regardless of delivery order.
            let ordered = batches.keys.sorted { $0.uuidString < $1.uuidString }
            events = ordered.flatMap { batches[$0] ?? [] }
            let merged = Self.deduplicate(events).filter {
                $0.timestamp >= start && $0.timestamp <= now && !isFrozen($0.timestamp, $0.provider)
            }
            if merged.contains(where: { $0.device == UsageSync.shared }) { devices[UsageSync.shared] = "" }
            let rows = Self.aggregate(merged, pricing: rates, calendar: calendar)
            local += rows
            report.devices.merge(devices) { _, new in new }
            if day >= last - 1 {
                hours += Self.aggregate(merged.filter { $0.timestamp >= cutoff }, pricing: rates, calendar: calendar, hourly: true)
            } else if before == report.unavailableFiles {
                partitions[day] = CachedPartition(signatures: signatures, devices: devices, rows: rows)
            }
        }
        report.history = SpendHistory(days: local, calendar: calendar, hours: hours)
        return report
    }
}
