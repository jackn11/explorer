import AppKit
import ExplorerCore
import ExplorerSystem

/// Where a folder sits among the sidebar's places: column view starts at the nearest sidebar row that
/// contains the folder, as Finder's does.
///
/// Answered from the sidebar as last read and from the paths alone; the disk is never touched.
public final class SidebarPlaces: PlacesProviding {
    private let content: any SidebarContentProviding
    private let destinations: SidebarDestinations

    /// - Parameters:
    ///   - content: the sidebar's contents (the app's `SidebarModel`).
    ///   - home: the user's home folder (iCloud Drive and the Trash are places inside it).
    public init(content: any SidebarContentProviding, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.content = content
        destinations = SidebarDestinations(home: home)
    }

    /// The deepest sidebar row that is a folder and contains `folder` (a favourite, the home folder, a
    /// volume, iCloud Drive, the Trash); a folder that is such a row is its own root. With no such row,
    /// the root of the folder's volume as its path tells it: "/Volumes/Name" for other volumes, else "/".
    public func root(for folder: URL) -> URL {
        let path = Self.path(folder)
        var best: String?
        for section in content.snapshot.sections {
            for item in section.items {
                guard case .folder(let url)? = destinations.location(for: item) else { continue }
                let candidate = Self.path(url)
                guard Self.contains(candidate, path) else { continue }
                if best.map({ candidate.count > $0.count }) ?? true {
                    best = candidate
                }
            }
        }
        return URL(fileURLWithPath: best ?? Self.volumeRoot(of: path), isDirectory: true)
    }

    /// The title of the sidebar row that is this folder, if there is one.
    public func rowName(of folder: URL) -> String? {
        let path = Self.path(folder)
        for section in content.snapshot.sections {
            for item in section.items {
                guard case .folder(let url)? = destinations.location(for: item), Self.path(url) == path else { continue }
                return item.title
            }
        }
        return nil
    }

    /// A folder's path with "." and ".." resolved in the text, without a trailing slash (except "/").
    private static func path(_ url: URL) -> String {
        url.standardizedFileURL.path
    }

    /// Whether the folder at `ancestor` is the folder at `path` or contains it, by path components.
    private static func contains(_ ancestor: String, _ path: String) -> Bool {
        if ancestor == path || ancestor == "/" { return true }
        return path.hasPrefix(ancestor + "/")
    }

    private static func volumeRoot(of path: String) -> String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        if parts.count >= 2, parts[0] == "Volumes" {
            return "/Volumes/" + parts[1]
        }
        return "/"
    }
}
