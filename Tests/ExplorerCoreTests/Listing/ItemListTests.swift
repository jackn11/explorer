import Foundation
import os
import Testing
@testable import ExplorerCore

/// A source a test drives by hand.
@MainActor final class FakeSource: ItemSource {
    private var handler: (@MainActor (ItemSourceEvent) -> Void)?
    private(set) var starts = 0
    private(set) var stops = 0

    func start(_ handler: @escaping @MainActor (ItemSourceEvent) -> Void) {
        starts += 1
        self.handler = handler
    }

    func stop() {
        stops += 1
        handler = nil
    }

    func send(_ event: ItemSourceEvent) {
        handler?(event)
    }
}

/// Does with a list's changes what a table view does: keeps its own rows and applies each reported change
/// to them. Every time the result is not exactly the list's rows, it notes a problem.
@MainActor final class Mirror {
    private(set) var rows: [FileItem] = []
    private(set) var changes: [ItemList.Change] = []
    private(set) var problems: [String] = []

    init(_ list: ItemList) {
        list.onChange = { [weak list, self] change in
            guard let list else { return }
            self.apply(change, items: list.items)
        }
    }

    var reloads: Int { changes.filter { $0 == .reload }.count }
    var stateChanges: Int { changes.filter { $0 == .stateChanged }.count }

    private func apply(_ change: ItemList.Change, items: [FileItem]) {
        changes.append(change)
        switch change {
        case .stateChanged:
            if rows != items { problems.append("the rows changed with a state change") }
        case .reload:
            rows = items
        case .update(let removed, let inserted, let updated):
            if removed.isEmpty, inserted.isEmpty, updated.isEmpty { problems.append("an update with nothing in it") }
            for row in removed.reversed() {
                guard row < rows.count else {
                    problems.append("removed row \(row) of \(rows.count)")
                    rows = items
                    return
                }
                rows.remove(at: row)
            }
            for row in inserted {
                guard row <= rows.count, row < items.count else {
                    problems.append("inserted row \(row) of \(rows.count)")
                    rows = items
                    return
                }
                rows.insert(items[row], at: row)
            }
            // All that is left is reloading rows where they are: every row must already be the right item.
            guard rows.count == items.count else {
                problems.append("\(rows.count) rows after removing and inserting, the list has \(items.count)")
                rows = items
                return
            }
            for row in rows.indices where FilePaths.key(rows[row].url) != FilePaths.key(items[row].url) {
                problems.append("row \(row) holds another item after removing and inserting")
                break
            }
            for row in updated {
                guard row < rows.count else {
                    problems.append("updated row \(row) of \(rows.count)")
                    continue
                }
                if inserted.contains(row) { problems.append("row \(row) both inserted and updated") }
                if rows[row] == items[row] { problems.append("row \(row) reported updated without a change") }
                rows[row] = items[row]
            }
            if rows != items {
                problems.append("rows differ from the list after the update")
                rows = items
            }
        }
    }
}

/// Stands in for Spotlight's record of when files were last opened, and keeps what it was asked.
final class FakeLastOpened: Sendable {
    private struct State {
        var dates: [URL: Date] = [:]
        var requests: [[URL]] = []
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    func set(_ url: URL, _ date: Date?) { state.withLock { $0.dates[url] = date } }
    var requests: [[URL]] { state.withLock { $0.requests } }

    var reader: ItemList.LastOpenedReader {
        { [state] urls in
            state.withLock { held in
                held.requests.append(urls)
                return held.dates.filter { urls.contains($0.key) }
            }
        }
    }
}

@MainActor @Suite struct ItemListTests {
    private let byName = SortRule(key: .name, ascending: true)

    private func hour(_ number: Int) -> Date {
        Date(timeIntervalSince1970: Double(number) * 3600)
    }

    /// A started list on a fake source, with the first `.reset` already in.
    private func makeList(sort: SortRule? = nil, showsHidden: Bool = false,
                          inlineLimit: Int = ItemList.inlineLimit) -> (list: ItemList, source: FakeSource, mirror: Mirror) {
        let source = FakeSource()
        let list = ItemList(source: source, sort: sort ?? byName, showsHidden: showsHidden, inlineLimit: inlineLimit)
        let mirror = Mirror(list)
        list.start()
        source.send(.reset)
        return (list, source, mirror)
    }

    // MARK: Exact changes

    @Test func addingRemovingAndUpdatingReportExactRows() {
        let (list, source, mirror) = makeList()
        let b = madeUpItem("b", size: 1), d = madeUpItem("d", size: 1), a = madeUpItem("a", size: 1), c = madeUpItem("c", size: 1)

        source.send(.added([d, b]))
        #expect(list.items.map(\.name) == ["b", "d"])
        #expect(mirror.changes.last == .update(removed: [], inserted: [0, 1], updated: []))

        source.send(.added([c]))
        #expect(mirror.changes.last == .update(removed: [], inserted: [1], updated: []))
        source.send(.added([a]))
        #expect(mirror.changes.last == .update(removed: [], inserted: [0], updated: []))
        #expect(list.items.map(\.name) == ["a", "b", "c", "d"])

        // An attribute the order does not look at: the row is reloaded where it is.
        var bigger = c
        bigger.size = 99
        source.send(.updated([bigger]))
        #expect(mirror.changes.last == .update(removed: [], inserted: [], updated: [2]))
        #expect(list.items[2].size == 99)

        // The same item again, unchanged: nothing to report.
        let count = mirror.changes.count
        source.send(.updated([bigger]))
        #expect(mirror.changes.count == count)

        source.send(.removed([b.url, d.url]))
        #expect(mirror.changes.last == .update(removed: [1, 3], inserted: [], updated: []))
        #expect(list.items.map(\.name) == ["a", "c"])

        // Removing what is not there reports nothing.
        source.send(.removed([b.url]))
        #expect(mirror.changes.count == count + 1)
        #expect(mirror.problems.isEmpty, "\(mirror.problems)")
        #expect(mirror.rows == list.items)
    }

    @Test func anItemWhosePlaceChangesIsRemovedAndInserted() {
        let (list, source, mirror) = makeList()
        let items = ["a", "b", "c", "d", "e"].map { madeUpItem($0) }
        source.send(.added(items))
        // Shown under another name now (the name on disk and the URL stay): it moves from row 1 to row 3.
        var renamed = items[1]
        renamed.displayName = "cz"
        source.send(.updated([renamed]))
        #expect(list.items.map(\.displayName) == ["a", "c", "cz", "d", "e"])
        #expect(mirror.changes.last == .update(removed: [1], inserted: [2], updated: []))
        #expect(mirror.problems.isEmpty, "\(mirror.problems)")
    }

    @Test func anItemThatStillFitsKeepsItsRowWhileItsValueChanges() {
        // Newest first, as a downloads folder is often shown. A file being written gets a new date again
        // and again and stays at the top: its row must be reloaded, not removed and inserted.
        let newestFirst = SortRule(key: .dateModified, ascending: false)
        let (list, source, mirror) = makeList(sort: newestFirst)
        let old = madeUpItem("old", modified: hour(1)), middle = madeUpItem("middle", modified: hour(5))
        var growing = madeUpItem("growing", size: 1, modified: hour(9))
        source.send(.added([old, middle, growing]))
        #expect(list.items.map(\.name) == ["growing", "middle", "old"])

        growing.modified = hour(10)
        growing.size = 2
        source.send(.updated([growing]))
        #expect(mirror.changes.last == .update(removed: [], inserted: [], updated: [0]))

        // "old" is touched but still older than "middle": it stays in the last row.
        var touched = old
        touched.modified = hour(3)
        source.send(.updated([touched]))
        #expect(mirror.changes.last == .update(removed: [], inserted: [], updated: [2]))

        // Now it becomes the newest: that is a move.
        touched.modified = hour(20)
        source.send(.updated([touched]))
        #expect(mirror.changes.last == .update(removed: [2], inserted: [0], updated: []))
        #expect(list.items.map(\.name) == ["old", "growing", "middle"])

        // Two neighbours change at once and swap: one of them moves, the other is reloaded in place.
        var first = list.items[1], second = list.items[2]      // growing (10), middle (5)
        first.modified = hour(4)
        second.modified = hour(6)
        source.send(.updated([first, second]))
        #expect(list.items.map(\.name) == ["old", "middle", "growing"])
        #expect(mirror.problems.isEmpty, "\(mirror.problems)")
        #expect(mirror.rows == list.items)
    }

    @Test func oneEventWithEverythingInItIsOneExactChange() {
        let (list, source, mirror) = makeList()
        source.send(.added(["b", "d", "f", "h", "j"].map { madeUpItem($0, size: 1) }))
        // The source's events are separate, but a list that is busy folds what waits into one step; the
        // same happens here with a single added batch that also re-delivers known items.
        let changedD = madeUpItem("d", size: 2)
        source.send(.added([madeUpItem("a", size: 1), changedD, madeUpItem("k", size: 1), madeUpItem("e", size: 1)]))
        #expect(list.items.map(\.name) == ["a", "b", "d", "e", "f", "h", "j", "k"])
        #expect(mirror.changes.last == .update(removed: [], inserted: [0, 3, 7], updated: [2]))
        #expect(mirror.problems.isEmpty, "\(mirror.problems)")
    }

    @Test func manyItemsChangingAtOnceStayExact() {
        // More changed items than are checked one by one for still fitting their row: each is taken out
        // and put back, and the report must still be exact.
        let bySize = SortRule(key: .size, ascending: true)
        let (list, source, mirror) = makeList(sort: bySize)
        var generator = Scrambler(seed: 21)
        var items = (0..<400).map { madeUpItem("item \($0)", size: Int64(generator.below(10_000))) }
        source.send(.added(items))
        #expect(list.items == ItemSorting.sorted(items, by: bySize))

        for round in 0..<6 {
            var changed: [FileItem] = []
            for index in items.indices where generator.below(2) == 0 {
                items[index].size = round % 2 == 0 ? Int64(generator.below(10_000)) : (items[index].size ?? 0) + 1
                changed.append(items[index])
            }
            #expect(changed.count > ItemListCore.fittingLimit)
            source.send(.updated(changed))
            #expect(list.items == ItemSorting.sorted(items, by: bySize), "round \(round)")
            #expect(mirror.rows == list.items, "round \(round)")
        }
        // A few at once, each a little bigger than before and so still in place: reloaded, not moved.
        var nudged: [FileItem] = []
        for row in [3, 100, 250] {
            var item = list.items[row]
            guard let next = list.items[row + 1].size, let size = item.size, next > size + 1 else { continue }
            item.size = size + 1
            nudged.append(item)
        }
        if !nudged.isEmpty {
            source.send(.updated(nudged))
            if case .update(let removed, let inserted, let updated) = mirror.changes.last {
                #expect(removed.isEmpty && inserted.isEmpty)
                #expect(updated.count == nudged.count)
            } else {
                Issue.record("expected an update")
            }
        }
        #expect(mirror.problems.isEmpty, "\(mirror.problems.prefix(3))")
        #expect(mirror.reloads == 0)
    }

    // MARK: Hidden items

    @Test func hiddenItemsAreLeftOutUntilShown() {
        let (list, source, mirror) = makeList()
        let visible = madeUpItem("visible"), hidden = madeUpItem(".hidden", hidden: true), other = madeUpItem("other")
        source.send(.added([visible, hidden, other]))
        #expect(list.items.map(\.name) == ["other", "visible"])
        #expect(list.index(of: hidden.url) == nil)
        #expect(list.item(for: hidden.url) == nil)

        // Changes to an item that is not shown report nothing.
        var count = mirror.changes.count
        var bigger = hidden
        bigger.size = 5
        source.send(.updated([bigger]))
        source.send(.removed([hidden.url]))
        source.send(.added([hidden]))
        #expect(mirror.changes.count == count)

        // An item that becomes hidden leaves; one that stops being hidden arrives.
        var nowHidden = other
        nowHidden.isHidden = true
        source.send(.updated([nowHidden]))
        #expect(mirror.changes.last == .update(removed: [0], inserted: [], updated: []))
        var nowVisible = hidden
        nowVisible.isHidden = false
        source.send(.updated([nowVisible]))
        #expect(mirror.changes.last == .update(removed: [], inserted: [0], updated: []))
        #expect(list.items.map(\.name) == [".hidden", "visible"])

        // Showing hidden items is a reload, and they are there, in order.
        count = mirror.reloads
        list.showsHidden = true
        #expect(mirror.reloads == count + 1)
        #expect(list.items.map(\.name) == [".hidden", "other", "visible"])
        #expect(list.index(of: other.url) == 1)
        list.showsHidden = true          // no change, no report
        #expect(mirror.reloads == count + 1)
        list.showsHidden = false
        #expect(mirror.reloads == count + 2)
        #expect(list.items.map(\.name) == [".hidden", "visible"])
        #expect(mirror.problems.isEmpty, "\(mirror.problems)")
        #expect(mirror.rows == list.items)
    }

    // MARK: Sort order

    @Test func changingTheSortSortsAgainAndReportsAReload() {
        let (list, source, mirror) = makeList()
        source.send(.added([madeUpItem("a", size: 30), madeUpItem("b", size: 10), madeUpItem("c", size: 20),
                            madeUpItem("Folder", directory: true)]))
        #expect(list.items.map(\.name) == ["a", "b", "c", "Folder"])
        let reloads = mirror.reloads

        list.sort = SortRule(key: .size, ascending: true)
        #expect(list.items.map(\.name) == ["b", "c", "a", "Folder"])
        #expect(mirror.reloads == reloads + 1)
        #expect(list.sort == SortRule(key: .size, ascending: true))

        list.sort = SortRule(key: .size, ascending: true)       // the same again: nothing happens
        #expect(mirror.reloads == reloads + 1)

        list.sort = SortRule(key: .name, ascending: true, foldersFirst: true)
        #expect(list.items.map(\.name) == ["Folder", "a", "b", "c"])
        #expect(mirror.reloads == reloads + 2)

        // New items go where the new order wants them.
        source.send(.added([madeUpItem("Another", directory: true), madeUpItem("aa", size: 1)]))
        #expect(list.items.map(\.name) == ["Another", "Folder", "a", "aa", "b", "c"])
        #expect(mirror.changes.last == .update(removed: [], inserted: [0, 3], updated: []))
        #expect(mirror.problems.isEmpty, "\(mirror.problems)")
    }

    // MARK: State

    @Test func stateFollowsTheSource() {
        let source = FakeSource()
        let list = ItemList(source: source, sort: byName, showsHidden: false)
        let mirror = Mirror(list)
        var relocated: [URL] = []
        list.onRelocated = { relocated.append($0) }
        #expect(list.state == .loading)
        #expect(list.items.isEmpty)
        #expect(source.starts == 0)

        list.start()
        list.start()                       // a second start does nothing
        #expect(source.starts == 1)
        source.send(.reset)
        #expect(list.state == .loading)
        #expect(mirror.changes.isEmpty)    // nothing changed: nothing reported

        source.send(.added([madeUpItem("a"), madeUpItem("b")]))
        #expect(list.state == .loading)
        source.send(.finishedInitialLoad)
        #expect(list.state == .loaded)
        #expect(mirror.changes.last == .stateChanged)
        #expect(mirror.stateChanges == 1)

        // The folder moved: the client is told, and the fresh listing follows.
        let moved = URL(fileURLWithPath: "/made-up/elsewhere", isDirectory: true)
        source.send(.relocated(moved))
        #expect(relocated == [moved])
        source.send(.reset)
        #expect(list.state == .loading)
        #expect(list.items.isEmpty)
        #expect(mirror.changes.suffix(2) == [.reload, .stateChanged])
        source.send(.added([madeUpItem("a", in: "/made-up/elsewhere")]))
        source.send(.finishedInitialLoad)
        #expect(list.state == .loaded)
        #expect(list.items.map(\.url.path) == ["/made-up/elsewhere/a"])

        // Failure empties the list.
        let failure = ListingFailure.notFound(moved)
        source.send(.failed(failure))
        #expect(list.state == .failed(failure))
        #expect(list.items.isEmpty)
        #expect(mirror.changes.suffix(2) == [.reload, .stateChanged])

        // And it can come back.
        source.send(.reset)
        #expect(list.state == .loading)
        source.send(.finishedInitialLoad)
        #expect(list.state == .loaded)
        #expect(mirror.problems.isEmpty, "\(mirror.problems)")
    }

    @Test func stopEndsReporting() {
        let (list, source, mirror) = makeList()
        source.send(.added([madeUpItem("a")]))
        let count = mirror.changes.count
        list.stop()
        #expect(source.stops == 1)
        source.send(.added([madeUpItem("b")]))         // the fake source dropped its handler, as a real one does
        list.sort = SortRule(key: .size)
        list.showsHidden = true
        #expect(mirror.changes.count == count)
        #expect(list.items.map(\.name) == ["a"])       // the rows stay as they were
        list.stop()
        list.start()                                   // neither does anything now
        #expect(source.stops == 1)
        #expect(source.starts == 1)
    }

    @Test func aListThatIsLetGoStopsItsSource() {
        let source = FakeSource()
        var list: ItemList? = ItemList(source: source, sort: byName, showsHidden: false)
        list?.start()
        #expect(source.stops == 0)
        list = nil
        #expect(source.stops == 1)

        // One that was never started, or was stopped already, does not stop it again.
        let untouched = FakeSource()
        list = ItemList(source: untouched, sort: byName, showsHidden: false)
        list = nil
        #expect(untouched.stops == 0)
    }

    // MARK: Lookup

    @Test func lookupFindsItemsHoweverTheURLIsSpelled() {
        let (list, source, _) = makeList()
        let names = (0..<200).map { "item \($0)" }
        var items = names.map { madeUpItem($0, size: 1) }
        items.append(madeUpItem("Folder", directory: true))
        let composed = "caf\u{00E9}"
        items.append(FileItem(url: FilePaths.url("/made-up/" + composed, isDirectory: false), name: composed, displayName: composed))
        source.send(.added(items.shuffled()))

        for (row, item) in list.items.enumerated() {
            #expect(list.index(of: item.url) == row)
            #expect(list.item(for: item.url) == item)
        }
        // A path typed somewhere else: no trailing slash on the folder, decomposed accents.
        let folderRow = list.items.firstIndex { $0.name == "Folder" }
        #expect(folderRow != nil)
        #expect(list.index(of: URL(fileURLWithPath: "/made-up/Folder", isDirectory: false)) == folderRow)
        #expect(list.index(of: URL(fileURLWithPath: "/made-up/Folder/", isDirectory: true)) == folderRow)
        let typed = URL(fileURLWithPath: "/made-up/cafe\u{0301}", isDirectory: false)
        #expect(typed != FilePaths.url("/made-up/" + composed, isDirectory: false))     // not the same URL…
        #expect(list.item(for: typed)?.name == composed)                                 // …but the same item
        #expect(list.index(of: typed) != nil)
        // What is not in the list.
        #expect(list.index(of: URL(fileURLWithPath: "/made-up/nope")) == nil)
        #expect(list.item(for: URL(fileURLWithPath: "/elsewhere/item 1")) == nil)
    }

    // MARK: The moving of rows

    @Test func removingAndInsertingManyRowsAtOnceMatchesDoingItOneByOne() {
        var generator = Scrambler(seed: 11)
        for round in 0..<60 {
            let count = generator.below(120)
            let original = (0..<count).map { madeUpItem(String(format: "%04d", $0 * 2 + 1)) }

            // Remove: a random set of rows, few or many.
            var rows = Array(original.indices).filter { _ in generator.below(round % 2 == 0 ? 12 : 2) == 0 }
            rows.sort()
            var fast = original
            ItemListCore.remove(from: &fast, at: rows)
            var slow = original
            for row in rows.reversed() { slow.remove(at: row) }
            #expect(fast == slow, "remove, round \(round)")

            // Insert: new items in order, each in front of a row of the list as it is now.
            let howMany = generator.below(round % 2 == 0 ? 6 : 40)
            var slots = (0..<howMany).map { _ in generator.below(fast.count + 1) }
            slots.sort()
            let new = (0..<howMany).map { madeUpItem("new \(round) \($0)") }
            var inserted = fast
            ItemListCore.insert(new, into: &inserted, at: slots)
            var expected = fast
            for offset in new.indices { expected.insert(new[offset], at: slots[offset] + offset) }
            #expect(inserted == expected, "insert, round \(round)")
        }
    }

    // MARK: Chance

    // Random sequences of events: after every step the rows equal a fresh sort of everything delivered, and
    // the changes the list reported, replayed on a copy of the rows, give exactly the list's rows.
    // (Three tests rather than one with arguments: the run script counts started against finished tests,
    // and a test's argument cases are announced when they start but not when they end.)

    @Test func randomEventsAppliedAtOnceKeepTheRowsExact() async {
        for seed in 1...4 { await runRandomEvents(seed: UInt64(seed), inlineLimit: .max, steps: 260) }
    }

    @Test func randomEventsWorkedOutInTheBackgroundKeepTheRowsExact() async {
        for seed in 5...8 { await runRandomEvents(seed: UInt64(seed), inlineLimit: 0, steps: 260) }
    }

    @Test func randomEventsPartlyInTheBackgroundKeepTheRowsExact() async {
        for seed in 9...12 { await runRandomEvents(seed: UInt64(seed), inlineLimit: 150, steps: 260) }
    }

    private func runRandomEvents(seed: UInt64, inlineLimit: Int, steps: Int) async {
        var generator = Scrambler(seed: seed)
        var sort = SortRule(key: .name, ascending: true, foldersFirst: true)
        var showsHidden = false
        let (list, source, mirror) = makeList(sort: sort, showsHidden: showsHidden, inlineLimit: inlineLimit)
        var truth: [String: FileItem] = [:]         // every item the source has delivered, by path
        var serial = 0
        let kinds: [String?] = [nil, "Folder", "PDF document", "Plain Text Document"]

        func newItem() -> FileItem {
            serial += 1
            let name = "\(["file", "File", "Élan", "zeta"][generator.below(4)]) \(generator.below(40)) n\(serial)"
            let directory = generator.below(5) == 0
            return madeUpItem(name, directory: directory, package: directory && generator.below(4) == 0,
                              hidden: generator.below(7) == 0, kind: kinds[generator.below(4)],
                              size: generator.below(4) == 0 ? nil : Int64(generator.below(30)),
                              modified: generator.below(5) == 0 ? nil : hour(generator.below(20)),
                              tags: generator.below(3) == 0 ? ["Tag \(generator.below(4))"] : [])
        }
        func someKnown(_ most: Int) -> [FileItem] {
            let keys = truth.keys.sorted()
            guard !keys.isEmpty else { return [] }
            var picked: [String: FileItem] = [:]
            for _ in 0..<(1 + generator.below(most)) {
                let key = keys[generator.below(keys.count)]
                picked[key] = truth[key]
            }
            return picked.keys.sorted().compactMap { picked[$0] }
        }
        func changed(_ item: FileItem) -> FileItem {
            var item = item
            switch generator.below(7) {
            case 0: break                                                    // delivered again, unchanged
            case 1: item.size = item.isDirectory ? nil : Int64(generator.below(30))
            case 2: item.modified = generator.below(6) == 0 ? nil : hour(generator.below(20))
            case 3: item.isHidden.toggle()
            case 4: item.displayName = "\(["alpha", "Omega", "file"][generator.below(3)]) \(generator.below(60))"
            case 5: item.tags = generator.below(2) == 0 ? [] : ["Tag \(generator.below(4))"]
            default: item.kind = kinds[generator.below(4)]
            }
            return item
        }
        func add(_ most: Int) {
            let batch = (0..<(1 + generator.below(most))).map { _ in newItem() }
            for item in batch { truth[FilePaths.key(item.url)] = item }
            source.send(.added(batch))
        }
        func remove(_ most: Int) {
            let batch = someKnown(most)
            guard !batch.isEmpty else { return }
            for item in batch { truth[FilePaths.key(item.url)] = nil }
            source.send(.removed(batch.map(\.url)))
        }
        func update(_ most: Int) {
            let batch = someKnown(most).map(changed)
            guard !batch.isEmpty else { return }
            for item in batch { truth[FilePaths.key(item.url)] = item }
            source.send(.updated(batch))
        }

        for step in 0..<steps {
            switch generator.below(100) {
            case 0..<34: add(25)
            case 34..<52: remove(10)
            case 52..<82: update(10)
            case 82..<87:
                sort = SortRule(key: SortKey.allCases[generator.below(SortKey.allCases.count)],
                                 ascending: generator.below(2) == 0, foldersFirst: generator.below(2) == 0)
                list.sort = sort
            case 87..<91:
                showsHidden.toggle()
                list.showsHidden = showsHidden
            case 91..<93:
                truth = [:]
                source.send(.reset)
            case 93..<96:
                // What a source should not send, and a list takes in its stride: an update for an item it
                // never delivered, an addition of one it did, a removal of one it never had.
                let stranger = newItem()
                truth[FilePaths.key(stranger.url)] = stranger
                source.send(.updated([stranger]))
                let again = someKnown(3).map(changed)
                for item in again { truth[FilePaths.key(item.url)] = item }
                if !again.isEmpty { source.send(.added(again)) }
                source.send(.removed([URL(fileURLWithPath: "/made-up/never there \(step)")]))
            default:
                // Several events on each other's heels (they are folded together when the list is busy).
                add(40)
                update(6)
                remove(6)
                add(3)
                if generator.below(3) == 0 {
                    sort = SortRule(key: .size, ascending: generator.below(2) == 0)
                    list.sort = sort
                }
                update(6)
            }
            await list.settled()

            let expected = ItemSorting.sorted(truth.values.filter { showsHidden || !$0.isHidden }, by: sort)
            guard list.items == expected else {
                Issue.record("rows differ from a fresh sort: seed \(seed), inline limit \(inlineLimit), step \(step), \(list.items.count) rows against \(expected.count)")
                return
            }
            guard mirror.rows == list.items, mirror.problems.isEmpty else {
                Issue.record("the reported changes do not replay: seed \(seed), inline limit \(inlineLimit), step \(step): \(mirror.problems.prefix(3))")
                return
            }
            if !expected.isEmpty {
                let row = generator.below(expected.count)
                #expect(list.index(of: expected[row].url) == row, "seed \(seed) step \(step)")
                #expect(list.item(for: expected[row].url) == expected[row], "seed \(seed) step \(step)")
            }
        }
        #expect(list.isSettled)
        #expect(serial > 500)
        if inlineLimit == .max {
            // Nothing went to the background, so nothing was ever pending between events.
            #expect(mirror.changes.contains { if case .update = $0 { true } else { false } })
        }
    }

    // MARK: Large work goes to the background

    @Test func largeBatchesAreMergedInTheBackgroundAndStillReportedExactly() async {
        let (list, source, mirror) = makeList()
        var generator = Scrambler(seed: 3)
        var truth: [FileItem] = []
        // The batch sizes a lister delivers: 256, doubling to 8192.
        for size in [256, 512, 1024, 2048, 4096, 8192, 8192] {
            let batch = (0..<size).map { _ in madeUpItem("item \(generator.below(1_000_000)) \(truth.count + generator.below(1_000_000))", size: Int64(generator.below(100))) }
            truth.append(contentsOf: batch)
            source.send(.added(batch))
        }
        source.send(.finishedInitialLoad)
        // The first, small batch was applied on the spot; the big ones are still being worked on.
        #expect(list.items.count >= 256)
        #expect(list.state == .loading)
        #expect(!list.isSettled)
        await list.settled()

        var unique: [String: FileItem] = [:]
        for item in truth { unique[FilePaths.key(item.url)] = item }
        #expect(list.items == ItemSorting.sorted(Array(unique.values), by: byName))
        #expect(list.state == .loaded)
        #expect(mirror.changes.last == .stateChanged)
        #expect(mirror.rows == list.items)
        #expect(mirror.problems.isEmpty, "\(mirror.problems.prefix(3))")
        #expect(mirror.reloads == 0)          // every step was reported as exact rows, the big ones too

        // A long list sorts again in the background: the old order stays readable until the new one is in.
        let before = list.items
        list.sort = SortRule(key: .size, ascending: false)
        #expect(list.items == before)
        #expect(!list.isSettled)
        // What arrives meanwhile waits its turn.
        let late = madeUpItem("late arrival", size: 1_000_000)
        source.send(.added([late]))
        #expect(list.index(of: late.url) == nil)
        await list.settled()
        #expect(list.items.first == late)
        unique[FilePaths.key(late.url)] = late
        #expect(list.items == ItemSorting.sorted(Array(unique.values), by: SortRule(key: .size, ascending: false)))
        #expect(mirror.reloads == 1)
        #expect(mirror.rows == list.items)
        #expect(mirror.problems.isEmpty, "\(mirror.problems.prefix(3))")
    }

    @Test func theListIsTheOnlyOwnerOfItsRowsWhenBackgroundWorkLands() async {
        // Rows worked out in the background must arrive without a second owner: if the background thread
        // still held them, the very next small change would have to copy the whole array before touching
        // it (for 100,000 rows that is the main thread busy for milliseconds). A row replaced in place
        // moves nothing, so the array's storage must be at the same address before and after.
        let source = FakeSource()
        let list = ItemList(source: source, sort: byName, showsHidden: false)
        var addresses: [Int] = []
        var changesSeen: [ItemList.Change] = []
        list.onChange = { [weak list] change in
            changesSeen.append(change)
            guard let list, addresses.isEmpty, case .update(_, let inserted, _) = change, inserted.count == 5000 else { return }
            addresses.append(list.items.withUnsafeBufferPointer { Int(bitPattern: $0.baseAddress) })
            var first = list.items[0]
            first.size = 123_456
            source.send(.updated([first]))        // small: applied at once, inside this very callback
            addresses.append(list.items.withUnsafeBufferPointer { Int(bitPattern: $0.baseAddress) })
        }
        list.start()
        source.send(.reset)
        source.send(.added((0..<5000).map { madeUpItem("item \($0)", size: 1) }))
        #expect(!list.isSettled)                  // large: on its way through the background
        await list.settled()

        #expect(addresses.count == 2)
        #expect(addresses.first == addresses.last)
        #expect(addresses.first != 0)
        #expect(list.items[0].size == 123_456)
        #expect(changesSeen.last == .update(removed: [], inserted: [], updated: [0]))
    }

    @Test func aResetWhileTheBackgroundWorksDropsItsResult() async {
        let (list, source, mirror) = makeList(inlineLimit: 0)
        source.send(.added((0..<3000).map { madeUpItem("old \($0)") }))
        #expect(!list.isSettled)
        source.send(.reset)                       // the source starts over before the rows were ready
        #expect(list.isSettled)
        #expect(list.items.isEmpty)
        source.send(.added([madeUpItem("new")]))
        source.send(.finishedInitialLoad)
        await list.settled()
        await wait(seconds: 0.3)                 // time for the dropped work to come back, were it not dropped
        #expect(list.items.map(\.name) == ["new"])
        #expect(list.state == .loaded)
        #expect(mirror.rows == list.items)
        #expect(mirror.problems.isEmpty, "\(mirror.problems)")
    }

    @Test func stoppingWhileTheBackgroundWorksReportsNothingMore() async {
        let (list, source, mirror) = makeList(inlineLimit: 0)
        source.send(.added((0..<3000).map { madeUpItem("item \($0)") }))
        let count = mirror.changes.count
        list.stop()
        await list.settled()                      // returns at once for a stopped list
        await wait(seconds: 0.3)
        #expect(mirror.changes.count == count)
        #expect(list.items.isEmpty)
    }

    @Test func theInlineLimitDecidesWhereTheWorkIsDone() async {
        // Little work: done before `send` returns.
        let (small, smallSource, _) = makeList()
        smallSource.send(.added((0..<200).map { madeUpItem("item \($0)") }))
        #expect(small.isSettled)
        #expect(small.items.count == 200)

        // The same with no allowance: not there yet when `send` returns, there once settled.
        let (strict, strictSource, _) = makeList(inlineLimit: 0)
        strictSource.send(.added((0..<200).map { madeUpItem("item \($0)") }))
        #expect(!strict.isSettled)
        #expect(strict.items.isEmpty)
        await strict.settled()
        #expect(strict.items.count == 200)
        #expect(strict.items == small.items)
    }

    // MARK: Dates last opened

    @Test func datesLastOpenedAreNotAskedForUntilTheyAreWanted() async {
        let (list, source, _) = makeList()
        let spotlight = FakeLastOpened()
        list.lastOpenedReader = spotlight.reader
        source.send(.added([madeUpItem("a"), madeUpItem("b")]))
        source.send(.finishedInitialLoad)
        await wait(seconds: 0.2)
        #expect(spotlight.requests.isEmpty)
        #expect(list.items.allSatisfy { $0.lastOpened == nil })
    }

    @Test func showingTheColumnLoadsTheDatesAndReportsTheRows() async {
        let (list, source, mirror) = makeList()
        let spotlight = FakeLastOpened()
        let five = hour(5), nine = hour(9)
        let a = madeUpItem("a"), b = madeUpItem("b"), c = madeUpItem("c", opened: nine)
        spotlight.set(a.url, five)
        list.lastOpenedReader = spotlight.reader
        source.send(.added([a, b, c]))
        source.send(.finishedInitialLoad)
        list.showsLastOpened = true
        #expect(await waitUntil { list.items.first?.lastOpened == five })
        // One request, naming only the items that came without a date; one row changed.
        #expect(spotlight.requests.count == 1)
        #expect(Set(spotlight.requests.first ?? []) == [a.url, b.url])
        #expect(mirror.changes.last == .update(removed: [], inserted: [], updated: [0]))
        #expect(list.items.map(\.lastOpened) == [five, nil, nine])
        #expect(mirror.problems.isEmpty)
    }

    @Test func sortingByDateLastOpenedLoadsTheDatesAndOrdersByThem() async {
        let (list, source, mirror) = makeList()
        let spotlight = FakeLastOpened()
        let a = madeUpItem("a"), b = madeUpItem("b"), c = madeUpItem("c"), d = madeUpItem("d")
        spotlight.set(a.url, hour(1))
        spotlight.set(c.url, hour(3))
        spotlight.set(d.url, hour(2))
        list.lastOpenedReader = spotlight.reader
        source.send(.added([a, b, c]))
        source.send(.finishedInitialLoad)
        #expect(spotlight.requests.isEmpty)
        list.sort = SortRule(key: .dateLastOpened, ascending: false)
        // Newest first; "b" was never opened and has no date.
        #expect(await waitUntil { list.items.filter { $0.lastOpened != nil }.map(\.name) == ["c", "a"] })
        #expect(list.items.count == 3)
        // A file that arrives later is asked about as well, and takes its place by its date.
        source.send(.added([d]))
        #expect(await waitUntil { list.items.filter { $0.lastOpened != nil }.map(\.name) == ["c", "d", "a"] })
        #expect(mirror.problems.isEmpty)
    }

    @Test func anItemReadAgainFromDiskKeepsItsDateAndIsAskedAboutAgain() async {
        let (list, source, mirror) = makeList()
        let spotlight = FakeLastOpened()
        let five = hour(5), seven = hour(7)
        let a = madeUpItem("a", size: 1)
        spotlight.set(a.url, five)
        list.lastOpenedReader = spotlight.reader
        list.showsLastOpened = true
        source.send(.added([a]))
        source.send(.finishedInitialLoad)
        #expect(await waitUntil { list.items.first?.lastOpened == five })
        // The file changes on disk (a new reading of it carries no date) and was opened again meanwhile.
        spotlight.set(a.url, seven)
        source.send(.updated([madeUpItem("a", size: 2)]))
        #expect(list.items.first?.size == 2)
        #expect(list.items.first?.lastOpened == five)          // kept until the new date has been read
        #expect(await waitUntil { list.items.first?.lastOpened == seven })
        #expect(mirror.problems.isEmpty)
    }

    @Test func aLargeFolderIsAskedAboutInBatches() async {
        let (list, source, _) = makeList()
        let spotlight = FakeLastOpened()
        list.lastOpenedReader = spotlight.reader
        list.showsLastOpened = true
        source.send(.added((0..<1200).map { madeUpItem("item \($0)") }))
        source.send(.finishedInitialLoad)
        #expect(await waitUntil { spotlight.requests.count == 3 })
        await wait(seconds: 0.2)
        #expect(spotlight.requests.map(\.count) == [500, 500, 200])
        #expect(Set(spotlight.requests.flatMap { $0 }).count == 1200)
    }

    @Test func hiddenItemsAreAskedAboutWhenTheyComeIntoView() async {
        let (list, source, _) = makeList()
        let spotlight = FakeLastOpened()
        let four = hour(4)
        let shown = madeUpItem("shown"), hidden = madeUpItem(".hidden", hidden: true)
        spotlight.set(hidden.url, four)
        list.lastOpenedReader = spotlight.reader
        list.showsLastOpened = true
        source.send(.added([shown, hidden]))
        source.send(.finishedInitialLoad)
        #expect(await waitUntil { !spotlight.requests.isEmpty })
        list.showsHidden = true
        #expect(await waitUntil { list.items.first { $0.name == ".hidden" }?.lastOpened == four })
    }
}
