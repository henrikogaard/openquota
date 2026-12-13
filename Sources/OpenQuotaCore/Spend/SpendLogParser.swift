import Foundation
import CoreFoundation

/// Adapts OpenUsage's Claude request and Codex rollout normalization; see docs/estimated-spend.md.
struct SpendLogParser {
    let provider: SpendProvider
    let fileIdentity: String
    private var model = ""
    private var sessionID = ""
    private var ledger = CodexLedger()
    private var sawMeta = false
    private var childGate: Date?
    private var fast = false
    private var ultrafast = false
    private(set) var incomplete = false
    /// Copilot totals already counted in this file, as `model|tokens…`.
    private var copilotSeen = Set<String>()

    init(provider: SpendProvider, fileIdentity: String) {
        self.provider = provider
        self.fileIdentity = fileIdentity
    }

    /// What a parser carries from line to line (Codex's running totals,
    /// Copilot's totals already counted), saved so a file can be read on from
    /// where the last pass stopped. For OpenCode's database it holds the id of
    /// the last message read.
    struct State: Codable, Equatable {
        var model = ""
        var sessionID = ""
        var previous: [Int]? // Before the request ledger, only four cumulative counters were saved.
        var ledger: CodexLedger?
        var sawMeta = false
        var childGate: Date?
        var fast = false
        var ultrafast = false
        var copilotSeen: [String]?
        var cursorID: String?
    }

    var state: State {
        get {
            State(model: model, sessionID: sessionID,
                  ledger: provider == .codex ? ledger : nil,
                  sawMeta: sawMeta, childGate: childGate, fast: fast, ultrafast: ultrafast,
                  copilotSeen: provider == .copilot ? copilotSeen.sorted() : nil)
        }
        set {
            model = newValue.model
            // Older parser states used the absolute rollout path as a missing session id.
            sessionID = newValue.sessionID.hasPrefix("/") ? "" : newValue.sessionID
            ledger = newValue.ledger ?? CodexLedger()
            if newValue.ledger == nil, let old = newValue.previous, old.count == 4,
               old.allSatisfy({ (0...1_000_000_000_000).contains($0) }) {
                ledger.previous = CodexTokens(input: old[0], cached: old[1], output: old[2],
                                              reasoning: old[3], total: old[0] + old[2])
            }
            sawMeta = newValue.sawMeta
            childGate = newValue.childGate
            fast = newValue.fast
            ultrafast = newValue.ultrafast
            copilotSeen = Set(newValue.copilotSeen ?? [])
        }
    }

    mutating func parse(_ line: Data, lineNumber: Int) -> [SpendEvent] {
        guard line.range(of: Data("usage".utf8)) != nil
            || (provider == .codex && line.range(of: Data("\"type\"".utf8)) != nil) else { return [] }
        guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else {
            incomplete = true
            return []
        }
        if provider == .codex { return codex(object) }
        if provider == .copilot { return copilot(object) }
        guard object["isApiErrorMessage"] as? Bool != true,
              let message = object["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any] else { return [] }
        guard let timestamp = Self.date(object["timestamp"]),
              let tokens = Self.claudeTokens(usage) else { incomplete = true; return [] }
        let session = Self.text(object["sessionId"])
        let request = Self.text(object["requestId"])
        let identity = Self.text(message["id"]) ?? request ?? "\(session ?? logName):\(lineNumber)"
        let model = Self.text(message["model"]) ?? ""
        let cost = Self.number(object["costUSD"])
        var event = SpendEvent(
            timestamp: timestamp, provider: .claude, model: model, tokens: tokens,
            recordedUSD: cost, identity: identity,
            sidechain: object["isSidechain"] as? Bool == true,
            hasSpeed: usage["speed"] != nil, sessionID: session)
        event.requestID = request
        event.client = Self.client(object["entrypoint"])
        var events = [event]
        for (index, iteration) in ((usage["iterations"] as? [[String: Any]]) ?? []).enumerated()
            where iteration["type"] as? String == "advisor_message" {
            guard let tokens = Self.claudeTokens(iteration), let model = Self.text(iteration["model"]) else {
                incomplete = true
                continue
            }
            var advisor = event
            advisor.identity += ":advisor:\(index)"
            advisor.model = model
            advisor.tokens = tokens
            advisor.recordedUSD = nil
            events.append(advisor)
        }
        return events
    }

    private var logName: String { (fileIdentity as NSString).lastPathComponent }

    /// Copilot CLI writes per-model totals when a session shuts down. A
    /// resumed session that did nothing repeats the same totals, so identical
    /// ones count once; usage of a session still running is not there yet.
    private mutating func copilot(_ object: [String: Any]) -> [SpendEvent] {
        guard object["type"] as? String == "session.shutdown",
              let data = object["data"] as? [String: Any],
              let metrics = data["modelMetrics"] as? [String: Any], !metrics.isEmpty else { return [] }
        guard let timestamp = Self.date(object["timestamp"]) else { incomplete = true; return [] }
        let folder = (fileIdentity as NSString).deletingLastPathComponent
        let session = Self.text((folder as NSString).lastPathComponent)
        var events: [SpendEvent] = []
        for (model, value) in metrics.sorted(by: { $0.key < $1.key }) {
            guard model.utf8.count <= 512,
                  let usage = (value as? [String: Any])?["usage"] as? [String: Any] else { continue }
            let input = Self.integer(usage["inputTokens"]) ?? 0
            let output = Self.integer(usage["outputTokens"]) ?? 0
            let cacheWrite = Self.integer(usage["cacheWriteTokens"]) ?? 0
            // Input tokens include the ones read from cache.
            let cacheRead = min(Self.integer(usage["cacheReadTokens"]) ?? 0, input)
            let signature = "\(model)|\(input)|\(output)|\(cacheRead)|\(cacheWrite)"
            guard input + output + cacheWrite > 0, copilotSeen.insert(signature).inserted else { continue }
            events.append(SpendEvent(
                timestamp: timestamp, provider: .copilot, model: model,
                tokens: TokenBreakdown(input: input - cacheRead, cacheWrite5m: cacheWrite, cacheRead: cacheRead, output: output),
                recordedUSD: nil, identity: "\(session ?? logName):\(signature)", sessionID: session))
        }
        return events
    }

    /// Only bounded, billing-relevant state crosses a scan boundary. Identified requests
    /// are final. Older, anonymous records wait for a snapshot to confirm the gap.
    struct CodexLedger: Codable, Equatable {
        var previous: CodexTokens?
        var latest: Date?
        var last: CodexTokens?
        var sequenceTime: Date?
        var sequenceStart: CodexTokens?
        var active = false
        var pending: [CodexRequest] = []
        var recentResponses: [Int] = []

        mutating func rebase(_ total: CodexTokens, at time: Date) {
            previous = total
            latest = max(time, latest ?? time)
            pending.removeAll()
            if total.isEmpty { sequenceStart = nil; sequenceTime = nil }
        }
    }

    struct CodexRequest: Codable, Equatable {
        var timestamp: Date
        var model: String
        var fast: Bool
        var ultrafast: Bool
        var usage: CodexTokens
    }

    private mutating func codex(_ object: [String: Any]) -> [SpendEvent] {
        guard let payload = object["payload"] as? [String: Any] else { return [] }
        let type = object["type"] as? String
        if type == "session_meta", !sawMeta {
            sawMeta = true
            sessionID = Self.text(payload["id"]) ?? Self.text(payload["session_id"]) ?? ""
            let source = payload["source"] as? [String: Any]
            let child = Self.text(payload["forked_from_id"]) != nil
                || Self.text(payload["parent_thread_id"]) != nil
                || payload["thread_source"] as? String == "subagent"
                || (source?["subagent"] != nil && !(source?["subagent"] is NSNull))
            if child { childGate = Self.date(object["timestamp"]) ?? .distantFuture }
            return []
        }
        if type == "turn_context" {
            ledger.active = false
            if let value = Self.model(payload) { model = value }
            updateTier(payload)
            return []
        }
        if type == "event_msg" {
            switch payload["type"] as? String {
            case "thread_settings_applied":
                updateTier(payload)
                return []
            case "task_started":
                if let gate = childGate, let started = Self.number(payload["started_at"]) {
                    let threshold = gate == .distantFuture ? Self.date(object["timestamp"]) : gate
                    if let threshold, started >= threshold.timeIntervalSince1970.rounded(.down) {
                        childGate = nil
                        ledger.last = nil
                    }
                }
                return []
            case "token_count": break
            default: return []
            }
        } else if type != "token_usage_record" { return [] }

        let info = payload["info"] as? [String: Any]
        guard type == "token_usage_record" || info != nil else { return [] }
        guard let timestamp = Self.date(object["timestamp"]) else { incomplete = true; return [] }
        if let value = Self.model(payload) ?? info.flatMap(Self.model) { model = value }
        // Forks can omit task_started. Parent history is copied in a burst at the
        // fork instant, followed by a gap before the first live model response.
        if let gate = childGate, gate != .distantFuture {
            if timestamp.timeIntervalSince(gate) >= 1 {
                childGate = nil
                ledger.last = nil
            } else {
                childGate = max(gate, timestamp)
            }
        }

        if type == "token_usage_record" {
            guard childGate == nil else { return [] }
            guard let usage = CodexTokens.read(payload["usage"]), !usage.isEmpty else {
                incomplete = true
                return []
            }
            updateTier(payload)
            let request = CodexRequest(timestamp: timestamp, model: model, fast: fast, ultrafast: ultrafast, usage: usage)
            guard let id = Self.text(payload["response_id"]) else {
                ledger.active = false
                guard ledger.pending.count < 256 else { incomplete = true; return [] }
                ledger.pending.append(request)
                return []
            }
            ledger.active = true
            // Catch nearby replays before they advance the baseline. Across files
            // and longer gaps the scanner also deduplicates by session and response.
            let fingerprint = LocalSpendScanner.fingerprint(id)
            guard !ledger.recentResponses.contains(fingerprint) else { return [] }
            if ledger.recentResponses.count >= 64 { ledger.recentResponses.removeFirst() }
            ledger.recentResponses.append(fingerprint)
            let pending = ledger.pending
            let advanced = pending.reduce(ledger.previous ?? CodexTokens()) { $0 + $1.usage } + usage
            ledger.rebase(advanced, at: timestamp)
            ledger.last = usage
            return pending.map { event($0) } + [event(request, responseID: id)]
        }
        guard let info else { return [] }
        return snapshot(info, at: timestamp)
    }

    private mutating func snapshot(_ info: [String: Any], at time: Date) -> [SpendEvent] {
        let total = CodexTokens.read(info["total_token_usage"])
        let last = CodexTokens.read(info["last_token_usage"])
        if childGate != nil || ledger.active {
            // A paired snapshot can reset the context after compaction or resume.
            // It is a new baseline, never a second charge for a ledger entry.
            if let total { ledger.rebase(total, at: time) }
            else if childGate != nil, let last, last != ledger.last {
                ledger.rebase((ledger.previous ?? CodexTokens()) + last, at: time)
                ledger.last = last
            }
            return []
        }
        let previous = ledger.previous
        let latest = ledger.latest
        let pending = ledger.pending
        if let total { ledger.rebase(total, at: time) }
        func supplied(_ key: String) -> Bool { info[key] != nil && !(info[key] is NSNull) }
        guard (!supplied("total_token_usage") || total != nil), (!supplied("last_token_usage") || last != nil) else {
            incomplete = true
            return []
        }
        if let last, last.isEmpty {
            // A nonzero total with no token components is a context-size marker.
            ledger.last = nil
            return []
        }
        if let total, total == previous { return [] }
        if let last, last.total != last.input + last.output { incomplete = true; return [] }

        let usage: CodexTokens
        var extra: [CodexRequest] = []
        if let total {
            let difference = total.subtracting(previous ?? CodexTokens())
            if let last {
                let restarted = total == last
                if restarted, ledger.sequenceTime == time, ledger.sequenceStart == last {
                    ledger.previous = previous
                    ledger.latest = latest
                    ledger.pending = pending
                    return []
                }
                let lowered = previous.map { total.isLower(than: $0) } ?? false
                let rewound = lowered && latest.map { time > $0 } == true
                let valid = previous == nil || rewound ? total.subtracting(last) != nil : difference == last
                if !restarted && !valid {
                    guard let difference, let final = pending.last,
                          pending.reduce(CodexTokens(), { $0 + $1.usage }) == difference,
                          let remainder = final.usage.subtracting(last) else {
                        if let latest, time < latest || (time == latest && lowered && !total.isEmpty) {
                            ledger.previous = previous
                            ledger.pending = pending
                        }
                        incomplete = true
                        return []
                    }
                    extra = Array(pending.dropLast())
                    if !remainder.isEmpty {
                        var part = final
                        part.usage = remainder
                        extra.append(part)
                    }
                }
                if restarted {
                    ledger.sequenceTime = time
                    ledger.sequenceStart = last
                } else if rewound && pending.count > (pending.last?.usage == last ? 1 : 0) {
                    incomplete = true
                }
                usage = last
            } else {
                // Older rollouts supply cumulative counts alone.
                guard let difference else { incomplete = true; return [] }
                usage = difference
            }
        } else {
            guard let last else { incomplete = true; return [] }
            guard last != ledger.last else { return [] }
            ledger.rebase((previous ?? CodexTokens()) + last, at: time)
            usage = last
        }
        guard !usage.isEmpty else { return [] }
        ledger.last = usage
        let current = CodexRequest(timestamp: time, model: model, fast: fast, ultrafast: ultrafast, usage: usage)
        return extra.map { event($0) } + [event(current)]
    }

    private func event(_ request: CodexRequest, responseID: String? = nil) -> SpendEvent {
        let usage = request.usage
        let tokens = TokenBreakdown(input: usage.input - usage.cached - usage.written,
                                    cacheWrite5m: usage.written, cacheRead: usage.cached, output: usage.output)
        let session = sessionID.isEmpty ? nil : sessionID
        let key = session ?? logName
        let identity: String
        if let responseID {
            identity = "\(key)|response|\(responseID)"
        } else {
            // Keep legacy identities stable for archived copies already in history.
            let parts = [key, String(request.timestamp.timeIntervalSince1970), request.model, String(usage.input),
                         String(usage.cached), String(usage.output), String(usage.reasoning)]
            identity = parts.joined(separator: "|") + (usage.written == 0 ? "" : "|\(usage.written)")
        }
        return SpendEvent(timestamp: request.timestamp, provider: .codex, model: request.model, tokens: tokens,
                          recordedUSD: nil, identity: identity, fast: request.fast, ultrafast: request.ultrafast,
                          sessionID: session)
    }

    private mutating func updateTier(_ payload: [String: Any]) {
        let settings = payload["thread_settings"] as? [String: Any]
        let value = settings?["service_tier"] ?? payload["service_tier"]
        if let tier = Self.text(value) {
            fast = tier == "fast" || tier == "priority"
            ultrafast = tier == "ultrafast"
            if !["fast", "priority", "ultrafast", "default", "standard", "auto"].contains(tier) {
                incomplete = true
            }
        } else if settings != nil || value is NSNull {
            fast = false
            ultrafast = false
        }
    }

    private static func claudeTokens(_ usage: [String: Any]) -> TokenBreakdown? {
        guard let input = integer(usage["input_tokens"]), let output = integer(usage["output_tokens"]) else {
            return nil
        }
        if let speed = usage["speed"] as? String, !["fast", "standard"].contains(speed) { return nil }
        let creation = usage["cache_creation"] as? [String: Any]
        guard let write5 = integer(creation != nil ? (creation?["ephemeral_5m_input_tokens"] ?? 0)
                                  : (usage["cache_creation_input_tokens"] ?? 0)),
              let write1 = integer(creation?["ephemeral_1h_input_tokens"] ?? 0),
              let read = integer(usage["cache_read_input_tokens"] ?? 0) else { return nil }
        return TokenBreakdown(input: input, cacheWrite5m: write5, cacheWrite1h: write1,
                              cacheRead: read, output: output, isFast: usage["speed"] as? String == "fast")
    }

    /// The Claude app that wrote a line ("claude-desktop", "cli", "sdk-ts", …),
    /// kept only when it looks like a short identifier.
    static func client(_ value: Any?) -> String {
        guard let value = text(value), value.count <= 32,
              value.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return "cli" }
        return value.lowercased()
    }

    static func number(_ value: Any?) -> Double? {
        guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              value.doubleValue.isFinite, value.doubleValue >= 0, value.doubleValue <= 1_000_000_000_000
        else { return nil }
        return value.doubleValue
    }

    static func integer(_ value: Any?) -> Int? {
        guard let value = number(value), value.rounded(.down) == value else { return nil }
        return Int(value)
    }

    static func text(_ value: Any?) -> String? {
        guard let value = value as? String, !value.isEmpty, value.utf8.count <= 512 else { return nil }
        return value
    }

    static func date(_ value: Any?) -> Date? {
        guard let value = text(value) else { return nil }
        return (try? Date(value, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .colon)))
            ?? (try? Date(value, strategy: .iso8601))
    }

    private static func model(_ object: [String: Any]) -> String? {
        text(object["model"]) ?? text(object["model_name"])
            ?? text((object["metadata"] as? [String: Any])?["model"])
    }

    struct CodexTokens: Codable, Equatable {
        var input = 0
        var cached = 0
        var written = 0
        var output = 0
        var reasoning = 0
        var total = 0

        var isEmpty: Bool { input == 0 && output == 0 }

        private var consistent: Bool {
            cached >= 0 && written >= 0 && reasoning >= 0 && cached + written <= input
                && reasoning <= output && total >= input + output
        }

        static func read(_ value: Any?) -> Self? {
            guard let object = value as? [String: Any],
                  let input = SpendLogParser.integer(object["input_tokens"] ?? object["prompt_tokens"] ?? object["input"]),
                  let cached = SpendLogParser.integer(object["cached_input_tokens"] ?? object["cache_read_input_tokens"] ?? object["cached_tokens"] ?? 0),
                  let written = SpendLogParser.integer(object["cache_write_input_tokens"] ?? 0),
                  let output = SpendLogParser.integer(object["output_tokens"] ?? object["completion_tokens"] ?? object["output"]),
                  let reasoning = SpendLogParser.integer(object["reasoning_output_tokens"] ?? object["reasoning_tokens"] ?? 0),
                  let total = SpendLogParser.integer(object["total_tokens"] ?? (input + output)) else { return nil }
            let counts = Self(input: input, cached: cached, written: written, output: output, reasoning: reasoning, total: total)
            return counts.consistent ? counts : nil
        }

        static func + (lhs: Self, rhs: Self) -> Self {
            Self(input: lhs.input + rhs.input, cached: lhs.cached + rhs.cached, written: lhs.written + rhs.written,
                 output: lhs.output + rhs.output, reasoning: lhs.reasoning + rhs.reasoning, total: lhs.total + rhs.total)
        }

        func isLower(than other: Self) -> Bool {
            input < other.input || cached < other.cached || written < other.written
                || output < other.output || reasoning < other.reasoning || total < other.total
        }

        func subtracting(_ other: Self) -> Self? {
            let result = Self(input: input - other.input, cached: cached - other.cached, written: written - other.written,
                              output: output - other.output, reasoning: reasoning - other.reasoning, total: total - other.total)
            return result.consistent ? result : nil
        }
    }
}
