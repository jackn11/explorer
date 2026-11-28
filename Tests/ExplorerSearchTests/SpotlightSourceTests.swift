import ExplorerCore
import Foundation
import Testing
@testable import ExplorerSearch

/// Search results as items, against a sealed system folder.
extension SpotlightTests {
    @Suite struct SpotlightSourceTests {
        /// Collects what a source delivers, on the main actor.
        @MainActor private final class Collected {
            var events: [String] = []
            var items: [URL: FileItem] = [:]
            var finished = false
            var failed = false

            func take(_ event: ItemSourceEvent) {
                switch event {
                case .reset:
                    events.append("reset")
                    items = [:]
                case .added(let added):
                    events.append("added")
                    for item in added { items[item.url] = item }
                case .updated(let updated):
                    for item in updated { items[item.url] = item }
                case .removed(let urls):
                    for url in urls { items[url] = nil }
                case .finishedInitialLoad:
                    events.append("finished")
                    finished = true
                case .failed:
                    events.append("failed")
                    failed = true
                case .relocated:
                    events.append("relocated")
                }
            }
        }

        @MainActor private func wait(_ seconds: Double, until done: () -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while !done() {
                if Date() > end { return false }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return true
        }

        @Test @MainActor func theApplicationsOfASealedFolderArriveAsItemsAndTheListingFinishes() async {
            let request = SpotlightRequest(rawQuery: "kMDItemContentTypeTree = \"com.apple.application\"",
                                           scopes: ["/System/Applications"], appliesFinderFilter: false)
            let source = SpotlightSource(request)
            let collected = Collected()
            source.start { collected.take($0) }
            #expect(await wait(30) { collected.finished })
            source.stop()
            #expect(collected.events.first == "reset")
            #expect(collected.events.last == "finished")
            #expect(!collected.failed)
            // Many applications, each read from disk as an item: an application, with its name and kind.
            #expect(collected.items.count > 20)
            #expect(collected.items.values.allSatisfy { $0.isApplication && $0.isPackage && !$0.displayName.isEmpty })
            #expect(collected.items.keys.allSatisfy { $0.path.hasPrefix("/System/Applications/") })
        }

        @Test @MainActor func nothingArrivesAfterStop() async {
            let request = SpotlightRequest(rawQuery: "kMDItemContentTypeTree = \"com.apple.application\"",
                                           scopes: ["/System/Applications"], appliesFinderFilter: false)
            let source = SpotlightSource(request)
            let collected = Collected()
            source.start { collected.take($0) }
            source.stop()
            let count = collected.events.count
            try? await Task.sleep(for: .milliseconds(600))
            #expect(collected.events.count == count)
            #expect(collected.events == ["reset"])
        }

        @Test @MainActor func aQueryTheEngineRefusesFails() async {
            let source = SpotlightSource(SpotlightRequest(rawQuery: "((", scopes: [], appliesFinderFilter: false))
            let collected = Collected()
            source.start { collected.take($0) }
            #expect(await wait(5) { collected.failed })
            #expect(collected.events == ["reset", "failed"])
            source.stop()
        }
    }
}
