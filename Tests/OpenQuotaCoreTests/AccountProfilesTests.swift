import Foundation
import XCTest
@testable import OpenQuotaCore

final class AccountProfilesTests: XCTestCase {
    func test_storePersistsProfileMetadataAndRemovesProfiles() throws {
        let directory = try temporaryDirectory()
        let credentialFile = directory.appendingPathComponent("credentials.json")
        try Data("private-token-marker".utf8).write(to: credentialFile)
        let store = LocalAccountProfileStore(url: directory.appendingPathComponent("profiles.json"))

        let profile = try store.add(
            providerID: "grok",
            label: " Work ",
            credentialPath: credentialFile.path)

        XCTAssertEqual(profile.label, "Work")
        XCTAssertEqual(try store.profiles(), [profile])
        let persisted = try String(contentsOf: directory.appendingPathComponent("profiles.json"),
                                   encoding: .utf8)
        let persistedProfiles = try JSONDecoder().decode(
            [LocalAccountProfile].self, from: Data(persisted.utf8))
        XCTAssertEqual(persistedProfiles.first?.credentialPath, profile.credentialPath)
        XCTAssertTrue(persisted.contains("Work"))
        XCTAssertFalse(persisted.contains("private-token-marker"))

        try store.remove(id: profile.id)
        XCTAssertTrue(try store.profiles().isEmpty)
    }

    func test_renameChangesOnlyTheLabel() throws {
        let directory = try temporaryDirectory()
        let credentialFile = directory.appendingPathComponent("credentials.json")
        try Data("{}".utf8).write(to: credentialFile)
        let store = LocalAccountProfileStore(url: directory.appendingPathComponent("profiles.json"))
        let profile = try store.add(providerID: "grok", label: "Work", credentialPath: credentialFile.path)

        let renamed = try store.rename(id: profile.id, label: " Personal ")
        XCTAssertEqual(renamed.label, "Personal")
        XCTAssertEqual(try store.profiles(),
                       [LocalAccountProfile(id: profile.id, providerID: "grok", label: "Personal",
                                            credentialPath: profile.credentialPath)])
        XCTAssertThrowsError(try store.rename(id: profile.id, label: " ")) {
            XCTAssertEqual($0 as? LocalAccountProfileError, .invalidLabel)
        }
        XCTAssertThrowsError(try store.rename(id: "missing", label: "Other")) {
            XCTAssertEqual($0 as? LocalAccountProfileError, .profileNotFound)
        }
    }

    func test_storeValidatesProviderPathFileTypeAndSize() throws {
        let directory = try temporaryDirectory()
        let credentialFile = directory.appendingPathComponent("credentials.json")
        try Data("{}".utf8).write(to: credentialFile)
        let store = LocalAccountProfileStore(url: directory.appendingPathComponent("profiles.json"))

        XCTAssertThrowsError(try store.add(
            providerID: "claude", label: "Work", credentialPath: credentialFile.path)) {
            XCTAssertEqual($0 as? LocalAccountProfileError, .invalidProvider)
        }
        XCTAssertThrowsError(try store.add(
            providerID: "codex", label: "Work", credentialPath: credentialFile.path)) {
            XCTAssertEqual($0 as? LocalAccountProfileError, .invalidProvider)
        }
        XCTAssertThrowsError(try store.add(
            providerID: "grok", label: "Work", credentialPath: "relative/path")) {
            XCTAssertEqual($0 as? LocalAccountProfileError, .invalidCredentialPath)
        }
        XCTAssertThrowsError(try store.add(
            providerID: "grok", label: "Work", credentialPath: directory.path)) {
            XCTAssertEqual($0 as? LocalAccountProfileError, .credentialNotRegularFile)
        }

        let oversizedFile = directory.appendingPathComponent("large.json")
        try Data(repeating: 0, count: Int(LocalAccountProfileStore.maxCredentialFileBytes) + 1)
            .write(to: oversizedFile)
        XCTAssertThrowsError(try store.add(
            providerID: "grok", label: "Work", credentialPath: oversizedFile.path)) {
            XCTAssertEqual($0 as? LocalAccountProfileError, .credentialFileTooLarge)
        }
    }

    func test_storeEnforcesProfileLimit() throws {
        let directory = try temporaryDirectory()
        let store = LocalAccountProfileStore(url: directory.appendingPathComponent("profiles.json"))

        for index in 0..<LocalAccountProfileStore.maxProfiles {
            let credentialFile = directory.appendingPathComponent("credentials-\(index).json")
            try Data("{}".utf8).write(to: credentialFile)
            try store.add(
                providerID: "grok",
                label: "Profile \(index)",
                credentialPath: credentialFile.path)
        }
        let first = try XCTUnwrap(try store.profiles().first)
        let duplicatePath = first.credentialPath
        let duplicate = try store.add(
            providerID: "grok",
            label: "Renamed",
            credentialPath: duplicatePath)
        XCTAssertEqual(duplicate.id, first.id)
        XCTAssertEqual(try store.profiles().first?.label, "Renamed")
        XCTAssertEqual(try store.profiles().count, LocalAccountProfileStore.maxProfiles)

        let overflowFile = directory.appendingPathComponent("overflow.json")
        try Data("{}".utf8).write(to: overflowFile)
        XCTAssertThrowsError(try store.add(
            providerID: "grok", label: "Overflow", credentialPath: overflowFile.path)) {
            XCTAssertEqual($0 as? LocalAccountProfileError, .profileLimitReached)
        }
    }

    func test_profiledProviderNamespacesAccountsAndRewritesRefreshIdentity() async throws {
        let first = AccountDescriptor(
            account: AccountIdentity(providerID: "grok", id: "grok@1", label: "Personal"),
            source: .configFile,
            isDefaultHome: true)
        let second = AccountDescriptor(
            account: AccountIdentity(providerID: "grok", id: "grok@2", label: "Business"),
            source: .keychainItem,
            isDefaultHome: true)
        let base = StaticProfileTestProvider(accounts: [first, second])
        let profile = LocalAccountProfile(
            id: "profile-1", providerID: "grok", label: "Work", credentialPath: "/unused")
        let provider = ProfiledProvider(profile: profile, base: base)
        let accounts = try await provider.accounts()

        XCTAssertEqual(accounts.map(\.account.id), [
            AccountIdentity.makeID(providerID: "grok", identityKey: "profile-1/grok@1"),
            AccountIdentity.makeID(providerID: "grok", identityKey: "profile-1/grok@2"),
        ])
        XCTAssertEqual(accounts[0].account.label, "Work · Personal")
        XCTAssertEqual(accounts[1].account.label, "Work · Business")
        XCTAssertTrue(accounts.allSatisfy { !$0.isDefaultHome })
        XCTAssertEqual(accounts.map(\.source), [.configFile, .keychainItem])

        let snapshot = try await provider.refresh(account: accounts[1])
        XCTAssertEqual(snapshot.account.id, accounts[1].account.id)
        XCTAssertEqual(snapshot.account.label, "Work · Business")
        XCTAssertEqual(snapshot.account.plan, "Team")
        XCTAssertEqual(snapshot.providerID, "grok")
    }

    func test_localRetryDoesNotSwitchToTheOnlyRemainingLogin() async throws {
        let first = AccountDescriptor(account: .init(providerID: "grok", id: "grok@a"), source: .configFile)
        let second = AccountDescriptor(account: .init(providerID: "grok", id: "grok@b"), source: .configFile)
        let both = StaticProfileTestProvider(accounts: [first, second])
        let remaining = StaticProfileTestProvider(accounts: [second])
        let profile = LocalAccountProfile(id: "work", providerID: "grok", label: "Work", credentialPath: "/unused")
        let original = ProfiledProvider(profile: profile, base: both)
        let current = ProfiledProvider(profile: profile, base: remaining)
        let originalIDs = try await original.accounts().map(\.id)
        let detected = try await remaining.localAccountForRetry(id: first.id)
        let departed = try await current.localAccountForRetry(id: originalIDs[0])
        let retained = try await current.localAccountForRetry(id: originalIDs[1])
        XCTAssertNil(detected)
        XCTAssertNil(departed)
        XCTAssertEqual(retained?.id, originalIDs[1])

        let empty = ProfiledProvider(profile: profile, base: StaticProfileTestProvider(accounts: []))
        let placeholder = try await empty.accounts().first?.id
        let placeholderID = try XCTUnwrap(placeholder)
        let restored = try await current.localAccountForRetry(id: placeholderID)
        let ambiguous = try await original.localAccountForRetry(id: placeholderID)
        XCTAssertEqual(restored?.id, originalIDs[1])
        XCTAssertNil(ambiguous)
    }

    func test_singleAccountProfileUsesOnlyProfileLabel() async throws {
        let descriptor = AccountDescriptor(
            account: AccountIdentity(providerID: "grok", id: "grok@1", label: "Old label"),
            source: .configFile)
        let provider = ProfiledProvider(
            profile: LocalAccountProfile(
                id: "profile-2", providerID: "grok", label: "Personal", credentialPath: "/unused"),
            base: StaticProfileTestProvider(accounts: [descriptor]))

        let accounts = try await provider.accounts()
        let account = try XCTUnwrap(accounts.first)
        XCTAssertEqual(account.account.label, "Personal")
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        return directory
    }
}

private struct StaticProfileTestProvider: UsageProvider {
    let descriptors: [AccountDescriptor]
    let id: String

    init(accounts: [AccountDescriptor]) {
        self.descriptors = accounts
        self.id = accounts.first?.account.providerID ?? "test"
    }

    var displayName: String { "Test" }
    var dashboardURL: URL? { nil }

    func accounts() async throws -> [AccountDescriptor] {
        descriptors
    }

    func refresh(account: AccountDescriptor) async throws -> UsageSnapshot {
        var identity = account.account
        identity.plan = "Team"
        return UsageSnapshot(account: identity, providerID: id)
    }
}
