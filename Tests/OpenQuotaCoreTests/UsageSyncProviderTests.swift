import Foundation
import XCTest
@testable import OpenQuotaCore

final class UsageSyncProviderTests: XCTestCase {
    private let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: home.path) { try FileManager.default.removeItem(at: home) }
    }

    private func makeDirectory(_ path: String) throws -> URL {
        let url = home.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testMissingProvidersLeaveTheFilesystemUntouched() {
        for provider in UsageSyncProvider.allCases {
            XCTAssertNil(provider.startingDirectory(home: home))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.path))
    }

    func testPickerStartsAtExistingServiceRootsOnly() throws {
        let roots: [UsageSyncProvider: String] = [
            .jottacloud: "Jottacloud",
            .iCloud: "Library/Mobile Documents/com~apple~CloudDocs",
            .dropbox: "Library/CloudStorage/Dropbox",
            .googleDrive: "Library/CloudStorage/GoogleDrive-person",
            .oneDrive: "Library/CloudStorage/OneDrive-Personal",
        ]
        for (provider, path) in roots {
            let root = try makeDirectory(path)
            XCTAssertEqual(provider.startingDirectory(home: home)?.path, root.path)
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        }
    }

    func testLegacyFolderIsSuggestedOnlyWhenUnambiguous() throws {
        let original = try makeDirectory("Dropbox")
        XCTAssertEqual(UsageSyncProvider.dropbox.startingDirectory(home: home)?.path, original.path)
        _ = try makeDirectory("Library/CloudStorage/Dropbox (Team)")
        XCTAssertNil(UsageSyncProvider.dropbox.startingDirectory(home: home))
    }

    func testAmbiguousAccountsFilesSymlinksAndLookalikesRequireManualSelection() throws {
        let root = try makeDirectory("Library/CloudStorage/OneDrive-Personal")
        _ = try makeDirectory("Library/CloudStorage/OneDrive-Work")
        _ = try makeDirectory("Library/CloudStorage/DropboxBackup")
        _ = try makeDirectory("Library/CloudStorage/Jottacloud-Backup")
        try Data().write(to: home.appendingPathComponent("Dropbox"))
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent("Google Drive"),
                                                   withDestinationURL: root)
        for provider in UsageSyncProvider.allCases {
            XCTAssertNil(provider.startingDirectory(home: home))
        }
    }
}
