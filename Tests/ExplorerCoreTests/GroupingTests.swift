import Foundation
import Testing
import UniformTypeIdentifiers
@testable import ExplorerCore

/// Finder's groups (View > Use Groups, Group By): which heading an item goes under, and the order of the
/// headings.
@Suite struct GroupingTests {
    private func item(_ name: String, type: UTType? = nil, folder: Bool = false, app: Bool = false, size: Int64? = nil,
                      modified: Date? = nil, tags: [String] = []) -> FileItem {
        FileItem(url: URL(fileURLWithPath: "/fixtures/" + name, isDirectory: folder || app), name: name, displayName: name,
                 isDirectory: folder || app, isPackage: app, isApplication: app, size: size, modified: modified,
                 contentType: type, tags: tags)
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Lisbon")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }

    private func day(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    @Test func withoutGroupsAndByNameEverythingIsOneGroupWithoutAHeading() {
        let items = [item("b.txt"), item("a.txt")]
        #expect(Grouping(key: .none).groups(of: items) == [ItemGroup(title: "", items: items)])
        #expect(Grouping(key: .name).groups(of: items) == [ItemGroup(title: "", items: items)])
        #expect(Grouping(key: .kind).groups(of: []).isEmpty)
        #expect(GroupKey.allCases.map(\.title) == ["None", "Name", "Kind", "Application", "Date Last Opened", "Date Added",
                                                    "Date Modified", "Date Created", "Size", "Tags", "Shared By", "Volume"])
        // Shared By is offered only where items are kept in iCloud, Volume where several disks' items are.
        #expect(GroupKey.offered(inCloud: true, acrossVolumes: true) == GroupKey.allCases)
        #expect(GroupKey.offered(inCloud: true) == GroupKey.allCases.filter { $0 != .volume })
        #expect(GroupKey.offered(inCloud: false) == GroupKey.allCases.filter { $0 != .sharedBy && $0 != .volume })
        #expect(GroupKey.offered(inCloud: false, acrossVolumes: true) == GroupKey.allCases.filter { $0 != .sharedBy })
    }

    /// Finder's groups by disk: the disks themselves under what kind they are (in the singular for one),
    /// the startup disk first; anything else under the name of the disk it is on; "Other" last.
    @Test func byVolumeDisksGoUnderTheirKindAndItemsUnderTheirDisk() {
        let places: [String: VolumePlace] = [
            "Macintosh HD": .startup, "Data": .local, "Scratch": .local, "Stick": .removable, "Server": .remote,
            "a.txt": .on("Macintosh HD"), "b.txt": .on("Backup"), "c.txt": .on("Macintosh HD"),
        ]
        let grouping = Grouping(key: .volume, volumePlace: { places[$0.name] })
        let disks = ["Server", "Stick", "Scratch", "Macintosh HD", "Data"].map { item($0, folder: true) }
        #expect(grouping.groups(of: disks).map(\.title) == ["Startup Volume", "Local Volumes", "Removable Volume", "Remote Volume"])
        #expect(grouping.groups(of: disks).map { $0.items.map(\.name) } == [["Macintosh HD"], ["Scratch", "Data"], ["Stick"], ["Server"]])
        let files = ["a.txt", "b.txt", "unknown.txt", "c.txt"].map { item($0) }
        #expect(grouping.groups(of: files).map(\.title) == ["Backup", "Macintosh HD", "Other"])
        #expect(grouping.groups(of: files).map { $0.items.map(\.name) } == [["b.txt"], ["a.txt", "c.txt"], ["unknown.txt"]])
        // A disk that happens to be called as a kind of disk is still a disk's name.
        let named = Grouping(key: .volume, volumePlace: { _ in .on("local") })
        #expect(named.groups(of: files).map(\.title) == ["local"])
        #expect(grouping.makesHeadings)
    }

    /// Finder's groups by who shares an item through iCloud: "Shared By Me" first, then the others by
    /// name, "Shared" where the system gives no name, and "Not Shared" last.
    @Test func bySharerTheGroupsAreFindersWithTheUsersOwnFirst() {
        func shared(_ name: String, _ sharer: CloudState.Sharer?) -> FileItem {
            var made = item(name)
            made.cloud = CloudState(download: .current, isShared: sharer != nil || name.hasPrefix("unnamed"), sharer: sharer)
            return made
        }
        var plainInCloud = item("plain.txt")
        plainInCloud.cloud = CloudState(download: .current)
        let items = [item("local.txt"), shared("zoe.txt", .other("Zoe Park")), shared("mine.txt", .me), plainInCloud,
                     shared("unnamed.txt", nil), shared("adam.txt", .other("Adam Lee")), shared("other.txt", .other(nil)),
                     shared("mine2.txt", .me)]
        let groups = Grouping(key: .sharedBy).groups(of: items)
        #expect(groups.map(\.title) == ["Shared By Me", "Shared By Adam Lee", "Shared By Zoe Park", "Shared", "Not Shared"])
        #expect(groups.map { $0.items.map(\.name) } == [["mine.txt", "mine2.txt"], ["adam.txt"], ["zoe.txt"], ["unnamed.txt", "other.txt"],
                                                         ["local.txt", "plain.txt"]])
        #expect(Grouping(key: .sharedBy).makesHeadings)
    }

    @Test func byKindItemsGoUnderFindersBroadKindsInAlphabeticalOrder() {
        let items = [
            item("notes.txt", type: .plainText), item("Projects", folder: true), item("photo.jpg", type: .jpeg),
            item("Safari.app", app: true), item("report.pdf", type: .pdf), item("film.mov", type: .quickTimeMovie),
            item("song.mp3", type: .mp3), item("archive.zip", type: .zip), item("unknown"), item("deck.key", type: .presentation),
            item("sheet.xlsx", type: .spreadsheet), item("main.swift", type: .swiftSource), item("page.html", type: .html),
            item("letter.rtf", type: .rtf), item("pic.png", type: .png),
        ]
        let groups = Grouping(key: .kind).groups(of: items)
        #expect(groups.map(\.title) == ["Applications", "Documents", "Folders", "HTML", "Images", "Movies", "Music", "Other",
                                        "PDF Documents", "Presentations", "Source code", "Spreadsheets"])
        func names(_ title: String) -> [String] { groups.first { $0.title == title }?.items.map(\.name) ?? [] }
        // The items of a group keep the order they came in.
        #expect(names("Documents") == ["notes.txt", "letter.rtf"])
        #expect(names("Images") == ["photo.jpg", "pic.png"])
        #expect(names("Other") == ["archive.zip", "unknown"])
        #expect(names("Folders") == ["Projects"])
    }

    @Test func byDateTheGroupsAreFindersNewestFirst() {
        let now = day(2026, 11, 26, 15)
        let items = [
            item("old.txt", modified: day(2024, 3, 1)), item("today.txt", modified: day(2026, 11, 26, 1)),
            item("week.txt", modified: day(2026, 11, 21)), item("yesterday.txt", modified: day(2026, 11, 25, 23)),
            item("month.txt", modified: day(2026, 11, 1)), item("september.txt", modified: day(2026, 9, 15)),
            item("lastyear.txt", modified: day(2025, 12, 31)), item("none.txt"), item("october.txt", modified: day(2026, 10, 20)),
            item("today2.txt", modified: day(2026, 11, 26, 14)), item("tomorrow.txt", modified: day(2026, 11, 27, 9)),
        ]
        let groups = Grouping(key: .dateModified, now: now, calendar: calendar).groups(of: items)
        #expect(groups.map(\.title) == ["Today", "Yesterday", "Previous 7 Days", "Previous 30 Days", "October", "September",
                                        "2025", "2024", "No Date"])
        #expect(groups[0].items.map(\.name) == ["today.txt", "today2.txt"])
        #expect(groups[3].items.map(\.name) == ["month.txt"])
        // No date, or one that is still to come.
        #expect(groups.last?.items.map(\.name) == ["none.txt", "tomorrow.txt"])
        // Each date key reads its own date.
        #expect(Grouping(key: .dateCreated, now: now, calendar: calendar).groups(of: items).map(\.title) == ["No Date"])
    }

    @Test func bySizeTheGroupsAreFindersLargestFirst() {
        let items = [
            item("tiny.txt", size: 500), item("Folder", folder: true), item("film.mov", size: 2_500_000_000),
            item("photo.jpg", size: 3_000_000), item("doc.pdf", size: 250_000), item("empty.txt", size: 0),
            item("huge.img", size: 2_000_000_000_000), item("backup.dmg", size: 50_000_000_000),
        ]
        let groups = Grouping(key: .size).groups(of: items)
        #expect(groups.map(\.title) == ["From 1 TB to 100 TB", "From 10 GB to 1 TB", "From 100 MB to 10 GB", "From 1 MB to 100 MB",
                                        "From 10 KB to 1 MB", "Under 10 KB", "---"])
        #expect(groups[5].items.map(\.name) == ["tiny.txt", "empty.txt"])
        #expect(groups[6].items.map(\.name) == ["Folder"])
    }

    @Test func byTagsEachTagIsAGroupInFindersOrderAndUntaggedItemsComeLast() {
        let items = [
            item("plain.txt"), item("work.txt", tags: ["Work"]), item("both.txt", tags: ["Zebra", "Red"]),
            item("red.txt", tags: ["Red"]), item("zebra.txt", tags: ["Zebra"]), item("apple.txt", tags: ["Apple"]),
        ]
        let groups = Grouping(key: .tags, tagOrder: ["Red", "Work"]).groups(of: items)
        // Finder's order first, then the other tags by name.
        #expect(groups.map(\.title) == ["Red", "Work", "Apple", "Zebra", "No Tags"])
        // An item with several tags is under each of them, as in Finder.
        #expect(groups[0].items.map(\.name) == ["both.txt", "red.txt"])
        #expect(groups[3].items.map(\.name) == ["both.txt", "zebra.txt"])
        #expect(groups[4].items.map(\.name) == ["plain.txt"])
        // As rows: the item's one place in the list stands under both headings. A tag named twice counts once.
        let rows = Grouping(key: .tags, tagOrder: ["Red", "Work"]).rows(of: items)
        #expect(rows.map(\.title) == ["Red", "Work", "Apple", "Zebra", "No Tags"])
        #expect(rows.map(\.rows) == [[2, 3], [1], [5], [2, 4], [0]])
        let twice = Grouping(key: .tags).rows(of: [item("twice.txt", tags: ["Red", "Red"])])
        #expect(twice.map(\.rows) == [[0]])
    }

    @Test func theGroupsAreAlsoGivenAsRowsOfTheItems() {
        let items = [item("a.pdf", type: .pdf), item("Folder", folder: true), item("b.pdf", type: .pdf), item("photo.jpg", type: .jpeg)]
        let rows = Grouping(key: .kind).rows(of: items)
        #expect(rows.map(\.title) == ["Folders", "Images", "PDF Documents"])
        #expect(rows.map(\.rows) == [[1], [3], [0, 2]])
        #expect(Grouping(key: .kind).makesHeadings)
        #expect(!Grouping(key: .name).makesHeadings && !Grouping(key: .none).makesHeadings)
    }

    @Test func byApplicationTheGroupsAreTheApplicationsByNameAndTheRestComesLast() {
        let items = [item("a.pdf", type: .pdf), item("Folder", folder: true), item("b.txt", type: .plainText), item("c.pdf", type: .pdf)]
        let grouping = Grouping(key: .application) { item in
            switch item.contentType {
            case .some(.pdf): return "Preview"
            case .some(.plainText): return "TextEdit"
            default: return nil
            }
        }
        let groups = grouping.groups(of: items)
        #expect(groups.map(\.title) == ["Preview", "TextEdit", "Other"])
        #expect(groups[0].items.map(\.name) == ["a.pdf", "c.pdf"])
        #expect(groups[2].items.map(\.name) == ["Folder"])
    }
}
