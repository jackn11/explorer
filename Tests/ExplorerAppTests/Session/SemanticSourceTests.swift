import AppKit
import ExplorerCore
import ExplorerSearch
import ExplorerSystem
import Testing
@testable import ExplorerApp

/// A stand-in for the index of the search by meaning: what it holds and what it finds are the test's to say,
/// it notes every search and build it is asked for, and it tells whoever follows it (`changes()`) when the
/// test changes what it holds.
private nonisolated final class MeaningStandIn: SemanticSearching, @unchecked Sendable {
    // `@unchecked Sendable`: everything that changes is read and written under `lock`.
    nonisolated struct Search: Equatable {
        var words: String
        var limit: Int
        var within: [URL]?
    }

    let folders: [URL] = []
    private let lock = NSLock()
    private var held = SemanticIndexStatus()
    private var found: [SemanticMatch]
    private var asked: [Search] = []
    private var built = 0
    private var buildsWait = false
    private var listeners: [AsyncStream<SemanticIndexStatus>.Continuation] = []

    init(_ found: [SemanticMatch] = [], passages: Int = 5, building: Bool = false, closeScore: Float? = nil, model: Bool = true) {
        self.found = found
        held.files = passages > 0 ? 3 : 0
        held.passages = passages
        held.isBuilding = building
        held.revision = 1
        held.closeScore = closeScore
        held.modelAvailable = model
    }

    var searches: [Search] { lock.withLock { asked } }
    var builds: Int { lock.withLock { built } }

    func status() async -> SemanticIndexStatus { lock.withLock { held } }

    /// Makes the index: holds passages afterwards, with a new revision told to whoever follows it. Waits
    /// while the test holds builds back.
    func build(fresh: Bool, onProgress: @escaping @Sendable (SemanticIndexStatus) -> Void) async -> SemanticIndexStatus {
        lock.withLock {
            built += 1
            held.isBuilding = true
        }
        while lock.withLock({ buildsWait }) { try? await Task.sleep(for: .milliseconds(10)) }
        return change { $0.passages = 5 }
    }

    func search(_ query: String, limit: Int, within folders: [URL]?) async -> [SemanticMatch] {
        lock.withLock {
            asked.append(Search(words: query, limit: limit, within: folders))
            return found
        }
    }

    func changes() -> AsyncStream<SemanticIndexStatus> {
        let (stream, continuation) = AsyncStream.makeStream(of: SemanticIndexStatus.self)
        lock.withLock { listeners.append(continuation) }
        return stream
    }

    func holdBuilds() { lock.withLock { buildsWait = true } }
    func letBuildsGo() { lock.withLock { buildsWait = false } }

    /// What the index finds from now on, and a new revision told as the end of an update it made by itself.
    func find(_ new: [SemanticMatch]) {
        lock.withLock { found = new }
        change { _ in }
    }

    /// Changes what the index holds and tells it: by default a build that ended with a new revision.
    @discardableResult
    func change(revision: Bool = true, building: Bool = false, _ edit: (inout SemanticIndexStatus) -> Void) -> SemanticIndexStatus {
        let (now, hearing) = lock.withLock {
            if revision { held.revision += 1 }
            held.isBuilding = building
            edit(&held)
            return (held, listeners)
        }
        for listener in hearing { listener.yield(now) }
        return now
    }
}

/// What a source sent and the notices it posted, kept in words.
@MainActor private final class Heard {
    nonisolated struct Notice: Equatable {
        var place: Location?
        var count: Int?
        var far: Bool?
    }

    var events: [String] = []
    /// The items of the last `.added` and of the last `.updated`, as they were sent.
    var added: [FileItem] = []
    var updated: [FileItem] = []
    var notices: [Notice] = []
    /// A notification centre of the test's own, so that no other test's source is heard.
    let center = NotificationCenter()
    private var token: (any NSObjectProtocol)?

    init() {
        token = center.addObserver(forName: SemanticSource.didList, object: nil, queue: nil) { [weak self] note in
            let notice = Notice(place: note.userInfo?[SemanticSource.placeKey] as? Location, count: note.userInfo?[SemanticSource.countKey] as? Int,
                                far: note.userInfo?[SemanticSource.farKey] as? Bool)
            MainActor.assumeIsolated { self?.notices.append(notice) }
        }
    }

    func take(_ event: ItemSourceEvent) {
        switch event {
        case .reset: events.append("reset")
        case .added(let items):
            added = items
            events.append("added " + items.map(\.name).joined(separator: ","))
        case .removed(let urls): events.append("removed " + urls.map(\.lastPathComponent).joined(separator: ","))
        case .updated(let items):
            updated = items
            events.append("updated " + items.map(\.name).joined(separator: ","))
        case .finishedInitialLoad: events.append("finished")
        case .failed: events.append("failed")
        case .relocated(let url): events.append("relocated " + url.path)
        }
    }
}

/// A folder of made-up notes for one test (`remove` takes it away again).
private nonisolated struct Notes {
    let folder: URL

    init(_ names: [String]) throws {
        folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in names { try "a note called \(name)".write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8) }
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }

    func url(_ name: String) -> URL { folder.appendingPathComponent(name) }

    /// A match for one of the notes (or for a file that is not there).
    func match(_ name: String, _ score: Float, byName: Bool = false) -> SemanticMatch {
        SemanticMatch(url: url(name), score: score, snippet: "a note", byName: byName)
    }
}

/// How long a test waits for what it is waiting for. Long, since a wait ends as soon as that has happened:
/// a source does its work in steps on the main thread, which the window tests running beside these in the
/// same process can hold for seconds at a time.
private let patience: TimeInterval = 60

/// A search by meaning as the items of a place: the files the index finds, best first, read from the disk
/// with their places among them, found again whenever the index holds something new, with a notice each
/// time they are listed.
@Suite struct SemanticSourceTests {
    private let place = Location.search("heron notes", .thisMac, nil, .semantic)

    /// Starts a source and waits until its listing is loaded.
    private func started(_ place: Location, _ service: MeaningStandIn?, _ heard: Heard) async -> SemanticSource {
        let source = SemanticSource(place, service: service, center: heard.center)
        source.start { heard.take($0) }
        _ = await HiddenWindows.waitUntil(patience) { heard.events.contains("finished") && !heard.notices.isEmpty }
        return source
    }

    /// The files found arrive as items in the index's order, each with its place among them (0 the best),
    /// after a fresh start and before the listing says it is loaded. What was typed is asked for without
    /// the spaces around it, forty files at most.
    @Test func theFilesFoundArriveWithTheirPlacesBestFirst() async throws {
        let notes = try Notes(["Apple notes.txt", "Budget.txt", "Cherry list.txt"])
        defer { notes.remove() }
        let stub = MeaningStandIn([notes.match("Cherry list.txt", 0.9), notes.match("Apple notes.txt", 0.8), notes.match("Budget.txt", 0.7)])
        let heard = Heard()
        let source = await started(.search("  heron notes ", .thisMac, nil, .semantic), stub, heard)
        defer { source.stop() }
        #expect(heard.events == ["reset", "added Cherry list.txt,Apple notes.txt,Budget.txt", "finished"])
        #expect(heard.added.map(\.rank) == [0, 1, 2])
        #expect(heard.added.map(\.url) == [notes.url("Cherry list.txt"), notes.url("Apple notes.txt"), notes.url("Budget.txt")])
        #expect(heard.added.allSatisfy { $0.size != nil && $0.modified != nil })
        #expect(stub.searches == [MeaningStandIn.Search(words: "heron notes", limit: 40, within: nil)])
        #expect(stub.builds == 0)
    }

    /// This Mac searches everything the index holds; a folder, that folder; places, those places. The
    /// network is never searched: nothing is found there, and the listing is still loaded.
    @Test func theScopeSearchedIsHandedOn() async throws {
        let notes = try Notes(["Apple notes.txt"])
        defer { notes.remove() }
        let one = notes.folder.appendingPathComponent("one", isDirectory: true)
        let two = notes.folder.appendingPathComponent("two", isDirectory: true)
        for (area, within) in [(SearchArea.thisMac, nil), (.folder(one), [one]), (.places([one, two]), [one, two]), (.places([]), [])] as [(SearchArea, [URL]?)] {
            let stub = MeaningStandIn([notes.match("Apple notes.txt", 0.8)])
            let heard = Heard()
            let source = await started(.search("heron", area, nil, .semantic), stub, heard)
            #expect(stub.searches.map(\.within) == [within], "\(area)")
            #expect(heard.events == ["reset", "added Apple notes.txt", "finished"], "\(area)")
            source.stop()
        }
        let stub = MeaningStandIn([notes.match("Apple notes.txt", 0.8)])
        let heard = Heard()
        let network = Location.search("heron", .network, nil, .semantic)
        let source = await started(network, stub, heard)
        defer { source.stop() }
        #expect(heard.events == ["reset", "finished"])
        #expect(heard.notices == [Heard.Notice(place: network, count: 0, far: false)])
        #expect(stub.searches.isEmpty)
    }

    /// When the index holds something new, the words are looked for again and only the difference is
    /// sent: what is no longer found goes, what is newly found comes, what moved is updated with its new
    /// place; the rest is not sent again. Progress while a build runs, and a change that leaves the
    /// revision as it was, look for nothing.
    @Test func somethingNewInTheIndexIsLookedForAgainAndOnlyTheDifferenceSent() async throws {
        let notes = try Notes(["a.txt", "b.txt", "c.txt", "d.txt"])
        defer { notes.remove() }
        let stub = MeaningStandIn([notes.match("a.txt", 0.9), notes.match("b.txt", 0.8), notes.match("c.txt", 0.7)])
        let heard = Heard()
        let source = await started(place, stub, heard)
        defer { source.stop() }
        #expect(heard.events == ["reset", "added a.txt,b.txt,c.txt", "finished"])

        // Progress, something the line under a search would say (films waiting), a build that has a new
        // revision but is still running.
        stub.change(revision: false, building: true) { $0.filesRead = 1 }
        stub.change(revision: false) { $0.videosWaiting = 2 }
        stub.change(building: true) { $0.filesRead = 2 }
        await HiddenWindows.settle(0.3)
        #expect(stub.searches.count == 1)
        #expect(heard.events.count == 3)

        stub.find([notes.match("c.txt", 0.95), notes.match("a.txt", 0.9), notes.match("d.txt", 0.6)])
        #expect(await HiddenWindows.waitUntil(patience) { heard.notices.count == 2 })
        #expect(heard.events.dropFirst(3) == ["removed b.txt", "added d.txt", "updated c.txt,a.txt"])
        #expect(heard.added.map(\.rank) == [2])
        #expect(heard.updated.map(\.rank) == [0, 1])
        #expect(stub.searches.count == 2)
        #expect(heard.notices.last == Heard.Notice(place: place, count: 3, far: false))

        // The same again: looked for, nothing to send.
        stub.find([notes.match("c.txt", 0.95), notes.match("a.txt", 0.9), notes.match("d.txt", 0.6)])
        #expect(await HiddenWindows.waitUntil(patience) { heard.notices.count == 3 })
        #expect(heard.events.count == 6)
    }

    /// No words, no index and a place that is no search by meaning: nothing is asked and nothing listed,
    /// and the listing is loaded at once.
    @Test func withoutWordsOrAnIndexNothingIsListed() async throws {
        let notes = try Notes(["a.txt"])
        defer { notes.remove() }
        let cases: [(Location, MeaningStandIn?)] = [(.search("   ", .thisMac, nil, .semantic), MeaningStandIn([notes.match("a.txt", 0.9)])),
                                                    (.search("heron", .thisMac, nil, .semantic), nil),
                                                    (.search("heron", .thisMac, nil, .spotlight), MeaningStandIn([notes.match("a.txt", 0.9)]))]
        for (place, service) in cases {
            let heard = Heard()
            let source = await started(place, service, heard)
            #expect(heard.events == ["reset", "finished"], "\(place)")
            #expect(heard.notices == [Heard.Notice(place: place, count: 0, far: false)], "\(place)")
            #expect(service?.searches.isEmpty ?? true, "\(place)")
            source.stop()
        }
    }

    /// A file the index still knows but that is gone from the disk is left out; the others keep their
    /// places.
    @Test func aFileThatIsGoneIsLeftOut() async throws {
        let notes = try Notes(["a.txt"])
        defer { notes.remove() }
        let stub = MeaningStandIn([notes.match("gone.txt", 0.9), notes.match("a.txt", 0.8)])
        let heard = Heard()
        let source = await started(place, stub, heard)
        defer { source.stop() }
        #expect(heard.events == ["reset", "added a.txt", "finished"])
        #expect(heard.added.map(\.rank) == [1])
        #expect(heard.notices == [Heard.Notice(place: place, count: 1, far: false)])
    }

    /// Once stopped, nothing more arrives: not the answer to a search under way, not what the index finds
    /// afterwards, and no notice.
    @Test func nothingArrivesAfterStop() async throws {
        let notes = try Notes(["a.txt", "b.txt"])
        defer { notes.remove() }
        let stub = MeaningStandIn([notes.match("a.txt", 0.9)])
        let heard = Heard()
        let early = SemanticSource(place, service: stub, center: heard.center)
        early.start { heard.take($0) }
        early.stop()
        await HiddenWindows.settle(0.3)
        #expect(heard.events == ["reset"])
        #expect(heard.notices.isEmpty)

        let later = Heard()
        let source = await started(place, stub, later)
        #expect(later.events == ["reset", "added a.txt", "finished"])
        source.stop()
        let asked = stub.searches.count
        stub.find([notes.match("b.txt", 0.9)])
        await HiddenWindows.settle(0.3)
        #expect(later.events == ["reset", "added a.txt", "finished"])
        #expect(later.notices.count == 1)
        #expect(stub.searches.count == asked)
    }

    /// The notice says which place was listed, how many files, and whether the best of them is only the
    /// nearest there is: under the model's mark for a close match, and not asked for by its name. A model
    /// whose scores do not tell, and a list with nothing in it, are never only the nearest.
    @Test func theNoticeSaysThePlaceTheCountAndWhetherOnlyTheNearestWasFound() async throws {
        let notes = try Notes(["a.txt", "b.txt"])
        defer { notes.remove() }
        func notice(_ found: [SemanticMatch], close: Float?) async -> Heard.Notice? {
            let heard = Heard()
            let source = await started(place, MeaningStandIn(found, closeScore: close), heard)
            source.stop()
            return heard.notices.count == 1 ? heard.notices.first : nil
        }
        #expect(await notice([notes.match("a.txt", 0.3), notes.match("b.txt", 0.2)], close: 0.5) == Heard.Notice(place: place, count: 2, far: true))
        #expect(await notice([notes.match("a.txt", 0.3, byName: true), notes.match("b.txt", 0.2)], close: 0.5)?.far == false)
        #expect(await notice([notes.match("a.txt", 0.7), notes.match("b.txt", 0.2)], close: 0.5)?.far == false)
        #expect(await notice([notes.match("a.txt", 0.3)], close: nil)?.far == false)
        #expect(await notice([], close: 0.5) == Heard.Notice(place: place, count: 0, far: false))
        // The best file listed counts: one the disk no longer has is not listed.
        #expect(await notice([notes.match("gone.txt", 0.9), notes.match("a.txt", 0.3)], close: 0.5) == Heard.Notice(place: place, count: 1, far: true))
    }

    /// With no index yet, the first one is made when the search needs it: nothing is listed meanwhile, and
    /// the listing is loaded. When it is made, the files found come, with their notice, from one search.
    @Test func theFirstIndexIsMadeWhenASearchNeedsIt() async throws {
        let notes = try Notes(["a.txt"])
        defer { notes.remove() }
        let stub = MeaningStandIn([notes.match("a.txt", 0.9)], passages: 0)
        stub.holdBuilds()
        let heard = Heard()
        let source = SemanticSource(place, service: stub, center: heard.center)
        source.start { heard.take($0) }
        defer { source.stop() }
        #expect(await HiddenWindows.waitUntil(patience) { stub.builds == 1 && heard.events == ["reset", "finished"] })
        await HiddenWindows.settle(0.2)
        #expect(heard.notices.isEmpty)
        #expect(stub.searches.isEmpty)
        stub.letBuildsGo()
        #expect(await HiddenWindows.waitUntil(patience) { heard.notices.count == 1 })
        #expect(heard.events == ["reset", "finished", "added a.txt"])
        await HiddenWindows.settle(0.2)
        #expect(stub.builds == 1 && stub.searches.count == 1 && heard.notices.count == 1)
    }

    /// A first index that is being made already (another window asked for it, or it makes itself) is
    /// waited for, not made a second time; without a model none is made, and nothing is listed.
    @Test func aFirstIndexBeingMadeIsWaitedForNotMadeTwice() async throws {
        let notes = try Notes(["a.txt"])
        defer { notes.remove() }
        let stub = MeaningStandIn([notes.match("a.txt", 0.9)], passages: 0, building: true)
        let heard = Heard()
        let source = SemanticSource(place, service: stub, center: heard.center)
        source.start { heard.take($0) }
        defer { source.stop() }
        #expect(await HiddenWindows.waitUntil(patience) { heard.events == ["reset", "finished"] })
        await HiddenWindows.settle(0.2)
        #expect(stub.searches.isEmpty && heard.notices.isEmpty)
        stub.change { $0.passages = 5 }
        #expect(await HiddenWindows.waitUntil(patience) { heard.notices.count == 1 })
        #expect(heard.events == ["reset", "finished", "added a.txt"])
        #expect(stub.builds == 0)

        let modelless = MeaningStandIn([notes.match("a.txt", 0.9)], passages: 0, model: false)
        let without = Heard()
        let other = await started(place, modelless, without)
        defer { other.stop() }
        #expect(without.events == ["reset", "finished"])
        #expect(without.notices == [Heard.Notice(place: place, count: 0, far: false)])
        #expect(modelless.builds == 0 && modelless.searches.isEmpty)
    }
}

extension UITests {
    /// A search by meaning shown in a window: in the list view, like any other search, its files best match
    /// first when the window sorts by relevance.
    @Suite struct SemanticSourceWindowTests {
        /// No disks: the place shown here asks for none.
        private final class NoVolumes: VolumeProviding {
            let volumes: [Volume] = []
            func addChangeHandler(_ handler: @escaping @MainActor ([Volume]) -> Void) -> VolumeChangeToken { VolumeChangeToken() }
            func removeChangeHandler(_ token: VolumeChangeToken) {}
        }

        /// The test world's stand-in window parts, but a real list view to show the files in.
        private final class RealList: BrowserComponentFactory {
            private let stubs = StubComponents()
            func makeContentView(_ style: ViewStyle, services: AppServices) -> any BrowserContentView { ListViewController(services: services) }
            func makeSidebar(services: AppServices) -> any SidebarComponent { stubs.makeSidebar(services: services) }
            func makePreview(services: AppServices) -> any PreviewComponent { stubs.makePreview(services: services) }
            func makeQuickLook(for source: any QuickLookSource, services: AppServices) -> any QuickLookComponent {
                stubs.makeQuickLook(for: source, services: services)
            }
        }

        @Test func aSearchByMeaningIsListedBestMatchFirst() async throws {
            defer { HiddenWindows.closeAll() }
            let notes = try Notes(["Apple notes.txt", "Budget.txt", "Cherry list.txt"])
            defer { notes.remove() }
            let stub = MeaningStandIn([notes.match("Cherry list.txt", 0.9), notes.match("Apple notes.txt", 0.8), notes.match("Budget.txt", 0.7)])
            var settings = BrowserSettings()
            settings.viewStyle = .list
            let world = TestWorld(settings: settings)
            // The app's own sources, with Finder's searches never read and the stand-in as the index.
            world.services.sources = LiveSources(volumes: NoVolumes(), tagColors: world.tagColors,
                                                 canned: CannedSearches(directory: notes.folder.appendingPathComponent("none", isDirectory: true)),
                                                 semanticSearch: { stub })
            world.services.components = RealList()
            let controller = BrowserWindowController(services: world.services, location: .search("words", .thisMac, nil, .semantic))
            controller.state.setSort(SortRule(key: .relevance))
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay)
            #expect(await HiddenWindows.waitUntil(patience) { controller.content.summary.state == .loaded && controller.content.summary.itemCount == 3 })
            let list = try #require(controller.content as? ListViewController)
            let shown = (0..<list.outline.numberOfRows).compactMap { (list.outline.item(atRow: $0) as? ListNode)?.item.name }
            #expect(shown == ["Cherry list.txt", "Apple notes.txt", "Budget.txt"])
            #expect(list.sort.key == .relevance)
            #expect(stub.searches.map(\.words) == ["words"])
            controller.window?.close()
        }
    }
}
