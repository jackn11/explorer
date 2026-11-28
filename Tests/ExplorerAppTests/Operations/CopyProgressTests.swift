import AppKit
@testable import ExplorerCore
import Testing
@testable import ExplorerApp

extension UITests {
    /// The window that shows a copy which takes a while.
    @Suite struct CopyProgressTests {
        @Test func aQuickCopyNeverShowsTheWindow() async {
            let world = TestWorld()
            let progress = CopyProgressController(services: world.services, delay: 0.3)
            progress.begin(title: "Copying “a.txt”", control: CopyControl())
            await HiddenWindows.settle(0.1)
            progress.finish()
            await HiddenWindows.settle(0.4)
            #expect(world.windows.shown.isEmpty)
            #expect(!progress.isShown)
        }

        @Test func aCopyThatTakesAWhileShowsWhatItIsDoingAndCanBeStopped() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            world.windows.parksWindows = true
            let control = CopyControl()
            // The test's own clock, so that the time left can be worked out without waiting.
            var clock: TimeInterval = 100
            let progress = CopyProgressController(services: world.services, delay: 0.05, now: { clock })
            progress.begin(title: "Copying 3 items", control: control)
            #expect(await HiddenWindows.waitUntil { progress.isShown })
            #expect(world.windows.shown.count == 1)
            #expect(world.windows.problems.isEmpty)
            #expect(progress.titleLabel.stringValue == "Copying 3 items")
            // Before the sizes are known: an indeterminate bar.
            progress.update()
            #expect(progress.bar.isIndeterminate)
            #expect(progress.detailLabel.stringValue == "Preparing to copy…")
            // With sizes: how much of how much.
            control.update {
                $0.bytesTotal = 2_000_000
                $0.bytesDone = 500_000
            }
            progress.update()
            #expect(!progress.bar.isIndeterminate)
            #expect(progress.bar.doubleValue == 500_000)
            // Finder's line: the amounts, then the time left, which is not known in the first seconds.
            #expect(progress.detailLabel.stringValue == "500 KB of 2 MB – Estimating time remaining…")
            // Four seconds later another 500 KB are done: 125 KB a second, 1 MB to go.
            clock = 104
            control.update { $0.bytesDone = 1_000_000 }
            progress.update()
            #expect(progress.detailLabel.stringValue == "1 MB of 2 MB – About 10 seconds")
            // Stop asks the copy to end; the window stays until the copy says it is over.
            progress.stop(nil)
            #expect(control.isCancelled)
            #expect(progress.detailLabel.stringValue == "Stopping…")
            #expect(progress.isShown)
            progress.finish()
            #expect(!progress.isShown)
        }

        /// Window > Show Progress Window: work still in its delay shows its window at once, with the
        /// words of its kind ("Compress", "Preparing to compress …").
        @Test func showProgressWindowBringsUpTheWorkUnderWay() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            world.windows.parksWindows = true
            let controller = BrowserWindowController(services: world.services, location: .folder(URL(fileURLWithPath: "/fixtures/a")))
            let progress = CopyProgressController(services: world.services, delay: 60)
            progress.begin(title: "Compressing “a” to “a.zip”", control: CopyControl(), panelTitle: "Compress",
                           waiting: "Preparing to compress “a.zip”.")
            controller.showProgressWindow(nil)
            #expect(progress.isShown)
            #expect(progress.panel?.title == "Compress")
            #expect(progress.detailLabel.stringValue == "Preparing to compress “a.zip”.")
            progress.finish()
            // Nothing under way: the error sound.
            let sounds = world.feedback.errorSounds
            controller.showProgressWindow(nil)
            #expect(world.feedback.errorSounds == sounds + 1)
            controller.window?.close()
        }

        @Test func theWordsAreFinders() {
            #expect(BrowserWindowController.copyTitle([URL(fileURLWithPath: "/fixtures/a/report.pdf")]) == "Copying “report.pdf”")
            #expect(BrowserWindowController.copyTitle([URL(fileURLWithPath: "/a"), URL(fileURLWithPath: "/b")]) == "Copying 2 items")
            var progress = CopyControl.Progress()
            progress.filesDone = 4
            #expect(CopyProgressController.detail(for: progress) == "4 items copied")
            progress.bytesTotal = 1_330_000_000
            progress.bytesDone = 64_000_000
            #expect(CopyProgressController.detail(for: progress, timeLeft: 70) == "64 MB of 1.33 GB – About a minute")
            #expect(CopyProgressController.detail(for: progress, estimates: true) == "64 MB of 1.33 GB – Estimating time remaining…")
            #expect(CopyProgressController.detail(for: progress) == "64 MB of 1.33 GB")
        }
    }
}
