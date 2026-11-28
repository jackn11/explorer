import Foundation

/// A cloud service's folder on this Mac (OneDrive, Dropbox, Google Drive…): macOS keeps one folder per
/// account under `~/Library/CloudStorage`, and Finder shows each as a row under Locations.
public struct CloudStorageFolder: Sendable, Equatable {
    /// The name Finder shows for it (the system's own name for the folder: "OneDrive", "Dropbox").
    public var name: String
    public var url: URL

    public init(name: String, url: URL) {
        self.name = name
        self.url = url
    }
}

public enum CloudStorageFolders {
    /// Where macOS keeps the cloud services' folders.
    public static func folder(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent("Library/CloudStorage", isDirectory: true)
    }

    /// The folders there, by name. None when the Mac has no such service (the folder is missing or
    /// empty). Only the folder itself is listed: nothing inside a service's folder is read, and nothing
    /// is downloaded. Reads the disk: call it off the main thread.
    public static func read(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [CloudStorageFolder] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .localizedNameKey]
        guard let found = try? FileManager.default.contentsOfDirectory(at: folder(home: home), includingPropertiesForKeys: keys,
                                                                     options: [.skipsHiddenFiles]) else { return [] }
        var folders: [CloudStorageFolder] = []
        for url in found {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isDirectory == true else { continue }
            let name = values.localizedName ?? url.lastPathComponent
            folders.append(CloudStorageFolder(name: name, url: url.standardizedFileURL))
        }
        return folders.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
