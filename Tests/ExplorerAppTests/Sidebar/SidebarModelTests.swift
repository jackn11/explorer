import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

/// The live sidebar contents on a real `SidebarStore` whose lists and volumes are stand-ins: several
/// listeners, Finder's whole tag list, and the check for missed changes when Explorer becomes active.
@Suite struct SidebarModelTests {
    /// Stands in for Finder's lists: the test decides what each holds and when a change is announced.
    private nonisolated final class StubLists: SidebarListSource, @unchecked Sendable {
        // `@unchecked Sendable`: every property is read and written under `lock`.
        private let lock = NSLock()
        private var contents: [SidebarListKind: SidebarListContents] = [
            .favorites: SidebarListContents(seed: 1, entries: []),
            .locations: SidebarListContents(seed: 1, entries: []),
        ]
        private var handler: (@Sendable () -> Void)?

        func set(_ kind: SidebarListKind, _ new: SidebarListContents) {
            lock.withLock { contents[kind] = new }
        }

        func announceChange() {
            lock.withLock { handler }?()
        }

        func read(_ kind: SidebarListKind) -> SidebarListContents? { lock.withLock { contents[kind] } }
        func seed(of kind: SidebarListKind) -> UInt32? { lock.withLock { contents[kind]?.seed } }

        @MainActor func setChangeHandler(_ handler: (@Sendable () -> Void)?) {
            lock.withLock { self.handler = handler }
        }
    }

    @MainActor private final class StubVolumes: VolumeProviding {
        let volumes: [Volume] = [Fixture.startup]
        func addChangeHandler(_ handler: @escaping @MainActor ([Volume]) -> Void) -> VolumeChangeToken { VolumeChangeToken() }
        func removeChangeHandler(_ token: VolumeChangeToken) {}
    }

    /// Finder's tag list as the test wants it read; what is read can be changed between reads.
    private nonisolated final class TagFile: @unchecked Sendable {
        // `@unchecked Sendable`: `tags` is read and written under `lock`.
        private let lock = NSLock()
        private var tags: [SidebarTag]

        init(_ tags: [SidebarTag]) { self.tags = tags }
        func set(_ new: [SidebarTag]) { lock.withLock { tags = new } }
        func read() -> [SidebarTag] { lock.withLock { tags } }
    }

    private struct Rig {
        let lists: StubLists
        let tags: TagFile
        let center: NotificationCenter
        let model: SidebarModel
        let scratch: ScratchFolder
    }

    private func entry(_ id: UInt32, _ path: String) -> SidebarListEntry {
        SidebarListEntry(id: id, name: (path as NSString).lastPathComponent, url: URL(fileURLWithPath: path, isDirectory: true))
    }

    private func makeRig() throws -> Rig {
        let lists = StubLists()
        lists.set(.favorites, SidebarListContents(seed: 1, entries: [entry(1, "/Users/tester/Projects")]))
        let tags = TagFile(Fixture.allTags)
        // The store looks for Finder's tag file in a folder of the test's own, which has none: it then
        // lists the seven standard tags.
        let scratch = try ScratchFolder()
        let store = SidebarStore(lists: lists, volumes: StubVolumes(), tagsFolder: scratch.url, home: Fixture.home,
                                 standardLabels: { ["None", "Gray", "Green", "Purple", "Blue", "Yellow", "Red", "Orange"] })
        let center = NotificationCenter()
        let model = SidebarModel(store: store, activation: center, standardLabels: { [] }, readTags: { _ in tags.read() })
        return Rig(lists: lists, tags: tags, center: center, model: model, scratch: scratch)
    }

    private final class Counter {
        var count = 0
    }

    private func favourites(_ model: SidebarModel) -> [String] {
        model.snapshot.section(.favorites)?.items.map(\.title) ?? []
    }

    @Test func everyListenerHearsOfTheFirstReadAndOfChanges() async throws {
        let rig = try makeRig()
        let first = Counter(), second = Counter()
        rig.model.observe(first) { first.count += 1 }
        rig.model.observe(second) { second.count += 1 }
        #expect(rig.model.snapshot.sections.isEmpty)

        rig.model.start()
        #expect(await HiddenWindows.waitUntil(10) { favourites(rig.model) == ["Projects"] && rig.model.allTags == Fixture.allTags })
        #expect(first.count >= 1)
        #expect(first.count == second.count)
        // The store's own snapshot holds only the tags Finder shows (here the standard seven).
        #expect(rig.model.snapshot.section(.tags)?.items.count == 8)

        // Finder's Favorites change and the system announces it.
        let before = first.count
        rig.lists.set(.favorites, SidebarListContents(seed: 2, entries: [entry(1, "/Users/tester/Projects"), entry(2, "/Users/tester/Music")]))
        rig.lists.announceChange()
        #expect(await HiddenWindows.waitUntil(10) { favourites(rig.model) == ["Projects", "Music"] })
        #expect(first.count > before)
        #expect(first.count == second.count)
    }

    @Test func aListenerThatIsGoneIsNotCalled() async throws {
        let rig = try makeRig()
        var gone: Counter? = Counter()
        let calls = Counter()
        rig.model.observe(try #require(gone)) { calls.count += 1 }
        gone = nil
        rig.model.start()
        #expect(await HiddenWindows.waitUntil(10) { favourites(rig.model) == ["Projects"] })
        await rig.model.waitForTags()
        #expect(calls.count == 0)
    }

    @Test func becomingActiveChecksTheListsForChangesNobodyAnnounced() async throws {
        let rig = try makeRig()
        rig.model.start()
        #expect(await HiddenWindows.waitUntil(10) { favourites(rig.model) == ["Projects"] })
        await rig.model.waitForTags()

        // Finder's list changes (its change counter moves), but no notification arrives.
        rig.lists.set(.favorites, SidebarListContents(seed: 7, entries: [entry(3, "/Users/tester/Papers")]))
        await HiddenWindows.settle(0.2)
        #expect(favourites(rig.model) == ["Projects"])

        // Explorer becomes the active app: the store compares the counters and reads again.
        rig.center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(await HiddenWindows.waitUntil(10) { favourites(rig.model) == ["Papers"] })
    }

    @Test func becomingActiveReadsTheTagListAgain() async throws {
        let rig = try makeRig()
        rig.model.start()
        // Both first reads are in: the sidebar's and the tag list's.
        #expect(await HiddenWindows.waitUntil(10) { favourites(rig.model) == ["Projects"] && rig.model.allTags == Fixture.allTags })
        await rig.model.waitForTags()
        let reads = rig.model.tagReadCount
        let listener = Counter()
        rig.model.observe(listener) { listener.count += 1 }

        // A hidden tag is recoloured in Finder Settings: the sidebar's own rows do not change.
        var changed = Fixture.allTags
        changed[1].colorIndex = 2
        rig.tags.set(changed)
        rig.center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(await HiddenWindows.waitUntil(10) { rig.model.allTags == changed })
        #expect(rig.model.tagReadCount > reads)
        #expect(listener.count == 1)

        // Nothing changed: read again, but nobody is told.
        rig.center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        await rig.model.waitForTags()
        await HiddenWindows.settle(0.1)
        #expect(listener.count == 1)
    }
}
