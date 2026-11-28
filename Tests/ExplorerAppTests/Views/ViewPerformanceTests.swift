import AppKit
import ExplorerCore
import Testing
@testable import ExplorerApp

/// How long the file views take with very large folders (targets: 10,000 items shown in under 0.3 s,
/// 100,000 in under 2 s, one more file appearing in a 100,000-item folder in under 5 ms).
///
/// The numbers are printed; a test fails only beyond a generous bound, since the Mac may be busy with
/// other things while the tests run. The folders are made up (a fake source hands over every item at
/// once), so this measures sorting, the list and the view, not the disk.
extension UITests {
    @Suite(.serialized) struct ViewPerformanceTests {
        private struct Timing {
            /// From asking for the folder until the view said it was loaded.
            var listed: Duration
            /// Laying out and drawing the window after that.
            var painted: Duration
            /// One more file arriving: until the view had its row and had drawn again.
            var insert: Duration
        }

        private func milliseconds(_ duration: Duration) -> Double {
            Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
        }

        private func measure<Content: BrowserContentView>(_ rig: ViewRig<Content>, count: Int) async throws -> Timing {
            let folder = "/big/\(count)"
            rig.world.places.roots = [Fixtures.folder(folder)]
            rig.world.sources.folders[Fixtures.folder(folder)] = Fixtures.many(count, in: folder)
            let clock = ContinuousClock()
            let start = clock.now
            rig.content.show(Fixtures.place(folder), selecting: [])
            let loaded = await HiddenWindows.waitUntil(30) {
                rig.content.summary.state == .loaded && rig.content.summary.itemCount == count
            }
            try #require(loaded, "the view never finished listing \(count) items")
            // The moment the view reported the full count, not the moment the wait noticed it.
            let listed = (rig.spy.lastSummaryChange ?? clock.now) - start
            let beforePaint = clock.now
            rig.display()
            let painted = clock.now - beforePaint

            let source = try #require(rig.world.sources.latest(for: Fixtures.place(folder)))
            let beforeInsert = clock.now
            source.send(.added([.fixture("\(folder)/item 000500 new.dat", size: 1, file: UInt64(count + 10))]))
            if rig.content.summary.itemCount != count + 1 {
                _ = await HiddenWindows.waitUntil(10) { rig.content.summary.itemCount == count + 1 }
            }
            rig.display()
            let insert = clock.now - beforeInsert
            #expect(rig.content.summary.itemCount == count + 1)
            return Timing(listed: listed, painted: painted, insert: insert)
        }

        private func report(_ view: String, _ count: Int, _ timing: Timing) {
            let line = String(format: "PERFORMANCE %@ view, %d items: listed in %.0f ms, painted in %.1f ms, one more file in %.2f ms",
                              view, count, milliseconds(timing.listed), milliseconds(timing.painted), milliseconds(timing.insert))
            print(line)
        }

        /// Very generous: these bounds only catch something gone badly wrong; the numbers that matter are
        /// the printed ones, read against the targets in each test.
        private func check(_ timing: Timing, count: Int) {
            let total = milliseconds(timing.listed) + milliseconds(timing.painted)
            #expect(total < (count >= 100_000 ? 20_000 : 5_000), "showing \(count) items took \(Int(total)) ms")
            #expect(milliseconds(timing.insert) < 500, "one more file took \(milliseconds(timing.insert)) ms")
        }

        @Test(arguments: [10_000, 100_000]) func columnView(count: Int) async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try ViewRigs.columns(TestWorld())
            let timing = try await measure(rig, count: count)
            report("column", count, timing)
            check(timing, count: count)
            // Only the rows on screen exist as views.
            #expect((rig.content.panes.last?.table.subviews.count ?? 0) < 200)
        }

        @Test(arguments: [10_000, 100_000]) func listView(count: Int) async throws {
            defer { HiddenWindows.closeAll() }
            let rig = try ViewRigs.list(TestWorld())
            let timing = try await measure(rig, count: count)
            report("list", count, timing)
            check(timing, count: count)
            #expect(rig.content.outline.subviews.count < 200)
        }

        @Test(arguments: [10_000, 100_000]) func iconView(count: Int) async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let rig = try ViewRigs.make(IconViewController(services: world.services), in: world)
            let timing = try await measure(rig, count: count)
            report("icon", count, timing)
            check(timing, count: count)
        }
    }
}
