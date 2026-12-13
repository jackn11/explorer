import AppKit
import ExplorerCore
import ExplorerSystem

/// What a click on a sidebar row does.
nonisolated enum SidebarRowAction: Equatable, Sendable {
    /// The row is a place: the window shows it.
    case show(Location)
    /// A favourite that is a file (a document, an app): it is opened, as a click in Finder's sidebar does.
    case open(URL)
    /// "All Tags…": shows or hides the tags Finder keeps out of the sidebar.
    case toggleAllTags
    /// A favourite Finder still lists but that cannot be reached now: nothing happens but the error sound.
    case unavailable
}

nonisolated extension Location {
    /// The place behind the sidebar's Semantic Search row: a search by meaning with nothing typed yet. The
    /// row stays the highlighted one for as long as the window shows a search by meaning.
    static let semanticSearchStart = Location.search("", .thisMac, nil, .semantic)
}

/// The places behind sidebar rows that have no path in Finder's lists, and what each row does.
nonisolated struct SidebarDestinations: Sendable {
    /// The user's home folder.
    let home: URL
    /// The folder Finder shows as iCloud Drive. No API gives it to an app without an iCloud entitlement;
    /// it is this fixed place in the home folder.
    let iCloudDrive: URL
    /// The user's Trash folder, as Foundation names it.
    let trash: URL

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
        iCloudDrive = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        let userHome = FileManager.default.homeDirectoryForCurrentUser
        if home.standardizedFileURL.path == userHome.standardizedFileURL.path,
           let asked = FileManager.default.urls(for: .trashDirectory, in: .userDomainMask).first {
            trash = asked
        } else {
            trash = home.appendingPathComponent(".Trash", isDirectory: true)
        }
    }

    /// What a click on the row does.
    func action(for item: SidebarItem) -> SidebarRowAction {
        switch item.kind {
        case .recents: return .show(.recents)
        case .semanticSearch: return .show(.semanticSearchStart)
        case .filing: return .show(.filing)
        case .shared: return .show(.shared)
        case .computer: return .show(.computer)
        case .tag(let name, _): return .show(.tag(name))
        case .home: return .show(.folder(item.url ?? home))
        case .folder(let url): return .show(.folder(url))
        case .volume(let url, _): return .show(.folder(url))
        case .iCloudDrive: return .show(.folder(iCloudDrive))
        // The Trash is shown as the plain folder until it has a view of its own.
        case .trash: return .show(.folder(trash))
        // AirDrop is a page in the window, as in Finder (`AirDropViewController`).
        case .airDrop: return .show(.airDrop)
        // Network is a page in the window too (`NetworkViewController`): nothing is handed to Finder.
        case .network: return .show(.network)
        case .file(let url): return .open(url)
        case .allTags: return .toggleAllTags
        case .unresolved: return .unavailable
        }
    }

    /// The place the row shows, for rows that are places.
    func location(for item: SidebarItem) -> Location? {
        if case .show(let location) = action(for: item) { return location }
        return nil
    }
}

/// The picture at the left of a sidebar row: an SF Symbol drawn as a template, and for tags a colour.
nonisolated struct SidebarGlyph: Equatable, Sendable {
    /// The SF Symbol's name.
    var symbol: String
    /// The label number whose colour the symbol takes (a tag's dot), or nil for the sidebar's own tint.
    var labelNumber: Int?
    /// The system's own sidebar picture to use in the symbol's place when it can be read: a name in
    /// `SidebarGlyph.picturesFolder`. For the two rows whose Finder glyph is no public symbol (Applications
    /// and AirDrop; the pictures are the ones a Finder window shows, compared 2026-11-25).
    var picture: String?

    /// Where macOS keeps its sidebar pictures (`Sidebar….icns`, drawn in black to be tinted).
    static let picturesFolder = "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources"

    init(_ symbol: String, labelNumber: Int? = nil, picture: String? = nil) {
        self.symbol = symbol
        self.labelNumber = labelNumber
        self.picture = picture
    }
}

/// Which SF Symbol stands for which row. Finder draws its sidebar with glyphs of its own; these are the
/// public symbols closest to them (AirDrop and Applications have no public twin).
nonisolated struct SidebarGlyphs: Sendable {
    /// The user's standard folders, by standardized path.
    private let folderSymbols: [String: String]

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        var symbols: [String: String] = [:]
        func add(_ directory: FileManager.SearchPathDirectory, _ mask: FileManager.SearchPathDomainMask, _ symbol: String) {
            if let url = FileManager.default.urls(for: directory, in: mask).first {
                symbols[url.standardizedFileURL.path] = symbol
            }
        }
        add(.applicationDirectory, .localDomainMask, "square.grid.2x2")
        add(.applicationDirectory, .userDomainMask, "square.grid.2x2")
        add(.desktopDirectory, .userDomainMask, "menubar.dock.rectangle")
        add(.documentDirectory, .userDomainMask, "doc")
        add(.downloadsDirectory, .userDomainMask, "arrow.down.circle")
        add(.moviesDirectory, .userDomainMask, "film")
        add(.musicDirectory, .userDomainMask, "music.note")
        add(.picturesDirectory, .userDomainMask, "photo")
        // The same folders of the home folder given, by their names: the same paths for the user's own home,
        // and the right symbols for another (a made-up home for pictures, a test's).
        for (name, symbol) in [("Desktop", "menubar.dock.rectangle"), ("Documents", "doc"), ("Downloads", "arrow.down.circle"),
                               ("Movies", "film"), ("Music", "music.note"), ("Pictures", "photo")] {
            symbols[home.appendingPathComponent(name, isDirectory: true).standardizedFileURL.path] = symbol
        }
        symbols[home.standardizedFileURL.path] = "house"
        folderSymbols = symbols
    }

    /// The glyph for a row.
    func glyph(for item: SidebarItem, volumeKind: Volume.Kind? = nil, isStartupDisk: Bool = false) -> SidebarGlyph {
        switch item.kind {
        case .recents: return SidebarGlyph("clock")
        case .semanticSearch: return SidebarGlyph("sparkle.magnifyingglass")
        case .filing: return SidebarGlyph("tray.and.arrow.down")
        // Two people, as in Finder's sidebar (seen in a Finder window, 2026-11-25).
        case .shared: return SidebarGlyph("person.2")
        case .airDrop: return SidebarGlyph("dot.radiowaves.left.and.right", picture: "SidebarAirDrop")
        case .iCloudDrive: return SidebarGlyph("icloud")
        case .home: return SidebarGlyph("house")
        case .folder(let url):
            let path = url.standardizedFileURL.path
            // A cloud service's folder (its row is under Locations): a cloud, as in Finder.
            if item.id.hasPrefix("cloud:") { return SidebarGlyph("cloud") }
            return SidebarGlyph(folderSymbols[path] ?? "folder", picture: folderSymbols[path] == "square.grid.2x2" ? "SidebarApplicationsFolder" : nil)
        case .file: return SidebarGlyph("doc")
        case .volume(_, let ejectable):
            if volumeKind == .network { return SidebarGlyph("externaldrive.connected.to.line.below") }
            if isStartupDisk || volumeKind == .hardDisk || !ejectable { return SidebarGlyph("internaldrive") }
            return SidebarGlyph("externaldrive")
        case .computer: return SidebarGlyph("desktopcomputer")
        case .network: return SidebarGlyph("network")
        case .trash: return SidebarGlyph("trash")
        case .tag(_, let colorIndex):
            // A coloured dot; a ring for a tag without a colour, as in Finder.
            return (1...7).contains(colorIndex) ? SidebarGlyph("circle.fill", labelNumber: colorIndex) : SidebarGlyph("circle")
        case .allTags: return SidebarGlyph("circlebadge.2")
        case .unresolved: return SidebarGlyph("questionmark.folder")
        }
    }

    /// Every symbol name this table can give, so a test can check that each exists on this macOS.
    static let allSymbols = [
        "clock", "person.2", "dot.radiowaves.left.and.right", "icloud", "house", "folder", "doc",
        "square.grid.2x2", "menubar.dock.rectangle", "arrow.down.circle", "film", "music.note", "photo",
        "externaldrive.connected.to.line.below", "internaldrive", "externaldrive", "desktopcomputer", "network", "trash",
        "circle.fill", "circle", "circlebadge.2", "questionmark.folder", "eject.fill",
    ]
}

/// One line of the sidebar as the outline view knows it: a heading with rows under it, or a row.
///
/// The same object stands for the same thing for as long as it is shown, across re-reads of Finder's lists,
/// which is what lets the outline view keep its rows, their order and the highlight while others come and
/// go.
final class SidebarNode: NSObject {
    enum Content: Equatable {
        case heading(title: String)
        case row(SidebarItem)
    }

    /// Stays the same for as long as the node stands for the same thing.
    let id: String
    var content: Content
    /// The rows under a heading, in order.
    var children: [SidebarNode] = []

    init(id: String, content: Content) {
        self.id = id
        self.content = content
    }

    /// The row's item, or nil for a heading.
    var item: SidebarItem? {
        if case .row(let item) = content { return item }
        return nil
    }

    var isHeading: Bool {
        if case .heading = content { return true }
        return false
    }
}

/// The sidebar's lines in order, worked out from a snapshot: the rows above the first heading, then each
/// section that has rows under its heading.
nonisolated struct SidebarLayout: Equatable, Sendable {
    struct Section: Equatable, Sendable {
        var id: String
        var title: String
        var rows: [SidebarItem]
    }

    /// Recents and Shared: rows without a heading.
    var top: [SidebarItem]
    var sections: [Section]

    /// - Parameters:
    ///   - snapshot: Finder's sidebar.
    ///   - allTags: Finder's whole tag list.
    ///   - showsAllTags: whether the Tags section lists every tag of `allTags` (after "All Tags…" was
    ///     clicked) instead of only those Finder shows.
    init(snapshot: SidebarSnapshot, allTags: [SidebarTag], showsAllTags: Bool) {
        var top: [SidebarItem] = []
        var sections: [Section] = []
        // A row's identifier names it for as long as it is shown. Should the lists ever hold the same
        // identifier twice, the second row is left out: two lines cannot be one.
        var seen = Set<String>()
        for section in snapshot.sections {
            var rows = section.items
            if section.kind == .tags, showsAllTags, !allTags.isEmpty {
                rows = Self.everyTag(allTags, shown: rows)
            }
            rows = rows.filter { seen.insert($0.id).inserted }
            // Finder shows no heading for a section without rows.
            guard !rows.isEmpty else { continue }
            if let title = section.title {
                sections.append(Section(id: "section:\(section.kind)", title: title, rows: rows))
            } else {
                top.append(contentsOf: rows)
            }
        }
        self.top = top
        self.sections = sections
    }

    /// The Tags section with every tag of Finder's list, in the list's order, and "All Tags…" last. A tag
    /// that the snapshot already shows keeps the row it has there.
    private static func everyTag(_ tags: [SidebarTag], shown: [SidebarItem]) -> [SidebarItem] {
        var shownByName: [String: SidebarItem] = [:]
        var others: [SidebarItem] = []
        for item in shown {
            if case .tag(let name, _) = item.kind {
                shownByName[name] = item
            } else {
                others.append(item)
            }
        }
        var rows: [SidebarItem] = []
        var listed = Set<String>()
        for tag in tags where listed.insert(tag.name).inserted {
            rows.append(shownByName[tag.name]
                ?? SidebarItem(id: "tag:\(tag.name)", title: tag.name, kind: .tag(name: tag.name, colorIndex: tag.colorIndex)))
        }
        // A tag the snapshot shows but the list read does not hold (the two are read at different moments).
        for item in shown {
            if case .tag(let name, _) = item.kind, listed.insert(name).inserted {
                rows.append(item)
            }
        }
        return rows + others
    }
}
