import Foundation
import Testing
@testable import ExplorerSystem

/// The sidebar's rules, on made-up list entries and volumes.
@Suite struct SidebarBuilderTests {
    private func build(favorites: SidebarListContents? = SidebarListContents(seed: 1, entries: []),
                       locations: SidebarListContents? = Sample.locations(),
                       volumes: [Volume] = [Sample.startupDisk],
                       tags: [SidebarTag] = []) -> SidebarSnapshot {
        SidebarBuilder.snapshot(favorites: favorites, locations: locations, volumes: volumes, tags: tags, home: Sample.home)
    }

    // MARK: Sections

    /// A cloud service's folder (OneDrive, Dropbox: `~/Library/CloudStorage`) is a row under Locations,
    /// after the disks and before AirDrop, Network and the Trash.
    @Test func cloudServicesFoldersAreRowsUnderLocations() {
        let drive = CloudStorageFolder(name: "OneDrive", url: URL(fileURLWithPath: "/Users/tester/Library/CloudStorage/OneDrive-Personal", isDirectory: true))
        let snapshot = SidebarBuilder.snapshot(favorites: SidebarListContents(seed: 1, entries: []), locations: Sample.locations(),
                                               volumes: [Sample.startupDisk], tags: [], home: Sample.home, cloud: [drive])
        let rows = snapshot.section(.locations)?.items ?? []
        let cloud = rows.first { $0.id.hasPrefix("cloud:") }
        #expect(cloud?.title == "OneDrive")
        #expect(cloud?.kind == .folder(drive.url))
        // After every disk.
        let index = rows.firstIndex { $0.id.hasPrefix("cloud:") } ?? -1
        let lastDisk = rows.lastIndex { if case .volume = $0.kind { return true } else { return false } } ?? -1
        #expect(index > lastDisk)
        if let trash = rows.firstIndex(where: { $0.kind == .trash }) { #expect(index < trash) }
        // None: no row.
        #expect(!(build().section(.locations)?.items ?? []).contains { $0.id.hasPrefix("cloud:") })
    }

    /// The folders are read from the home folder given: one row per folder, by name; files and hidden
    /// entries are not rows, and a home without the folder has none.
    @Test func theCloudFoldersOfAHomeAreItsFoldersThereByName() throws {
        let home = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(CloudStorageFolders.read(home: home).isEmpty)
        let storage = CloudStorageFolders.folder(home: home)
        try FileManager.default.createDirectory(at: storage.appendingPathComponent("Dropbox"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: storage.appendingPathComponent("Box-Work"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: storage.appendingPathComponent(".hidden"), withIntermediateDirectories: true)
        try Data().write(to: storage.appendingPathComponent("a file"))
        let found = CloudStorageFolders.read(home: home)
        #expect(found.map(\.name) == ["Box-Work", "Dropbox"])
        #expect(found.allSatisfy { $0.url.path.hasPrefix(storage.resolvingSymlinksInPath().path) || $0.url.path.hasPrefix(storage.path) })
    }

    @Test func sectionsComeInFindersOrderWithFindersTitles() {
        let snapshot = build()
        #expect(snapshot.sections.map(\.kind) == [.top, .favorites, .locations, .tags])
        #expect(snapshot.sections.map(\.title) == [nil, "Favorites", "Locations", "Tags"])
        #expect(snapshot.section(.top)?.id == .top)
    }

    @Test func recentsAndSharedLeadWithoutAHeading() {
        let snapshot = build()
        #expect(snapshot.kinds(.top) == [.recents, .shared])
        #expect(snapshot.titles(.top) == ["Recents", "Shared"])
        #expect(snapshot.section(.top)?.items.map(\.id) == ["recents", "shared"])
        #expect(snapshot.section(.top)?.items.allSatisfy { $0.url == nil } == true)
    }

    @Test func sharedFollowsItsSwitchWhereverItIsStored() {
        let off = [FinderListNames.showsShared: false]
        let on = [FinderListNames.showsShared: true]
        #expect(build(locations: Sample.locations(switches: off)).kinds(.top) == [.recents])
        #expect(build(favorites: SidebarListContents(seed: 1, entries: [], switches: off)).kinds(.top) == [.recents])
        #expect(build(favorites: SidebarListContents(seed: 1, entries: [], switches: on),
                      locations: Sample.locations(switches: on)).kinds(.top) == [.recents, .shared])
        // One list saying no is enough, whatever the other says.
        #expect(build(favorites: SidebarListContents(seed: 1, entries: [], switches: on),
                      locations: Sample.locations(switches: off)).kinds(.top) == [.recents])
    }

    // MARK: Favorites

    @Test func favoritesKeepTheListsOrderAndNames() {
        let favorites = SidebarListContents(seed: 9, entries: [
            Sample.folder(11, "/Applications"),
            Sample.folder(12, "/Users/tester/Desktop"),
            Sample.folder(13, "/Users/tester/Projects/Big Idea", name: "Idea"),
        ])
        let snapshot = build(favorites: favorites)
        #expect(snapshot.titles(.favorites) == ["Applications", "Desktop", "Idea"])
        #expect(snapshot.kinds(.favorites) == [
            .folder(URL(fileURLWithPath: "/Applications", isDirectory: true)),
            .folder(URL(fileURLWithPath: "/Users/tester/Desktop", isDirectory: true)),
            .folder(URL(fileURLWithPath: "/Users/tester/Projects/Big Idea", isDirectory: true)),
        ])
        #expect(snapshot.section(.favorites)?.items.map(\.id) == ["favorite:11", "favorite:12", "favorite:13"])
        #expect(snapshot.section(.favorites)?.items.map { $0.url?.path } == ["/Applications", "/Users/tester/Desktop", "/Users/tester/Projects/Big Idea"])
    }

    @Test func anUnresolvedFavoriteIsKeptAndMarked() {
        let favorites = SidebarListContents(seed: 1, entries: [
            Sample.folder(1, "/Applications"),
            SidebarListEntry(id: 2, name: "On The Stick", url: nil),
            Sample.folder(3, "/Users/tester/Documents"),
        ])
        let items = build(favorites: favorites).section(.favorites)?.items ?? []
        #expect(items.map(\.title) == ["Applications", "On The Stick", "Documents"])
        #expect(items[1].kind == .unresolved)
        #expect(items[1].url == nil)
        #expect(items[1].id == "favorite:2")
    }

    @Test func aFavoriteOfAKindExplorerDoesNotKnowIsKeptAndMarkedToo() {
        let favorites = SidebarListContents(seed: 1, entries: [
            Sample.special(1, "smb://server.example/share", name: "Team Share"),
            Sample.special(2, "x-something-new:place", name: ""),      // nothing to show: no row
            SidebarListEntry(id: 3, name: "", url: nil),               // likewise
            Sample.folder(4, "/Applications"),
        ])
        let items = build(favorites: favorites).section(.favorites)?.items ?? []
        #expect(items.map(\.title) == ["Team Share", "Applications"])
        #expect(items.first?.kind == .unresolved)
        #expect(items.first?.url == nil)
    }

    @Test func favoritesThatAreFilesOrTheHomeFolder() {
        let favorites = SidebarListContents(seed: 1, entries: [
            SidebarListEntry(id: 1, name: "Notes.txt", url: URL(fileURLWithPath: "/Users/tester/Notes.txt", isDirectory: false)),
            SidebarListEntry(id: 2, name: "tester", url: Sample.home),
            SidebarListEntry(id: 3, name: "", url: URL(fileURLWithPath: "/Users/tester/Music", isDirectory: true)),
        ])
        let items = build(favorites: favorites).section(.favorites)?.items ?? []
        #expect(items.map(\.kind) == [
            .file(URL(fileURLWithPath: "/Users/tester/Notes.txt", isDirectory: false)),
            .home,
            .folder(URL(fileURLWithPath: "/Users/tester/Music", isDirectory: true)),
        ])
        // An entry without a name of its own is named after its folder.
        #expect(items.map(\.title) == ["Notes.txt", "tester", "Music"])
    }

    @Test func aFavoriteThatIsAnAppIsAFileToOpenNotAFolderToBrowse() {
        let app = URL(fileURLWithPath: "/Applications/Tool.app", isDirectory: true)
        let favorites = SidebarListContents(seed: 1, entries: [
            SidebarListEntry(id: 1, name: "Tool", url: app, isPackage: true),
            SidebarListEntry(id: 2, name: "Apps", url: URL(fileURLWithPath: "/Applications", isDirectory: true)),
        ])
        let items = build(favorites: favorites).section(.favorites)?.items ?? []
        #expect(items.map(\.kind) == [.file(app), .folder(URL(fileURLWithPath: "/Applications", isDirectory: true))])
    }

    @Test func specialEntriesAmongTheFavorites() {
        // Special entries may sit among the favourites too (older Finders are said to have kept AirDrop
        // and Recents there).
        let favorites = SidebarListContents(seed: 1, entries: [
            Sample.special(1, "nwnode://domain-AirDrop"),
            Sample.folder(2, "/System/Library/CoreServices/Finder.app/Contents/Resources/MyLibraries/myDocuments.cannedSearch", name: "Recents"),
            Sample.folder(3, "/System/Library/CoreServices/Finder.app/Contents/Resources/MyLibraries/SharedDocuments.cannedSearch", name: "Shared"),
            Sample.special(4, "com-apple-sfl://com.apple.LSSharedFileList.IsComputer"),
            Sample.special(5, "x-something-new:place"),
            Sample.special(6, "x-finder:Trash"),
            Sample.special(7, "x-apple-finder:icloud"),
            Sample.special(8, "x-finder:Computer"),
            Sample.special(9, "x-finder:Network"),
            Sample.folder(10, "/Applications"),
        ])
        let snapshot = build(favorites: favorites)
        // The canned searches are the top rows, not second copies; placeholders and unknown kinds are no rows.
        #expect(snapshot.kinds(.favorites) == [.airDrop, .trash, .iCloudDrive, .computer, .network,
                                               .folder(URL(fileURLWithPath: "/Applications", isDirectory: true))])
        #expect(snapshot.titles(.favorites) == ["AirDrop", "Trash", "iCloud Drive", "Computer", "Network", "Applications"])
        #expect(snapshot.kinds(.top) == [.recents, .shared])
    }

    // MARK: Locations

    @Test func locationsFollowFindersOrderNotTheLists() {
        let snapshot = build(volumes: [Sample.startupDisk])
        #expect(snapshot.kinds(.locations) == [
            .iCloudDrive,
            .home,
            .volume(URL(fileURLWithPath: "/", isDirectory: true), ejectable: false),
            .airDrop,
            .network,
            .trash,
        ])
        // Finder's own names for the special rows, whatever the list calls them; the list's for the rest.
        #expect(snapshot.titles(.locations) == ["iCloud Drive", "tester", "Startup", "AirDrop", "Network", "Trash"])
        #expect(snapshot.section(.locations)?.items.map(\.id)
            == ["location:icloud", "location:home", "volume:/", "location:airdrop", "location:network", "location:trash"])
        #expect(snapshot.section(.locations)?.items.map { $0.url?.path } == [nil, "/Users/tester", "/", nil, nil, nil])
    }

    /// Network is not an entry of Finder's list: the row is there unless Finder's switch for it is off. On a
    /// Mac the list has neither entry nor switch and Finder shows Network between AirDrop and Trash (seen
    /// side by side, 2026-11-25); Explorer showed none.
    @Test func networkIsThereUnlessItsSwitchIsOff() {
        #expect(build(locations: Sample.locations(), volumes: []).kinds(.locations).contains(.network))
        #expect(build(locations: Sample.locations(switches: [FinderListNames.showsNetwork: true]), volumes: []).kinds(.locations).contains(.network))
        #expect(!build(locations: Sample.locations(switches: [FinderListNames.showsNetwork: false]), volumes: []).kinds(.locations).contains(.network))
        // An entry for it in the list is the same one row.
        let listed = Sample.locations(extra: [Sample.special(30, "x-finder:Network")])
        #expect(build(locations: listed, volumes: []).kinds(.locations).filter { $0 == .network }.count == 1)
        // Without the list at all, only what is known without it is shown.
        #expect(!build(locations: nil, volumes: []).kinds(.locations).contains(.network))
    }

    @Test func eachSpecialEntryMapsToItsRow() {
        // (The Network row, which is there whatever the list holds, is left aside here.)
        func rows(_ entry: SidebarListEntry) -> [SidebarItem.Kind] {
            let kinds = build(locations: SidebarListContents(seed: 1, entries: [entry]), volumes: []).kinds(.locations)
            return entry.url?.absoluteString == "x-finder:Network" ? kinds : kinds.filter { $0 != .network }
        }
        #expect(rows(Sample.special(1, "nwnode://domain-AirDrop", identifier: FinderListNames.airDropItem)) == [.airDrop])
        #expect(rows(Sample.special(1, "x-finder:Trash", identifier: FinderListNames.trashItem)) == [.trash])
        #expect(rows(Sample.special(1, "x-apple-finder:icloud", identifier: FinderListNames.iCloudDriveItem)) == [.iCloudDrive])
        #expect(rows(SidebarListEntry(id: 1, name: "tester", url: Sample.home, specialIdentifier: FinderListNames.homeItem)) == [.home])
        // The home folder is known by its identifier even when it is somewhere unusual, and by its place
        // even without the identifier.
        #expect(rows(SidebarListEntry(id: 1, name: "me", url: URL(fileURLWithPath: "/Volumes/Homes/me", isDirectory: true),
                                      specialIdentifier: FinderListNames.homeItem)) == [.home])
        #expect(rows(SidebarListEntry(id: 1, name: "tester", url: Sample.home)) == [.home])
        #expect(rows(Sample.special(1, "x-finder:Computer")) == [.computer])
        #expect(rows(Sample.special(1, "x-finder:Network")) == [.network])
    }

    @Test func placeholdersAndUnknownEntriesAreNeverRows() {
        let locations = SidebarListContents(seed: 1, entries: [
            Sample.special(1, "com-apple-sfl://com.apple.LSSharedFileList.IsComputer", identifier: FinderListNames.computerItem),
            Sample.special(2, "com-apple-sfl://com.apple.LSSharedFileList.IsICloudDrive", identifier: FinderListNames.iCloudDriveItem),
            Sample.special(3, "com-apple-sfl://com.apple.LSSharedFileList.IsRemoteDisc", identifier: FinderListNames.remoteDiscItem),
            Sample.special(4, "nwnode://domain-SomethingElse"),
            Sample.special(5, "x-apple-finder:other"),
            Sample.special(6, "x-finder:Unknown"),
            Sample.special(7, "x-finder-provider:whatever"),
            SidebarListEntry(id: 8, name: "Unmounted", url: nil),
        ])
        #expect(build(locations: locations, volumes: []).kinds(.locations) == [.network])
    }

    @Test func aSpecialRowAppearsOnce() {
        let locations = SidebarListContents(seed: 1, entries: [
            Sample.special(1, "x-finder:Trash"), Sample.special(2, "x-finder:Trash"),
            Sample.special(3, "nwnode://domain-AirDrop"), Sample.special(4, "x-finder:AirDrop"),
        ])
        #expect(build(locations: locations, volumes: []).kinds(.locations) == [.airDrop, .network, .trash])
    }

    // MARK: Volumes

    private func volumeTitles(switches: [String: Bool], extra: [SidebarListEntry] = []) -> [String] {
        let volumes = [Sample.stick, Sample.startupDisk, Sample.server, Sample.secondDisk]
        let snapshot = build(locations: Sample.locations(switches: switches, extra: extra), volumes: volumes)
        return (snapshot.section(.locations)?.items ?? []).compactMap { item in
            if case .volume = item.kind { return item.title }
            return nil
        }
    }

    @Test func volumesShowWithTheStartupDiskFirstAndEjectButtonsOnTheRest() {
        let volumes = [Sample.stick, Sample.startupDisk, Sample.server, Sample.secondDisk]
        let snapshot = build(volumes: volumes)
        #expect(snapshot.kinds(.locations) == [
            .iCloudDrive,
            .home,
            .volume(URL(fileURLWithPath: "/", isDirectory: true), ejectable: false),
            .volume(URL(fileURLWithPath: "/Volumes/Stick", isDirectory: true), ejectable: true),
            .volume(URL(fileURLWithPath: "/Volumes/Share", isDirectory: true), ejectable: true),
            .volume(URL(fileURLWithPath: "/Volumes/Second", isDirectory: true), ejectable: true),
            .airDrop,
            .network,
            .trash,
        ])
    }

    @Test func eachSwitchHidesItsKindOfVolume() {
        #expect(volumeTitles(switches: [:]) == ["Startup", "Stick", "Share", "Second"])
        #expect(volumeTitles(switches: [FinderListNames.showsHardDisks: true, FinderListNames.showsEjectableVolumes: true,
                                        FinderListNames.showsNetworkVolumes: true]) == ["Startup", "Stick", "Share", "Second"])
        // The startup disk is in the list (as on macOS 27.0), so it shows even with hard disks switched off.
        #expect(volumeTitles(switches: [FinderListNames.showsHardDisks: false]) == ["Startup", "Stick", "Share"])
        #expect(volumeTitles(switches: [FinderListNames.showsEjectableVolumes: false]) == ["Startup", "Share", "Second"])
        #expect(volumeTitles(switches: [FinderListNames.showsNetworkVolumes: false]) == ["Startup", "Stick", "Second"])
        #expect(volumeTitles(switches: [FinderListNames.showsHardDisks: false, FinderListNames.showsEjectableVolumes: false,
                                        FinderListNames.showsNetworkVolumes: false]) == ["Startup"])
    }

    @Test func aVolumeTheListNamesShowsWhateverItsSwitchSays() {
        let allOff = [FinderListNames.showsHardDisks: false, FinderListNames.showsEjectableVolumes: false,
                      FinderListNames.showsNetworkVolumes: false]
        // Listed with another spelling of the same mount point: still the same volume.
        let listed = [Sample.folder(20, "/Volumes/Stick/", name: "Stick"), Sample.folder(21, "/Volumes/Gone", name: "Gone")]
        #expect(volumeTitles(switches: allOff, extra: listed) == ["Startup", "Stick"])
    }

    @Test func aVolumeInTheListThatIsNotMountedIsNoRow() {
        let snapshot = build(locations: Sample.locations(extra: [Sample.folder(20, "/Volumes/Gone", name: "Gone")]),
                             volumes: [Sample.startupDisk])
        #expect(!snapshot.titles(.locations).contains("Gone"))
    }

    @Test func volumeKinds() {
        #expect(Sample.startupDisk.kind == .hardDisk)
        #expect(Sample.secondDisk.kind == .hardDisk)
        #expect(Sample.stick.kind == .ejectable)
        #expect(Sample.server.kind == .network)
        // A disk image: the system does not say whether it is internal.
        #expect(Volume(url: URL(fileURLWithPath: "/Volumes/Image", isDirectory: true), name: "Image", isEjectable: true,
                       isRemovable: true, isInternal: nil).kind == .ejectable)
        // An external disk that does not call itself ejectable is still not a built-in hard disk.
        #expect(Volume(url: URL(fileURLWithPath: "/Volumes/USB", isDirectory: true), name: "USB", isInternal: false).kind == .ejectable)
        #expect(!Sample.startupDisk.canBeEjected)
        #expect(Sample.secondDisk.canBeEjected && Sample.stick.canBeEjected && Sample.server.canBeEjected)
    }

    @Test func withoutTheLocationsListTheHomeFolderAndEveryVolumeShow() {
        let snapshot = build(favorites: nil, locations: nil, volumes: [Sample.stick, Sample.startupDisk])
        #expect(snapshot.kinds(.top) == [.recents, .shared])
        #expect(snapshot.kinds(.favorites).isEmpty)
        #expect(snapshot.kinds(.locations) == [
            .home,
            .volume(URL(fileURLWithPath: "/", isDirectory: true), ejectable: false),
            .volume(URL(fileURLWithPath: "/Volumes/Stick", isDirectory: true), ejectable: true),
        ])
        #expect(snapshot.titles(.locations) == ["tester", "Startup", "Stick"])
    }

    // MARK: Tags

    @Test func tagsEndWithAllTags() {
        let tags = [
            SidebarTag(name: "Urgent", colorIndex: 6),
            SidebarTag(name: "Plain", colorIndex: 0),
            SidebarTag(name: "Hidden", colorIndex: 2, isVisible: false),
            SidebarTag(name: "Later", colorIndex: 4),
        ]
        let snapshot = build(tags: tags)
        #expect(snapshot.kinds(.tags) == [
            .tag(name: "Urgent", colorIndex: 6), .tag(name: "Plain", colorIndex: 0), .tag(name: "Later", colorIndex: 4), .allTags,
        ])
        #expect(snapshot.titles(.tags) == ["Urgent", "Plain", "Later", "All Tags…"])
        #expect(snapshot.section(.tags)?.items.map(\.id) == ["tag:Urgent", "tag:Plain", "tag:Later", "all-tags"])
        #expect(build(tags: []).kinds(.tags) == [.allTags])
    }

    @Test func rowIdentifiersAreUniqueAcrossTheSidebar() {
        let favorites = SidebarListContents(seed: 1, entries: [
            SidebarListEntry(id: 1, name: "tester", url: Sample.home),
            Sample.special(2, "x-finder:Trash"),
            Sample.folder(3, "/Volumes/Stick"),
        ])
        let snapshot = build(favorites: favorites, volumes: [Sample.startupDisk, Sample.stick],
                             tags: [SidebarTag(name: "Trash", colorIndex: 0)])
        let ids = snapshot.sections.flatMap(\.items).map(\.id)
        #expect(Set(ids).count == ids.count)
    }
}
