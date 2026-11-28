import ExplorerCore
import Foundation
import Testing
@testable import ExplorerApp

extension UITests {
    /// Applications as Finder shows it: the user's folder and the system's listed as one.
    @Suite struct MergedSourceTests {
        private func item(_ path: String) -> FileItem { .fixture(path, isDirectory: true) }
        private func url(_ path: String) -> URL { URL(fileURLWithPath: path) }

        @Test func onlyTheTwoApplicationsFoldersHaveASystemPartner() {
            #expect(LiveSources.systemPartner(of: URL(fileURLWithPath: "/Applications", isDirectory: true))?.path == "/System/Applications")
            #expect(LiveSources.systemPartner(of: URL(fileURLWithPath: "/Applications/", isDirectory: true))?.path == "/System/Applications")
            #expect(LiveSources.systemPartner(of: URL(fileURLWithPath: "/Applications/Utilities", isDirectory: true))?.path == "/System/Applications/Utilities")
            for other in ["/", "/System/Applications", "/Users/someone/Applications", "/Applications/Utilities/More", "/Library"] {
                #expect(LiveSources.systemPartner(of: URL(fileURLWithPath: other, isDirectory: true)) == nil, "\(other)")
            }
        }

        @Test func twoFoldersAreListedAsOnePlace() {
            let own = FakeItemSource([item("/Applications/Mine.app")])
            let system = FakeItemSource([item("/System/Applications/Calculator.app"), item("/System/Applications/Clock.app")])
            let merged = MergedSource([own, system])
            var events: [String] = []
            merged.start { event in
                switch event {
                case .reset: events.append("reset")
                case .added(let items): events.append("added " + items.map(\.name).joined(separator: ","))
                case .removed(let urls): events.append("removed " + urls.map(\.lastPathComponent).joined(separator: ","))
                case .updated(let items): events.append("updated " + items.map(\.name).joined(separator: ","))
                case .finishedInitialLoad: events.append("finished")
                case .failed: events.append("failed")
                case .relocated(let url): events.append("relocated " + url.path)
                }
            }
            // One fresh start, both folders' items, and "finished" once, after both.
            #expect(events == ["reset", "added Mine.app", "added Calculator.app,Clock.app", "finished"])
            #expect(own.isRunning && system.isRunning)

            // Changes in either folder pass through.
            events = []
            system.send(.added([item("/System/Applications/Chess.app")]))
            own.send(.removed([url("/Applications/Mine.app")]))
            #expect(events == ["added Chess.app", "removed Mine.app"])

            // One folder starting over takes back only what it had delivered.
            events = []
            system.send(.reset)
            #expect(events == ["removed Calculator.app,Clock.app,Chess.app"])
            system.send(.added([item("/System/Applications/Clock.app")]))
            system.send(.finishedInitialLoad)
            #expect(events == ["removed Calculator.app,Clock.app,Chess.app", "added Clock.app"])

            // The place itself moving or failing is the place's; the partner's trouble is not.
            events = []
            system.send(.failed(.notFound(url("/System/Applications"))))
            system.send(.relocated(url("/elsewhere")))
            #expect(events.isEmpty)
            own.send(.relocated(url("/Apps")))
            own.send(.failed(.noPermission(url("/Apps"))))
            #expect(events == ["relocated /Apps", "failed"])

            // Stopped: both stop, and nothing more arrives.
            events = []
            merged.stop()
            #expect(!own.isRunning && !system.isRunning)
            own.send(.added([item("/Applications/Late.app")]))
            #expect(events.isEmpty)
        }

        /// A listing like a real folder's: started once; after a stop it never delivers again.
        @MainActor private final class OneShotSource: ItemSource {
            let items: [FileItem]
            private var stopped = false
            init(_ items: [FileItem]) { self.items = items }

            func start(_ handler: @escaping @MainActor (ItemSourceEvent) -> Void) {
                guard !stopped else { return }
                handler(.reset)
                handler(.added(items))
                handler(.finishedInitialLoad)
            }

            func stop() { stopped = true }
        }

        /// Every folder came up empty on 2026-11-25 because the wrappers stopped the folder's listing before
        /// starting it. A real listing does not start again after a stop. Both Applications folders hold a
        /// "Utilities" on a Mac. Finder lists one; two were listed here (found in a review of the code,
        /// 2026-11-25). The place's own is the one shown; the other is kept back and takes its place only if
        /// the place's own goes.
        @Test func aNameIsListedOnceAndThePlacesOwnItemWins() {
            func record(_ merged: MergedSource) -> () -> [String] {
                var events: [String] = []
                merged.start { event in
                    switch event {
                    case .added(let items): events.append("added " + items.map(\.url.path).sorted().joined(separator: ","))
                    case .removed(let urls): events.append("removed " + urls.map(\.path).sorted().joined(separator: ","))
                    case .updated(let items): events.append("updated " + items.map(\.url.path).sorted().joined(separator: ","))
                    case .finishedInitialLoad: events.append("finished")
                    default: break
                    }
                }
                return { let now = events; events = []; return now }
            }
            // The place's own listing arrives first.
            let own = FakeItemSource([item("/Applications/Mine.app"), item("/Applications/Utilities")])
            let system = FakeItemSource([item("/System/Applications/Clock.app"), item("/System/Applications/Utilities")])
            let merged = MergedSource([own, system])
            let events = record(merged)
            #expect(events() == ["added /Applications/Mine.app,/Applications/Utilities", "added /System/Applications/Clock.app", "finished"])
            // What happens to the one kept back is nobody's business: changes to it and its going say nothing.
            system.send(.updated([item("/System/Applications/Utilities"), item("/System/Applications/Clock.app")]))
            #expect(events() == ["updated /System/Applications/Clock.app"])
            // The place's own goes: the one kept back is shown. It comes back: the other gives way again.
            own.send(.removed([url("/Applications/Utilities")]))
            #expect(events() == ["removed /Applications/Utilities", "added /System/Applications/Utilities"])
            own.send(.added([item("/Applications/Utilities")]))
            #expect(events() == ["removed /System/Applications/Utilities", "added /Applications/Utilities"])
            // The place starts over (its folder was listed again): for the moment the other's is shown.
            own.send(.reset)
            #expect(events() == ["removed /Applications/Mine.app,/Applications/Utilities", "added /System/Applications/Utilities"])
            own.send(.added([item("/Applications/Utilities")]))
            #expect(events() == ["removed /System/Applications/Utilities", "added /Applications/Utilities"])
            // The other folder starts over: only what was shown of it is taken back, and its Utilities is
            // kept back again.
            system.send(.reset)
            #expect(events() == ["removed /System/Applications/Clock.app"])
            system.send(.added([item("/System/Applications/Utilities"), item("/System/Applications/Chess.app")]))
            #expect(events() == ["added /System/Applications/Chess.app"])
            system.send(.removed([url("/System/Applications/Utilities")]))
            #expect(events().isEmpty)
            merged.stop()

            // The other folder's listing arrives first: its item gives way when the place's own arrives.
            let late = FakeItemSource([item("/Applications/UTILITIES")])
            late.manual = true
            let early = FakeItemSource([item("/System/Applications/Utilities"), item("/System/Applications/Clock.app")])
            let second = MergedSource([late, early])
            let more = record(second)
            #expect(more() == ["added /System/Applications/Clock.app,/System/Applications/Utilities"])
            late.send(.reset)
            // (Names are the same whatever their capitals, as in Finder.)
            late.send(.added([item("/Applications/UTILITIES")]))
            late.send(.finishedInitialLoad)
            #expect(more() == ["removed /System/Applications/Utilities", "added /Applications/UTILITIES", "finished"])
            second.stop()
        }

        @Test func theWrappersStartAListingWithoutStoppingItFirst() {
            var names: [String] = []
            let merged = MergedSource([OneShotSource([item("/Applications/Mine.app")]), OneShotSource([item("/System/Applications/Clock.app")])])
            merged.start { event in
                if case .added(let items) = event { names += items.map(\.name) }
            }
            #expect(names == ["Mine.app", "Clock.app"])

            names = []
            let sized = PackageSizingSource(OneShotSource([item("/Library/Fonts")]), sizes: PackageSizes()) { _ in nil }
            sized.start { event in
                if case .added(let items) = event { names += items.map(\.name) }
            }
            #expect(names == ["Fonts"])
        }

        @Test func aPartnerThatCannotBeListedStillLetsThePlaceFinish() {
            let own = FakeItemSource([item("/Applications/Mine.app")])
            let system = FakeItemSource()
            system.failure = .noPermission(url("/System/Applications"))
            let merged = MergedSource([own, system])
            var finished = 0, failed = 0
            merged.start { event in
                if case .finishedInitialLoad = event { finished += 1 }
                if case .failed = event { failed += 1 }
            }
            #expect(finished == 1)
            #expect(failed == 0)
        }
    }
}
