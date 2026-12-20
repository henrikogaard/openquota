import Foundation
import XCTest
@testable import OpenQuotaCore

final class ClaudeCLIUsageTests: XCTestCase {
    func test_parseReadsLastRateLimitEvent() throws {
        let output = Data("""
        {"type":"system","subtype":"init","session_id":"fixture-session"}
        {"type":"rate_limit_event","rate_limit_info":{"status":"allowed","unifiedWindows":{"five_hour":{"utilization":0.01,"resetsAt":1792444800}}}}
        not json
        {"type":"rate_limit_event","rate_limit_info":{"status":"allowed","unifiedWindows":{"five_hour":{"utilization":0.04,"resetsAt":1792444800},"seven_day":{"utilization":1.2,"resetsAt":1792605600}}}}
        {"type":"result","subtype":"success","is_error":false}
        """.utf8)
        let now = Date(timeIntervalSince1970: 1_792_400_000)
        let reading = try ClaudeCLIUsageCheck.parse(output, now: now)
        XCTAssertEqual(reading.recordedAt, now)
        XCTAssertEqual(try XCTUnwrap(reading.fiveHour?.usedPercentage), 4, accuracy: 0.0001)
        XCTAssertEqual(reading.fiveHour?.resetsAt, 1_792_444_800)
        XCTAssertEqual(reading.sevenDay?.usedPercentage, 100)
    }

    func test_parseWithoutLimitsFails() {
        let failed = Data(#"{"type":"result","is_error":true,"result":"Not logged in"}"#.utf8)
        XCTAssertThrowsError(try ClaudeCLIUsageCheck.parse(failed)) {
            XCTAssertEqual($0 as? ProviderError, .unauthorized)
        }
        let apiKey = Data(#"{"type":"result","is_error":false}"#.utf8)
        XCTAssertThrowsError(try ClaudeCLIUsageCheck.parse(apiKey))
    }

    func test_nonzeroExitStillReportsQuotaWithoutExposingDiagnostics() async throws {
        let folder = try makeDirectory()
        let executable = folder.appendingPathComponent("claude")
        try Data("""
        #!/bin/sh
        echo '{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","unifiedWindows":{"seven_day":{"utilization":1}}}}'
        echo '{"type":"result","is_error":true,"result":"private diagnostic"}'
        exit 1
        """.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let reading = try await ClaudeCLIUsageCheck.run(
            configDirectory: folder.path, workingDirectory: folder, executablePath: executable.path,
            environment: [:], homeDirectory: folder)
        XCTAssertEqual(reading.sevenDay?.usedPercentage, 100)
        do {
            _ = try await CLIProvider.run(binary: executable, args: [])
            XCTFail("Other CLI providers still require a successful exit")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .serverError(1))
        }
    }

    func test_cliErrorsOnlySuggestSignInForKnownAuthenticationFailures() {
        let unknown = Data(#"{"type":"result","is_error":true,"result":"private diagnostic"}"#.utf8)
        XCTAssertThrowsError(try ClaudeCLIUsageCheck.parse(unknown, exitStatus: 1)) {
            guard case .badResponse(let message) = $0 as? ProviderError else { return XCTFail() }
            XCTAssertFalse(message.contains("private diagnostic"))
        }
        let limited = Data(#"{"type":"rate_limit_event","rate_limit_info":{"status":"rejected"}}"#.utf8)
        XCTAssertThrowsError(try ClaudeCLIUsageCheck.parse(limited, exitStatus: 1)) {
            XCTAssertEqual($0 as? ProviderError, .rateLimited(retryAfter: nil))
        }
    }

    func test_missingCLIIndicatesInstallationIssue() async throws {
        let root = try makeDirectory()
        do {
            _ = try await ClaudeCLIUsageCheck.run(
                configDirectory: root.path, workingDirectory: root,
                executablePath: root.appendingPathComponent("missing").path, environment: [:], homeDirectory: root)
            XCTFail("Expected unavailable CLI")
        } catch ProviderError.cliUnavailable {
            // The recovery UI must not offer a sign-in command for an absent CLI.
        }
    }

    func test_scopedRetryHonorsFailedAttemptsAndNewPassiveReadings() throws {
        let now = Date()
        let latest = now.addingTimeInterval(-120)
        let requests = ClaudeCLIRefreshRequests()
        requests.request(accountID: "work", now: now)
        XCTAssertTrue(try requests.shouldCheck(accountID: "work", latest: latest, now: now))
        XCTAssertFalse(try requests.shouldCheck(accountID: "other", latest: latest, now: now))
        let encoded = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970))
        XCTAssertFalse(try requests.shouldCheck(accountID: "work", latest: encoded, now: now.addingTimeInterval(300)))
        requests.recordFailure(accountID: "work", priorReading: latest, now: now)
        requests.request(now: now.addingTimeInterval(5))
        XCTAssertThrowsError(try requests.shouldCheck(accountID: "work", latest: latest, now: now.addingTimeInterval(59))) {
            XCTAssertTrue($0 is RefreshDeferred)
        }
        XCTAssertThrowsError(try requests.shouldCheck(accountID: "work", latest: latest, now: now.addingTimeInterval(60))) {
            XCTAssertTrue($0 is RefreshDeferred, "An early global refresh does not queue a paid check")
        }
        requests.request(accountID: "work", now: now.addingTimeInterval(60))
        XCTAssertTrue(try requests.shouldCheck(accountID: "work", latest: latest, now: now.addingTimeInterval(60)))
        XCTAssertFalse(try requests.shouldCheck(accountID: "work", latest: now.addingTimeInterval(10), now: now.addingTimeInterval(70)))
    }

    func test_failedProbeAcceptsPassiveReadingWrittenDuringCheck() async throws {
        let root = try makeDirectory()
        let store = SubscriptionConnectionStore(url: root.appendingPathComponent("connections.json"))
        var connection = try store.addClaude(label: "Work", configurationDirectory: root.path)
        connection.cliUsageCheck = true
        let url = try store.readingURL(for: connection.id)
        let provider = ClaudeStatusLineProvider(connections: [connection], store: store) { _, _ in
            let passive = ClaudeUsageReading(recordedAt: Date(), fiveHour: nil,
                                             sevenDay: .init(usedPercentage: 88, resetsAt: nil))
            try JSONEncoder.openQuota.encode(passive).write(to: url)
            throw ProviderError.timedOut
        }
        let accounts = try await provider.accounts()
        let recovered = try await provider.refresh(account: XCTUnwrap(accounts.first))
        XCTAssertEqual(recovered.windows.first?.used, 88)
        XCTAssertNil(recovered.errorMessage)
    }

    func test_retryDuringCooldownLeavesFailureTimestampIntact() async throws {
        let root = try makeDirectory()
        let store = SubscriptionConnectionStore(url: root.appendingPathComponent("connections.json"))
        var connection = try store.addClaude(label: "Work", configurationDirectory: root.path)
        connection.cliUsageCheck = true
        let counter = CheckCounter()
        let requests = ClaudeCLIRefreshRequests()
        let provider = ClaudeStatusLineProvider(connections: [connection], store: store, refreshRequests: requests) { _, _ in
            _ = counter.increment()
            throw ProviderError.timedOut
        }
        let snapshots = SnapshotStore()
        let scheduler = RefreshScheduler(providers: [provider], store: snapshots)
        await scheduler.refreshAll()
        let before = await snapshots.snapshot(for: connection.accountID)
        XCTAssertEqual(before?.errorMessage, ProviderError.timedOut.userMessage)
        requests.request(accountID: connection.accountID)
        await scheduler.refreshAll(force: true)
        let after = await snapshots.snapshot(for: connection.accountID)
        XCTAssertEqual(counter.value, 1)
        XCTAssertEqual(before, after)
    }

    func test_relaunchRetainsFailedProbeUntilANewerPassiveReading() async throws {
        let root = try makeDirectory()
        let store = SubscriptionConnectionStore(url: root.appendingPathComponent("connections.json"))
        var connection = try store.addClaude(label: "Work", configurationDirectory: root.path)
        connection.cliUsageCheck = true
        let counter = CheckCounter()
        let check: ClaudeStatusLineProvider.CLICheck = { _, _ in
            _ = counter.increment()
            throw ProviderError.timedOut
        }
        let cache = SnapshotCache(url: root.appendingPathComponent("snapshots.json"))
        let first = SnapshotStore()
        let provider = ClaudeStatusLineProvider(connections: [connection], store: store, cliCheck: check)
        await RefreshScheduler(providers: [provider], store: first).refreshAll()
        try cache.save(await first.snapshots)
        let saved = cache.load()
        let failed = try XCTUnwrap(saved[connection.accountID])
        let attemptedAt = try XCTUnwrap(failed.lastAttemptedAt)
        XCTAssertNotNil(failed.errorMessage)

        let restarted = SnapshotStore()
        await restarted.restore(saved)
        let requests = ClaudeCLIRefreshRequests()
        requests.restoreFailures(from: saved, connections: [connection])
        let resumed = ClaudeStatusLineProvider(connections: [connection], store: store,
                                              refreshRequests: requests, cliCheck: check)
        let scheduler = RefreshScheduler(providers: [resumed], store: restarted)
        await scheduler.refreshAll()
        XCTAssertEqual(counter.value, 1)

        let url = try store.readingURL(for: connection.id)
        func writeReading(at date: Date) throws {
            let passive = ClaudeUsageReading(recordedAt: date, fiveHour: nil,
                                             sevenDay: .init(usedPercentage: 44, resetsAt: nil))
            try JSONEncoder.openQuota.encode(passive).write(to: url)
        }
        try writeReading(at: attemptedAt.addingTimeInterval(-120))
        await scheduler.refreshAll(force: true)
        let unchanged = await restarted.snapshot(for: connection.accountID)
        XCTAssertEqual(unchanged, failed)
        try writeReading(at: attemptedAt.addingTimeInterval(1))
        await scheduler.refreshAll(force: true)
        let recovered = await restarted.snapshot(for: connection.accountID)
        XCTAssertNil(recovered?.errorMessage)
        XCTAssertEqual(recovered?.windows.first?.used, 44)
        XCTAssertEqual(counter.value, 1)
    }

    func test_restoredCooldownUsesOriginalAttemptForAutomaticAndManualChecks() throws {
        let root = try makeDirectory()
        let store = SubscriptionConnectionStore(url: root.appendingPathComponent("connections.json"))
        var connection = try store.addClaude(label: "Main", configurationDirectory: root.path)
        connection.cliUsageCheck = true
        let id = connection.accountID
        let attempted = Date()
        let earlier = attempted.addingTimeInterval(-120)
        let failure = UsageSnapshot(account: AccountIdentity(providerID: "claude", id: id),
                                    providerID: "claude", fetchedAt: earlier, isStale: true,
                                    errorMessage: "Failed", lastAttemptedAt: attempted)
        for manual in [false, true] {
            let requests = ClaudeCLIRefreshRequests()
            let restart = attempted.addingTimeInterval(10)
            requests.restoreFailures(from: [id: failure], connections: [connection], now: restart)
            let delay = manual ? ClaudeCLIUsageCheck.manualFloor : ClaudeCLIUsageCheck.minimumInterval
            XCTAssertThrowsError(try requests.shouldCheck(accountID: id, latest: earlier,
                                                          now: attempted.addingTimeInterval(delay - 1))) {
                XCTAssertTrue($0 is RefreshDeferred)
            }
            let eligible = attempted.addingTimeInterval(delay)
            if manual { requests.request(accountID: id, now: eligible) }
            XCTAssertTrue(try requests.shouldCheck(accountID: id, latest: earlier, now: eligible))
        }
    }

    func test_launchEnvironmentDropsOverridesAndSetsConfigOnlyForNonDefaultFolder() throws {
        let home = URL(fileURLWithPath: "/Users/fixture")
        let executable = URL(fileURLWithPath: "/opt/claude/bin/claude")
        let inherited = [
            "PATH": "/usr/bin", "HOME": "/Users/fixture",
            "ANTHROPIC_API_KEY": "fixture-key", "ANTHROPIC_BASE_URL": "https://example.com",
            "CLAUDE_CONFIG_DIR": "/elsewhere", "CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "claude-desktop",
        ]
        let defaultEnv = ClaudeCLIUsageCheck.launchEnvironment(
            executable: executable, configDirectory: "/Users/fixture/.claude",
            environment: inherited, homeDirectory: home)
        XCTAssertNil(defaultEnv["CLAUDE_CONFIG_DIR"])
        XCTAssertFalse(defaultEnv.keys.contains { $0.hasPrefix("CLAUDE") || $0.hasPrefix("ANTHROPIC_") })
        XCTAssertEqual(defaultEnv["HOME"], "/Users/fixture")
        XCTAssertTrue(try XCTUnwrap(defaultEnv["PATH"]).hasPrefix("/opt/claude/bin:"))

        let work = ClaudeCLIUsageCheck.launchEnvironment(
            executable: executable, configDirectory: "/Users/fixture/.claude-work",
            environment: inherited, homeDirectory: home)
        XCTAssertEqual(work["CLAUDE_CONFIG_DIR"], "/Users/fixture/.claude-work")
    }

    func test_checkRunsAtMostEvery30MinutesUnlessRefreshPressed() async throws {
        let directory = try makeDirectory()
        let config = directory.appendingPathComponent("claude-config")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        let store = SubscriptionConnectionStore(url: directory.appendingPathComponent("connections.json"))
        let added = try store.addClaude(label: "Work", configurationDirectory: config.path)
        try store.setCLIUsageCheck(true, for: added.id)
        let connection = try XCTUnwrap(try store.connections().first)
        XCTAssertEqual(connection.cliUsageCheck, true)

        let counter = CheckCounter()
        let requests = ClaudeCLIRefreshRequests()
        let provider = ClaudeStatusLineProvider(
            connections: [connection], store: store, refreshRequests: requests,
            cliCheck: { configDirectory, workingDirectory in
                XCTAssertEqual(configDirectory, connection.directory)
                XCTAssertEqual(workingDirectory, try store.appOwnedDirectory(for: connection.id))
                let used = Double(counter.increment() * 10)
                return ClaudeUsageReading(
                    recordedAt: Date(), fiveHour: .init(usedPercentage: used, resetsAt: nil), sevenDay: nil)
            })
        let accounts = try await provider.accounts()
        let account = try XCTUnwrap(accounts.first)

        let first = try await provider.refresh(account: account)
        XCTAssertEqual(first.windows.first?.used, 10)
        XCTAssertFalse(first.isStale)
        let second = try await provider.refresh(account: account)
        XCTAssertEqual(counter.value, 1, "A fresh check is reused")
        XCTAssertEqual(second.windows.first?.used, 10)

        // A Refresh press within a minute of the last check reuses it too.
        requests.request()
        _ = try await provider.refresh(account: account)
        XCTAssertEqual(counter.value, 1)

        // Once the last check is past the manual floor, that press runs one.
        let checkURL = try store.cliReadingURL(for: connection.id)
        let aged = ClaudeUsageReading(
            recordedAt: Date().addingTimeInterval(-120),
            fiveHour: .init(usedPercentage: 10, resetsAt: nil), sevenDay: nil)
        try JSONEncoder.openQuota.encode(aged).write(to: checkURL)
        let pressed = try await provider.refresh(account: account)
        XCTAssertEqual(counter.value, 2)
        XCTAssertEqual(pressed.windows.first?.used, 20)
        _ = try await provider.refresh(account: account)
        XCTAssertEqual(counter.value, 2, "A press is used once")

        // Past 30 minutes a check runs without a press.
        let old = ClaudeUsageReading(
            recordedAt: Date().addingTimeInterval(-ClaudeCLIUsageCheck.minimumInterval - 1),
            fiveHour: .init(usedPercentage: 10, resetsAt: nil), sevenDay: nil)
        try JSONEncoder.openQuota.encode(old).write(to: checkURL)
        _ = try await provider.refresh(account: account)
        XCTAssertEqual(counter.value, 3)
    }

    func test_newerStatusLineReadingSkipsCheckAndDisabledNeverChecks() async throws {
        let directory = try makeDirectory()
        let config = directory.appendingPathComponent("claude-config")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        let store = SubscriptionConnectionStore(url: directory.appendingPathComponent("connections.json"))
        let added = try store.addClaude(label: "Work", configurationDirectory: config.path)
        try JSONEncoder.openQuota.encode(ClaudeUsageReading(
            recordedAt: Date(), fiveHour: .init(usedPercentage: 42, resetsAt: nil), sevenDay: nil))
            .write(to: store.readingURL(for: added.id))
        let counter = CheckCounter()
        let check: ClaudeStatusLineProvider.CLICheck = { _, _ in
            _ = counter.increment()
            throw ProviderError.timedOut
        }

        let disabled = ClaudeStatusLineProvider(connections: [added], store: store, cliCheck: check)
        let disabledAccounts = try await disabled.accounts()
        let plain = try await disabled.refresh(account: XCTUnwrap(disabledAccounts.first))
        XCTAssertEqual(plain.windows.first?.used, 42)

        try store.setCLIUsageCheck(true, for: added.id)
        let enabled = ClaudeStatusLineProvider(
            connections: try store.connections(), store: store, cliCheck: check)
        let enabledAccounts = try await enabled.accounts()
        let viaStatusLine = try await enabled.refresh(account: XCTUnwrap(enabledAccounts.first))
        XCTAssertEqual(viaStatusLine.windows.first?.used, 42)
        XCTAssertEqual(counter.value, 0)

        try store.setCLIUsageCheck(false, for: added.id)
        XCTAssertNil(try store.connections().first?.cliUsageCheck)
    }

    func test_connectionsWithoutFlagStillDecode() throws {
        let json = #"[{"label":"Claude","directory":"/tmp","id":"A268A6D6-B5D3-4785-B601-5F3FB87B72EC","kind":"claudeStatusLine"}]"#
        let values = try JSONDecoder.openQuota.decode([SubscriptionConnection].self, from: Data(json.utf8))
        XCTAssertNil(values.first?.cliUsageCheck)
    }

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("openquota-cli-\(UUID().uuidString)")
            .standardizedFileURL.resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }
}

private final class CheckCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

final class ClaudeProfileStatusTests: XCTestCase {
    func test_statusFollowsFolderAndOauthAccount() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("openquota-home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }

        XCTAssertEqual(ClaudeProfileStatus.check(configDirectory: "~/.claude-work", homeDirectory: home), .folderMissing)
        let work = home.appendingPathComponent(".claude-work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        XCTAssertEqual(ClaudeProfileStatus.check(configDirectory: "~/.claude-work", homeDirectory: home), .signedOut)
        try Data(#"{"oauthAccount":{"emailAddress":"work@example.com","accountUuid":"x"}}"#.utf8)
            .write(to: work.appendingPathComponent(".claude.json"))
        XCTAssertEqual(ClaudeProfileStatus.check(configDirectory: work.path, homeDirectory: home),
                       .signedIn(email: "work@example.com"))

        // The default folder reads ~/.claude.json, not ~/.claude/.claude.json.
        let main = home.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: main, withIntermediateDirectories: true)
        try Data(#"{"oauthAccount":{"emailAddress":"wrong@example.com"}}"#.utf8)
            .write(to: main.appendingPathComponent(".claude.json"))
        XCTAssertEqual(ClaudeProfileStatus.check(configDirectory: "~/.claude", homeDirectory: home), .signedOut)
        try Data(#"{"oauthAccount":{"emailAddress":"me@example.com"}}"#.utf8)
            .write(to: home.appendingPathComponent(".claude.json"))
        XCTAssertEqual(ClaudeProfileStatus.check(configDirectory: "~/.claude", homeDirectory: home),
                       .signedIn(email: "me@example.com"))
    }

    func test_signInCommand() {
        let home = URL(fileURLWithPath: "/Users/fixture")
        let main = ClaudeProfileStatus.signInCommand(configDirectory: "~/.claude", homeDirectory: home)
        XCTAssertEqual(ClaudeProfileStatus.signInCommand(configDirectory: "/Users/fixture/.claude/", homeDirectory: home), main)
        XCTAssertTrue(main.contains(#"unset -m "CLAUDE*" "ANTHROPIC_*""#))
        XCTAssertFalse(main.contains("CLAUDE_CONFIG_DIR="))
        let work = ClaudeProfileStatus.signInCommand(configDirectory: "~/.claude-work", homeDirectory: home)
        XCTAssertTrue(work.hasSuffix(#"-- "$HOME/.claude-work""#))
        let spaced = ClaudeProfileStatus.signInCommand(configDirectory: "/Volumes/it's here", homeDirectory: home)
        XCTAssertTrue(spaced.hasSuffix(#"-- '/Volumes/it'\''s here'"#))
    }

    #if os(macOS)
    func test_copiedCommandMatchesProbeForSymlinkedDefaultAndCustomFolder() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .standardizedFileURL.resolvingSymlinksInPath()
        let target = home.appendingPathComponent("profile")
        let custom = home.appendingPathComponent("work's $folder")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: custom, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(".claude"), withDestinationURL: target)
        let executable = home.appendingPathComponent("claude")
        try Data("""
        #!/bin/sh
        [ -z "$ANTHROPIC_API_KEY$ANTHROPIC_BASE_URL$CLAUDE_CODE_OAUTH_TOKEN" ] || exit 1
        printf '%s' "${CLAUDE_CONFIG_DIR-default}"
        """.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let env = ["PATH": home.path, "HOME": home.path, "CLAUDE_CONFIG_DIR": "/other",
                   "ANTHROPIC_API_KEY": "mock", "ANTHROPIC_BASE_URL": "mock", "CLAUDE_CODE_OAUTH_TOKEN": "mock"]
        for (folder, expected) in [(target.path, "default"), (custom.path, custom.path)] {
            let probe = ClaudeCLIUsageCheck.launchEnvironment(executable: executable, configDirectory: folder,
                                                              environment: env, homeDirectory: home)
            XCTAssertEqual(probe["CLAUDE_CONFIG_DIR"] ?? "default", expected)
            let command = ClaudeProfileStatus.signInCommand(configDirectory: folder, homeDirectory: home)
            let output = try await CLIProvider.run(binary: URL(fileURLWithPath: "/bin/sh"),
                                                   args: ["-c", command], environment: env, currentDirectory: home)
            XCTAssertEqual(String(decoding: output, as: UTF8.self), expected)
        }
    }
    #endif
}

final class AccountEmailTests: XCTestCase {
    func test_sameAccountMatchesEmailWithinProviderOnly() {
        func snap(_ provider: String, _ id: String, _ email: String?) -> UsageSnapshot {
            UsageSnapshot(account: AccountIdentity(providerID: provider, id: id, label: id, email: email), providerID: provider)
        }
        let a = snap("claude", "a", "Me@Example.com")
        let b = snap("claude", "b", "me@example.com")
        let c = snap("claude", "c", "other@example.com")
        let d = snap("codex", "d", "me@example.com")
        let e = snap("claude", "e", nil)
        let all = [a, b, c, d, e]
        XCTAssertEqual(a.sameAccount(in: all).map(\.account.id), ["b"])
        XCTAssertEqual(c.sameAccount(in: all).count, 0)
        XCTAssertEqual(e.sameAccount(in: all).count, 0)
        XCTAssertEqual(d.sameAccount(in: all).count, 0)
    }

    func test_storeKeepsCachedEmailWhenRegisterHasNone() async {
        let store = SnapshotStore()
        let withEmail = AccountIdentity(providerID: "codex", id: "codex@1", label: "Work", email: "work@example.com")
        await store.register(account: withEmail)
        await store.finishRefresh(accountID: "codex@1", result: .success(UsageSnapshot(account: withEmail, providerID: "codex")))
        await store.register(account: AccountIdentity(providerID: "codex", id: "codex@1", label: "Work"))
        let snapshot = await store.snapshot(for: "codex@1")
        XCTAssertEqual(snapshot?.account.email, "work@example.com")
    }

    func test_claudeCardCarriesFolderEmail() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("openquota-email-\(UUID().uuidString)")
            .standardizedFileURL.resolvingSymlinksInPath()
        let config = directory.appendingPathComponent("claude-work")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        try Data(#"{"oauthAccount":{"emailAddress":"work@example.com"}}"#.utf8)
            .write(to: config.appendingPathComponent(".claude.json"))
        let store = SubscriptionConnectionStore(url: directory.appendingPathComponent("connections.json"))
        let connection = try store.addClaude(label: "Work", configurationDirectory: config.path)
        try JSONEncoder.openQuota.encode(ClaudeUsageReading(
            recordedAt: Date(), fiveHour: .init(usedPercentage: 5, resetsAt: nil), sevenDay: nil))
            .write(to: store.readingURL(for: connection.id))
        let provider = ClaudeStatusLineProvider(connections: [connection], store: store)
        let accounts = try await provider.accounts()
        XCTAssertEqual(accounts.first?.account.email, "work@example.com")
        let snapshot = try await provider.refresh(account: XCTUnwrap(accounts.first))
        XCTAssertEqual(snapshot.account.email, "work@example.com")
    }

    func test_identityWithoutEmailStillDecodes() throws {
        let json = #"{"providerID":"claude","id":"claude@1","label":"Claude"}"#
        let identity = try JSONDecoder().decode(AccountIdentity.self, from: Data(json.utf8))
        XCTAssertNil(identity.email)
    }
}
