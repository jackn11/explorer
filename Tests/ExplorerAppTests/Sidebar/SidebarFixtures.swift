import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

// Stand-ins and made-up data for the tests of the sidebar, eject, the preview and Quick Look. None of the
// paths in the fixtures is ever touched: they are text only.

/// Sidebar contents a test sets by hand.
final class FixtureSidebarContent: SidebarContentProviding {
    private(set) var snapshot: SidebarSnapshot
    private(set) var allTags: [SidebarTag]
    private var observers: [(owner: () -> AnyObject?, handler: () -> Void)] = []

    init(_ snapshot: SidebarSnapshot = Fixture.snapshot(), allTags: [SidebarTag] = Fixture.allTags) {
        self.snapshot = snapshot
        self.allTags = allTags
    }

    func observe(_ owner: AnyObject, handler: @escaping () -> Void) {
        observers.append((owner: { [weak owner] in owner }, handler: handler))
    }

    /// Replaces what the sidebar holds and tells every observer, as the live model does.
    func set(_ snapshot: SidebarSnapshot? = nil, allTags: [SidebarTag]? = nil) {
        if let snapshot { self.snapshot = snapshot }
        if let allTags { self.allTags = allTags }
        for observer in observers where observer.owner() != nil {
            observer.handler()
        }
    }
}

/// Stands in for the volume monitor: lists made-up volumes and records what would have been ejected.
/// Nothing is ever unmounted.
final class RecordingVolumes: VolumeEjecting {
    var volumes: [Volume]
    private(set) var ejected: [(volume: Volume, options: FileManager.UnmountOptions)] = []
    /// The failures to answer the next ejects with, in order; when it runs out, ejects succeed.
    var failures: [EjectFailure?] = []

    init(_ volumes: [Volume] = [Fixture.startup, Fixture.stick]) {
        self.volumes = volumes
    }

    func eject(_ volume: Volume, options: FileManager.UnmountOptions) async throws(EjectFailure) {
        ejected.append((volume, options))
        if !failures.isEmpty, let failure = failures.removeFirst() {
            throw failure
        }
    }
}

/// Stands in for the disk grouping: volumes listed together share a disk; any other volume is alone.
nonisolated struct FixtureDisks: DiskGroupProviding {
    var groups: [[URL]] = []

    func volumesSharingDisk(with volume: URL, among candidates: [URL]) async -> [URL] {
        let path = volume.standardizedFileURL.path
        guard let group = groups.first(where: { $0.contains { $0.standardizedFileURL.path == path } }) else { return [volume] }
        let paths = Set(group.map { $0.standardizedFileURL.path })
        return candidates.filter { paths.contains($0.standardizedFileURL.path) }
    }
}

/// Records what the sidebar told its window.
final class SidebarSpy: SidebarComponentDelegate {
    private(set) var chosen: [(location: Location, modifiers: NSEvent.ModifierFlags)] = []
    /// When set, a chosen place is shown at once, as a window does for a plain click.
    weak var follows: (any SidebarComponent)?

    func sidebar(_ sidebar: any SidebarComponent, didChoose location: Location, modifiers: NSEvent.ModifierFlags) {
        chosen.append((location, modifiers))
        follows?.showCurrent(location)
    }

    private(set) var revealed: [URL] = []
    func sidebar(_ sidebar: any SidebarComponent, reveal url: URL) { revealed.append(url) }

    private(set) var dropped: [(urls: [URL], folder: URL, action: DropAction)] = []
    func sidebar(_ sidebar: any SidebarComponent, drop urls: [URL], into folder: URL, action: DropAction) {
        dropped.append((urls, folder, action))
    }

    private(set) var trashed: [[URL]] = []
    func sidebar(_ sidebar: any SidebarComponent, trash urls: [URL]) { trashed.append(urls) }

    private(set) var tagged: [(urls: [URL], tag: String)] = []
    func sidebar(_ sidebar: any SidebarComponent, tag urls: [URL], with name: String) { tagged.append((urls, name)) }
    private(set) var askedAbout: [[URL]] = []
    func sidebar(_ sidebar: any SidebarComponent, suggestPlacesFor urls: [URL]) { askedAbout.append(urls) }

    /// The places a drag sprang open (each is also among the chosen ones: it is shown as for a click).
    private(set) var sprung: [Location] = []
    func sidebar(_ sidebar: any SidebarComponent, dragSprangOpen location: Location) {
        sprung.append(location)
        self.sidebar(sidebar, didChoose: location, modifiers: [])
    }

    /// The drags the sidebar said were over: true for one dropped on it.
    private(set) var dragsEnded: [Bool] = []
    func sidebar(_ sidebar: any SidebarComponent, dragEndedWithDrop dropped: Bool) { dragsEnded.append(dropped) }
}

/// A throwaway folder named `explorer-tests-<uuid>` under the temporary directory, removed when the test
/// lets go of it. `scripts/mac-clean.sh` looks for that name.
final class ScratchFolder {
    let url: URL

    init() throws {
        let made = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        url = made.standardizedFileURL
    }

    isolated deinit {
        try? FileManager.default.removeItem(at: url)
    }

    /// Writes a file and returns where it is.
    @discardableResult
    func file(_ name: String, _ contents: Data = Data()) throws -> URL {
        let made = url.appendingPathComponent(name, isDirectory: false)
        try contents.write(to: made)
        return made
    }

    @discardableResult
    func folder(_ name: String) throws -> URL {
        let made = url.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        return made
    }
}

/// Puts a part of a window into a real window that is shown where it can never be seen: outside every
/// display, or (for pictures) behind the wallpaper.
func hostOffDisplay(_ controller: NSViewController, size: NSSize = NSSize(width: 220, height: 640),
                    placement: HiddenPlacement = .offDisplay) throws -> ExplorerWindow {
    let window = ExplorerWindow(contentRect: NSRect(origin: .zero, size: size),
                                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .darkAqua)
    controller.view.frame = NSRect(origin: .zero, size: size)
    window.contentViewController = controller
    window.setContentSize(size)
    try HiddenWindows.show(window, placement)
    window.layoutIfNeeded()
    return window
}

/// Made-up sidebar data. The paths are text only.
enum Fixture {
    static let home = URL(fileURLWithPath: "/Users/tester", isDirectory: true)
    static let projects = URL(fileURLWithPath: "/Users/tester/Projects", isDirectory: true)
    static let applications = URL(fileURLWithPath: "/Applications", isDirectory: true)
    static let notes = URL(fileURLWithPath: "/Users/tester/Notes.txt", isDirectory: false)
    static let stickURL = URL(fileURLWithPath: "/Volumes/Stick", isDirectory: true)
    static let secondURL = URL(fileURLWithPath: "/Volumes/Second", isDirectory: true)
    static let shareURL = URL(fileURLWithPath: "/Volumes/Share", isDirectory: true)

    static let startup = Volume(url: URL(fileURLWithPath: "/", isDirectory: true), name: "Startup", isInternal: true, isRootFileSystem: true)
    static let stick = Volume(url: stickURL, name: "Stick", isEjectable: true, isRemovable: true, isInternal: false)
    static let second = Volume(url: secondURL, name: "Second", isEjectable: true, isRemovable: true, isInternal: false)
    static let share = Volume(url: shareURL, name: "Share", isLocal: false)

    static let recents = SidebarItem(id: "recents", title: "Recents", kind: .recents)
    static let shared = SidebarItem(id: "shared", title: "Shared", kind: .shared)
    static let projectsRow = SidebarItem(id: "favorite:1", title: "Projects", kind: .folder(projects), url: projects)
    static let applicationsRow = SidebarItem(id: "favorite:2", title: "Applications", kind: .folder(applications), url: applications)
    static let notesRow = SidebarItem(id: "favorite:3", title: "Notes.txt", kind: .file(notes), url: notes)
    static let goneRow = SidebarItem(id: "favorite:4", title: "Gone", kind: .unresolved)
    static let iCloudRow = SidebarItem(id: "location:icloud", title: "iCloud Drive", kind: .iCloudDrive)
    static let homeRow = SidebarItem(id: "location:home", title: "tester", kind: .home, url: home)
    static let computerRow = SidebarItem(id: "location:computer", title: "Computer", kind: .computer)
    static let startupRow = SidebarItem(id: "volume:/", title: "Startup", kind: .volume(startup.url, ejectable: false), url: startup.url)
    static let stickRow = SidebarItem(id: "volume:/Volumes/Stick", title: "Stick", kind: .volume(stickURL, ejectable: true), url: stickURL)
    static let secondRow = SidebarItem(id: "volume:/Volumes/Second", title: "Second", kind: .volume(secondURL, ejectable: true), url: secondURL)
    static let networkRow = SidebarItem(id: "location:network", title: "Network", kind: .network)
    static let airDropRow = SidebarItem(id: "location:airdrop", title: "AirDrop", kind: .airDrop)
    static let trashRow = SidebarItem(id: "location:trash", title: "Trash", kind: .trash)
    static let redRow = SidebarItem(id: "tag:Red", title: "Red", kind: .tag(name: "Red", colorIndex: 6))
    static let workRow = SidebarItem(id: "tag:Work", title: "Work", kind: .tag(name: "Work", colorIndex: 0))
    static let allTagsRow = SidebarItem(id: "all-tags", title: "All Tags…", kind: .allTags)

    /// Finder's whole tag list in the fixtures: two of the four tags are kept out of the sidebar.
    static let allTags = [
        SidebarTag(name: "Red", colorIndex: 6),
        SidebarTag(name: "Later", colorIndex: 4, isVisible: false),
        SidebarTag(name: "Work", colorIndex: 0),
        SidebarTag(name: "Archive", colorIndex: 3, isVisible: false),
    ]

    static let favorites = [projectsRow, applicationsRow, notesRow, goneRow]
    static let locations = [iCloudRow, homeRow, computerRow, startupRow, stickRow, networkRow, airDropRow, trashRow]
    static let tags = [redRow, workRow, allTagsRow]

    /// The sidebar as Finder orders it: Recents and Shared, Favorites, Locations, Tags.
    static func snapshot(favorites: [SidebarItem] = favorites, locations: [SidebarItem] = locations,
                         tags: [SidebarItem] = tags) -> SidebarSnapshot {
        SidebarSnapshot(sections: [
            SidebarSection(kind: .top, title: nil, items: [recents, shared]),
            SidebarSection(kind: .favorites, title: "Favorites", items: favorites),
            SidebarSection(kind: .locations, title: "Locations", items: locations),
            SidebarSection(kind: .tags, title: "Tags", items: tags),
        ])
    }
}
