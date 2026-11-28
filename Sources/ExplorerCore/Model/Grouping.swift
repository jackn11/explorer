import Foundation
import UniformTypeIdentifiers

/// What a view's items can be grouped by: Finder's View > Group By list.
public enum GroupKey: String, Sendable, CaseIterable {
    case none
    case name
    case kind
    case application
    case dateLastOpened
    case dateAdded
    case dateModified
    case dateCreated
    case size
    case tags
    /// Who shares an item through iCloud. Offered where items are kept in iCloud (`offered(inCloud:)`).
    case sharedBy
    /// The disk an item is on, or for a disk itself what kind of disk it is. Offered where items of
    /// several disks are shown together: Computer, and the places that are searches.
    case volume

    /// The keys a place offers, in Finder's order: Shared By only where items are kept in iCloud (iCloud
    /// Drive, and Shared), Volume only where items of several disks are shown together.
    public static func offered(inCloud: Bool, acrossVolumes: Bool = false) -> [GroupKey] {
        allCases.filter { key in
            switch key {
            case .sharedBy: return inCloud
            case .volume: return acrossVolumes
            default: return true
            }
        }
    }

    /// Finder's title for it in the Group By menu.
    public var title: String {
        switch self {
        case .none: return "None"
        case .name: return "Name"
        case .kind: return "Kind"
        case .application: return "Application"
        case .dateLastOpened: return "Date Last Opened"
        case .dateAdded: return "Date Added"
        case .dateModified: return "Date Modified"
        case .dateCreated: return "Date Created"
        case .size: return "Size"
        case .tags: return "Tags"
        case .sharedBy: return "Shared By"
        case .volume: return "Volume"
        }
    }

    /// The date of an item this key groups by, for the four date keys.
    func date(of item: FileItem) -> Date?? {
        switch self {
        case .dateLastOpened: return .some(item.lastOpened)
        case .dateAdded: return .some(item.added)
        case .dateModified: return .some(item.modified)
        case .dateCreated: return .some(item.created)
        default: return nil
        }
    }
}

/// Where an item is among the disks, for Group By Volume.
public enum VolumePlace: Sendable, Hashable {
    /// The item is the startup disk itself.
    case startup
    /// The item is a disk of this Mac that stays in it.
    case local
    /// The item is a disk that can be taken out or ejected.
    case removable
    /// The item is a disk on another computer.
    case remote
    /// The item is on the disk of this name.
    case on(String)
}

/// One group of a grouped view: its heading and its items.
public struct ItemGroup: Sendable, Equatable {
    /// Finder's heading for the group. Empty for the one group of Group By Name, which has no heading.
    public var title: String
    public var items: [FileItem]

    public init(title: String, items: [FileItem]) {
        self.title = title
        self.items = items
    }
}

/// Sorts a view's items into Finder's groups.
///
/// The headings are Finder's own words (its `GROUP_…` and `GV…` strings). The items of a group keep the
/// order they were given in, which is the view's sort order. An item with several tags is in the group of
/// each of them, as in Finder: by tags, and only then, one item can stand under several headings.
public struct Grouping: Sendable {
    public var key: GroupKey
    /// "Now", for the date groups.
    public var now: Date
    public var calendar: Calendar
    /// The name of the application that opens an item, for Group By Application. Nil: none is known.
    public var applicationName: @Sendable (FileItem) -> String?
    /// The user's tags in the order Finder lists them; tags not among them follow by name.
    public var tagOrder: [String]
    /// Where an item is among the disks, for Group By Volume. Nil: not known.
    public var volumePlace: @Sendable (FileItem) -> VolumePlace?

    public init(key: GroupKey, now: Date = Date(), calendar: Calendar = .current, tagOrder: [String] = [],
                applicationName: @escaping @Sendable (FileItem) -> String? = { _ in nil },
                volumePlace: @escaping @Sendable (FileItem) -> VolumePlace? = { _ in nil }) {
        self.key = key
        self.now = now
        self.calendar = calendar
        self.tagOrder = tagOrder
        self.applicationName = applicationName
        self.volumePlace = volumePlace
    }

    /// True when the key makes headings: Group By Name sorts by name and has none.
    public var makesHeadings: Bool { key != .none && key != .name }

    /// The groups as rows of `items`: for each heading, which of the items are under it (their places in
    /// `items`, in order). For a view that keeps its own row for each item. By tags, the place of an item
    /// with several tags is under each of their headings.
    public func rows(of items: [FileItem]) -> [(title: String, rows: [Int])] {
        grouped(Array(items.indices)) { items[$0] }.map { (title: $0.title, rows: $0.members) }
    }

    /// The groups, in the order Finder shows them. One group without a heading when nothing is grouped.
    public func groups(of items: [FileItem]) -> [ItemGroup] {
        grouped(items) { $0 }.map { ItemGroup(title: $0.title, items: $0.members) }
    }

    /// One group while it is being put together: its heading and whatever stands for its items.
    private typealias Gathered<Member> = (title: String, members: [Member])

    /// The groups of `members`, each of which stands for the item `item` gives for it.
    private func grouped<Member>(_ members: [Member], item: (Member) -> FileItem) -> [Gathered<Member>] {
        guard !members.isEmpty else { return [] }
        func byName(_ a: Gathered<Member>, _ b: Gathered<Member>) -> Bool {
            a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
        switch key {
        case .none, .name:
            return [(title: "", members: members)]
        case .kind:
            return gathered(members) { [Self.kindGroup(of: item($0))] }.sorted(by: byName)
        case .application:
            return lastGroup("Other", gathered(members) { [applicationName(item($0)) ?? "Other"] }.sorted(by: byName))
        case .dateLastOpened, .dateAdded, .dateModified, .dateCreated:
            return ranked(members) { datePlace(of: item($0)) }
        case .size:
            return ranked(members) { Self.sizePlace(of: item($0)) }
        case .tags:
            return tagGroups(members, item: item)
        case .sharedBy:
            return ranked(members, thenByName: true) { Self.sharedPlace(of: item($0)) }
        case .volume:
            return volumeGroups(members, item: item)
        }
    }

    /// Members gathered by their headings (one each, or for tags as many as the item has), the headings in
    /// the order they first appear.
    private func gathered<Member>(_ members: [Member], by headings: (Member) -> [String]) -> [Gathered<Member>] {
        var order: [String] = []
        var groups: [String: [Member]] = [:]
        for member in members {
            for title in headings(member) {
                if groups[title] == nil { order.append(title) }
                groups[title, default: []].append(member)
            }
        }
        return order.map { (title: $0, members: groups[$0] ?? []) }
    }

    /// Members gathered by a heading that has a rank: the groups by rank, and with `thenByName` the ones of
    /// one rank by their headings.
    private func ranked<Member>(_ members: [Member], thenByName: Bool = false,
                                by place: (Member) -> (rank: Int, title: String)) -> [Gathered<Member>] {
        var ranks: [String: Int] = [:]
        let groups = gathered(members) { member in
            let placed = place(member)
            ranks[placed.title] = placed.rank
            return [placed.title]
        }
        return groups.sorted { a, b in
            let (ra, rb) = (ranks[a.title] ?? 0, ranks[b.title] ?? 0)
            if ra != rb { return ra < rb }
            return thenByName && a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
    }

    /// The same groups with the one of this heading moved to the end.
    private func lastGroup<Member>(_ title: String, _ groups: [Gathered<Member>]) -> [Gathered<Member>] {
        groups.filter { $0.title != title } + groups.filter { $0.title == title }
    }

    // MARK: Shared By

    /// Finder's groups by who shares an item (its GV16, GV19 and GV18): "Shared By Me" first, then
    /// "Shared By <name>" for each other person by name, "Shared" for items shared by someone the system
    /// gives no name for, and "Not Shared" last.
    static func sharedPlace(of item: FileItem) -> (rank: Int, title: String) {
        guard let cloud = item.cloud, cloud.isShared else { return (3, "Not Shared") }
        switch cloud.sharer {
        case .me?: return (0, "Shared By Me")
        case .other(let name?)?: return (1, "Shared By " + name)
        case .other(nil)?, nil: return (2, "Shared")
        }
    }

    // MARK: Volume

    /// Finder's groups by disk (its GV1 to GV4 and GV7): the startup disk first, then the disks of this Mac,
    /// the ones that can be taken out and the ones on other computers, each heading in the singular for
    /// one disk; an item that is no disk is under the name of the disk it is on, those headings by name;
    /// "Other" last for what is not known.
    private func volumeGroups<Member>(_ members: [Member], item: (Member) -> FileItem) -> [Gathered<Member>] {
        // (The rank is part of what is gathered by: a disk called "local" is not the local disks.)
        func place(_ member: Member) -> (rank: Int, title: String) {
            switch volumePlace(item(member)) {
            case .startup?: return (0, "0:")
            case .local?: return (1, "1:")
            case .removable?: return (2, "2:")
            case .remote?: return (3, "3:")
            case .on(let name)?: return (4, "4:" + name)
            case nil: return (5, "5:")
            }
        }
        return ranked(members, thenByName: true, by: place).map { group in
            let name = String(group.title.dropFirst(2))
            let one = group.members.count == 1
            let title: String
            switch group.title.first {
            case "0": title = "Startup Volume"
            case "1": title = one ? "Local Volume" : "Local Volumes"
            case "2": title = one ? "Removable Volume" : "Removable Volumes"
            case "3": title = one ? "Remote Volume" : "Remote Volumes"
            case "4": title = name
            default: title = "Other"
            }
            return (title: title, members: group.members)
        }
    }

    // MARK: Kind

    /// Finder's heading for an item's kind: one of a few broad kinds, not the Kind column's words.
    public static func kindGroup(of item: FileItem) -> String {
        if item.isApplication { return "Applications" }
        if item.isFolder { return "Folders" }
        guard let type = item.contentType else { return "Other" }
        if type.conforms(to: .pdf) { return "PDF Documents" }
        if type.conforms(to: .image) { return "Images" }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return "Movies" }
        if type.conforms(to: .audio) { return "Music" }
        if type.conforms(to: .presentation) { return "Presentations" }
        if type.conforms(to: .spreadsheet) { return "Spreadsheets" }
        if type.conforms(to: .font) { return "Fonts" }
        if type.conforms(to: .html) { return "HTML" }
        if type.conforms(to: .sourceCode) || type.conforms(to: .script) { return "Source code" }
        if type.conforms(to: .text) || type.conforms(to: .compositeContent) || type.conforms(to: .content) { return "Documents" }
        return "Other"
    }

    // MARK: Dates

    /// Finder's date groups, newest first: Today, Yesterday, Previous 7 Days, Previous 30 Days, then each
    /// earlier month of this year by its name, then each earlier year; items without the date come last.
    /// This is where an item stands among them: a rank that puts the groups newest first, and the heading.
    private func datePlace(of item: FileItem) -> (rank: Int, title: String) {
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? now
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? now
        let week = calendar.date(byAdding: .day, value: -7, to: today) ?? now
        let month = calendar.date(byAdding: .day, value: -30, to: today) ?? now
        guard let date = key.date(of: item) ?? nil, date < tomorrow else { return (Int.max, "No Date") }
        if date >= today { return (0, "Today") }
        if date >= yesterday { return (1, "Yesterday") }
        if date >= week { return (2, "Previous 7 Days") }
        if date >= month { return (3, "Previous 30 Days") }
        let thisYear = calendar.component(.year, from: now)
        let year = calendar.component(.year, from: date)
        if year == thisYear {
            // (The month's name as it stands alone, in the calendar's language.)
            let month = calendar.component(.month, from: date)
            let names = calendar.standaloneMonthSymbols
            return (100 - month, names.indices.contains(month - 1) ? names[month - 1] : String(month))
        }
        return (1_000 + (thisYear - year), String(year))
    }

    // MARK: Size

    /// The sizes at which one size group ends and the next begins.
    static let sizeSteps: [Int64] = [10_000, 1_000_000, 100_000_000, 10_000_000_000, 1_000_000_000_000, 100_000_000_000_000]

    static func sizeWords(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: bytes)
    }

    /// Finder's size groups, largest first ("From 1 MB to 100 MB", "Under 10 KB"); items without a size
    /// (folders, until they are added up) come last under Finder's "---". This is where an item stands.
    static func sizePlace(of item: FileItem) -> (rank: Int, title: String) {
        guard let size = item.size else { return (Int.max, "---") }
        let steps = Self.sizeSteps
        guard let above = steps.lastIndex(where: { size >= $0 }) else {
            return (steps.count + 1, "Under " + Self.sizeWords(steps[0]))
        }
        // (Nothing is larger than the last step; if something were, it would be in the largest group.)
        let from = min(above, steps.count - 2)
        return (steps.count - from, "From " + Self.sizeWords(steps[from]) + " to " + Self.sizeWords(steps[from + 1]))
    }

    // MARK: Tags

    /// A group for each tag, in Finder's order of the tags; an item with several tags is in the group of
    /// each of them, as in Finder. Items without tags come last under "No Tags".
    private func tagGroups<Member>(_ members: [Member], item: (Member) -> FileItem) -> [Gathered<Member>] {
        func rank(_ tag: String) -> Int { tagOrder.firstIndex(of: tag) ?? Int.max }
        func before(_ a: String, _ b: String) -> Bool {
            let (ra, rb) = (rank(a), rank(b))
            return ra != rb ? ra < rb : a.localizedStandardCompare(b) == .orderedAscending
        }
        let groups = gathered(members) { member -> [String] in
            // (Each tag once, however often the file names it.)
            var seen: Set<String> = []
            let tags = item(member).tags.filter { seen.insert($0).inserted }
            return tags.isEmpty ? ["No Tags"] : tags
        }
        return lastGroup("No Tags", groups.sorted { before($0.title, $1.title) })
    }
}
