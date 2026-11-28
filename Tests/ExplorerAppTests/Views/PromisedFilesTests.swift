import AppKit
import UniformTypeIdentifiers
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

/// Stands in for the app a drag comes from (Mail, Photos): it promises one file and writes it where it is
/// told to. Its two methods are called by the system on a queue of its own.
nonisolated final class TestPromiser: NSObject, NSFilePromiseProviderDelegate, @unchecked Sendable {
    let name: String
    let contents: Data

    init(name: String, contents: Data) {
        self.name = name
        self.contents = contents
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        name
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping ((any Error)?) -> Void) {
        do {
            try contents.write(to: url)
            completionHandler(nil)
        } catch {
            completionHandler(error)
        }
    }
}

extension UITests {
    /// Files another app promises while they are dragged (a Mail attachment, a photo from Photos). The
    /// promise here is the test's own, on a pasteboard of its own: no other app is involved.
    @Suite struct PromisedFilesTests {
        /// A drag that carries a promise and no file is seen as one, and dropped into a folder it counts as a
        /// copy.
        @Test func aDragOfPromisedFilesIsSeenAndCountsAsACopy() throws {
            let scratch = try ScratchFolder()
            let inbox = try scratch.folder("Inbox")
            let promiser = TestPromiser(name: "attachment.txt", contents: Data("from Mail".utf8))
            let drag = FakeDraggingInfo(files: [], sequence: 1, allows: .copy)
            drag.draggingPasteboard.clearContents()
            #expect(drag.draggingPasteboard.writeObjects([NSFilePromiseProvider(fileType: UTType.plainText.identifier, delegate: promiser)]))
            let drops = FileDrops()
            #expect(drops.carriesPromises(drag))
            #expect(PromisedFiles.receivers(on: drag.draggingPasteboard).count == 1)
            #expect(drops.action(for: drag, into: inbox) == .copy)
        }

        /// The files of a drop arrive one by one, on whatever queue the system uses: the answer comes once
        /// every promised file has been noted, without the ones that failed.
        @Test func theFilesOfADropAreAnsweredOnceAllHaveArrived() async {
            let reception = PromisedFiles.Reception(expected: 3)
            let a = URL(fileURLWithPath: "/fixtures/Inbox/a.txt")
            let b = URL(fileURLWithPath: "/fixtures/Inbox/b.txt")
            let c = URL(fileURLWithPath: "/fixtures/Inbox/c.txt")
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { reception.note(a) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.10) { reception.note(b, failed: true) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) { reception.note(c) }
            // (In whatever order they came: three timers due close together may fire at once on a busy Mac.)
            let arrived = await reception.files()
            #expect(Set(arrived) == [a, c] && arrived.count == 2, "\(arrived)")
            // Everything there before it is asked for: answered at once.
            let early = PromisedFiles.Reception(expected: 1)
            early.note(a)
            #expect(await early.files() == [a])
            // A file that never comes: after the patience given, what has arrived.
            let slow = PromisedFiles.Reception(expected: 2)
            slow.note(a)
            #expect(await slow.files(patience: 0.2) == [a])
            // Nothing promised, nothing to wait for.
            #expect(await PromisedFiles.Reception(expected: 0).files().isEmpty)
        }

        @Test func aPlainDragOfFilesCarriesNoPromiseAndASourceThatAllowsNoCopyGetsNothing() throws {
            let scratch = try ScratchFolder()
            let inbox = try scratch.folder("Inbox")
            let drops = FileDrops()
            #expect(!drops.carriesPromises(FakeDraggingInfo(files: [scratch.url], sequence: 1)))
            let promiser = TestPromiser(name: "a.txt", contents: Data())
            let drag = FakeDraggingInfo(files: [], sequence: 2, allows: .move)
            drag.draggingPasteboard.clearContents()
            #expect(drag.draggingPasteboard.writeObjects([NSFilePromiseProvider(fileType: UTType.plainText.identifier, delegate: promiser)]))
            #expect(drops.carriesPromises(drag))
            #expect(drops.action(for: drag, into: inbox) == .none)
            // Never into the Trash.
            let trash = scratch.url.appendingPathComponent(".Trash/x", isDirectory: true)
            #expect(drops.action(for: drag, into: trash) == .none)
        }
    }
}
