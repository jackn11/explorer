import Foundation
import Testing
@testable import ExplorerSystem

/// What the system calls for every file another app promised in a drag.
@Suite struct PromisedFilesReaderTests {
    /// The system calls it on a queue of its own, never on the main thread: it has to be callable there. (A
    /// closure that belongs to the main actor ends the program when another thread calls it, which is how
    /// Explorer 0.1.24 ended when a promised file was dropped on it.)
    @Test func itIsCalledOnAQueueOfTheSystemsOwn() async {
        let reception = PromisedFiles.Reception(expected: 2)
        let reader = PromisedFiles.reader(noting: reception)
        let written = URL(fileURLWithPath: "/fixtures/Inbox/attachment.txt")
        let failed = URL(fileURLWithPath: "/fixtures/Inbox/other.txt")
        let queue = OperationQueue()
        queue.addOperation { reader(written, nil) }
        queue.addOperation { reader(failed, CocoaError(.fileWriteUnknown)) }
        #expect(await reception.files(patience: 10) == [written])
    }
}
