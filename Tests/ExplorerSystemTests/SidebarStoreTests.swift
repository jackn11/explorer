import Foundation
import Testing
@testable import ExplorerSystem

/// The live sidebar, on stand-ins for Finder's lists and for the volumes, with the tag file in a scratch
/// folder. Finder's own lists are not touched here (the one test that reads them is in SharedFileListTests).
@MainActor
@Suite struct SidebarStoreTests {
    /// A store on stand-ins, with everything it reported collected.
    private struct Setup {
        let lists: FakeLists
        let volumes: FakeVolumes
        let folder: TestFolder
        let store: SidebarStore
        let reported: Collected<SidebarSnapshot>
    }

    private func makeStore(favorites: SidebarListContents? = SidebarListContents(seed: 1, entries: [Sample.folder(11, "/Applications")]),
                           locations: SidebarListContents? = Sample.locations(),
                           volumes: [Volume] = [Sample.startupDisk]) throws -> Setup {
        let lists = FakeLists(favorites: favorites, locations: locations)
        let fakeVolumes = FakeVolumes(volumes)
        let folder = try TestFolder()
        let store = SidebarStore(lists: lists, volumes: fakeVolumes, tagsFolder: folder.url, home: Sample.home,
                                 standardLabels: { Sample.labels })
        let reported = Collected<SidebarSnapshot>()
        store.onChange = { reported.add($0) }
        return Setup(lists: lists, volumes: fakeVolumes, folder: folder, store: store, reported: reported)
    }

    @Test func nothingIsReadBeforeStart() throws {
        let setup = try makeStore()
        defer { setup.folder.remove() }
        #expect(setup.store.snapshot.sections.isEmpty)
        #expect(!setup.store.hasLoaded)
        #expect(setup.lists.readCount == 0)
        #expect(!setup.lists.isObserved)
        #expect(setup.volumes.handlerCount == 0)
    }

    @Test func startReadsEverythingAndReportsIt() async throws {
        let setup = try makeStore()
        defer { setup.folder.remove() }
        setup.store.start()
        #expect(await waitUntil { setup.reported.count == 1 })
        let snapshot = try #require(setup.reported.last)
        #expect(snapshot == setup.store.snapshot)
        #expect(setup.store.hasLoaded)
        #expect(snapshot.sections.map(\.kind) == [.top, .favorites, .locations, .tags])
        #expect(snapshot.titles(.top) == ["Recents", "Shared"])
        #expect(snapshot.titles(.favorites) == ["Applications"])
        #expect(snapshot.titles(.locations) == ["iCloud Drive", "tester", "Startup", "AirDrop", "Network", "Trash"])
        // No tag file in the scratch folder: the seven standard labels, then All Tags….
        #expect(snapshot.titles(.tags) == ["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Gray", "All Tags…"])
        #expect(setup.lists.isObserved)
        #expect(setup.volumes.handlerCount == 1)
        setup.store.stop()
    }

    @Test func aChangeAnnouncedByTheListGivesANewSnapshot() async throws {
        let setup = try makeStore()
        defer { setup.folder.remove() }
        setup.store.start()
        #expect(await waitUntil { setup.reported.count == 1 })

        setup.lists.set(.favorites, SidebarListContents(seed: 2, entries: [
            Sample.folder(11, "/Applications"), Sample.folder(12, "/Users/tester/Downloads"),
        ]))
        setup.lists.announceChange()
        #expect(await waitUntil { setup.reported.count == 2 })
        #expect(setup.reported.last?.titles(.favorites) == ["Applications", "Downloads"])
        #expect(setup.store.snapshot.titles(.favorites) == ["Applications", "Downloads"])
        setup.store.stop()
    }

    @Test func anAnnouncedChangeThatChangesNothingIsNotReported() async throws {
        let setup = try makeStore()
        defer { setup.folder.remove() }
        setup.store.start()
        #expect(await waitUntil { setup.reported.count == 1 })
        let reads = setup.store.reloadCount
        setup.lists.announceChange()
        #expect(await waitUntil { setup.store.reloadCount > reads })
        await settle()
        #expect(setup.reported.count == 1)
        setup.store.stop()
    }

    @Test func aChangedSeedAtActivationGivesANewSnapshot() async throws {
        let setup = try makeStore()
        defer { setup.folder.remove() }
        setup.store.start()
        #expect(await waitUntil { setup.reported.count == 1 })

        // The list changed while Explorer was in the background and no change was announced.
        setup.lists.set(.locations, Sample.locations(seed: 7, switches: [FinderListNames.showsShared: false]))
        await settle()
        #expect(setup.reported.count == 1)

        setup.store.applicationDidBecomeActive()
        #expect(await waitUntil { setup.reported.count == 2 })
        #expect(setup.reported.last?.titles(.top) == ["Recents"])
        setup.store.stop()
    }

    @Test func unchangedSeedsAtActivationMeanNoRead() async throws {
        let setup = try makeStore()
        defer { setup.folder.remove() }
        setup.store.start()
        #expect(await waitUntil { setup.reported.count == 1 })
        let reads = setup.lists.readCount
        #expect(await setup.store.reloadIfListsChanged() == false)
        #expect(setup.lists.readCount == reads)
        #expect(setup.reported.count == 1)

        // A changed seed on either list is enough.
        setup.lists.set(.favorites, SidebarListContents(seed: 5, entries: []))
        #expect(await setup.store.reloadIfListsChanged() == true)
        #expect(setup.lists.readCount > reads)
        #expect(setup.reported.last?.titles(.favorites) == [])
        #expect(await setup.store.reloadIfListsChanged() == false)
        setup.store.stop()
    }

    @Test func mountingAndUnmountingGiveNewSnapshots() async throws {
        let setup = try makeStore()
        defer { setup.folder.remove() }
        setup.store.start()
        #expect(await waitUntil { setup.reported.count == 1 })

        setup.volumes.set([Sample.startupDisk, Sample.stick])
        // Shown at once, from what is already known.
        #expect(setup.reported.count == 2)
        #expect(setup.store.snapshot.titles(.locations) == ["iCloud Drive", "tester", "Startup", "Stick", "AirDrop", "Network", "Trash"])
        #expect(setup.store.snapshot.section(.locations)?.items[3].kind
            == .volume(URL(fileURLWithPath: "/Volumes/Stick", isDirectory: true), ejectable: true))
        // And the lists are read again, since which of their entries resolve depends on what is mounted.
        let reads = setup.store.reloadCount
        #expect(await waitUntil { setup.store.reloadCount > reads })

        setup.volumes.set([Sample.startupDisk])
        #expect(setup.reported.count == 3)
        #expect(setup.store.snapshot.titles(.locations) == ["iCloud Drive", "tester", "Startup", "AirDrop", "Network", "Trash"])
        setup.store.stop()
    }

    @Test func rewritingTheTagFileGivesANewSnapshot() async throws {
        let setup = try makeStore()
        defer { setup.folder.remove() }
        try TagArchive.write([TagArchive.item("Urgent", label: 6), TagArchive.item("Later", label: 4, showing: false)], to: setup.folder.url)
        setup.store.start()
        #expect(await waitUntil { setup.reported.count == 1 })
        #expect(setup.store.snapshot.kinds(.tags) == [.tag(name: "Urgent", colorIndex: 6), .allTags])

        try TagArchive.write([TagArchive.item("Urgent", label: 6), TagArchive.item("Later", label: 4), TagArchive.item("Plain")], to: setup.folder.url)
        #expect(await waitUntil { setup.reported.count == 2 })
        #expect(setup.store.snapshot.kinds(.tags)
            == [.tag(name: "Urgent", colorIndex: 6), .tag(name: "Later", colorIndex: 4), .tag(name: "Plain", colorIndex: 0), .allTags])

        // A file that cannot be understood: back to the standard labels.
        try Data("damaged".utf8).write(to: setup.folder.url.appendingPathComponent(SidebarTags.fileName), options: .atomic)
        #expect(await waitUntil { setup.reported.count == 3 })
        #expect(setup.store.snapshot.titles(.tags) == ["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Gray", "All Tags…"])
        setup.store.stop()
    }

    @Test func theTagFileIsWatchedOnceItsFolderCanBeOpened() async throws {
        // As before Full Disk Access is granted: the folder cannot be opened, so nothing is watched.
        let lists = FakeLists()
        let outer = try TestFolder()
        defer { outer.remove() }
        let tagsFolder = outer.url.appendingPathComponent("not-yet", isDirectory: true)
        let store = SidebarStore(lists: lists, volumes: FakeVolumes(), tagsFolder: tagsFolder, home: Sample.home,
                                 standardLabels: { Sample.labels })
        let reported = Collected<SidebarSnapshot>()
        store.onChange = { reported.add($0) }
        store.start()
        #expect(await waitUntil { reported.count == 1 })
        #expect(store.snapshot.titles(.tags).count == 8)

        // The folder becomes readable; the next activation takes it up.
        try FileManager.default.createDirectory(at: tagsFolder, withIntermediateDirectories: true)
        try TagArchive.write([TagArchive.item("Found", label: 3)], to: tagsFolder)
        #expect(await store.reloadIfListsChanged() == true)
        #expect(store.snapshot.kinds(.tags) == [.tag(name: "Found", colorIndex: 3), .allTags])
        // And from then on the file is watched.
        try TagArchive.write([TagArchive.item("Found", label: 3), TagArchive.item("More")], to: tagsFolder)
        #expect(await waitUntil { store.snapshot.titles(.tags) == ["Found", "More", "All Tags…"] })
        store.stop()
    }

    @Test func aBurstOfChangesCostsFewReads() async throws {
        let setup = try makeStore()
        defer { setup.folder.remove() }
        setup.store.start()
        #expect(await waitUntil { setup.reported.count == 1 })
        let reads = setup.store.reloadCount
        setup.lists.set(.favorites, SidebarListContents(seed: 3, entries: []))
        for _ in 0..<50 {
            setup.lists.announceChange()
        }
        #expect(await waitUntil { setup.reported.count == 2 })
        await settle()
        // Fifty announcements, but each read answers every request made before it began.
        #expect(setup.store.reloadCount - reads < 25)
        #expect(setup.reported.count == 2)
        setup.store.stop()
    }

    @Test func stopEndsDelivery() async throws {
        let setup = try makeStore()
        defer { setup.folder.remove() }
        setup.store.start()
        #expect(await waitUntil { setup.reported.count == 1 })
        setup.store.stop()
        #expect(!setup.lists.isObserved)
        #expect(setup.volumes.handlerCount == 0)

        setup.lists.set(.favorites, SidebarListContents(seed: 9, entries: []))
        setup.lists.announceChange()
        setup.volumes.set([Sample.startupDisk, Sample.stick])
        try TagArchive.write([TagArchive.item("Late")], to: setup.folder.url)
        await settle(.milliseconds(300))
        #expect(setup.reported.count == 1)

        // An explicit read still works, and start() resumes observing.
        let snapshot = await setup.store.reload()
        #expect(snapshot.titles(.favorites) == [])
        #expect(snapshot.titles(.tags) == ["Late", "All Tags…"])
        #expect(setup.reported.count == 2)
        setup.store.start()
        #expect(setup.lists.isObserved)
        setup.store.stop()
    }

    @Test func stopDropsAReadThatWasWaitingBehindAnother() async throws {
        let setup = try makeStore()
        defer { setup.folder.remove() }
        setup.lists.gate.close()
        setup.store.start()
        // The first read is under way (held at the favourites), and a change is announced meanwhile.
        #expect(await waitUntil { setup.lists.gate.waiting == 1 })
        setup.lists.announceChange()
        await settle()
        setup.store.stop()
        setup.lists.gate.open()
        await settle()
        // The read under way finished (favourites, then locations) and was thrown away; the one that was
        // waiting behind it never ran, so nothing was reported after stop() returned.
        #expect(setup.reported.count == 0)
        #expect(setup.lists.readCount == 2)
    }

    @Test func aStoreThatIsLetGoStopsObserving() async throws {
        let lists = FakeLists()
        let volumes = FakeVolumes()
        let folder = try TestFolder()
        defer { folder.remove() }
        do {
            let store = SidebarStore(lists: lists, volumes: volumes, tagsFolder: folder.url, home: Sample.home, standardLabels: { Sample.labels })
            store.start()
            await store.reload()
            #expect(lists.isObserved)
            #expect(volumes.handlerCount == 1)
        }
        #expect(await waitUntil { !lists.isObserved && volumes.handlerCount == 0 })
    }

    @Test func listsThatCannotBeReadStillGiveASidebar() async throws {
        let setup = try makeStore(favorites: nil, locations: nil, volumes: [Sample.startupDisk, Sample.stick])
        defer { setup.folder.remove() }
        let snapshot = await setup.store.reload()
        #expect(snapshot.titles(.top) == ["Recents", "Shared"])
        #expect(snapshot.titles(.favorites) == [])
        #expect(snapshot.titles(.locations) == ["tester", "Startup", "Stick"])
        #expect(snapshot.titles(.tags).last == "All Tags…")
        // Nothing to compare seeds with: activation does not read again.
        #expect(await setup.store.reloadIfListsChanged() == false)
    }
}
