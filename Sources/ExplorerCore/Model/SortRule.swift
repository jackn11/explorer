import Foundation

/// What a view can be sorted by: Finder's View > Sort By list, and the order of a search that ranks what it
/// finds.
public enum SortKey: String, Sendable, CaseIterable {
    case name
    case kind
    case dateLastOpened
    case dateAdded
    case dateModified
    case dateCreated
    case size
    case tags
    /// The order a search that ranks its results gives them (`FileItem.rank`), the best first: only such
    /// a search can be sorted by it. (Last, so that the places of the keys before it stay as they are.)
    case relevance

    /// The keys any place can be sorted by: Finder's list, without the order only a ranking search has.
    public static let general: [SortKey] = allCases.filter { $0 != .relevance }

    /// The direction Finder starts with when this key is first chosen: newest and largest first,
    /// everything else A to Z, and the best match first.
    public var startsAscending: Bool {
        switch self {
        case .name, .kind, .tags, .relevance: return true
        case .dateLastOpened, .dateAdded, .dateModified, .dateCreated, .size: return false
        }
    }
}

/// How a view is sorted: by what, in which direction, and whether folders come first.
/// (Not called `SortOrder`: Foundation has a type of that name, and every file that imports both would have
/// to spell out which one it means.)
public struct SortRule: Sendable, Equatable {
    public var key: SortKey
    public var ascending: Bool
    /// Finder's "Keep folders on top" (Settings > Advanced). Folders come first whatever the direction.
    public var foldersFirst: Bool

    public init(key: SortKey = .name, ascending: Bool? = nil, foldersFirst: Bool = false) {
        self.key = key
        self.ascending = ascending ?? key.startsAscending
        self.foldersFirst = foldersFirst
    }
}
