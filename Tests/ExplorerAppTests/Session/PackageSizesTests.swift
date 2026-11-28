import ExplorerCore
import Foundation
import os
import Testing
@testable import ExplorerApp

extension UITests {
    /// Applications and other packages get a size, as in Finder's Size column.
    @Suite struct PackageSizesTests {
        private func app(_ name: String, modified: TimeInterval = 100) -> FileItem {
            var item = FileItem.fixture("/Applications/\(name).app", isDirectory: true, modified: Date(timeIntervalSinceReferenceDate: modified))
            item.isPackage = true
            item.isApplication = true
            return item
        }

        @Test func aPackageIsDeliveredAgainWithItsSizeAndAPlainFolderIsLeftAlone() async {
            let folder = FileItem.fixture("/Applications/Utilities", isDirectory: true)
            var file = FileItem.fixture("/Applications/readme.txt")
            file.size = 12
            let inner = FakeItemSource([app("Calculator"), folder, file, app("Clock")])
            let sizes = PackageSizes()
            let source = PackageSizingSource(inner, sizes: sizes) { url in
                url.lastPathComponent == "Calculator.app" ? 4_954_666 : 8_700_000
            }
            var latest: [String: Int64?] = [:]
            var finished = false
            source.start { event in
                switch event {
                case .added(let items), .updated(let items):
                    for item in items { latest[item.name] = item.size }
                case .finishedInitialLoad: finished = true
                default: break
                }
            }
            // At once: everything as the folder gave it (the listing is not held up).
            #expect(finished)
            #expect(latest["readme.txt"] == .some(12))
            #expect(latest["Utilities"] == .some(nil))
            // Then the packages come again with their sizes.
            #expect(await HiddenWindows.waitUntil { latest["Calculator.app"] == .some(4_954_666) && latest["Clock.app"] == .some(8_700_000) })
            #expect(latest["Utilities"] == .some(nil))

            // The folder reports a package again (its attributes changed, the date did not): the size is
            // there at once, without measuring again.
            let measured = OSAllocatedUnfairLock(initialState: 0)
            let again = PackageSizingSource(FakeItemSource([app("Calculator")]), sizes: sizes) { _ in
                measured.withLock { $0 += 1 }
                return 1
            }
            var first: Int64??
            again.start { event in
                if case .added(let items) = event { first = items.first?.size }
            }
            #expect(first == .some(.some(4_954_666)))
            await HiddenWindows.settle(0.2)
            #expect(measured.withLock { $0 } == 0)

            // A package that changed is measured anew.
            #expect(sizes.remembered(for: app("Calculator", modified: 200)) == nil)
            source.stop()
            again.stop()
        }

        /// Finder's "Calculate all sizes": switched on, the plain folders already listed are measured and
        /// come again with their sizes, and folders listed later too; switched off, they come again without
        /// one. A package keeps its size either way.
        @Test func withAllSizesAskedForPlainFoldersGetASizeToo() async {
            let utilities = FileItem.fixture("/Applications/Utilities", isDirectory: true)
            let inner = FakeItemSource([app("Calculator"), utilities])
            let source = PackageSizingSource(inner, sizes: PackageSizes()) { url in
                url.lastPathComponent == "Calculator.app" ? 5_000_000 : 123_000_000
            }
            var latest: [String: Int64?] = [:]
            source.start { event in
                if case .added(let items) = event { for item in items { latest[item.name] = item.size } }
                if case .updated(let items) = event { for item in items { latest[item.name] = item.size } }
            }
            #expect(await HiddenWindows.waitUntil { latest["Calculator.app"] == .some(5_000_000) })
            #expect(latest["Utilities"] == .some(nil))
            #expect(!source.sizesFolders)

            source.setSizesFolders(true)
            #expect(await HiddenWindows.waitUntil { latest["Utilities"] == .some(123_000_000) })
            // A folder that appears while it is on is measured too.
            inner.send(.added([FileItem.fixture("/Applications/Games", isDirectory: true)]))
            #expect(await HiddenWindows.waitUntil { latest["Games"] == .some(123_000_000) })

            source.setSizesFolders(false)
            #expect(latest["Utilities"] == .some(nil))
            #expect(latest["Games"] == .some(nil))
            #expect(latest["Calculator.app"] == .some(5_000_000))
            source.stop()
        }

        /// The option is a list view's: folders are added up only while lists are what the windows show.
        @Test func foldersAreSizedOnlyForListsWithTheOptionOn() {
            var settings = BrowserSettings()
            #expect(!LiveSources.sizesFolders(settings))
            settings.listCalculatesAllSizes = true
            settings.viewStyle = .column
            #expect(!LiveSources.sizesFolders(settings))
            settings.viewStyle = .list
            #expect(LiveSources.sizesFolders(settings))
        }

        @Test func aStoppedSourceDeliversNoLateSize() async {
            let inner = FakeItemSource([app("Slow")])
            let source = PackageSizingSource(inner, sizes: PackageSizes()) { _ in
                try? await Task.sleep(for: .milliseconds(150))
                return 5
            }
            var events = 0
            source.start { _ in events += 1 }
            let before = events
            source.stop()
            await HiddenWindows.settle(0.4)
            #expect(events == before)
            #expect(!inner.isRunning)
        }

        /// One very large application (Xcode has 130,000 files) used to hold up every size after it: sizes
        /// were worked out one at a time. Three are worked out at once, never more.
        @Test func severalPackagesAreMeasuredAtOnceButNeverMoreThanThree() async {
            let names = ["Huge", "A", "B", "C", "D", "E", "F"]
            let inner = FakeItemSource(names.map { app($0) })
            let running = OSAllocatedUnfairLock(initialState: (now: 0, most: 0, done: [String]()))
            let source = PackageSizingSource(inner, sizes: PackageSizes()) { url in
                let name = url.deletingPathExtension().lastPathComponent
                running.withLock { $0.now += 1; $0.most = max($0.most, $0.now) }
                // The huge one takes as long as all the others together.
                try? await Task.sleep(for: .milliseconds(name == "Huge" ? 400 : 40))
                running.withLock { $0.now -= 1; $0.done.append(name) }
                return 1
            }
            var sized: [String] = []
            source.start { event in
                if case .updated(let items) = event { sized += items.filter { $0.size != nil }.map { $0.url.deletingPathExtension().lastPathComponent } }
            }
            #expect(await HiddenWindows.waitUntil(5) { sized.count == names.count })
            #expect(running.withLock { $0.most } == 3)
            // The small ones did not wait for the huge one: it is the last to be done.
            #expect(sized.last == "Huge")
            #expect(Set(sized) == Set(names))
            source.stop()
        }

        /// A size that was being worked out when its listing was stopped (the view was changed) is kept:
        /// the next listing of the same folder has it at once instead of reading the package again.
        @Test func aSizeWorkedOutForAStoppedListingIsKeptForTheNext() async {
            let sizes = PackageSizes()
            let measured = OSAllocatedUnfairLock(initialState: 0)
            let measure: PackageSizingSource.Measure = { _ in
                measured.withLock { $0 += 1 }
                try? await Task.sleep(for: .milliseconds(120))
                return 77
            }
            let first = PackageSizingSource(FakeItemSource([app("Slow")]), sizes: sizes, measure: measure)
            first.start { _ in }
            first.stop()
            #expect(await HiddenWindows.waitUntil(3) { sizes.remembered(for: app("Slow")) == 77 })
            let second = PackageSizingSource(FakeItemSource([app("Slow")]), sizes: sizes, measure: measure)
            var size: Int64??
            second.start { event in
                if case .added(let items) = event { size = items.first?.size }
            }
            #expect(size == .some(.some(77)))
            await HiddenWindows.settle(0.3)
            #expect(measured.withLock { $0 } == 1)
            second.stop()
        }

        @Test func theSizeOfAPackageIsItsFilesAddedUp() throws {
            let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("explorer-tests-package-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let inside = root.appendingPathComponent("Thing.app/Contents/Resources", isDirectory: true)
            try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
            try Data(count: 1000).write(to: inside.appendingPathComponent("a.bin"))
            try Data(count: 234).write(to: root.appendingPathComponent("Thing.app/Contents/Info.plist"))
            #expect(PackageSizes.measure(root.appendingPathComponent("Thing.app", isDirectory: true)) == 1234)
            // A second name for a file (a hard link) adds nothing: it is the same file, counted once, as
            // Finder counts it. A copy is another file.
            try FileManager.default.linkItem(at: inside.appendingPathComponent("a.bin"), to: inside.appendingPathComponent("a-again.bin"))
            try FileManager.default.linkItem(at: inside.appendingPathComponent("a.bin"), to: root.appendingPathComponent("Thing.app/Contents/a-third.bin"))
            #expect(PackageSizes.measure(root.appendingPathComponent("Thing.app", isDirectory: true)) == 1234)
            try FileManager.default.copyItem(at: inside.appendingPathComponent("a.bin"), to: inside.appendingPathComponent("a-copy.bin"))
            #expect(PackageSizes.measure(root.appendingPathComponent("Thing.app", isDirectory: true)) == 2234)
            #expect(PackageSizes.measure(root.appendingPathComponent("NoSuch.app", isDirectory: true)) == nil || PackageSizes.measure(root.appendingPathComponent("NoSuch.app", isDirectory: true)) == 0)
        }
    }
}
