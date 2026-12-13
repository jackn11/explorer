import Foundation
import Testing
@testable import ExplorerCore

/// An item made up for sorting and list tests: no disk involved.
func madeUpItem(_ name: String, display: String? = nil, in folder: String = "/made-up", directory: Bool = false,
                package: Bool = false, hidden: Bool = false, kind: String? = nil, size: Int64? = nil,
                modified: Date? = nil, created: Date? = nil, added: Date? = nil, opened: Date? = nil,
                tags: [String] = [], rank: Int? = nil) -> FileItem {
    FileItem(url: URL(fileURLWithPath: folder + "/" + name, isDirectory: directory), name: name, displayName: display ?? name,
             isDirectory: directory, isPackage: package, isHidden: hidden, size: directory ? nil : size,
             created: created, modified: modified, added: added, lastOpened: opened, kind: kind, tags: tags, rank: rank)
}

@Suite struct ItemSortingTests {
    private func day(_ number: Double) -> Date {
        Date(timeIntervalSince1970: number * 86_400)
    }

    private func names(_ items: [FileItem], _ order: SortRule) -> [String] {
        ItemSorting.sorted(items, by: order).map(\.name)
    }

    @Test func namesSortTheWayFinderDoes() {
        let mixed = ["File 10", "File 2", "file 3", "Éclair", "eclair", "Zebra", "apple", "Apple", "résumé", "resume",
                     "File 02", "_under", ".dot", "10", "9", "a-b", "a_b", "a b", "ab"]
        let items = mixed.shuffled().map { madeUpItem($0) }
        let ascending = names(items, SortRule(key: .name, ascending: true))

        // The rule is `localizedStandardCompare`, which Apple documents as Finder's.
        let reference = mixed.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        #expect(ascending == reference)
        #expect(names(items, SortRule(key: .name, ascending: false)) == Array(reference.reversed()))

        // What that rule means, in any language: digits count as numbers, case and accents only break ties.
        func before(_ a: String, _ b: String) -> Bool {
            guard let first = ascending.firstIndex(of: a), let second = ascending.firstIndex(of: b) else { return false }
            return first < second
        }
        #expect(before("File 2", "File 10"))
        #expect(before("file 3", "File 10"))
        #expect(before("9", "10"))
        #expect(before("apple", "Zebra") && before("Apple", "Zebra"))
        #expect(before("eclair", "File 2") && before("Éclair", "File 2"))
        #expect(before("resume", "Zebra") && before("résumé", "Zebra"))
        // Same letters: the pair stays together, nothing sorts between them.
        #expect(abs((ascending.firstIndex(of: "apple") ?? 0) - (ascending.firstIndex(of: "Apple") ?? 99)) == 1)
        #expect(abs((ascending.firstIndex(of: "eclair") ?? 0) - (ascending.firstIndex(of: "Éclair") ?? 99)) == 1)
    }

    @Test func theNameShownSortsNotTheNameOnDisk() {
        let items = [madeUpItem("zzz.app", display: "Alpha"), madeUpItem("aaa.app", display: "Omega"), madeUpItem("mmm.txt")]
        #expect(names(items, SortRule(key: .name, ascending: true)) == ["zzz.app", "mmm.txt", "aaa.app"])
    }

    @Test func everyKeyInBothDirections() {
        let a = madeUpItem("a", kind: "Alias", size: 300, modified: day(3), created: day(1), added: day(2), opened: day(9), tags: ["Red"], rank: 2)
        let b = madeUpItem("b", kind: "Folder", size: 20, modified: day(1), created: day(2), added: day(3), opened: day(7), tags: ["Blue", "Zed"], rank: 0)
        let c = madeUpItem("c", kind: "PDF document", size: 1, modified: day(2), created: day(3), added: day(1), opened: day(8), tags: ["Green"], rank: 1)
        let items = [b, c, a]
        let expected: [(SortKey, [String])] = [
            (.name, ["a", "b", "c"]),
            (.kind, ["a", "b", "c"]),               // Alias, Folder, PDF document
            (.size, ["c", "b", "a"]),               // 1, 20, 300
            (.dateModified, ["b", "c", "a"]),
            (.dateCreated, ["a", "b", "c"]),
            (.dateAdded, ["c", "a", "b"]),
            (.dateLastOpened, ["b", "c", "a"]),
            (.tags, ["b", "c", "a"]),               // Blue, Green, Red: the first tag counts
            (.relevance, ["b", "c", "a"]),          // 0, 1, 2: the best match first
        ]
        #expect(Set(expected.map(\.0)) == Set(SortKey.allCases))
        for (key, ascending) in expected {
            #expect(names(items, SortRule(key: key, ascending: true)) == ascending, "\(key) ascending")
            #expect(names(items, SortRule(key: key, ascending: false)) == Array(ascending.reversed()), "\(key) descending")
        }
    }

    @Test func kindAndTagsCompareLikeNames() {
        let items = [madeUpItem("1", kind: "zip archive", tags: ["tag 10"]), madeUpItem("2", kind: "Application", tags: ["Tag 2"]),
                     madeUpItem("3", kind: "application alias", tags: ["tag 3"])]
        #expect(names(items, SortRule(key: .kind, ascending: true)) == ["2", "3", "1"])
        #expect(names(items, SortRule(key: .tags, ascending: true)) == ["2", "3", "1"])
    }

    @Test func itemsWithoutAValueGoLastInBothDirections() {
        let withValue1 = madeUpItem("m", kind: "A", size: 5, modified: day(1), created: day(1), added: day(1), opened: day(1), tags: ["A"], rank: 4)
        let withValue2 = madeUpItem("n", kind: "B", size: 9, modified: day(2), created: day(2), added: day(2), opened: day(2), tags: ["B"], rank: 7)
        let without1 = madeUpItem("z")
        let without2 = madeUpItem("a")
        let folder = madeUpItem("k", directory: true, kind: "A", modified: day(1), created: day(1), added: day(1), opened: day(1), tags: ["A"])
        for key in SortKey.allCases where key != .name {
            let items = [without1, withValue2, without2, withValue1]
            // The ones without a value come last both ways, and among themselves by name, A to Z.
            #expect(names(items, SortRule(key: key, ascending: true)) == ["m", "n", "a", "z"], "\(key) ascending")
            #expect(names(items, SortRule(key: key, ascending: false)) == ["n", "m", "a", "z"], "\(key) descending")
        }
        // A folder has no size: last when sorting by size, in both directions.
        #expect(names([folder, withValue2, withValue1], SortRule(key: .size, ascending: true)) == ["m", "n", "k"])
        #expect(names([folder, withValue2, withValue1], SortRule(key: .size, ascending: false)) == ["n", "m", "k"])
    }

    @Test func theNameBreaksTiesAlwaysAToZ() {
        let items = ["c", "a", "b"].map { madeUpItem($0, kind: "Same", size: 7, modified: day(1), created: day(1), added: day(1), opened: day(1), tags: ["Same"], rank: 3) }
        for key in SortKey.allCases where key != .name {
            #expect(names(items, SortRule(key: key, ascending: true)) == ["a", "b", "c"], "\(key) ascending")
            #expect(names(items, SortRule(key: key, ascending: false)) == ["a", "b", "c"], "\(key) descending")
        }
    }

    @Test func foldersFirstOnlyWhenSortingByName() {
        let items = [madeUpItem("b file", size: 1), madeUpItem("a folder", directory: true), madeUpItem("c folder", directory: true),
                     madeUpItem("a file", size: 3), madeUpItem("d.app", directory: true, package: true)]
        // Folders above files in both directions; each group in the direction asked for. A package is a file.
        #expect(names(items, SortRule(key: .name, ascending: true, foldersFirst: true))
                == ["a folder", "c folder", "a file", "b file", "d.app"])
        #expect(names(items, SortRule(key: .name, ascending: false, foldersFirst: true))
                == ["c folder", "a folder", "d.app", "b file", "a file"])
        // Without the setting they mix.
        #expect(names(items, SortRule(key: .name, ascending: true, foldersFirst: false))
                == ["a file", "a folder", "b file", "c folder", "d.app"])
        // The setting says "when sorting by name": no effect on any other key.
        for key in SortKey.allCases where key != .name {
            for ascending in [true, false] {
                #expect(names(items, SortRule(key: key, ascending: ascending, foldersFirst: true))
                        == names(items, SortRule(key: key, ascending: ascending, foldersFirst: false)), "\(key)")
            }
        }
    }

    /// A ranking search's order: the best match (rank 0) first, the items without a rank after every item
    /// with one in both directions, equal ranks by name A to Z; folders are not put first. The key comes
    /// last in Sort By's list, out of the keys every place offers.
    @Test func relevanceGoesByRankTheBestFirst() {
        let items = [madeUpItem("Quarterly notes", rank: 3), madeUpItem("unranked z"), madeUpItem("Budget", rank: 0),
                     madeUpItem("archive", directory: true, rank: 3), madeUpItem("unranked a"), madeUpItem("Invoice 10", rank: 1),
                     madeUpItem("Invoice 9", rank: 1)]
        #expect(names(items, SortRule(key: .relevance)) == ["Budget", "Invoice 9", "Invoice 10", "archive", "Quarterly notes", "unranked a", "unranked z"])
        #expect(names(items, SortRule(key: .relevance, ascending: false)) == ["archive", "Quarterly notes", "Invoice 9", "Invoice 10", "Budget", "unranked a", "unranked z"])
        #expect(names(items, SortRule(key: .relevance, foldersFirst: true)) == names(items, SortRule(key: .relevance)))
        #expect(SortRule(key: .relevance).ascending)
        #expect(SortKey.allCases.last == .relevance)
        #expect(SortKey.general == Array(SortKey.allCases.dropLast()))
        #expect(!SortKey.general.contains(.relevance))
    }

    @Test func theOrderIsTotalAndRepeatable() {
        // Shown under one name: an application whose extension is hidden next to a folder, and the same
        // name in two folders (a search). Nothing shown tells them apart; the order still must.
        let twins = [madeUpItem("X.app", display: "X", directory: true, package: true), madeUpItem("X", directory: true),
                     madeUpItem("same.txt", in: "/made-up/one"), madeUpItem("same.txt", in: "/made-up/two"),
                     madeUpItem("other"), madeUpItem("Other", size: 4), madeUpItem("x", size: 4)]
        for key in SortKey.allCases {
            for ascending in [true, false] {
                let order = SortRule(key: key, ascending: ascending, foldersFirst: ascending)
                let reference = ItemSorting.sorted(twins, by: order)
                for _ in 0..<30 {
                    #expect(ItemSorting.sorted(twins.shuffled(), by: order) == reference, "\(key)")
                }
                for (index, item) in reference.enumerated() {
                    #expect(ItemSorting.compare(item, item, by: order) == .orderedSame)
                    for later in reference[(index + 1)...] {
                        #expect(ItemSorting.compare(item, later, by: order) == .orderedAscending, "\(key) \(item.url.path) \(later.url.path)")
                        #expect(ItemSorting.compare(later, item, by: order) == .orderedDescending, "\(key)")
                        #expect(ItemSorting.isOrderedBefore(item, later, by: order))
                        #expect(!ItemSorting.isOrderedBefore(later, item, by: order))
                    }
                }
            }
        }
    }

    @Test func sortedAgreesWithCompareOnAThousandItems() {
        var generator = Scrambler(seed: 7)
        let kinds: [String?] = ["Folder", "PDF document", "Plain Text Document", nil]
        let items = (0..<1000).map { index -> FileItem in
            madeUpItem("\(["file", "File", "é", "Z"][generator.below(4)]) \(generator.below(300)) #\(index)",
                       directory: generator.below(5) == 0, kind: kinds[generator.below(4)],
                       size: generator.below(3) == 0 ? nil : Int64(generator.below(50)),
                       modified: generator.below(4) == 0 ? nil : day(Double(generator.below(40))),
                       tags: generator.below(2) == 0 ? [] : ["Tag \(generator.below(5))"])
        }
        for key in SortKey.allCases {
            let order = SortRule(key: key, ascending: generator.below(2) == 0, foldersFirst: true)
            let sorted = ItemSorting.sorted(items, by: order)
            #expect(sorted.count == items.count)
            #expect(Set(sorted.map(\.url)) == Set(items.map(\.url)))
            for index in 1..<sorted.count {
                #expect(ItemSorting.compare(sorted[index - 1], sorted[index], by: order) == .orderedAscending, "\(key) at \(index)")
            }
        }
        #expect(ItemSorting.sorted([], by: SortRule()).isEmpty)
        #expect(ItemSorting.sorted([items[0]], by: SortRule()) == [items[0]])
    }
}

/// A small repeatable source of numbers, so a test that uses chance runs the same way every time.
struct Scrambler {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed &* 0x9E37_79B9_7F4A_7C15 &+ 0x1234_5678_9ABC_DEF1
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }

    /// A number from 0 up to (not including) `limit`.
    mutating func below(_ limit: Int) -> Int {
        Int(next() % UInt64(max(limit, 1)))
    }
}
