import Foundation

/// One row of the sidebar.
public struct SidebarItem: Sendable, Equatable, Identifiable {
    /// What a row stands for.
    public enum Kind: Sendable, Equatable {
        /// Finder's Recents (recently used documents).
        case recents
        /// Finder's Shared (shared iCloud documents).
        case shared
        /// AirDrop (Explorer opens Finder's own AirDrop window for it).
        case airDrop
        /// Semantic Search, under Recents (an experiment; a row of Explorer's own, not one of Finder's).
        case semanticSearch
        /// Filing, under Semantic Search (a row of Explorer's own).
        case filing
        /// iCloud Drive.
        case iCloudDrive
        /// The user's home folder.
        case home
        /// A folder among the favourites.
        case folder(URL)
        /// A favourite that is a file rather than a folder (Finder allows those: an app, a document, a
        /// saved search).
        case file(URL)
        /// A mounted volume. `ejectable` says whether the row gets an eject button.
        case volume(URL, ejectable: Bool)
        /// The Computer window (the list of volumes).
        case computer
        /// The Network window.
        case network
        /// The Trash.
        case trash
        /// A tag; `colorIndex` is 0 for no colour, else 1 to 7 (Gray, Green, Purple, Blue, Yellow, Red,
        /// Orange: the numbering of `NSWorkspace.fileLabels`).
        case tag(name: String, colorIndex: Int)
        /// "All Tags…", the last row of the Tags section.
        case allTags
        /// A favourite Finder's list still holds but that could not be found without mounting a volume
        /// or asking the user: its volume is not mounted, or the folder is gone. Shown dimmed.
        case unresolved
    }

    /// Stays the same for as long as the row stands for the same thing, across re-reads.
    public let id: String
    /// The text of the row.
    public var title: String
    /// What the row stands for.
    public var kind: Kind
    /// The folder, file or mount point behind the row, for kinds that have one on disk.
    public var url: URL?

    /// A row.
    public init(id: String, title: String, kind: Kind, url: URL? = nil) {
        self.id = id
        self.title = title
        self.kind = kind
        self.url = url
    }
}

/// One section of the sidebar.
public struct SidebarSection: Sendable, Equatable, Identifiable {
    /// The four sections, in Finder's order.
    public enum Kind: Sendable, Equatable, CaseIterable {
        /// Recents and Shared, above the first heading.
        case top
        /// "Favorites".
        case favorites
        /// "Locations".
        case locations
        /// "Tags".
        case tags
    }

    /// Which section this is.
    public let kind: Kind
    /// Finder's heading for the section, or nil for the top rows, which have none.
    public var title: String?
    /// The rows, in order.
    public var items: [SidebarItem]

    /// The kind identifies the section.
    public var id: Kind { kind }

    /// A section.
    public init(kind: Kind, title: String?, items: [SidebarItem]) {
        self.kind = kind
        self.title = title
        self.items = items
    }
}

/// The whole sidebar at one moment: always the four sections, in Finder's order, some possibly empty
/// (Finder shows no heading for an empty section).
public struct SidebarSnapshot: Sendable, Equatable {
    /// The sections, in order.
    public var sections: [SidebarSection]

    /// A snapshot of the given sections.
    public init(sections: [SidebarSection]) {
        self.sections = sections
    }

    /// The section of a kind, if the snapshot has it.
    public func section(_ kind: SidebarSection.Kind) -> SidebarSection? {
        sections.first { $0.kind == kind }
    }
}
