import Foundation

/// Hints for the folder picker only. A directory name cannot establish that sync is active.
public enum UsageSyncProvider: String, CaseIterable, Sendable {
    case jottacloud = "Jottacloud"
    case iCloud = "iCloud Drive"
    case dropbox = "Dropbox"
    case googleDrive = "Google Drive"
    case oneDrive = "OneDrive"

    public func startingDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        let path = self == .iCloud ? "Library/Mobile Documents/com~apple~CloudDocs" : rawValue
        var candidates = [home.appendingPathComponent(path, isDirectory: true)]
        if self != .jottacloud && self != .iCloud {
            let storage = home.appendingPathComponent("Library/CloudStorage", isDirectory: true)
            let names = (try? FileManager.default.contentsOfDirectory(atPath: storage.path)) ?? []
            let prefix = self == .googleDrive ? "GoogleDrive" : rawValue
            for name in names where name == prefix || name.hasPrefix(prefix + "-") || name.hasPrefix(prefix + " (") {
                candidates.append(storage.appendingPathComponent(name, isDirectory: true))
            }
        }
        let roots = candidates.filter { url in
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            return attributes?[.type] as? FileAttributeType == .typeDirectory
        }
        return roots.count == 1 ? roots.first : nil
    }
}
