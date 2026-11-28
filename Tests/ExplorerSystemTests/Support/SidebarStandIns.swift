import Foundation
@testable import ExplorerSystem

/// Stand-in for Finder's lists: the test decides what each list holds, and when a change is announced.
final class FakeLists: SidebarListSource, @unchecked Sendable {
    // `@unchecked Sendable`: every property below is read and written under `lock`.
    private let lock = NSLock()
    private var contents: [SidebarListKind: SidebarListContents] = [:]
    private var handler: (@Sendable () -> Void)?
    private var reads = 0
    /// Closed by a test that needs a read to be under way; open otherwise.
    let gate = Gate()

    init(favorites: SidebarListContents? = SidebarListContents(seed: 1, entries: []),
         locations: SidebarListContents? = SidebarListContents(seed: 1, entries: [])) {
        contents[.favorites] = favorites
        contents[.locations] = locations
    }

    /// Replaces what a list holds (nil: the list cannot be read). Announces nothing.
    func set(_ kind: SidebarListKind, _ new: SidebarListContents?) {
        lock.withLock { contents[kind] = new }
    }

    /// Announces a change the way the system does: from whatever thread it happens to be on.
    func announceChange() {
        let current = lock.withLock { handler }
        DispatchQueue.global().async {
            current?()
        }
    }

    var readCount: Int { lock.withLock { reads } }
    var isObserved: Bool { lock.withLock { handler != nil } }

    func read(_ kind: SidebarListKind) -> SidebarListContents? {
        gate.pass()
        return lock.withLock {
            reads += 1
            return contents[kind]
        }
    }

    func seed(of kind: SidebarListKind) -> UInt32? {
        lock.withLock { contents[kind]?.seed }
    }

    @MainActor
    func setChangeHandler(_ handler: (@Sendable () -> Void)?) {
        lock.withLock { self.handler = handler }
    }
}

/// Stand-in for the volume monitor: the test sets the volumes.
@MainActor
final class FakeVolumes: VolumeProviding {
    private(set) var volumes: [Volume]
    private var handlers: [VolumeChangeToken: @MainActor ([Volume]) -> Void] = [:]

    init(_ volumes: [Volume] = []) {
        self.volumes = volumes
    }

    var handlerCount: Int { handlers.count }

    func set(_ new: [Volume]) {
        volumes = new
        for handler in handlers.values {
            handler(new)
        }
    }

    @discardableResult
    func addChangeHandler(_ handler: @escaping @MainActor ([Volume]) -> Void) -> VolumeChangeToken {
        let token = VolumeChangeToken()
        handlers[token] = handler
        return token
    }

    func removeChangeHandler(_ token: VolumeChangeToken) {
        handlers[token] = nil
    }
}

/// Made-up list entries for the sidebar tests.
extension Sample {
    static let home = URL(fileURLWithPath: "/Users/tester", isDirectory: true)
    static let labels = ["None", "Gray", "Green", "Purple", "Blue", "Yellow", "Red", "Orange"]

    static func folder(_ id: UInt32, _ path: String, name: String? = nil) -> SidebarListEntry {
        SidebarListEntry(id: id, name: name ?? (path as NSString).lastPathComponent, url: URL(fileURLWithPath: path, isDirectory: true))
    }

    static func special(_ id: UInt32, _ url: String, identifier: String? = nil, name: String = "") -> SidebarListEntry {
        SidebarListEntry(id: id, name: name, url: URL(string: url), specialIdentifier: identifier)
    }

    /// The Locations list as it reads on macOS 27.0: AirDrop, the Remote Disc placeholder, Trash, iCloud
    /// Drive, the home folder and the startup disk, in the list's own order (not the order Finder shows).
    static func locations(seed: UInt32 = 1, switches: [String: Bool] = [:], extra: [SidebarListEntry] = []) -> SidebarListContents {
        SidebarListContents(seed: seed, entries: [
            special(1, "nwnode://domain-AirDrop", identifier: FinderListNames.airDropItem),
            special(2, "com-apple-sfl://com.apple.LSSharedFileList.IsRemoteDisc", identifier: FinderListNames.remoteDiscItem),
            special(3, "x-finder:Trash", identifier: FinderListNames.trashItem, name: "T"),
            special(4, "x-apple-finder:icloud", identifier: FinderListNames.iCloudDriveItem, name: "iCloud"),
            SidebarListEntry(id: 5, name: "tester", url: home, specialIdentifier: FinderListNames.homeItem),
            folder(6, "/", name: "Startup"),
        ] + extra, switches: switches)
    }
}

extension SidebarSnapshot {
    /// The titles of one section's rows, in order.
    func titles(_ kind: SidebarSection.Kind) -> [String] {
        section(kind)?.items.map(\.title) ?? []
    }

    /// The kinds of one section's rows, in order.
    func kinds(_ kind: SidebarSection.Kind) -> [SidebarItem.Kind] {
        section(kind)?.items.map(\.kind) ?? []
    }
}
