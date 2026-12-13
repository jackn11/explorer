import Foundation

/// Finder's ordering of the items in a view, for every `SortKey`.
///
/// - Names compare with `localizedStandardCompare` on the name shown, which Apple documents as the Finder's
///   own way of sorting names: digits count as numbers ("File 2" before "File 10"), case and accents only
///   break ties ("apple" before "Apple", "resume" before "résumé").
/// - Sorting by anything else, items with equal values are ordered by name, always A to Z.
/// - An item with no value for the key (no date, a folder's size, no tags, no kind) comes after every item
///   that has one, in both directions.
/// - `foldersFirst` puts folders above files, in both directions, and only when sorting by name (Finder's
///   setting reads "Keep folders on top: In windows when sorting by name"). A package is a file here.
/// - Tags sort by the item's first tag name.
/// - Relevance sorts by the item's place among a ranking search's results (`FileItem.rank`), the best
///   first when ascending; an item without one comes after every item with one, as for any other key.
///
/// The order is total: two different items never compare as equal (the name on disk and then the path
/// decide when everything shown is equal), so a list sorted this way has exactly one arrangement and an
/// item's place can be found by bisection.
public enum ItemSorting {
    /// How `a` and `b` stand under `order`: `.orderedAscending` when `a` is shown above `b`,
    /// `.orderedDescending` when below, `.orderedSame` only for one and the same item.
    public static func compare(_ a: FileItem, _ b: FileItem, by order: SortRule) -> ComparisonResult {
        if order.key == .name, order.foldersFirst, a.isFolder != b.isFolder {
            return a.isFolder ? .orderedAscending : .orderedDescending
        }
        let byKey: ComparisonResult
        switch order.key {
        case .name:
            byKey = .orderedSame
        case .kind:
            byKey = values(a.kind, b.kind, ascending: order.ascending) { $0.localizedStandardCompare($1) }
        case .dateLastOpened:
            byKey = values(a.lastOpened, b.lastOpened, ascending: order.ascending, natural)
        case .dateAdded:
            byKey = values(a.added, b.added, ascending: order.ascending, natural)
        case .dateModified:
            byKey = values(a.modified, b.modified, ascending: order.ascending, natural)
        case .dateCreated:
            byKey = values(a.created, b.created, ascending: order.ascending, natural)
        case .size:
            byKey = values(a.size, b.size, ascending: order.ascending, natural)
        case .tags:
            byKey = values(a.tags.first, b.tags.first, ascending: order.ascending) { $0.localizedStandardCompare($1) }
        case .relevance:
            byKey = values(a.rank, b.rank, ascending: order.ascending, natural)
        }
        if byKey != .orderedSame { return byKey }

        // The name: the key itself when sorting by name, in the direction asked for; otherwise what orders
        // items with equal values, always A to Z.
        let byName = a.displayName.localizedStandardCompare(b.displayName)
        if byName != .orderedSame {
            return order.key == .name && !order.ascending ? reversed(byName) : byName
        }
        // Everything shown is equal (two items shown under one name: the same name in two folders of a
        // search, or a name with and without a hidden extension). What is not shown decides, the same way
        // every time.
        if a.name != b.name { return a.name < b.name ? .orderedAscending : .orderedDescending }
        let pathA = FilePaths.key(a.url)
        let pathB = FilePaths.key(b.url)
        if pathA != pathB { return pathA < pathB ? .orderedAscending : .orderedDescending }
        return .orderedSame
    }

    /// True when `a` is shown above `b` under `order`.
    public static func isOrderedBefore(_ a: FileItem, _ b: FileItem, by order: SortRule) -> Bool {
        compare(a, b, by: order) == .orderedAscending
    }

    /// `items` in the order a view shows them under `order`.
    public static func sorted(_ items: [FileItem], by order: SortRule) -> [FileItem] {
        guard items.count > 1 else { return items }
        // The places are sorted rather than the items themselves: an item is over 200 bytes, and sorting
        // moves what it sorts many times over.
        var places = Array(items.indices)
        places.sort { compare(items[$0], items[$1], by: order) == .orderedAscending }
        return places.map { items[$0] }
    }

    /// Compares two optional values: one without a value goes last whatever the direction.
    private static func values<T>(_ a: T?, _ b: T?, ascending: Bool, _ compare: (T, T) -> ComparisonResult) -> ComparisonResult {
        switch (a, b) {
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedDescending
        case (_, nil): return .orderedAscending
        case let (a?, b?):
            let result = compare(a, b)
            return ascending ? result : reversed(result)
        }
    }

    private static func natural<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
        a < b ? .orderedAscending : (a > b ? .orderedDescending : .orderedSame)
    }

    private static func reversed(_ result: ComparisonResult) -> ComparisonResult {
        switch result {
        case .orderedAscending: return .orderedDescending
        case .orderedDescending: return .orderedAscending
        case .orderedSame: return .orderedSame
        }
    }
}
