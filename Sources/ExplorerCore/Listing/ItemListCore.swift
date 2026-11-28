import Foundation

/// The rows of an `ItemList` and the rules that keep them sorted and filtered.
///
/// A plain value with no I/O and no actor: `ItemList` runs it on the main actor for small changes and on a
/// background thread for large ones (the first batches of a big folder, a new sort order), which is why the
/// logic lives here and not in the list itself.
///
/// Items are told apart by `FilePaths.key` (the path), not by URL equality, so a lookup still finds its item
/// when the URL was built another way (a path typed into the address bar, composed against decomposed
/// accents, a trailing slash or none).
struct ItemListCore: Sendable {
    /// Every item delivered, hidden ones included, by key.
    private(set) var all: [String: FileItem] = [:]
    /// The ones shown, in `sort` order.
    private(set) var items: [FileItem] = []
    private(set) var sort: SortRule
    private(set) var showsHidden: Bool

    init(sort: SortRule, showsHidden: Bool) {
        self.sort = sort
        self.showsHidden = showsHidden
    }

    // MARK: Changes from the source, folded together

    /// Additions, updates and removals that have not been applied yet, in the order they came. An addition
    /// and an update are the same thing here: "this is the item now". When the edit is applied, only the
    /// last word on each item counts.
    struct Edit: Sendable {
        private enum Step: Sendable {
            case put([FileItem])
            case remove([URL])
        }
        private var steps: [Step] = []
        /// How many items and URLs the steps hold: at least as many as will change.
        private(set) var count = 0

        var isEmpty: Bool { steps.isEmpty }

        mutating func put(_ items: [FileItem]) {
            guard !items.isEmpty else { return }
            steps.append(.put(items))
            count += items.count
        }

        mutating func remove(_ urls: [URL]) {
            guard !urls.isEmpty else { return }
            steps.append(.remove(urls))
            count += urls.count
        }

        /// The steps folded together: what each item is at the end, or that it is gone. (Working out the
        /// keys costs a little for every item, so it is done here, where the edit is applied, which for a
        /// large edit is not the main thread.)
        func folded() -> (puts: [String: FileItem], removals: Set<String>) {
            var puts: [String: FileItem] = [:]
            var removals: Set<String> = []
            for step in steps {
                switch step {
                case .put(let items):
                    for item in items {
                        let key = FilePaths.key(item.url)
                        removals.remove(key)
                        puts[key] = item
                    }
                case .remove(let urls):
                    for url in urls {
                        let key = FilePaths.key(url)
                        puts[key] = nil
                        removals.insert(key)
                    }
                }
            }
            return (puts, removals)
        }
    }

    /// What applying an edit did to `items`, in the terms a table view applies it: remove the rows at
    /// `removed` (places in the old `items`), then insert rows at `inserted`, then reload the rows at
    /// `updated` (both places in the new `items`).
    struct Difference: Sendable, Equatable {
        var removed = IndexSet()
        var inserted = IndexSet()
        var updated = IndexSet()

        var isEmpty: Bool { removed.isEmpty && inserted.isEmpty && updated.isEmpty }
    }

    enum Outcome: Sendable, Equatable {
        case nothing
        case difference(Difference)
        /// The order or the filter changed: everything may be somewhere else.
        case reload
    }

    /// Changed items are checked for still fitting where they are only up to this many per edit; beyond it
    /// every one is taken out and put back (a view reloads rather than animates that many anyway).
    static let fittingLimit = 64

    // MARK: Lookup

    func isShown(_ item: FileItem) -> Bool {
        showsHidden || !item.isHidden
    }

    /// The row of the item at `url`, or nil when the list does not show it.
    func index(of url: URL) -> Int? {
        guard let item = all[FilePaths.key(url)], isShown(item) else { return nil }
        return position(of: item)
    }

    /// The item at `url` as the list shows it, or nil when it does not show it.
    func item(for url: URL) -> FileItem? {
        guard let item = all[FilePaths.key(url)], isShown(item) else { return nil }
        return item
    }

    /// Where `item` (with the values the list is sorted by) is in `items`: by bisection, since the order is
    /// total and only the item itself compares as equal.
    private func position(of item: FileItem) -> Int? {
        var low = 0
        var high = items.count
        while low < high {
            let middle = (low + high) / 2
            switch ItemSorting.compare(items[middle], item, by: sort) {
            case .orderedAscending: low = middle + 1
            case .orderedDescending: high = middle
            case .orderedSame: return middle
            }
        }
        // Not where the order says it must be. That would take an inconsistent comparison; rather than drop
        // the item, look for it the slow way.
        let key = FilePaths.key(item.url)
        return items.firstIndex { FilePaths.key($0.url) == key }
    }

    /// The first place at or after `low` whose item goes after `item`.
    private func slot(for item: FileItem, from low: Int) -> Int {
        var low = low
        var high = items.count
        while low < high {
            let middle = (low + high) / 2
            if ItemSorting.compare(items[middle], item, by: sort) == .orderedDescending {
                high = middle
            } else {
                low = middle + 1
            }
        }
        return low
    }

    // MARK: Work

    /// Forgets everything (the source starts over) and takes the settings to use from now on.
    mutating func reset(sort: SortRule, showsHidden: Bool) {
        all = [:]
        items = []
        self.sort = sort
        self.showsHidden = showsHidden
    }

    /// Applies an edit and then the settings, and says what a view has to do about it.
    mutating func perform(_ edit: Edit, sort newSort: SortRule, showsHidden newShowsHidden: Bool) -> Outcome {
        let difference = apply(edit)
        guard newSort != sort || newShowsHidden != showsHidden else {
            return difference.isEmpty ? .nothing : .difference(difference)
        }
        configure(sort: newSort, showsHidden: newShowsHidden)
        return .reload
    }

    /// Roughly how many name comparisons `perform` will make: what decides whether it runs at once on the
    /// main thread or on a background thread.
    func cost(of edit: Edit, sort newSort: SortRule, showsHidden newShowsHidden: Bool) -> Int {
        var cost = 0
        let changes = edit.count
        if changes > 0 {
            cost += changes * (Self.bits(items.count + changes) + Self.bits(changes) + 1)
        }
        let total = all.count + changes
        if newSort != sort {
            cost += total * (Self.bits(total) + 1)
        } else if newShowsHidden != showsHidden {
            let hidden = max(total - items.count, 0)
            cost += newShowsHidden ? hidden * (Self.bits(total) + Self.bits(hidden) + 1) : total / 8
        }
        return cost
    }

    private static func bits(_ count: Int) -> Int {
        Int.bitWidth - max(count, 1).leadingZeroBitCount
    }

    private mutating func configure(sort newSort: SortRule, showsHidden newShowsHidden: Bool) {
        let sortChanged = newSort != sort
        let hiddenChanged = newShowsHidden != showsHidden
        sort = newSort
        showsHidden = newShowsHidden
        if sortChanged {
            items = ItemSorting.sorted(all.values.filter { isShown($0) }, by: sort)
        } else if hiddenChanged {
            if showsHidden {
                // The hidden items join the ones already in order.
                place(all.values.filter(\.isHidden))
            } else {
                var hidden: [Int] = []
                for index in items.indices where items[index].isHidden { hidden.append(index) }
                Self.remove(from: &items, at: hidden)
            }
        }
    }

    /// Applies an edit to `all` and `items` and returns exactly what changed in `items`.
    mutating func apply(_ edit: Edit) -> Difference {
        guard !edit.isEmpty else { return Difference() }
        let (puts, removals) = edit.folded()

        // First, with `items` still in order so every item can be found: what becomes of each one.
        var leaving: [Int] = []                         // rows that go: removed, hidden now, or moving
        var arriving: [FileItem] = []                   // items that come: new, shown now, or moving
        var replaced: [Int] = []                        // rows whose item changed but not its place
        var staying: [(row: Int, item: FileItem)] = []  // nothing the order looks at changed
        var unsure: [(row: Int, item: FileItem)] = []   // something did: it may still fit where it is

        for key in removals {
            guard let old = all.removeValue(forKey: key), isShown(old), let row = position(of: old) else { continue }
            leaving.append(row)
        }
        for (key, new) in puts {
            let old = all.updateValue(new, forKey: key)
            if old == new { continue }
            var row: Int?
            if let old, isShown(old) { row = position(of: old) }
            switch (row, isShown(new)) {
            case (nil, false):
                break
            case (nil, true):
                arriving.append(new)
            case (let row?, false):
                leaving.append(row)
            case (let row?, true):
                if let old, ItemSorting.compare(old, new, by: sort) == .orderedSame {
                    staying.append((row, new))
                } else {
                    unsure.append((row, new))
                }
            }
        }

        // Now the rows change. An item whose sort values did not change is replaced where it is.
        for (row, item) in staying {
            items[row] = item
            replaced.append(row)
        }
        // One whose values changed stays put when it still fits between its neighbours (a file being
        // written keeps its row while its date changes); otherwise it leaves and arrives again.
        if unsure.count <= Self.fittingLimit, leaving.count <= 4096 {
            var gone = Set(leaving)
            var undecided = Set(unsure.map(\.row))
            for (row, item) in unsure.sorted(by: { $0.row < $1.row }) {
                undecided.remove(row)
                if fits(item, at: row, gone: gone, undecided: undecided) {
                    items[row] = item
                    replaced.append(row)
                } else {
                    gone.insert(row)
                    leaving.append(row)
                    arriving.append(item)
                }
            }
        } else {
            for (row, item) in unsure {
                leaving.append(row)
                arriving.append(item)
            }
        }

        leaving.sort()
        replaced.sort()
        Self.remove(from: &items, at: leaving)
        let slots = place(arriving)

        var difference = Difference()
        difference.removed = IndexSet(leaving)
        for (offset, slot) in slots.enumerated() { difference.inserted.insert(slot + offset) }
        // A replaced row moves up by the rows removed above it and down by the rows inserted at or above it.
        var removedAbove = 0
        var insertedAbove = 0
        for row in replaced {
            while removedAbove < leaving.count, leaving[removedAbove] < row { removedAbove += 1 }
            let afterRemoval = row - removedAbove
            while insertedAbove < slots.count, slots[insertedAbove] <= afterRemoval { insertedAbove += 1 }
            difference.updated.insert(afterRemoval + insertedAbove)
        }
        return difference
    }

    /// Whether `item`, put at `row`, is in order with the nearest rows on both sides that are staying.
    /// Rows already decided to go are skipped, and so are rows to the right that are still undecided (each
    /// of those is checked in its turn against this one).
    private func fits(_ item: FileItem, at row: Int, gone: Set<Int>, undecided: Set<Int>) -> Bool {
        var left = row - 1
        while left >= 0, gone.contains(left) { left -= 1 }
        if left >= 0, ItemSorting.compare(items[left], item, by: sort) == .orderedDescending { return false }
        var right = row + 1
        while right < items.count, gone.contains(right) || undecided.contains(right) { right += 1 }
        if right < items.count, ItemSorting.compare(item, items[right], by: sort) == .orderedDescending { return false }
        return true
    }

    /// Puts new items into `items`, each where the order wants it. Returns, for each item in the order they
    /// end up, the row it went in front of, counted in `items` as it was before the call.
    @discardableResult
    private mutating func place(_ new: [FileItem]) -> [Int] {
        guard !new.isEmpty else { return [] }
        let sorted = ItemSorting.sorted(new, by: sort)
        var slots: [Int] = []
        slots.reserveCapacity(sorted.count)
        var low = 0
        for item in sorted {
            // Each search starts where the last one ended: the new items are in order too.
            low = slot(for: item, from: low)
            slots.append(low)
        }
        Self.insert(sorted, into: &items, at: slots)
        return slots
    }

    // MARK: Moving rows without copying the list

    /// Removes the rows at `rows` (ascending, no repeats). A few are removed one by one; many are squeezed
    /// out in one pass that swaps the survivors forward, so nothing is copied or reference-counted.
    static func remove(from items: inout [FileItem], at rows: [Int]) {
        guard let first = rows.first else { return }
        if rows.count <= 8 {
            for row in rows.reversed() { items.remove(at: row) }
            return
        }
        var write = first
        var next = 1
        for read in (first + 1)..<items.count {
            if next < rows.count, rows[next] == read {
                next += 1
            } else {
                items.swapAt(write, read)
                write += 1
            }
        }
        items.removeLast(items.count - write)
    }

    /// Inserts `new` (in order) so that `new[i]` goes in front of what is now row `slots[i]` (ascending).
    /// A few are inserted one by one; many in one pass from the back.
    static func insert(_ new: [FileItem], into items: inout [FileItem], at slots: [Int]) {
        guard !new.isEmpty else { return }
        if new.count <= 8 {
            for offset in new.indices { items.insert(new[offset], at: slots[offset] + offset) }
            return
        }
        let oldCount = items.count
        // Room at the end. What is appended only fills the room; every one of these places is written
        // again below, either with an old item moving up or with a new item.
        items.append(contentsOf: new)
        var write = items.count - 1
        var read = oldCount - 1
        for offset in new.indices.reversed() {
            while read >= slots[offset] {
                items.swapAt(write, read)
                write -= 1
                read -= 1
            }
            items[write] = new[offset]
            write -= 1
        }
    }
}
