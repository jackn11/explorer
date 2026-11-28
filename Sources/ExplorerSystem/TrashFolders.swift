import Foundation

/// The user's Trash folders: their own, the one every other mounted disk keeps for them, and iCloud Drive's.
/// Finder's Trash window shows them together, and Empty Trash empties them all.
public enum TrashFolders {
    /// Every Trash folder that exists, the user's own first. Where each is comes from Foundation (nothing is
    /// put together from names here). Reads the disk: call it off the main thread.
    public static func all(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        let files = FileManager.default
        var found: [URL] = []
        func add(_ url: URL?) {
            guard let url else { return }
            var isFolder: ObjCBool = false
            guard files.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue else { return }
            let path = url.standardizedFileURL.path
            guard !found.contains(where: { $0.standardizedFileURL.path == path }) else { return }
            found.append(url)
        }
        add(files.urls(for: .trashDirectory, in: .userDomainMask).first)
        for volume in files.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? [] {
            add(try? files.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: volume, create: false))
        }
        // iCloud Drive keeps a Trash of its own, inside its folder.
        let iCloudDrive = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        if files.fileExists(atPath: iCloudDrive.path) {
            add(try? files.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: iCloudDrive, create: false))
        }
        return found
    }
}
