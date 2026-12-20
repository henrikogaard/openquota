import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc

@_silgen_name("posix_openpt")
private func linux_posix_openpt(_ flags: Int32) -> Int32
@_silgen_name("grantpt")
private func linux_grantpt(_ fd: Int32) -> Int32
@_silgen_name("unlockpt")
private func linux_unlockpt(_ fd: Int32) -> Int32
@_silgen_name("ptsname")
private func linux_ptsname(_ fd: Int32) -> UnsafeMutablePointer<CChar>?
#endif

/// Opt-in silent background usage check for an Antigravity CLI connection.
/// Prefers the official `agy usage --json` subcommand (introduced in `agy`
/// 1.5.22), which returns structured quota buckets in ~2 seconds with zero
/// prompts, zero model tokens, and no PTY. On older `agy` builds that do not
/// yet support `agy usage --json`, falls back to running the unmodified `agy`
/// CLI in a hidden POSIX PTY with a session-only `--settings` `statusLine`
/// capture hook and terminating it as soon as the startup snapshot arrives.
/// OpenQuota never reads Google OAuth tokens or calls internal APIs.
public enum AntigravityCLIUsageCheck {
    /// Automatic background check interval (1 hour).
    public static let minimumInterval: TimeInterval = 60 * 60
    /// Manual Refresh presses closer together than this reuse the last check.
    public static let manualFloor: TimeInterval = 60
    /// Readings stay current until the next scheduled hourly check is overdue.
    public static let staleAfter: TimeInterval = minimumInterval + 5 * 60
    public static let timeout: TimeInterval = 15
    /// Brief grace window after `quota` arrives in PTY fallback so `plan_tier` can populate too.
    public static let metadataGrace: TimeInterval = 1.2

    public static func run(
        configDirectory: String,
        executablePath: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        timeout: TimeInterval = timeout,
        metadataGrace: TimeInterval = metadataGrace
    ) async throws -> AntigravityUsageReading {
        guard let executable = resolveExecutable(
            preferredPath: executablePath, environment: environment, homeDirectory: homeDirectory) else {
            throw ProviderError.cliUnavailable(Localized.text(
                "Antigravity CLI (agy) was not found",
                "Fant ikke Antigravity CLI (agy)"))
        }
        let env = launchEnvironment(
            executable: executable,
            configDirectory: configDirectory,
            environment: environment,
            homeDirectory: homeDirectory)
        do {
            if let reading = try await runUsageCommand(
                executable: executable,
                environment: env,
                timeout: timeout) {
                return reading
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch ProviderError.timedOut {
            throw ProviderError.timedOut
        } catch {
            // Older agy builds (< 1.5.22) do not support `agy usage --json`;
            // fall back to the silent PTY statusLine capture below.
        }
        return try await runInPTY(
            executable: executable,
            environment: env,
            timeout: timeout,
            metadataGrace: metadataGrace)
    }

    private static func runUsageCommand(
        executable: URL,
        environment: [String: String],
        timeout: TimeInterval
    ) async throws -> AntigravityUsageReading? {
        let output = try await CLIProvider.run(
            binary: executable,
            args: ["usage", "--json"],
            environment: environment,
            currentDirectory: FileManager.default.temporaryDirectory,
            timeout: timeout)
        return try AntigravityUsageReading.parseUsageCommandJSON(output, now: Date())
    }

    static func resolveExecutable(
        preferredPath: String?,
        environment: [String: String],
        homeDirectory: URL
    ) -> URL? {
        if let preferredPath {
            guard preferredPath.hasPrefix("/"),
                  FileManager.default.isExecutableFile(atPath: preferredPath) else { return nil }
            return URL(fileURLWithPath: preferredPath).standardizedFileURL
        }
        return AntigravityCLIStatus.resolveExecutable(
            environment: environment, homeDirectory: homeDirectory)
    }

    static func launchEnvironment(
        executable: URL,
        configDirectory: String,
        environment: [String: String],
        homeDirectory: URL
    ) -> [String: String] {
        var result = environment
        let directories = [executable.deletingLastPathComponent().path]
            + CodexExecutableResolver.searchDirectories(environment: environment, homeDirectory: homeDirectory)
            + [homeDirectory.appendingPathComponent(".local/bin").path]
        var seen = Set<String>()
        result["PATH"] = directories.filter { seen.insert($0).inserted }.joined(separator: ":")
        result["TERM"] = "xterm-256color"
        result["NO_COLOR"] = "1"
        result["AGY_CLI_DISABLE_AUTO_UPDATE"] = "1"

        let expanded = URL(fileURLWithPath: ClaudeProfileStatus.expanded(
            configDirectory, homeDirectory: homeDirectory)).standardizedFileURL
        let defaultDir = homeDirectory
            .appendingPathComponent(AntigravityStatusLineInstaller.defaultRelativeDirectory)
            .standardizedFileURL
        if expanded.path != defaultDir.path, expanded.lastPathComponent == "antigravity-cli" {
            result["GEMINI_HOME"] = expanded.deletingLastPathComponent().path
        } else {
            result.removeValue(forKey: "GEMINI_HOME")
        }
        return result
    }

    private final class CancellationBox: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private var process: Process?

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        func attach(_ process: Process) {
            lock.lock()
            let alreadyCancelled = cancelled
            self.process = process
            lock.unlock()
            if alreadyCancelled {
                Self.terminateProcess(process)
            }
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let current = process
            lock.unlock()
            if let current {
                Self.terminateProcess(current)
            }
        }

        static func terminateProcess(_ process: Process) {
            guard process.isRunning else { return }
            let pid = process.processIdentifier
            process.terminate()
            let deadline = Date().addingTimeInterval(0.5)
            while process.isRunning && Date() < deadline {
                usleep(20_000)
            }
            if process.isRunning, pid > 0 {
                _ = kill(pid, SIGKILL)
            }
        }
    }

    private static func runInPTY(
        executable: URL,
        environment: [String: String],
        timeout: TimeInterval,
        metadataGrace: TimeInterval
    ) async throws -> AntigravityUsageReading {
        let cancelBox = CancellationBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    do {
                        let reading = try runInPTYSync(
                            executable: executable,
                            environment: environment,
                            timeout: timeout,
                            metadataGrace: metadataGrace,
                            cancelBox: cancelBox)
                        continuation.resume(returning: reading)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            cancelBox.cancel()
        }
    }

    private static func runInPTYSync(
        executable: URL,
        environment: [String: String],
        timeout: TimeInterval,
        metadataGrace: TimeInterval,
        cancelBox: CancellationBox
    ) throws -> AntigravityUsageReading {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openquota-agy-check-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: tempDir.path)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let outputURL = tempDir.appendingPathComponent("raw.json")
        let tempOutURL = tempDir.appendingPathComponent("raw.json.tmp")
        let hookURL = tempDir.appendingPathComponent("capture.sh")
        let settingsURL = tempDir.appendingPathComponent("settings.json")

        let maxBytes = SubscriptionConnectionStore.maxFileBytes
        let hookSource = """
        #!/bin/sh
        head -c \(maxBytes) > \(shellQuote(tempOutURL.path)) && mv -f \(shellQuote(tempOutURL.path)) \(shellQuote(outputURL.path))
        """
        try Data(hookSource.utf8).write(to: hookURL, options: .atomic)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: hookURL.path)

        let settingsObject: [String: Any] = [
            "statusLine": [
                "enabled": true,
                "command": shellQuote(hookURL.path),
            ],
        ]
        let settingsData = try JSONSerialization.data(withJSONObject: settingsObject, options: [.sortedKeys])
        try settingsData.write(to: settingsURL, options: .atomic)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: settingsURL.path)

        let (masterFD, slaveFD) = try openPTY()
        var masterClosed = false
        var slaveClosed = false
        func closeMaster() {
            if !masterClosed {
                _ = close(masterFD)
                masterClosed = true
            }
        }
        func closeSlave() {
            if !slaveClosed {
                _ = close(slaveFD)
                slaveClosed = true
            }
        }
        defer {
            closeSlave()
            closeMaster()
        }

        // Non-blocking master so draining PTY output never stalls the poll loop.
        let flags = fcntl(masterFD, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(masterFD, F_SETFL, flags | O_NONBLOCK)
        }

        let slaveHandle = FileHandle(fileDescriptor: slaveFD, closeOnDealloc: false)
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--settings", settingsURL.path]
        process.environment = environment
        process.currentDirectoryURL = tempDir
        process.standardInput = slaveHandle
        process.standardOutput = slaveHandle
        process.standardError = slaveHandle

        guard !cancelBox.isCancelled else { throw CancellationError() }
        do {
            try process.run()
        } catch {
            throw ProviderError.cliUnavailable(Localized.text(
                "Could not launch Antigravity CLI (agy).",
                "Kunne ikke starte Antigravity CLI (agy)."))
        }
        // Parent no longer needs the slave side; closing it ensures closing
        // masterFD sends EOF/HUP cleanly to the child.
        closeSlave()
        cancelBox.attach(process)

        defer {
            closeMaster()
            CancellationBox.terminateProcess(process)
            if process.isRunning {
                process.waitUntilExit()
            }
        }

        let deadline = Date().addingTimeInterval(timeout)
        var bestReading: AntigravityUsageReading?
        var quotaArrivedAt: Date?
        var drainBuffer = [UInt8](repeating: 0, count: 4096)

        while Date() < deadline {
            if cancelBox.isCancelled { throw CancellationError() }
            while read(masterFD, &drainBuffer, drainBuffer.count) > 0 {}

            if let data = try? readBounded(outputURL, limit: maxBytes),
               !data.isEmpty,
               let reading = try? AntigravityUsageReading.capture(data, now: Date()) {
                bestReading = reading
                if quotaArrivedAt == nil {
                    quotaArrivedAt = Date()
                }
                if reading.planTier != nil {
                    return reading
                }
            }

            if let arrived = quotaArrivedAt,
               Date().timeIntervalSince(arrived) >= metadataGrace,
               let bestReading {
                return bestReading
            }

            if !process.isRunning {
                // One final read in case the hook finished just before exit.
                if let data = try? readBounded(outputURL, limit: maxBytes),
                   !data.isEmpty,
                   let reading = try? AntigravityUsageReading.capture(data, now: Date()) {
                    return reading
                }
                if let bestReading { return bestReading }
                break
            }

            usleep(50_000)
        }

        if let bestReading { return bestReading }
        throw ProviderError.badResponse(Localized.text(
            "Antigravity CLI check returned no quota. Sign in by running agy in Terminal.",
            "Antigravity CLI-sjekken returnerte ingen kvote. Logg inn ved å kjøre agy i Terminal."))
    }

    private static func openPTY() throws -> (master: Int32, slave: Int32) {
        #if canImport(Glibc)
        let master = linux_posix_openpt(O_RDWR | O_NOCTTY)
        #else
        let master = posix_openpt(O_RDWR | O_NOCTTY)
        #endif
        guard master >= 0 else {
            throw ProviderError.badResponse(Localized.text(
                "Could not open terminal session for agy.",
                "Kunne ikke åpne terminaløkt for agy."))
        }
        #if canImport(Glibc)
        let granted = linux_grantpt(master) == 0 && linux_unlockpt(master) == 0
        let namePointer = granted ? linux_ptsname(master) : nil
        #else
        let granted = grantpt(master) == 0 && unlockpt(master) == 0
        let namePointer = granted ? ptsname(master) : nil
        #endif
        guard let namePointer else {
            _ = close(master)
            throw ProviderError.badResponse(Localized.text(
                "Could not initialize terminal session for agy.",
                "Kunne ikke initialisere terminaløkt for agy."))
        }
        let slave = open(namePointer, O_RDWR | O_NOCTTY)
        guard slave >= 0 else {
            _ = close(master)
            throw ProviderError.badResponse(Localized.text(
                "Could not attach terminal session for agy.",
                "Kunne ikke koble til terminaløkt for agy."))
        }
        return (master, slave)
    }

    private static func readBounded(_ url: URL, limit: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else {
            throw SubscriptionConnectionStoreError.fileTooLarge
        }
        return data
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// Records Refresh presses so the next Antigravity check may run before its
/// hourly interval. Shared between the app and the provider.
public final class AntigravityCLIRefreshRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var requestedAt: Date?
    private var requestedByAccount: [String: Date] = [:]

    public init() {}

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

    func latest(for accountID: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return requestedByAccount[accountID] ?? requestedAt
    }

    public var latest: Date? {
        lock.lock()
        defer { lock.unlock() }
        return requestedAt
    }
}
