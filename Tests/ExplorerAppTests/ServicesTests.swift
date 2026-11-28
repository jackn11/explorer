import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

@Suite struct SettingsStoreTests {
    @Test func firstUseStartsFromTheSeedAndSavesNothing() {
        let store = MemoryStore()
        var seed = BrowserSettings()
        seed.viewStyle = .column
        seed.columnTextSize = 17
        let settings = SettingsStore(store: store, seed: seed)
        #expect(settings.isFirstUse)
        #expect(settings.current == seed)
        #expect(store.values.isEmpty)
    }

    @Test func aChangeIsSavedAndReadBack() {
        let store = MemoryStore()
        let settings = SettingsStore(store: store)
        settings.update {
            $0.viewStyle = .list
            $0.showsPathBar = true
            $0.newWindowTarget = .folder(URL(fileURLWithPath: "/fixtures/somewhere", isDirectory: true))
            $0.sidebarWidth = 222
        }
        let again = SettingsStore(store: store)
        #expect(!again.isFirstUse)
        #expect(again.current.viewStyle == .list)
        #expect(again.current.showsPathBar)
        #expect(again.current.newWindowTarget.stored == "folder:/fixtures/somewhere")
        #expect(again.current.sidebarWidth == 222)
        #expect(again.current == settings.current)
    }

    @Test func everyNewWindowTargetSurvivesStorage() {
        let all: [NewWindowTarget] = [.recents, .home, .desktop, .documents, .computer, .iCloudDrive,
                                      .folder(URL(fileURLWithPath: "/a b/c", isDirectory: true))]
        for target in all {
            #expect(NewWindowTarget(stored: target.stored)?.stored == target.stored)
        }
        #expect(NewWindowTarget(stored: "nonsense") == nil)
    }

    @Test func missingAndMalformedValuesKeepTheirDefaults() {
        let store = MemoryStore()
        store.set(["showsStatusBar": true, "viewStyle": "nope", "columnWidth": -5.0, "listTextSize": "big",
                   "newWindowTarget": 7] as [String: Any], forKey: SettingsStore.key)
        let settings = SettingsStore(store: store)
        let defaults = BrowserSettings()
        #expect(settings.current.showsStatusBar)
        #expect(settings.current.viewStyle == defaults.viewStyle)
        #expect(settings.current.columnWidth == defaults.columnWidth)
        #expect(settings.current.listTextSize == defaults.listTextSize)
        #expect(settings.current.newWindowTarget == defaults.newWindowTarget)
    }

    @Test func observersHearRealChangesOnlyAndOnlyWhileTheirOwnerLives() {
        let settings = SettingsStore(store: MemoryStore())
        var heard: [Bool] = []
        var owner: NSObject? = NSObject()
        if let owner { settings.observe(owner) { heard.append($0.showsPathBar) } }
        settings.update { $0.showsPathBar = true }
        settings.update { $0.showsPathBar = true }   // no change: nobody is called
        #expect(heard == [true])
        owner = nil
        settings.update { $0.showsPathBar = false }
        #expect(heard == [true])
    }
}

@Suite struct TestDoublesTests {
    @Test func aFakeSourceDeliversItsItemsThenStops() {
        let world = TestWorld()
        let folder = URL(fileURLWithPath: "/fixtures/a", isDirectory: true)
        world.sources.folders[folder] = [.fixture("/fixtures/a/one.txt"), .fixture("/fixtures/a/two", isDirectory: true)]
        let source = world.services.sources.source(for: .folder(folder))
        var events: [String] = []
        source.start { event in
            switch event {
            case .reset: events.append("reset")
            case .added(let items): events.append("added \(items.count)")
            case .finishedInitialLoad: events.append("finished")
            default: events.append("other")
            }
        }
        #expect(events == ["reset", "added 2", "finished"])
        let fake = world.sources.latest(for: .folder(folder))
        #expect(fake?.isRunning == true)
        fake?.send(.removed([URL(fileURLWithPath: "/fixtures/a/one.txt")]))
        #expect(events.last == "other")
        source.stop()
        fake?.send(.reset)
        #expect(events.count == 4)
        #expect(world.sources.requested == [.folder(folder)])
    }

    @Test func aFailingPlaceReportsItsFailure() {
        let world = TestWorld()
        let folder = URL(fileURLWithPath: "/fixtures/locked", isDirectory: true)
        world.sources.failures[.folder(folder)] = .noPermission(folder)
        var failure: ListingFailure?
        world.services.sources.source(for: .folder(folder)).start { event in
            if case .failed(let why) = event { failure = why }
        }
        #expect(failure == .noPermission(folder))
    }

    @Test func fakePlacesPickTheDeepestRoot() {
        let places = FakePlaces()
        places.roots = [URL(fileURLWithPath: "/fixtures", isDirectory: true),
                        URL(fileURLWithPath: "/fixtures/home/docs", isDirectory: true)]
        #expect(places.root(for: URL(fileURLWithPath: "/fixtures/home/docs/x/y")).path == "/fixtures/home/docs")
        #expect(places.root(for: URL(fileURLWithPath: "/fixtures/home/docsier")).path == "/fixtures")
        #expect(places.root(for: URL(fileURLWithPath: "/elsewhere")).path == "/")
    }

    @Test func questionsAreAnsweredFromTheScriptWithoutADialog() async {
        let world = TestWorld()
        world.windows.answers = [.alertSecondButtonReturn]
        let first = await world.services.windows.ask(NSAlert(), in: nil)
        let second = await world.services.windows.ask(NSAlert(), in: nil)
        #expect(first == .alertSecondButtonReturn)
        #expect(second == .abort)
        #expect(world.windows.asked.count == 2)
    }

}
