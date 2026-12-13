import Foundation

/// A place a browser window can show. Folders are the common case; the others are lists that are not
/// folders on disk.
public enum Location: Sendable, Hashable {
    /// A folder (or a package being browsed as one), by file URL.
    case folder(URL)
    /// The Mac itself: the list of volumes (Go > Computer).
    case computer
    /// Finder's Recents: recently used documents, from Spotlight.
    case recents
    /// Finder's Shared: items shared through iCloud, from Spotlight.
    case shared
    /// Everything carrying a tag, by the tag's name.
    case tag(String)
    /// What was typed into the search field, searched in a scope, narrowed by the criteria rows under the
    /// search field when there are any, and found the way the search's kind says: by Spotlight, or by
    /// meaning. The text may be empty when there are rows.
    case search(String, SearchArea, SearchFilter? = nil, SearchKind = .spotlight)
    /// AirDrop: not a list of files but a page from which files are sent to people nearby.
    case airDrop
    /// Network: the computers on the local network that share files; opening one connects to it. A page of
    /// its own, like AirDrop.
    case network
    /// A smart folder: the search a `.savedSearch` file holds, run as the file says (its query, its
    /// scopes, its options).
    case savedSearch(URL)
    /// Semantic Search (an experiment, 2026-11-26): a page where documents are looked for by meaning.
    case semanticSearch
    /// Filing: a page of Explorer's own with what was proposed about where items belong, to review and file,
    /// and the record of every change to where items are (`ChangeLog`).
    case filing

    /// The folder URL, for locations that are folders on disk.
    public var folderURL: URL? {
        if case .folder(let url) = self { return url }
        return nil
    }

    /// True for the places whose items are what a search finds, from folders all over the disk: Recents,
    /// Shared, a tag, a smart folder and a typed search of either kind.
    public var isSearch: Bool {
        switch self {
        case .recents, .shared, .tag, .search, .savedSearch: return true
        case .folder, .computer, .airDrop, .network, .semanticSearch, .filing: return false
        }
    }

    /// How a typed search finds its items; nil for a place that is no typed search.
    public var searchKind: SearchKind? {
        if case .search(_, _, _, let kind) = self { return kind }
        return nil
    }

    /// Two folder places are the same when their paths are, however the URLs were written
    /// ("/a/b" and "/a/b/", "/a/./b", "/a/x/../b"). Worked out from the text alone: the disk is not
    /// consulted, so a symbolic link and its target are different places, as in Finder.
    public static func == (left: Location, right: Location) -> Bool {
        switch (left, right) {
        case (.folder(let a), .folder(let b)): return Self.key(a) == Self.key(b)
        case (.computer, .computer), (.recents, .recents), (.shared, .shared), (.airDrop, .airDrop), (.network, .network),
             (.semanticSearch, .semanticSearch), (.filing, .filing): return true
        case (.tag(let a), .tag(let b)): return a == b
        case (.savedSearch(let a), .savedSearch(let b)): return Self.key(a) == Self.key(b)
        case (.search(let a, let scopeA, let filterA, let kindA), .search(let b, let scopeB, let filterB, let kindB)):
            return a == b && scopeA == scopeB && filterA == filterB && kindA == kindB
        default: return false
        }
    }

    public func hash(into hasher: inout Hasher) {
        switch self {
        case .folder(let url):
            hasher.combine(0)
            hasher.combine(Self.key(url))
        case .computer: hasher.combine(1)
        case .recents: hasher.combine(2)
        case .shared: hasher.combine(3)
        case .tag(let name):
            hasher.combine(4)
            hasher.combine(name)
        case .search(let text, let scope, let filter, let kind):
            hasher.combine(5)
            hasher.combine(text)
            hasher.combine(scope)
            hasher.combine(filter)
            hasher.combine(kind)
        case .airDrop: hasher.combine(6)
        case .network: hasher.combine(8)
        case .semanticSearch: hasher.combine(9)
        case .filing: hasher.combine(10)
        case .savedSearch(let url):
            hasher.combine(7)
            hasher.combine(Self.key(url))
        }
    }

    /// A folder URL's path with "." and ".." resolved in the text and no trailing slash.
    public static func key(_ url: URL) -> String { url.standardized.path }
}

/// Finder's criteria rows under the search field ("Kind is PDF", "Last opened date is within last 7 days"),
/// as far as a place needs them: the query they make together, and the rows themselves, encoded by the
/// search module, so that they can be shown again (going back, a window restored, a search saved).
public struct SearchFilter: Sendable, Hashable {
    /// The Spotlight query of the rows together; a search runs it together with the typed text. Empty when
    /// the rows only change how the search runs (the two below).
    public var query: String
    /// The rows, as the search module encoded them. Nothing here reads them.
    public var rows: Data
    /// A row "System files are included": the search runs without the filter that leaves them out.
    public var includesSystemFiles: Bool
    /// A row "Spotlight items are included": mail messages, contacts and chats are not left out.
    public var includesSpotlightItems: Bool
    /// The tokens in the search field (suggestions that were chosen there), as the search module encoded
    /// them; empty when there are none. Their query is part of `query`. Nothing here reads them.
    public var tokens: Data

    public init(query: String, rows: Data, includesSystemFiles: Bool = false, includesSpotlightItems: Bool = false, tokens: Data = Data()) {
        self.query = query
        self.rows = rows
        self.includesSystemFiles = includesSystemFiles
        self.includesSpotlightItems = includesSpotlightItems
        self.tokens = tokens
    }
}

/// Where a typed search looks: the choices of Finder's scope bar. (Finder's setting for which of them a
/// search starts in is `SearchScope`, in ExplorerSystem.)
public enum SearchArea: Sendable, Hashable {
    /// "This Mac".
    case thisMac
    /// The folder the window was showing when the search began.
    case folder(URL)
    /// The connected servers' volumes: Finder's "Network", offered while a server is connected.
    case network
    /// Places the user chose with "Other…": each of them is searched.
    case places([URL])

    public static func == (left: SearchArea, right: SearchArea) -> Bool {
        switch (left, right) {
        case (.thisMac, .thisMac), (.network, .network): return true
        case (.folder(let a), .folder(let b)): return Location.key(a) == Location.key(b)
        case (.places(let a), .places(let b)): return a.map(Location.key) == b.map(Location.key)
        default: return false
        }
    }

    public func hash(into hasher: inout Hasher) {
        switch self {
        case .thisMac: hasher.combine(0)
        case .folder(let url):
            hasher.combine(1)
            hasher.combine(Location.key(url))
        case .network: hasher.combine(2)
        case .places(let urls):
            hasher.combine(3)
            hasher.combine(urls.map(Location.key))
        }
    }
}

/// How a typed search finds things.
public enum SearchKind: String, Sendable, Hashable, CaseIterable {
    /// By Spotlight: names and contents, as Finder's search.
    case spotlight
    /// By meaning: the files whose passages or pictures come closest to what was asked, best first, from
    /// the folders the semantic index reads.
    case semantic
}

/// The four ways a window can show a location, with Finder's own four-character codes
/// (`FXPreferredViewStyle` in com.apple.finder).
public enum ViewStyle: String, Sendable, CaseIterable {
    case icon = "icnv"
    case list = "Nlsv"
    case column = "clmv"
    case gallery = "glyv"
}
