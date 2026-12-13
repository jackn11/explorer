import AppKit
import ExplorerCore

// How a file view follows its `ItemList`. The pieces here hold no view of their own, so tables, the
// outline and the icon view share them: what kind of update a change calls for, where a row went, and how
// items are found again after everything was reloaded.

/// One change of an `ItemList`, in the form a view applies it.
///
/// A small change is applied as exactly those rows: removed, inserted, reloaded. That keeps the selection
/// and everything else in the view as it is. A change of more than 64 rows added or removed at once, or one
/// where every row may have moved (`ItemList.Change.reload`), is applied by reloading the view and then
/// putting the selection and the scroll position back.
public nonisolated struct LiveUpdate: Equatable, Sendable {
    /// More rows than this added and removed in one change, and the view reloads instead.
    public static let rowLimit = 64

    /// Rows that went: places in the list as it was.
    public var removed = IndexSet()
    /// Rows that came: places in the list as it is now.
    public var inserted = IndexSet()
    /// Rows whose item changed where it is: places in the list as it is now.
    public var updated = IndexSet()
    /// False when nothing is known about where rows went: the whole list may be in another order.
    public var isExact = true

    /// The update for a change, or nil for a change that moves no rows (the list's state changed).
    public init?(_ change: ItemList.Change) {
        switch change {
        case .stateChanged:
            return nil
        case .reload:
            isExact = false
        case .update(let removed, let inserted, let updated):
            self.removed = removed
            self.inserted = inserted
            self.updated = updated
        }
    }

    /// True when the view applies the change row by row; false when it reloads.
    public var appliesAsRows: Bool {
        isExact && removed.count + inserted.count <= Self.rowLimit
    }

    /// Where the row that was at `old` is now, or nil when it was removed. Only for exact updates.
    public func newIndex(ofOld old: Int) -> Int? {
        guard isExact, old >= 0, !removed.contains(old) else { return nil }
        let kept = old - removed.count(in: 0..<old)
        // The row lands at the first place `n` with exactly `kept` surviving rows before it:
        // n = kept + (rows inserted at or before n).
        var place = kept
        while true {
            let next = kept + inserted.count(in: 0...place)
            if next == place { return place }
            place = next
        }
    }

    /// Where the row that was at `old` is now; when it was removed, where the nearest row after it (or,
    /// failing that, before it) is. Nil when no row survived. `count` is the number of rows before the
    /// change.
    public func newIndex(ofOldOrNeighbour old: Int, count: Int) -> Int? {
        guard isExact, count > 0 else { return nil }
        var candidate = min(max(old, 0), count - 1)
        while candidate < count {
            if let place = newIndex(ofOld: candidate) { return place }
            candidate += 1
        }
        candidate = min(old, count) - 1
        while candidate >= 0 {
            if let place = newIndex(ofOld: candidate) { return place }
            candidate -= 1
        }
        return nil
    }
}

/// What is needed to find an item again after a reload: its URL, and the identity that stays the same
/// when it is renamed or moved within its volume.
public nonisolated struct ItemRef: Hashable, Sendable {
    public let url: URL
    public let identity: FileIdentity?

    public init(_ item: FileItem) {
        url = item.url
        identity = item.identity
    }

    public init(url: URL, identity: FileIdentity? = nil) {
        self.url = url
        self.identity = identity
    }
}

/// Finds items in a list again.
public enum ItemLookup {
    /// Where `refs` are in `list`: by URL, and by identity for those whose URL the list no longer has
    /// (a file renamed while it was selected). `places` has one entry per ref, nil for the ones the list
    /// does not show any more; those are also returned as `lost`.
    public static func rows(of refs: [ItemRef], in list: ItemList) -> (rows: IndexSet, places: [Int?], lost: [ItemRef]) {
        var rows = IndexSet()
        var places: [Int?] = []
        var lost: [ItemRef] = []
        places.reserveCapacity(refs.count)
        // Built only when a URL is gone: it costs a pass over the whole list.
        var byIdentity: [FileIdentity: Int]?
        for ref in refs {
            var place = list.index(of: ref.url)
            if place == nil, let identity = ref.identity {
                if byIdentity == nil {
                    var map: [FileIdentity: Int] = [:]
                    for (row, item) in list.items.enumerated() {
                        if let key = item.identity { map[key] = row }
                    }
                    byIdentity = map
                }
                place = byIdentity?[identity]
            }
            places.append(place)
            if let place {
                rows.insert(place)
            } else {
                lost.append(ref)
            }
        }
        return (rows, places, lost)
    }

    /// The rows to select for `urls` the window asked for.
    ///
    /// In a folder, items are matched by name: the URL asked for may spell the folder differently from the
    /// listing (through a symbolic link: "/tmp" and "/private/tmp"). In a place that is not a folder
    /// (`folder` nil: Recents, a search), by path. `thorough` adds a pass over the whole list for names
    /// that were not found the quick way (another spelling of the folder, another case of the name); it is
    /// meant for the last try, once the list is complete.
    public static func rows(for urls: [URL], in list: ItemList, folder: URL?, thorough: Bool) -> (rows: IndexSet, missing: [URL]) {
        var rows = IndexSet()
        var missing: [URL] = []
        for url in urls {
            if let row = list.index(of: url) {
                rows.insert(row)
            } else if let folder, let row = list.index(of: folder.appendingPathComponent(url.lastPathComponent)) {
                rows.insert(row)
            } else {
                missing.append(url)
            }
        }
        guard thorough, folder != nil, !missing.isEmpty else { return (rows, missing) }
        var names: [String: URL] = [:]
        for url in missing { names[url.lastPathComponent.lowercased()] = url }
        var stillMissing = Set(missing)
        for (row, item) in list.items.enumerated() {
            guard let url = names[item.name.lowercased()] else { continue }
            rows.insert(row)
            stillMissing.remove(url)
            if stillMissing.isEmpty { break }
        }
        return (rows, missing.filter { stillMissing.contains($0) })
    }

    /// The row to move to for Tab (forward) or Shift-Tab: the next or previous item by name, whatever the
    /// list is sorted by, going round at the ends. `current` is the row to start from, nil when nothing
    /// is selected (then the first or the last item by name). `sort` is how `items` is ordered: when that
    /// is by name already, the answer is the row next door. Items that `selectable` turns down (the folder
    /// dialog's files) are passed by; nil when there is none it accepts.
    public static func adjacentByName(to current: Int?, forward: Bool, in items: [FileItem], sortedBy sort: SortRule,
                                      selectable: ((FileItem) -> Bool)? = nil) -> Int? {
        func allowed(_ row: Int) -> Bool { selectable?(items[row]) ?? true }
        guard items.indices.contains(where: allowed) else { return nil }
        if sort.key == .name, !sort.foldersFirst {
            // Rows are in name order, A to Z or Z to A.
            let towardsEnd = forward == sort.ascending
            let step = towardsEnd ? 1 : items.count - 1
            var row = towardsEnd ? 0 : items.count - 1
            if let current, items.indices.contains(current) { row = (current + step) % items.count }
            while !allowed(row) { row = (row + step) % items.count }
            return row
        }
        let byName = SortRule(key: .name, ascending: true, foldersFirst: false)
        func isBefore(_ a: Int, _ b: Int) -> Bool {
            ItemSorting.compare(items[a], items[b], by: byName) == .orderedAscending
        }
        var first: Int?
        var last: Int?
        var best: Int?
        for row in items.indices where allowed(row) {
            if first.map({ isBefore(row, $0) }) ?? true { first = row }
            if last.map({ isBefore($0, row) }) ?? true { last = row }
            guard let current, items.indices.contains(current), row != current else { continue }
            if forward {
                // The first one after the current.
                if isBefore(current, row), best.map({ isBefore(row, $0) }) ?? true { best = row }
            } else {
                // The last one before the current.
                if isBefore(row, current), best.map({ isBefore($0, row) }) ?? true { best = row }
            }
        }
        if let best { return best }
        return forward ? first : last
    }
}

/// Keeps what the user is looking at in place while rows come and go above it.
///
/// AppKit keeps a table's scroll offset when rows are inserted or removed, which moves every row below the
/// change (seen on macOS 27.0: a row inserted at the top of a scrolled table shifted the visible rows down
/// by one). So the first visible row and how far it is scrolled past are noted before a change, and the
/// table is scrolled to put that row back where it was.
public struct TableScrollAnchor {
    /// The first row that can be seen.
    public let row: Int
    /// How far the top of the visible part is below that row's top edge (negative above the first row).
    public let offset: CGFloat

    /// The first visible row of `table`, or nil when it shows no rows or is not in a scroll view.
    public init?(of table: NSTableView) {
        guard let scroll = table.enclosingScrollView, table.numberOfRows > 0 else { return nil }
        let clip = scroll.contentView
        let top = clip.bounds.minY + scroll.contentInsets.top
        let visible = NSRect(x: table.bounds.minX, y: top, width: max(table.bounds.width, 1),
                             height: max(clip.bounds.height - scroll.contentInsets.top, 1))
        let range = table.rows(in: visible)
        guard range.length > 0 else { return nil }
        row = range.location
        offset = top - table.rect(ofRow: range.location).minY
    }

    /// True when the table showed its very top: its first row, not scrolled past at all.
    public var isAtTop: Bool { row == 0 && offset <= 0.5 }

    /// Scrolls `table` so that `row` (its place after the change) is where the anchor's row was.
    ///
    /// A table that showed its very top keeps showing its very top instead: rows that come in above the
    /// first one are then seen, as in Finder, where a new first item pushes the others down. (Held in
    /// place like a scrolled table, a list at its top hid them: the results of a search arrive in
    /// batches, and whatever sorted before the first batch's first row ended up above the window's edge,
    /// behind the search bar. Seen in the real app, 2026-11-25.)
    public func restore(in table: NSTableView, row: Int) {
        guard let scroll = table.enclosingScrollView, row >= 0, row < table.numberOfRows else { return }
        let clip = scroll.contentView
        if isAtTop {
            // The top as the clip view itself has it (under the toolbar, and under the headings of a
            // list, which are not part of the scroll view's own inset): as far up as it lets itself be
            // scrolled.
            let top = clip.constrainBoundsRect(NSRect(origin: NSPoint(x: clip.bounds.minX, y: -1_000_000), size: clip.bounds.size)).minY
            guard abs(clip.bounds.minY - top) > 0.01 else { return }
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: top))
            scroll.reflectScrolledClipView(clip)
            return
        }
        let wanted = table.rect(ofRow: row).minY + offset - scroll.contentInsets.top
        guard abs(wanted - clip.bounds.minY) > 0.01 else { return }
        let target = clip.constrainBoundsRect(NSRect(origin: NSPoint(x: clip.bounds.minX, y: wanted), size: clip.bounds.size))
        clip.scroll(to: target.origin)
        scroll.reflectScrolledClipView(clip)
    }
}
