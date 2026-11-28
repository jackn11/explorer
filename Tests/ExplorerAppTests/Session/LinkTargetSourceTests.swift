import ExplorerCore
import Foundation
import os
import Testing
@testable import ExplorerApp

extension UITests {
    /// Links to folders are known as such after the listing, without holding it up (`LinkTargetSource`).
    @Suite struct LinkTargetSourceTests {
        private func link(_ name: String, modified: TimeInterval = 100) -> FileItem {
            var item = FileItem.fixture("/fixtures/links/\(name)", modified: Date(timeIntervalSinceReferenceDate: modified))
            item.isSymbolicLink = true
            item.isAliasFile = true
            return item
        }

        @Test func aLinkToAFolderIsDeliveredAgainAsOneAndTheListingIsNotHeldUp() async {
            let folder = FileItem.fixture("/fixtures/links/Plain", isDirectory: true)
            let inner = FakeItemSource([link("to-folder"), folder, link("to-file")])
            let asked = OSAllocatedUnfairLock(initialState: [String]())
            let source = LinkTargetSource(inner) { url in
                asked.withLock { $0.append(url.lastPathComponent) }
                return url.lastPathComponent == "to-folder"
            }
            var latest: [String: Bool] = [:]
            var finished = false
            source.start { event in
                switch event {
                case .added(let items), .updated(let items):
                    for item in items { latest[item.name] = item.linksToFolder }
                case .finishedInitialLoad: finished = true
                default: break
                }
            }
            // At once: everything as the folder gave it.
            #expect(finished)
            #expect(latest == ["to-folder": false, "Plain": false, "to-file": false])
            // Then the link to a folder comes again as one; only links were looked at.
            #expect(await HiddenWindows.waitUntil { latest["to-folder"] == true })
            #expect(latest["to-file"] == false)
            #expect(Set(asked.withLock { $0 }) == ["to-folder", "to-file"])

            // Delivered again unchanged, a link keeps its answer at once and is not looked at again.
            inner.send(.updated([link("to-folder")]))
            #expect(latest["to-folder"] == true)
            await HiddenWindows.settle(0.2)
            #expect(asked.withLock { $0 }.filter { $0 == "to-folder" }.count == 1)
            // A link that changed is looked at anew.
            inner.send(.updated([link("to-folder", modified: 200)]))
            #expect(latest["to-folder"] == false)
            #expect(await HiddenWindows.waitUntil { latest["to-folder"] == true })
            source.stop()
        }
    }
}
