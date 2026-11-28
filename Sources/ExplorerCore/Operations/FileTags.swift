import Foundation

/// The tags of files: names only, the colours are the system's (its tag list gives each name its colour).
/// The whole list of names is read and written at once, as the system keeps it.
public enum FileTags {
    /// An item's tags as they are on disk now. Empty when it has none or cannot be read.
    public static func read(_ url: URL) -> [String] {
        var url = url
        // A URL remembers values it was asked for before; the tags may have changed since.
        url.removeAllCachedResourceValues()
        return (try? url.resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? []
    }

    /// Gives an item exactly these tags, coordinated with other programs that present it (a change of
    /// metadata only: they need not save first).
    public static func write(_ names: [String], to url: URL) throws(FileChangeError) {
        guard FileChanges.exists(url) else { throw .notFound(url) }
        var failure: FileChangeError?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .contentIndependentMetadataOnly, error: &coordinationError) { target in
            var target = target
            var values = URLResourceValues()
            values.tagNames = names
            do {
                try target.setResourceValues(values)
            } catch {
                failure = .notPermitted(url)
            }
        }
        if let failure { throw failure }
        if let coordinationError { throw .other(coordinationError.localizedDescription) }
    }
}

/// A change to the tags of items.
public enum TagChange: Equatable, Sendable {
    /// The tag is added where it is missing.
    case add(String)
    /// The tag is taken off where it is.
    case remove(String)
    /// The items' tags become exactly these.
    case set([String])
    /// These are added where missing and those taken off where they are (the Tags… editor on several
    /// items: it shows the tags they all have, and what is typed or taken out there applies to each).
    case edit(add: [String], remove: [String])

    /// An item's tags after the change. Names are compared without regard to case, as the system's tags
    /// are ("Red" and "red" are one tag): a tag is never there twice.
    public func applied(to tags: [String]) -> [String] {
        func same(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }
        switch self {
        case .add(let name):
            return tags.contains { same($0, name) } ? tags : tags + [name]
        case .remove(let name):
            return tags.filter { !same($0, name) }
        case .set(let names):
            var result: [String] = []
            for name in names where !result.contains(where: { same($0, name) }) { result.append(name) }
            return result
        case .edit(let added, let removed):
            var result = tags.filter { tag in !removed.contains { same($0, tag) } }
            for name in added where !result.contains(where: { same($0, name) }) { result.append(name) }
            return result
        }
    }

    /// Finder's name for the change in the Edit menu ("Undo Add Tag “Red”").
    var actionName: String {
        switch self {
        case .add(let name): return "Add Tag “\(name)”"
        case .remove(let name): return "Remove Tag “\(name)”"
        case .set, .edit: return "Edit Tags"
        }
    }
}
