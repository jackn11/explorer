import Foundation
import os

/// One line in the address bar's suggestion list.
public struct PathSuggestion: Sendable, Equatable {
    /// The entry's name, as shown in the list.
    public let name: String
    public let isFolder: Bool
    /// The entry's absolute path.
    public let path: String
    /// What the address bar's text becomes when the suggestion is taken: what the user typed up to the last
    /// "/" (kept exactly, "~/" included), then the name, then "/" for a folder so typing can go on.
    public let completion: String

    public init(name: String, isFolder: Bool, path: String, completion: String) {
        self.name = name
        self.isFolder = isFolder
        self.path = path
        self.completion = completion
    }
}

/// Works out the suggestions for text typed in the address bar: the entries of the folder typed so far
/// whose names start with what follows the last "/". Folder listings are remembered until `reset()`, so
/// each keystroke in the same folder costs no disk read.
///
/// Thread-safe. `suggestions(for:base:limit:)` reads the disk the first time it sees a folder, so call it
/// off the main thread.
public final class PathCompleter: Sendable {
    private let listings = OSAllocatedUnfairLock<[String: [Paths.Entry]]>(initialState: [:])

    public init() {}

    /// Forgets the remembered listings. Call when an edit session starts, so it sees the folder as it is now.
    public func reset() {
        listings.withLock { $0.removeAll() }
    }

    /// - Parameters:
    ///   - text: the address bar's text, as typed.
    ///   - base: the folder the window shows, for text that is not an absolute path.
    public func suggestions(for text: String, base: String?, limit: Int = 12) -> [PathSuggestion] {
        guard let context = Paths.context(text, base: base) else { return [] }
        let entries: [Paths.Entry]
        if let known = listings.withLock({ $0[context.dir] }) {
            entries = known
        } else {
            entries = Paths.listing(context.dir)
            listings.withLock { $0[context.dir] = entries }
        }
        let found = Paths.matches(entries, partial: context.partial, limit: limit)
        // Nothing to offer when the only match is a file that is already typed in full.
        if found.count == 1, !found[0].isFolder, found[0].name == context.partial { return [] }
        return found.map { entry in
            PathSuggestion(name: entry.name, isFolder: entry.isFolder,
                           path: (context.dir as NSString).appendingPathComponent(entry.name),
                           completion: context.keep + entry.name + (entry.isFolder ? "/" : ""))
        }
    }
}
