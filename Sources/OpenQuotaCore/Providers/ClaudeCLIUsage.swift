import Foundation

/// Opt-in active check for a Claude connection. Runs the user's own Claude
/// Code CLI once in print mode against that connection's config folder and
/// reads the `rate_limit_event` it streams back. OpenQuota never sees a
/// token: the CLI signs in as usual. Each check is one tiny request (one
/// word from the smallest model) and counts against the subscription, so
/// checks run at most every 30 minutes, or when the user presses Refresh.
public enum ClaudeCLIUsageCheck {
    public static let minimumInterval: TimeInterval = 30 * 60
    /// Refresh presses closer together than this reuse the last check.
    public static let manualFloor: TimeInterval = 60
    /// Readings stay current until the next scheduled check is overdue.
    public static let staleAfter: TimeInterval = minimumInterval + 5 * 60
    static let timeout: TimeInterval = 45

    /// No tools, MCP servers, slash commands, user hooks or saved session.
    static let arguments = [
        "-p", "Reply with only: ok",
        "--model", "haiku",
        "--output-format", "stream-json", "--verbose",
        "--max-turns", "1",
        "--tools", "",
        "--strict-mcp-config",
        "--disable-slash-commands",
        "--setting-sources", "project",
        "--no-session-persistence",
    ]

    public static func run(
        configDirectory: String,
        workingDirectory: URL,
        executablePath: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) async throws -> ClaudeUsageReading {
        guard let executable = resolveExecutable(
            preferredPath: executablePath, environment: environment, homeDirectory: homeDirectory) else {
            throw ProviderError.cliUnavailable(Localized.text("Claude Code CLI was not found", "Fant ikke Claude Code CLI"))
        }
        do {
            let result = try await CLIProvider.runWithStatus(
                binary: executable,
                args: arguments,
                environment: launchEnvironment(
                    executable: executable, configDirectory: configDirectory,
                    environment: environment, homeDirectory: homeDirectory),
                currentDirectory: workingDirectory,
                timeout: timeout)
            return try parse(result.output, exitStatus: result.status)
        } catch ProviderError.notLoggedIn {
            throw ProviderError.cliUnavailable(Localized.text(
                "Could not start Claude Code. Check the CLI installation.",
                "Kunne ikke starte Claude Code. Sjekk CLI-installasjonen."))
        }
    }

    static func resolveExecutable(
        preferredPath: String?, environment: [String: String], homeDirectory: URL
    ) -> URL? {
        if let preferredPath {
            guard preferredPath.hasPrefix("/"),
                  FileManager.default.isExecutableFile(atPath: preferredPath) else { return nil }
            return URL(fileURLWithPath: preferredPath).standardizedFileURL
        }
        let directories = CodexExecutableResolver.searchDirectories(
            environment: environment, homeDirectory: homeDirectory)
            + [homeDirectory.appendingPathComponent(".claude/local").path]
        for directory in directories {
            let candidate = URL(fileURLWithPath: directory).appendingPathComponent("claude")
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate.standardizedFileURL
            }
        }
        return nil
    }

    /// Drops every Claude/Anthropic override so the CLI uses the
    /// subscription login stored for `configDirectory`. The default folder
    /// must run without CLAUDE_CONFIG_DIR: setting it, even to ~/.claude,
    /// makes the CLI look for a different Keychain item.
    static func launchEnvironment(
        executable: URL,
        configDirectory: String,
        environment: [String: String],
        homeDirectory: URL
    ) -> [String: String] {
        var result = environment.filter {
            !$0.key.hasPrefix("CLAUDE") && !$0.key.hasPrefix("ANTHROPIC_")
        }
        let directories = [executable.deletingLastPathComponent().path]
            + CodexExecutableResolver.searchDirectories(environment: environment, homeDirectory: homeDirectory)
        var seen = Set<String>()
        result["PATH"] = directories.filter { seen.insert($0).inserted }.joined(separator: ":")
        result["CLAUDE_CONFIG_DIR"] = ClaudeProfileStatus.overrideDirectory(configDirectory, homeDirectory: homeDirectory)
        return result
    }

    /// Reads the last `rate_limit_event` from the CLI's stream-json output.
    static func parse(_ output: Data, exitStatus: Int32 = 0, now: Date = Date()) throws -> ClaudeUsageReading {
        struct Line: Decodable {
            struct Info: Decodable {
                struct Window: Decodable {
                    let utilization: Double?
                    let resetsAt: Double?
                }
                let unifiedWindows: [String: Window]?
                let status: String?
            }
            let type: String?
            let rate_limit_info: Info?
            let is_error: Bool?
            let result: String?
            let error: String?
        }
        var windows: [String: Line.Info.Window]?
        var failed = exitStatus != 0
        var rejected = false
        var signedOut = false
        for raw in output.split(separator: UInt8(ascii: "\n")) {
            guard let line = try? JSONDecoder().decode(Line.self, from: Data(raw)) else { continue }
            if line.type == "rate_limit_event", let info = line.rate_limit_info {
                rejected = info.status == "rejected"
                if let unified = info.unifiedWindows,
                   unified["five_hour"]?.utilization != nil || unified["seven_day"]?.utilization != nil {
                    windows = unified
                }
            } else if line.type == "result", line.is_error == true {
                failed = true
                // Raw diagnostics may contain private data. Only recognize
                // specific signals, and never display the CLI's text.
                signedOut = signedOut || line.result?.lowercased().hasPrefix("not logged in") == true
            } else if line.type == "assistant" {
                if line.error == "authentication_failed" { signedOut = true }
                if line.error == "rate_limit" { rejected = true }
            }
        }
        func window(_ key: String) -> ClaudeUsageReading.Window? {
            guard let value = windows?[key], let utilization = value.utilization,
                  utilization.isFinite else { return nil }
            return .init(usedPercentage: min(max(utilization, 0), 1) * 100, resetsAt: value.resetsAt)
        }
        let reading = ClaudeUsageReading(
            recordedAt: now, fiveHour: window("five_hour"), sevenDay: window("seven_day"))
        guard reading.fiveHour != nil || reading.sevenDay != nil else {
            if rejected { throw ProviderError.rateLimited(retryAfter: nil) }
            if signedOut { throw ProviderError.unauthorized }
            if failed {
                throw ProviderError.badResponse(Localized.text(
                    "Claude CLI stopped without reporting usage limits.",
                    "Claude CLI stoppet uten å rapportere bruksgrenser."))
            }
            throw ProviderError.badResponse(Localized.text(
                "Claude CLI reported no subscription limits", "Claude CLI rapporterte ingen abonnementsgrenser"))
        }
        return reading
    }
}

/// Records Refresh presses so the next Claude check may run before its
/// 30-minute interval. Shared between the app and the provider.
public final class ClaudeCLIRefreshRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var requestedAt: Date?
    private var requestedByAccount: [String: Date] = [:]
    private var failures: [String: (date: Date, priorReading: Date)] = [:]

    public init() {}

    /// Restore the cooldown from the same snapshots that drive the Retry button,
    /// before the first refresh. Desktop cards and passive-only logins never probe.
    public func restoreFailures(from snapshots: [String: UsageSnapshot], connections: [SubscriptionConnection],
                                now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        for connection in connections where connection.kind == .claudeStatusLine && connection.cliUsageCheck == true {
            let id = connection.accountID
            guard let snapshot = snapshots[id], snapshot.errorMessage != nil,
                  let attemptedAt = snapshot.lastAttemptedAt, attemptedAt <= now,
                  now.timeIntervalSince(attemptedAt) < ClaudeCLIUsageCheck.minimumInterval else { continue }
            // A reading already on disk when the probe failed must not clear
            // the warning or permit another paid probe on launch.
            failures[id] = (attemptedAt, attemptedAt)
        }
    }

    public func request(accountID: String? = nil, now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        if let accountID {
            requestedByAccount[accountID] = now
        } else {
            requestedAt = now
            requestedByAccount.removeAll()
        }
    }

    public var latest: Date? {
        lock.lock()
        defer { lock.unlock() }
        return requestedAt
    }

    /// A failed probe can still cost quota. Keep its error until the next
    /// eligible check or a newer passive reading, whichever comes first.
    func shouldCheck(accountID: String, latest: Date?, now: Date) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        var pressed = requestedByAccount[accountID] ?? requestedAt ?? .distantPast
        let reading = latest ?? .distantPast
        if let failure = failures[accountID] {
            // A global Refresh during the countdown must not silently queue
            // an extra paid check for the next automatic pass.
            if pressed < failure.date.addingTimeInterval(ClaudeCLIUsageCheck.manualFloor) {
                requestedByAccount[accountID] = .distantPast
                pressed = .distantPast
            }
            if reading > failure.priorReading { failures[accountID] = nil }
        }
        let failure = failures[accountID]
        let last = max(reading, failure?.date ?? .distantPast)
        let interval = pressed > last ? ClaudeCLIUsageCheck.manualFloor : ClaudeCLIUsageCheck.minimumInterval
        if now.timeIntervalSince(last) >= interval {
            // A successful reading is persisted at whole-second resolution.
            // Consume the press here so it cannot trigger a second paid check.
            requestedByAccount[accountID] = .distantPast
            return true
        }
        if failure != nil { throw RefreshDeferred() }
        return false
    }

    func recordFailure(accountID: String, priorReading: Date?, now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        failures[accountID] = (now, priorReading ?? .distantPast)
    }

    func clearFailure(accountID: String) {
        lock.lock()
        defer { lock.unlock() }
        failures[accountID] = nil
    }
}

/// What the setup wizard can see about a Claude config folder without
/// touching a token: whether it exists, and which account Claude Code says
/// is signed in there, from Claude Code's own `.claude.json`.
public enum ClaudeProfileStatus: Equatable, Sendable {
    case folderMissing
    case signedOut
    case signedIn(email: String?)

    public static func check(
        configDirectory: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Self {
        let directory = expanded(configDirectory, homeDirectory: homeDirectory)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory),
              isDirectory.boolValue else { return .folderMissing }
        // The default folder keeps its config beside it, in ~/.claude.json.
        let configFile = isDefault(directory, homeDirectory: homeDirectory)
            ? homeDirectory.appendingPathComponent(".claude.json")
            : URL(fileURLWithPath: directory).appendingPathComponent(".claude.json")
        guard let handle = try? FileHandle(forReadingFrom: configFile) else { return .signedOut }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 16 * 1_048_576),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let account = root["oauthAccount"] as? [String: Any] else { return .signedOut }
        return .signedIn(email: account["emailAddress"] as? String)
    }

    public static func isDefault(
        _ configDirectory: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        overrideDirectory(configDirectory, homeDirectory: homeDirectory) == nil
    }

    /// Installation stores canonical paths. The default Keychain login requires
    /// an absent override even when ~/.claude links to another directory.
    fileprivate static func overrideDirectory(_ configDirectory: String, homeDirectory: URL) -> String? {
        let path = URL(fileURLWithPath: expanded(configDirectory, homeDirectory: homeDirectory))
            .standardizedFileURL.resolvingSymlinksInPath().path
        let main = homeDirectory.appendingPathComponent(".claude").standardizedFileURL.resolvingSymlinksInPath()
        return path == main.path ? nil : path
    }

    /// Clear the same overrides as the active check in a child shell only.
    /// Pass a custom folder as a separate argument, never as shell source.
    public static func signInCommand(
        configDirectory: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String {
        let prefix = #"/bin/zsh -fc 'unset -m "CLAUDE*" "ANTHROPIC_*"; "#
        guard let path = overrideDirectory(configDirectory, homeDirectory: homeDirectory) else {
            return prefix + "exec claude'"
        }
        let command = prefix + #"export CLAUDE_CONFIG_DIR="$1"; exec claude' -- "#
        let home = homeDirectory.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-/")
        if path.hasPrefix(home), path.unicodeScalars.allSatisfy(safe.contains) {
            return command + "\"$HOME/\(path.dropFirst(home.count))\""
        }
        let quoted = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return command + quoted
    }

    static func expanded(_ path: String, homeDirectory: URL) -> String {
        if path == "~" { return homeDirectory.path }
        if path.hasPrefix("~/") { return homeDirectory.appendingPathComponent(String(path.dropFirst(2))).path }
        return path
    }
}
