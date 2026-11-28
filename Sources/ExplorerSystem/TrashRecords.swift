import Foundation

/// Where Finder would put back the items in a Trash folder.
///
/// When Finder moves an item to the Trash it notes where the item was in the Trash folder's own `.DS_Store`
/// (the file `FolderViewSettings` reads too): for each item, by its name in the Trash, "ptbL", the folder it
/// was in as a path from the top of its disk, and "ptbN", the name it had there (an item gets another name in
/// the Trash when its own is taken). Finder's Put Back uses these, and so does Explorer's. They are only ever
/// read: nothing of Finder's is written.
public enum TrashRecords {
    /// Where one item goes back to.
    public struct Place: Equatable, Sendable {
        public var folder: URL
        public var name: String

        public init(folder: URL, name: String) {
            self.folder = folder
            self.name = name
        }

        public var original: URL { folder.appendingPathComponent(name) }
    }

    /// The items of `trash` Finder knows the place of, by their names in the Trash. `volumeRoot` is the top
    /// of the disk the Trash folder is on ("/" for the Trash in the home folder). Empty when there is no
    /// record file or it has another shape. Reads the disk: call it off the main thread.
    public static func places(in trash: URL, volumeRoot: URL) -> [String: Place] {
        guard let data = try? Data(contentsOf: trash.appendingPathComponent(".DS_Store")) else { return [:] }
        return (try? places(from: data, volumeRoot: volumeRoot)) ?? [:]
    }

    /// The same, from the record file's bytes.
    static func places(from data: Data, volumeRoot: URL) throws -> [String: Place] {
        var folders: [String: String] = [:]
        var names: [String: String] = [:]
        for record in try DSStore.records(in: data) {
            guard case .string(let text) = record.value else { continue }
            switch record.field {
            case "ptbL": folders[record.name] = text
            case "ptbN": names[record.name] = text
            default: break
            }
        }
        var result: [String: Place] = [:]
        for (item, location) in folders {
            // A path from the top of the disk, with or without its first "/", "/" at its end or not.
            let relative = location.split(separator: "/", omittingEmptySubsequences: true).joined(separator: "/")
            let folder = relative.isEmpty ? volumeRoot : volumeRoot.appendingPathComponent(relative, isDirectory: true)
            let name = names[item].flatMap { $0.isEmpty ? nil : $0 } ?? item
            // A name with a "/" in it, or one that leads out of its folder, is no place to put anything.
            guard !name.contains("/"), name != ".", name != "..", !relative.split(separator: "/").contains("..") else { continue }
            result[item] = Place(folder: folder, name: name)
        }
        return result
    }

    /// The top of the disk a folder is on.
    public static func volumeRoot(of folder: URL) -> URL {
        (try? folder.resourceValues(forKeys: [.volumeURLKey]))?.volume ?? URL(fileURLWithPath: "/", isDirectory: true)
    }
}
