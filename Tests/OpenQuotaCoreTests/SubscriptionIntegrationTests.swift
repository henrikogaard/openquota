import Foundation
import XCTest
@testable import OpenQuotaCore

#if os(Linux)
import Glibc
#else
import Darwin
#endif

final class SubscriptionUsageTests: XCTestCase {
    func test_claudeCaptureRoundTripKeepsOnlySanitizedFields() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let input = Data(#"""
            {
              "session_id":"fixture-session",
              "cwd":"/private/project",
              "transcript":"do not keep",
              "rate_limits":{
                "five_hour":{"used_percentage":35.5,"resets_at":1800000000},
                "seven_day":{"used_percentage":72,"resets_at":1800600000}
              }
            }
            """#.utf8)
        let reading = try XCTUnwrap(ClaudeUsageReading.capture(input, now: now))
        let data = try JSONEncoder().encode(reading)
        let roundTrip = try JSONDecoder().decode(ClaudeUsageReading.self, from: data)

        XCTAssertEqual(roundTrip, reading)
        XCTAssertEqual(reading.recordedAt, now)
        XCTAssertEqual(reading.fiveHour?.usedPercentage, 35.5)
        let encoded = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(encoded.contains("fixture-session"))
        XCTAssertFalse(encoded.contains("private/project"))
        XCTAssertFalse(encoded.contains("transcript"))
    }

    func test_claudeCaptureAllowsPartialWindowsAndNoLimits() throws {
        let partial = try XCTUnwrap(ClaudeUsageReading.capture(Data(
            #"{"rate_limits":{"seven_day":{"used_percentage":40}},"context":"ignored"}"#.utf8)))
        XCTAssertNil(partial.fiveHour)
        XCTAssertEqual(partial.sevenDay?.usedPercentage, 40)
        XCTAssertNil(try ClaudeUsageReading.capture(Data(#"{"rate_limits":{}}"#.utf8)))
        XCTAssertNil(try ClaudeUsageReading.capture(Data(#"{"other":"value"}"#.utf8)))
    }

    func test_claudeCaptureRejectsInvalidPercentAndReset() {
        for input in [
            #"{"rate_limits":{"five_hour":{"used_percentage":101}}}"#,
            #"{"rate_limits":{"five_hour":{"used_percentage":40,"resets_at":-1}}}"#,
        ] {
            XCTAssertThrowsError(try ClaudeUsageReading.capture(Data(input.utf8)))
        }
    }

    func test_claudeProviderKeepsOriginalTimestampAcrossRepeatedPolling() async throws {
        let directory = try makeDirectory()
        let config = try makeDirectory(inside: directory, name: "claude-config")
        let store = SubscriptionConnectionStore(url: directory.appendingPathComponent("connections.json"))
        let connection = try store.addClaude(label: "Work", configurationDirectory: config.path)
        let account = AccountIdentity(providerID: "claude", id: connection.accountID, label: "Work")
        let recordedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let reading = ClaudeUsageReading(
            recordedAt: recordedAt,
            fiveHour: .init(usedPercentage: 50, resetsAt: nil),
            sevenDay: nil)
        try JSONEncoder.openQuota.encode(reading).write(to: store.readingURL(for: connection.id))
        let provider = ClaudeStatusLineProvider(connections: [connection], store: store)
        let descriptors = try await provider.accounts()
        let descriptor = try XCTUnwrap(descriptors.first)

        let first = try await provider.refresh(account: descriptor)
        let second = try await provider.refresh(account: descriptor)
        XCTAssertEqual(first.fetchedAt, recordedAt)
        XCTAssertEqual(second.fetchedAt, recordedAt)
        XCTAssertTrue(first.isStale)
        XCTAssertTrue(second.isStale)
        XCTAssertEqual(first.account.id, account.id)
    }

    func test_connectionsHaveIndependentReadingsAndStableIdentity() async throws {
        let directory = try makeDirectory()
        let configA = try makeDirectory(inside: directory, name: "claude-a")
        let configB = try makeDirectory(inside: directory, name: "claude-b")
        let store = SubscriptionConnectionStore(url: directory.appendingPathComponent("connections.json"))
        let first = try store.addClaude(label: "Same label", configurationDirectory: configA.path)
        let second = try store.addClaude(label: "Same label", configurationDirectory: configB.path)
        var renamed = first
        renamed.label = "Renamed"
        XCTAssertNotEqual(first.accountID, second.accountID)
        XCTAssertEqual(first.accountID, renamed.accountID)

        let reading = ClaudeUsageReading(
            recordedAt: Date(timeIntervalSince1970: 1_700_000_000),
            fiveHour: .init(usedPercentage: 25, resetsAt: nil),
            sevenDay: nil)
        try JSONEncoder.openQuota.encode(reading).write(to: store.readingURL(for: first.id))
        let provider = ClaudeStatusLineProvider(connections: [first, second], store: store)
        let accounts = try await provider.accounts()
        XCTAssertEqual(accounts.map(\.account.id), [first.accountID, second.accountID])
        let available = try await provider.refresh(account: accounts[0])
        XCTAssertEqual(available.windows.first?.used, 25)
        do {
            _ = try await provider.refresh(account: accounts[1])
            XCTFail("Missing status-line reading must not be a zero-quota success")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .awaitingReading)
        }
    }

    func test_readingSourceTagsOnlyDesktopWithAccount() throws {
        XCTAssertNil(ClaudeReadingSource.from(environment: [:]))
        XCTAssertNil(ClaudeReadingSource.from(environment: [
            "CLAUDE_CODE_ENTRYPOINT": "cli", "CLAUDE_CODE_ACCOUNT_UUID": "a"]))
        XCTAssertNil(ClaudeReadingSource.from(environment: ["CLAUDE_CODE_ENTRYPOINT": "claude-desktop"]))
        let a = try XCTUnwrap(ClaudeReadingSource.from(environment: [
            "CLAUDE_CODE_ENTRYPOINT": "claude-desktop", "CLAUDE_CODE_ACCOUNT_UUID": "a",
            "CLAUDE_CODE_ORGANIZATION_UUID": "org"]))
        let b = try XCTUnwrap(ClaudeReadingSource.from(environment: [
            "CLAUDE_CODE_ENTRYPOINT": "claude-desktop", "CLAUDE_CODE_ACCOUNT_UUID": "b",
            "CLAUDE_CODE_ORGANIZATION_UUID": "org"]))
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(ClaudeReadingSource(fileName: a.fileName), a)
        for name in ["reading.json", "reading-desktop-XYZ.json", "reading-desktop-ABCDEF12.json",
                     "reading-other-abcdef12.json", "reading-desktop-abcdef12-x.json", "../reading-desktop-abcdef12.json"] {
            XCTAssertNil(ClaudeReadingSource(fileName: name), name)
        }
    }

    func test_readingSourceCapKeepsMostRecentlyWrittenFiles() throws {
        let directory = try makeDirectory()
        let config = try makeDirectory(inside: directory, name: "claude-config")
        let store = SubscriptionConnectionStore(url: directory.appendingPathComponent("connections.json"))
        let connection = try store.addClaude(label: "Claude", configurationDirectory: config.path)
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        for index in 0..<ClaudeReadingSource.maxPerConnection {
            let source = try XCTUnwrap(ClaudeReadingSource(client: .desktop, accountHash: String(format: "0000000%x", index)))
            let url = try store.readingURL(for: connection.id, source: source)
            try Data("{}".utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
        // Sorts after every old file by name, so a name-based cap would drop it.
        let fresh = try XCTUnwrap(ClaudeReadingSource(client: .desktop, accountHash: "ffffffff"))
        try Data("{}".utf8).write(to: store.readingURL(for: connection.id, source: fresh))

        let sources = try store.readingSources(for: connection.id)
        XCTAssertEqual(sources.count, ClaudeReadingSource.maxPerConnection)
        XCTAssertTrue(sources.contains(fresh))
        XCTAssertEqual(sources, sources.sorted { $0.fileName < $1.fileName })
    }

    func test_desktopReadingOnAnotherAccountGetsItsOwnCard() async throws {
        let directory = try makeDirectory()
        let config = try makeDirectory(inside: directory, name: "claude-config")
        let store = SubscriptionConnectionStore(url: directory.appendingPathComponent("connections.json"))
        let connection = try store.addClaude(label: "Claude", configurationDirectory: config.path)
        let desktop = try XCTUnwrap(ClaudeReadingSource(client: .desktop, accountHash: "0123abcd"))
        let now = Date()
        try JSONEncoder.openQuota.encode(ClaudeUsageReading(
            recordedAt: now, fiveHour: .init(usedPercentage: 10, resetsAt: nil), sevenDay: nil))
            .write(to: store.readingURL(for: connection.id))
        try JSONEncoder.openQuota.encode(ClaudeUsageReading(
            recordedAt: now, fiveHour: .init(usedPercentage: 80, resetsAt: nil), sevenDay: nil))
            .write(to: store.readingURL(for: connection.id, source: desktop))

        let provider = ClaudeStatusLineProvider(connections: [connection], store: store)
        let accounts = try await provider.accounts()
        XCTAssertEqual(accounts.count, 2)
        XCTAssertEqual(accounts[0].account.id, connection.accountID)
        XCTAssertNotEqual(accounts[1].account.id, connection.accountID)
        XCTAssertEqual(accounts[1].account.label, "Claude · Desktop")
        let cli = try await provider.refresh(account: accounts[0])
        let app = try await provider.refresh(account: accounts[1])
        XCTAssertEqual(cli.windows.first?.used, 10)
        XCTAssertEqual(app.windows.first?.used, 80)
        XCTAssertEqual(app.account.id, accounts[1].account.id)
    }

    func test_codexHomeCanBePreparedBeforeConnectionIsSaved() throws {
        let directory = try makeDirectory()
        let store = SubscriptionConnectionStore(url: directory.appendingPathComponent("connections.json"))
        let id = UUID()
        let expected = store.appOwnedConnectionsDirectory
            .appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
            .appendingPathComponent("codex-home", isDirectory: true)
        let candidate = SubscriptionConnection(
            id: id, kind: .codexAppServer, label: "Work", directory: expected.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: expected.path))
        XCTAssertEqual(try store.codexHome(for: candidate).path, expected.path)
        XCTAssertTrue(try store.connections().isEmpty)
        let saved = try store.addCodex(id: id, label: "Work")
        XCTAssertEqual(try store.connections(), [saved])
        XCTAssertEqual(try store.codexHome(for: saved).path, expected.path)

        let other = SubscriptionConnection(
            kind: .codexAppServer, label: "Other", directory: expected.path)
        XCTAssertThrowsError(try store.codexHome(for: other)) {
            XCTAssertEqual($0 as? SubscriptionConnectionStoreError, .invalidStoredConnection)
        }
    }

    func test_subscriptionStoreUsesPrivateDirectoriesAndRetainsCodexHomeOnRemoval() throws {
        let directory = try makeDirectory()
        let store = SubscriptionConnectionStore(url: directory.appendingPathComponent("connections.json"))
        let connection = try store.addCodex(label: "Work")
        let home = try store.codexHome(for: connection)
        let parentMode = try FileManager.default.attributesOfItem(atPath: home.path)[.posixPermissions]
            as? NSNumber
        XCTAssertEqual(parentMode?.intValue, 0o700)
        let storeMode = try FileManager.default.attributesOfItem(
            atPath: directory.appendingPathComponent("connections.json").path)[.posixPermissions]
            as? NSNumber
        XCTAssertEqual(storeMode?.intValue, 0o600)
        let metadata = try String(
            contentsOf: directory.appendingPathComponent("connections.json"),
            encoding: .utf8)
        XCTAssertFalse(metadata.contains("auth.json"))
        XCTAssertFalse(metadata.contains("token"))

        let marker = home.appendingPathComponent("codex-owned-file")
        try Data("owned-by-codex".utf8).write(to: marker)
        try store.remove(id: connection.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertTrue(try store.connections().isEmpty)
    }

    func test_renameChangesOnlyTheLabel() throws {
        let directory = try makeDirectory()
        let store = SubscriptionConnectionStore(url: directory.appendingPathComponent("connections.json"))
        let first = try store.addCodex(label: "Work")
        let second = try store.addCodex(label: "Home")

        let renamed = try store.rename(id: first.id, label: "  Client  ")
        XCTAssertEqual(renamed.label, "Client")
        XCTAssertEqual(renamed.id, first.id)
        XCTAssertEqual(renamed.directory, first.directory)
        XCTAssertEqual(renamed.accountID, first.accountID)
        XCTAssertEqual(try store.connections().map(\.label), ["Client", "Home"])

        XCTAssertThrowsError(try store.rename(id: second.id, label: "   ")) {
            XCTAssertEqual($0 as? SubscriptionConnectionStoreError, .invalidLabel)
        }
        XCTAssertThrowsError(try store.rename(id: second.id, label: String(repeating: "x", count: 129))) {
            XCTAssertEqual($0 as? SubscriptionConnectionStoreError, .invalidLabel)
        }
        XCTAssertThrowsError(try store.rename(id: UUID(), label: "Other")) {
            XCTAssertEqual($0 as? SubscriptionConnectionStoreError, .connectionNotFound)
        }
        XCTAssertEqual(try store.connections().map(\.label), ["Client", "Home"])
    }

    func test_connectionStoreBoundsReadsAndRejectsDuplicateIDs() throws {
        let directory = try makeDirectory()
        let url = directory.appendingPathComponent("connections.json")
        let store = SubscriptionConnectionStore(url: url)
        try Data(repeating: 0x20, count: SubscriptionConnectionStore.maxFileBytes + 1)
            .write(to: url)
        XCTAssertThrowsError(try store.connections()) {
            XCTAssertEqual($0 as? SubscriptionConnectionStoreError, .fileTooLarge)
        }
        try Data("[]".utf8).write(to: url)
        let id = UUID()
        _ = try store.addCodex(id: id, label: "First")
        XCTAssertThrowsError(try store.addCodex(id: id, label: "Duplicate")) {
            XCTAssertEqual($0 as? SubscriptionConnectionStoreError, .duplicateConnectionID)
        }
    }

    func test_oldClaudeAndCodexProfilesRemainReadableWithoutTouchingCredentials() throws {
        let directory = try makeDirectory()
        let claudeSecret = directory.appendingPathComponent("claude-token")
        let codexSecret = directory.appendingPathComponent("codex-token")
        try Data("synthetic-claude-token".utf8).write(to: claudeSecret)
        try Data("synthetic-codex-token".utf8).write(to: codexSecret)
        let oldProfiles = [
            LocalAccountProfile(providerID: "claude", label: "Old Claude", credentialPath: claudeSecret.path),
            LocalAccountProfile(providerID: "codex", label: "Old Codex", credentialPath: codexSecret.path),
        ]
        let profilesURL = directory.appendingPathComponent("profiles.json")
        try JSONEncoder.openQuota.encode(oldProfiles).write(to: profilesURL)
        let beforeClaude = try Data(contentsOf: claudeSecret)
        let beforeCodex = try Data(contentsOf: codexSecret)

        let profiles = try LocalAccountProfileStore(url: profilesURL).profiles()

        XCTAssertEqual(profiles, oldProfiles)
        XCTAssertFalse(LocalAccountProfileStore.supportedProviderIDs.contains("claude"))
        XCTAssertFalse(LocalAccountProfileStore.supportedProviderIDs.contains("codex"))
        XCTAssertEqual(try Data(contentsOf: claudeSecret), beforeClaude)
        XCTAssertEqual(try Data(contentsOf: codexSecret), beforeCodex)
    }

    func test_codexMultiBucketMappingAndCreditsDoNotDoubleCount() throws {
        let json = #"""
            {
              "rateLimitsByLimitId":{
                "codex":{
                  "limitName":"Code",
                  "planType":"plus",
                  "primary":{"usedPercent":20,"windowDurationMins":300,"resetsAt":1800000000},
                  "secondary":{"usedPercent":40,"windowDurationMins":10080},
                  "credits":{"balance":"7.5"}
                },
                "cloud":{
                  "limitName":"Cloud",
                  "primary":{"usedPercent":30,"windowDurationMins":1440},
                  "credits":{"balance":"7.5"}
                }
              }
            }
            """#
        let account = AccountIdentity(providerID: "codex", id: "codex@test", label: "Work")
        let snapshot = try CodexUsageMapping.snapshot(result: Data(json.utf8), account: account)
        XCTAssertEqual(snapshot.account.plan, "plus")
        XCTAssertEqual(snapshot.creditsRemaining, 7.5)
        XCTAssertEqual(snapshot.windows.map(\.label), ["Cloud · 1d", "Code · 5h", "Code · 1w"])
        XCTAssertEqual(snapshot.windows.map(\.used), [30, 20, 40])
    }

    private func makeDirectory(inside parent: URL? = nil, name: String = UUID().uuidString) throws -> URL {
        let directory = (parent ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }
}

final class SubscriptionClaudeStatusLineInstallerTests: XCTestCase {
    func test_installerPreservesSettingsQuotesHelperAndRestoresOriginalStatusLine() throws {
        let root = try makeDirectory()
        let config = try makeDirectory(inside: root, name: "claude config")
        let helperDirectory = try makeDirectory(inside: root, name: "helper's path")
        let helper = helperDirectory.appendingPathComponent("openquota-bridge")
        try Data("#!/bin/sh\n".utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let original = #"""
            {"statusLine":{"type":"command","command":"printf before","padding":3,"refreshInterval":20},
             "unrelated":{"keep":true}}
            """#
        let settings = config.appendingPathComponent("settings.json")
        try Data(original.utf8).write(to: settings)
        let store = SubscriptionConnectionStore(url: root.appendingPathComponent("connections.json"))
        let installer = ClaudeStatusLineInstaller(store: store)

        let connection = try installer.install(
            label: "Work",
            configurationDirectory: config.path,
            helperExecutable: helper)
        let installed = try readSettings(settings)
        let statusLine = try XCTUnwrap(installed["statusLine"] as? [String: Any])
        let command = try XCTUnwrap(statusLine["command"] as? String)
        XCTAssertTrue(command.contains("helper'\\''s path"))
        XCTAssertEqual(statusLine["padding"] as? Int, 3)
        XCTAssertEqual(statusLine["refreshInterval"] as? Int, 20)
        XCTAssertEqual(installed["unrelated"] as? [String: Bool], ["keep": true])
        XCTAssertEqual(try store.connections(), [connection])

        XCTAssertTrue(try installer.disconnect(connection))
        let restored = try readSettings(settings)
        XCTAssertEqual(restored["unrelated"] as? [String: Bool], ["keep": true])
        let restoredStatus = try XCTUnwrap(restored["statusLine"] as? [String: Any])
        XCTAssertEqual(restoredStatus["command"] as? String, "printf before")
        XCTAssertEqual(restoredStatus["padding"] as? Int, 3)
        XCTAssertEqual(restoredStatus["refreshInterval"] as? Int, 20)
    }

    func test_disconnectPreservesLaterCommandAndUnrelatedUserEdits() throws {
        let root = try makeDirectory()
        let config = try makeDirectory(inside: root, name: "claude")
        let helper = try makeHelper(root)
        let settings = config.appendingPathComponent("settings.json")
        try Data(#"{"statusLine":{"type":"command","command":"echo before"},"keep":1}"#.utf8)
            .write(to: settings)
        let store = SubscriptionConnectionStore(url: root.appendingPathComponent("connections.json"))
        let installer = ClaudeStatusLineInstaller(store: store)
        let connection = try installer.install(
            label: "Work", configurationDirectory: config.path, helperExecutable: helper)
        var edited = try readSettings(settings)
        var statusLine = try XCTUnwrap(edited["statusLine"] as? [String: Any])
        statusLine["command"] = "user edited this"
        statusLine["padding"] = 9
        edited["statusLine"] = statusLine
        edited["newKey"] = "preserve me"
        try writeSettings(edited, to: settings)

        XCTAssertFalse(try installer.disconnect(connection))
        let after = try readSettings(settings)
        XCTAssertEqual((after["statusLine"] as? [String: Any])?["command"] as? String, "user edited this")
        XCTAssertEqual((after["statusLine"] as? [String: Any])?["padding"] as? Int, 9)
        XCTAssertEqual(after["newKey"] as? String, "preserve me")
    }

    func test_disconnectRestoresCommandWithoutOverwritingStatusLineEdits() throws {
        let root = try makeDirectory()
        let config = try makeDirectory(inside: root, name: "claude")
        let helper = try makeHelper(root)
        let settings = config.appendingPathComponent("settings.json")
        try Data(#"{"statusLine":{"type":"command","command":"echo before","padding":3}}"#.utf8)
            .write(to: settings)
        let store = SubscriptionConnectionStore(url: root.appendingPathComponent("connections.json"))
        let installer = ClaudeStatusLineInstaller(store: store)
        let connection = try installer.install(
            label: "Work", configurationDirectory: config.path, helperExecutable: helper)
        var edited = try readSettings(settings)
        var statusLine = try XCTUnwrap(edited["statusLine"] as? [String: Any])
        statusLine["padding"] = 9
        statusLine["userField"] = "keep"
        edited["statusLine"] = statusLine
        try writeSettings(edited, to: settings)

        XCTAssertTrue(try installer.disconnect(connection))
        let restored = try XCTUnwrap(try readSettings(settings)["statusLine"] as? [String: Any])
        XCTAssertEqual(restored["command"] as? String, "echo before")
        XCTAssertEqual(restored["padding"] as? Int, 9)
        XCTAssertEqual(restored["userField"] as? String, "keep")
    }

    func test_duplicateConfigurationAndUnsupportedStatusLineDoNotWrite() throws {
        let root = try makeDirectory()
        let config = try makeDirectory(inside: root, name: "claude")
        let helper = try makeHelper(root)
        let settings = config.appendingPathComponent("settings.json")
        let store = SubscriptionConnectionStore(url: root.appendingPathComponent("connections.json"))
        let installer = ClaudeStatusLineInstaller(store: store)
        let first = try installer.install(
            label: "First", configurationDirectory: config.path, helperExecutable: helper)
        let installedData = try Data(contentsOf: settings)
        XCTAssertThrowsError(try installer.install(
            label: "Duplicate", configurationDirectory: config.path, helperExecutable: helper))
        XCTAssertEqual(try Data(contentsOf: settings), installedData)

        try store.remove(id: first.id)
        try Data(#"{"statusLine":{"type":"unsupported","command":"echo"},"keep":true}"#.utf8)
            .write(to: settings)
        let unsupportedData = try Data(contentsOf: settings)
        XCTAssertThrowsError(try installer.install(
            label: "Other", configurationDirectory: config.path, helperExecutable: helper))
        XCTAssertEqual(try Data(contentsOf: settings), unsupportedData)

        let recursiveSettings = try JSONSerialization.data(withJSONObject: [
            "statusLine": ["type": "command", "command": "\(helper.path) --connection-directory /tmp"],
            "keep": true,
        ], options: [.sortedKeys])
        try recursiveSettings.write(to: settings)
        XCTAssertThrowsError(try installer.install(
            label: "Recursive", configurationDirectory: config.path, helperExecutable: helper))
        XCTAssertEqual(try Data(contentsOf: settings), recursiveSettings)

        let malformed = Data("{ not-json".utf8)
        try malformed.write(to: settings)
        XCTAssertThrowsError(try installer.install(
            label: "Malformed", configurationDirectory: config.path, helperExecutable: helper))
        XCTAssertEqual(try Data(contentsOf: settings), malformed)
        XCTAssertThrowsError(try installer.install(
            label: "Missing", configurationDirectory: root.appendingPathComponent("missing").path,
            helperExecutable: helper))
    }

    private func makeDirectory(inside parent: URL? = nil, name: String = UUID().uuidString) throws -> URL {
        let directory = (parent ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func makeHelper(_ root: URL) throws -> URL {
        let helper = root.appendingPathComponent("openquota-bridge")
        try Data("#!/bin/sh\n".utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        return helper
    }

    private func readSettings(_ url: URL) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func writeSettings(_ object: [String: Any], to url: URL) throws {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: url)
    }
}

private func canonicalPath(_ url: URL) -> String {
    var resolved = [CChar](repeating: 0, count: Int(PATH_MAX))
    return url.path.withCString { realpath($0, &resolved) != nil ? String(cString: resolved) : url.path }
}

final class SubscriptionCodexAppServerTests: XCTestCase {
    func test_appServerLaunchesEnvEntrypointFromMinimalGUIPath() async throws {
        let directory = try makeDirectory()
        let bin = try makeDirectory(inside: directory, name: "node bin")
        let lib = try makeDirectory(inside: directory, name: "lib")
        let home = try makeDirectory(inside: directory, name: "account")
        _ = try makeExecutable(in: bin, name: "openquota-test-runtime", script: """
        #!/bin/sh
        exec /bin/sh "$@"
        """)
        let entrypoint = try makeExecutable(in: lib, name: "codex.js", script:
            serverScript().replacingOccurrences(of: "#!/bin/sh", with: "#!/usr/bin/env openquota-test-runtime"))
        let executable = bin.appendingPathComponent("codex")
        try FileManager.default.createSymbolicLink(at: executable, withDestinationURL: entrypoint)
        let environment = [
            "PATH": "/usr/bin:/bin",
            "OPENAI_API_KEY": "synthetic-api-key",
            "CODEX_API_KEY": "synthetic-codex-key",
            "OPENAI_BASE_URL": "https://example.invalid",
        ]
        let result = try await CodexAppServerClient.readAccount(
            executable: executable, codexHome: home, environment: environment)
        XCTAssertEqual(result.planType, "plus")
        let observed = try String(contentsOf: home.appendingPathComponent("observed.txt"), encoding: .utf8)
        XCTAssertEqual(Array(observed.split(separator: "\n", omittingEmptySubsequences: false)[5..<8]), ["", "", ""])
        let opened = LockedURL()
        let plan = try await CodexAppServerClient.login(
            executable: executable, codexHome: home, environment: environment,
            openAuthURL: { opened.set($0) })
        XCTAssertEqual(plan, "plus")
        XCTAssertEqual(opened.value?.host, "auth.openai.com")
    }

    func test_appServerDrainsStderrAndShowsSafeStartupAdvice() async throws {
        let directory = try makeDirectory()
        let home = try makeDirectory(inside: directory, name: "account")
        for (diagnostic, advice) in [
            ("env: node: No such file or directory", Localized.text("Codex could not find Node.js.", "Codex fant ikke Node.js.")),
            ("error: unrecognized subcommand 'app-server'", Localized.text("This Codex CLI does not support app-server.", "Denne Codex CLI-en støtter ikke app-server.")),
            ("unexpected internal failure", Localized.text("Codex app-server stopped", "Codex app-server stoppet")),
        ] {
            let executable = try makeExecutable(in: directory, name: "codex", script: """
            #!/bin/sh
            IFS= read -r message
            printf '%131072s\\n' x >&2
            printf '%s\\n' "\(diagnostic)" 'sensitive-fixture-auth-token' >&2
            exit 17
            """)
            do {
                _ = try await CodexAppServerClient.readAccount(
                    executable: executable, codexHome: home, timeout: 5)
                XCTFail("The failed CLI must report an actionable error")
            } catch let error as ProviderError {
                XCTAssertTrue(error.userMessage.contains(advice), error.userMessage)
                XCTAssertFalse(error.userMessage.contains("sensitive-fixture-auth-token"))
                XCTAssertFalse(error.userMessage.contains(diagnostic))
            }
        }
    }

    func test_appServerHandshakeAccountReadAndGuidedLoginWithEarlyNotification() async throws {
        let directory = try makeDirectory()
        let home = try makeDirectory(inside: directory, name: "codex-home")
        let executable = try makeExecutable(in: directory, name: "codex", script: serverScript())
        let result = try await CodexAppServerClient.readAccount(executable: executable, codexHome: home)
        XCTAssertEqual(result.planType, "plus")
        XCTAssertEqual(result.email, "fixture@example.com")
        XCTAssertTrue(String(decoding: result.rateLimits, as: UTF8.self).contains("rateLimits"))
        let observed = try String(
            contentsOf: home.appendingPathComponent("observed.txt"),
            encoding: .utf8)
        let observedLines = observed.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        XCTAssertEqual(Array(observedLines[0..<4]), [
            // getcwd resolves symlinks; macOS /var -> /private/var
            canonicalPath(home),
            "app-server", "-c", #"cli_auth_credentials_store="file""#,
        ])
        XCTAssertTrue(observedLines[4].contains(#""name":"openquota""#))
        XCTAssertTrue(observedLines[4].contains(#""title":"OpenQuota""#))
        XCTAssertTrue(observedLines[4].contains(#""version":"0.1.0""#))
        XCTAssertEqual(Array(observedLines[5..<8]), ["", "", ""])

        let opened = LockedURL()
        let plan = try await CodexAppServerClient.login(
            executable: executable,
            codexHome: home,
            openAuthURL: { opened.set($0) })
        XCTAssertEqual(plan, "plus")
        XCTAssertEqual(opened.value?.host, "auth.openai.com")
    }

    func test_explicitlyMissingAccountGetsOneRefreshInSameHome() async throws {
        let folder = try makeDirectory()
        let home = try makeDirectory(inside: folder, name: "account")
        for mode in ["recover", "signed-out", "missing-field", "other-provider"] {
            let executable = try makeExecutable(in: folder, name: mode, script: serverScript(mode: mode))
            do {
                let result = try await CodexAppServerClient.readAccount(executable: executable, codexHome: home)
                XCTAssertEqual(mode, "recover")
                XCTAssertEqual(result.email, "fixture@example.com")
            } catch let error as ProviderError {
                XCTAssertNotEqual(mode, "recover")
                XCTAssertEqual(error.recoveryAction, mode == "signed-out" ? .signIn : .checkCLI)
                XCTAssertEqual(error.userMessage.contains("ChatGPT"), mode == "signed-out" || mode == "other-provider")
            }
            let requests = try String(contentsOf: home.appendingPathComponent(mode), encoding: .utf8)
                .split(separator: "\n")
            XCTAssertEqual(requests.count, mode == "missing-field" || mode == "other-provider" ? 1 : 2)
            XCTAssertTrue(requests.first?.contains(#""refreshToken":false"#) == true)
            if requests.count == 2 { XCTAssertTrue(requests[1].contains(#""refreshToken":true"#)) }
        }
    }

    func test_rpcFailuresOfferOnlyRelevantRecoveryWithoutDiagnostics() async throws {
        let folder = try makeDirectory()
        let home = try makeDirectory(inside: folder, name: "account")
        let cases: [(String, RecoveryAction)] = [
            ("401", .signIn), ("429", .rateLimited), ("-32601", .checkCLI), ("-32603", .retry)
        ]
        for (code, action) in cases {
            let executable = try makeExecutable(in: folder, name: code, script: serverScript(mode: code))
            do {
                _ = try await CodexAppServerClient.readAccount(executable: executable, codexHome: home)
                XCTFail("Expected an error for code \(code)")
            } catch let error as ProviderError {
                XCTAssertEqual(error.recoveryAction, action)
                XCTAssertFalse(error.userMessage.contains("private fixture"))
            }
        }
    }

    func test_appServerRejectsAPIKeyOnlyAccountAndInvalidAuthHost() async throws {
        let directory = try makeDirectory()
        let home = try makeDirectory(inside: directory, name: "codex-home")
        let apiOnly = try makeExecutable(
            in: directory, name: "codex-api", script: serverScript(accountType: "apiKey"))
        do {
            _ = try await CodexAppServerClient.readAccount(executable: apiOnly, codexHome: home)
            XCTFail("API key auth is not a subscription connection")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .signInRequired(Localized.text("Sign in with ChatGPT to use subscription limits", "Logg inn med ChatGPT for å se abonnementsgrensene")))
        }

        let wrongHost = try makeExecutable(
            in: directory, name: "codex-host", script: serverScript(authURL: "https://evil.example/login"))
        do {
            _ = try await CodexAppServerClient.login(
                executable: wrongHost, codexHome: home, openAuthURL: { _ in XCTFail("Must not open URL") })
            XCTFail("Untrusted sign-in host must be rejected")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .badResponse(Localized.text("Invalid Codex sign-in response", "Ugyldig påloggingssvar fra Codex")))
        }
    }

    func test_codexProviderUsesPersistedNonstandardExecutable() async throws {
        let directory = try makeDirectory()
        let store = SubscriptionConnectionStore(url: directory.appendingPathComponent("connections.json"))
        let connection = try store.addCodex(label: "Work")
        let executable = try makeExecutable(in: directory, name: "custom-codex", script: serverScript())
        try store.setCodexExecutable(executable, for: connection)
        let executableMetadata = try store.appOwnedDirectory(for: connection.id)
            .appendingPathComponent("codex-executable.json")
        let mode = try FileManager.default.attributesOfItem(atPath: executableMetadata.path)[.posixPermissions]
            as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
        let storedConnections = try String(
            contentsOf: directory.appendingPathComponent("connections.json"),
            encoding: .utf8)
        XCTAssertFalse(storedConnections.contains(executable.path))
        let provider = CodexUsageProvider(
            connections: [connection],
            store: store,
            environment: ["PATH": "/no-standard-codex-here"])
        let descriptors = try await provider.accounts()
        let descriptor = try XCTUnwrap(descriptors.first)
        let snapshot = try await provider.refresh(account: descriptor)
        XCTAssertEqual(snapshot.account.plan, "plus")
        XCTAssertEqual(snapshot.windows.first?.used, 20)
    }

    func test_appServerBoundsMalformedOversizedEOFAndRequestTimeout() async throws {
        let directory = try makeDirectory()
        let home = try makeDirectory(inside: directory, name: "codex-home")
        for (name, mode, expected, requestTimeout) in [
            ("codex-malformed", "malformed", Localized.text("Malformed Codex app-server response", "Ugyldig svar fra Codex app-server"), 2.0),
            ("codex-oversized", "oversized", Localized.text("Codex app-server output too large", "Utdata fra Codex app-server er for store"), 2.0),
            ("codex-eof", "eof", Localized.text("Codex app-server stopped", "Codex app-server stoppet"), 2.0),
            ("codex-timeout", "timeout", "timeout", 0.15),
        ] {
            let executable = try makeExecutable(in: directory, name: name, script: serverScript(mode: mode))
            do {
                _ = try await CodexAppServerClient.readAccount(
                    executable: executable,
                    codexHome: home,
                    timeout: 5,
                    requestTimeout: requestTimeout)
                XCTFail("\(mode) app-server should fail")
            } catch let error as ProviderError {
                if expected == "timeout" {
                    XCTAssertEqual(error, .timedOut)
                } else if mode == "eof" {
                    XCTAssertTrue(error.userMessage.contains(expected))
                } else {
                    XCTAssertEqual(error, .badResponse(expected))
                }
            }
        }
    }

    func test_cancellationKillsAndReapsAppServer() async throws {
        let directory = try makeDirectory()
        let home = try makeDirectory(inside: directory, name: "codex-home")
        let executable = try makeExecutable(
            in: directory, name: "codex-cancel", script: serverScript(mode: "cancel"))
        let task = Task {
            try await CodexAppServerClient.readAccount(
                executable: executable, codexHome: home, timeout: 10, requestTimeout: 5)
        }
        let pidFile = home.appendingPathComponent("server.pid")
        let deadline = Date().addingTimeInterval(2)
        while !FileManager.default.fileExists(atPath: pidFile.path), Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let pid = try XCTUnwrap(Int(String(contentsOf: pidFile, encoding: .utf8)))
        let cancelledAt = Date()
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled refresh should throw")
        } catch is CancellationError {
        }
        XCTAssertLessThan(Date().timeIntervalSince(cancelledAt), 2)
        XCTAssertEqual(kill(pid_t(pid), 0), -1)
    }

    func testProfileImportReplacesOverlapsAndKeepsTheAccountOutOfLocalSpend() async throws {
        let db = try makeDirectory().appendingPathComponent("usage.sqlite")
        let scanner = LocalSpendScanner(databaseURL: db)
        let id = UUID()
        let first = try CodexActivity.decode(Data(#"{"dailyUsageBuckets":[{"startDate":"2026-11-29","tokens":1},{"startDate":"2026-11-30","tokens":7}]}"#.utf8), owner: "a")
        _ = try await scanner.saveProfile(first, id: id)
        let next = try CodexActivity.decode(Data(#"{"dailyUsageBuckets":[{"startDate":"2026-11-30","tokens":5}]}"#.utf8), owner: "a")
        _ = try await scanner.saveProfile(next, id: id)
        let saved = try await LocalSpendScanner(databaseURL: db).codexProfile(id)
        XCTAssertEqual(saved?.days, ["2026-11-29": 1, "2026-11-30": 5])
        let local = await scanner.savedDays()
        XCTAssertTrue(local.isEmpty)
        let other = try CodexActivity.decode(Data(#"{"summary":{"lifetimeTokens":3}}"#.utf8), owner: "b")
        let switched = try await scanner.saveProfile(other, id: id)
        XCTAssertTrue(switched.days.isEmpty)
        try await scanner.forgetProfile(id)
        let forgotten = try await scanner.codexProfile(id)
        XCTAssertNil(forgotten)
    }

    func testCodexImportsDailyActivityWithoutAddingLifetime() async throws {
        let home = try makeDirectory()
        let executable = try makeExecutable(in: home, name: "profile", script: serverScript())
        let profile = try await CodexAppServerClient.readActivity(executable: executable, codexHome: home)
        XCTAssertEqual(profile.summary?.lifetimeTokens, 123_456_789_012)
        XCTAssertEqual(profile.days, ["2026-12-01": 23, "2026-12-02": 19])
        let missing = try CodexActivity.decode(Data(#"{"summary":null,"dailyUsageBuckets":null}"#.utf8))
        XCTAssertNil(missing.summary)
        XCTAssertTrue(missing.days.isEmpty)
        for invalid in [#"{"dailyUsageBuckets":[{"startDate":"2026-02-30","tokens":1}]}"#,
                        #"{"dailyUsageBuckets":[{"startDate":"2026-01-01","tokens":-5}]}"#] {
            XCTAssertThrowsError(try CodexActivity.decode(Data(invalid.utf8)))
        }
    }

    private func serverScript(
        accountType: String = "chatgpt",
        authURL: String = "https://auth.openai.com/oauth/authorize",
        mode: String = "normal"
    ) -> String {
        """
        #!/bin/sh
        MODE='\(mode)'
        TYPE='\(accountType)'
        AUTH_URL='\(authURL)'
        while IFS= read -r message; do
            request_id=$(printf '%s\\n' "$message" | sed -n 's/.*"id":\\([0-9][0-9]*\\).*/\\1/p')
            message=$(printf '%s\\n' "$message" | sed 's#\\\\/#/#g')
            case "$message" in
                *'"method":"initialize"'*)
                    printf '%s\\n' "$PWD" "$1" "$2" "$3" "$message" \\
                        "${OPENAI_API_KEY+x}" "${CODEX_API_KEY+x}" "${OPENAI_BASE_URL+x}" \\
                        > "$CODEX_HOME/observed.txt"
                    printf '{"jsonrpc":"2.0","id":%s,"result":{}}\\n' "$request_id"
                    ;;
                *'"method":"account/login/start"'*)
                    printf '{"jsonrpc":"2.0","method":"account/login/completed","params":{"loginId":"login-1","success":true}}\\n'
                    printf '{"jsonrpc":"2.0","id":%s,"result":{"loginId":"login-1","authUrl":"%s"}}\\n' "$request_id" "$AUTH_URL"
                    ;;
                *'"method":"account/read"'*)
                    case "$MODE" in
                        401|429|-32601|-32603)
                            printf '{"jsonrpc":"2.0","id":%s,"error":{"code":%s,"message":"private fixture"}}\\n' "$request_id" "$MODE"
                            continue
                            ;;
                        recover|signed-out|missing-field|other-provider)
                            echo "$message" >> "$CODEX_HOME/$MODE"
                            if [ "$MODE" = other-provider ]; then
                                printf '{"jsonrpc":"2.0","id":%s,"result":{"account":null,"requiresOpenaiAuth":false}}\\n' "$request_id"
                                continue
                            fi
                            if [ "$MODE" = missing-field ]; then
                                printf '{"jsonrpc":"2.0","id":%s,"result":{}}\\n' "$request_id"
                                continue
                            fi
                            if [ "$MODE" = signed-out ] || [ "$request_id" = 1 ]; then
                                printf '{"jsonrpc":"2.0","id":%s,"result":{"account":null,"requiresOpenaiAuth":true}}\\n' "$request_id"
                                continue
                            fi
                            ;;
                        malformed) printf 'not-json\\n'; exit 0 ;;
                        oversized) printf '%1048577s\\n' x; exit 0 ;;
                        eof) exit 0 ;;
                        timeout) sleep 5; exit 0 ;;
                        cancel) printf '%s' "$$" > "$CODEX_HOME/server.pid"; sleep 60; exit 0 ;;
                    esac
                    printf '{"jsonrpc":"2.0","id":%s,"result":{"account":{"type":"%s","planType":"plus","email":"fixture@example.com"},"requiresOpenaiAuth":true}}\\n' "$request_id" "$TYPE"
                    ;;
                *'"method":"account/usage/read"'*)
                    printf '{"jsonrpc":"2.0","id":%s,"result":{"summary":{"lifetimeTokens":123456789012},"dailyUsageBuckets":[{"startDate":"2026-12-01","tokens":12},{"startDate":"2026-12-01","tokens":23},{"startDate":"2026-12-02","tokens":19}]}}\\n' "$request_id"
                    ;;
                *'"method":"account/rateLimits/read"'*)
                    printf '{"jsonrpc":"2.0","id":%s,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":20,"windowDurationMins":300}}}}\\n' "$request_id"
                    ;;
            esac
        done
        """
    }

    private func makeDirectory(inside parent: URL? = nil, name: String = UUID().uuidString) throws -> URL {
        let directory = (parent ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func makeExecutable(in directory: URL, name: String, script: String) throws -> URL {
        let executable = directory.appendingPathComponent(name)
        try Data(script.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        return executable
    }
}

private final class LockedURL: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: URL?
    var value: URL? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
    func set(_ url: URL) {
        lock.lock()
        stored = url
        lock.unlock()
    }
}
