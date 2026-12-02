import Foundation
import Testing
@testable import ExplorerSystem

/// Work that is waited for only so long (what Spotlight is asked for a build): an answer in time is given,
/// one that is late is not waited for, and while it is still on its way nothing more is started.
@Suite struct TimedQuestionTests {
    @Test func anAnswerInTimeIsGiven() {
        let question = TimedQuestion<Int>()
        #expect(question.ask(waitingAtMost: 5) { 7 } == 7)
        #expect(question.ask(waitingAtMost: 5) { 8 } == 8)
        #expect(question.asked == 2)
    }

    @Test func aLateAnswerIsNotWaitedForAndNothingMoreIsStartedUntilItHasEnded() async throws {
        let question = TimedQuestion<Int>()
        let held = DispatchSemaphore(value: 0)
        let started = Date()
        #expect(question.ask(waitingAtMost: 0.1) { held.wait(); return 1 } == nil)
        #expect(Date().timeIntervalSince(started) < 3)
        // The first is still on its way: these are not started, and answer at once.
        let again = Date()
        #expect(question.ask(waitingAtMost: 5) { 2 } == nil)
        #expect(question.ask(waitingAtMost: 5) { 3 } == nil)
        #expect(Date().timeIntervalSince(again) < 1)
        #expect(question.asked == 1)
        // It ends at last: the next ask goes.
        held.signal()
        var answer: Int?
        for _ in 0..<200 where answer == nil {
            answer = question.ask(waitingAtMost: 5) { 4 }
            if answer == nil { try await Task.sleep(for: .milliseconds(20)) }
        }
        #expect(answer == 4 && question.asked == 2)
    }

    @Test func whenFilesWereLastOpenedIsAskedOfSpotlightWithoutHoldingABuildUp() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try "a note".write(to: folder.appendingPathComponent("note.txt"), atomically: true, encoding: .utf8)
        // Whatever Spotlight says of a folder made a moment ago (most likely nothing), it is said within
        // the time given; and no folders asked about is no question at all.
        let started = Date()
        _ = DocumentText.lastOpenedDates(under: [folder], waitingAtMost: 1)
        #expect(Date().timeIntervalSince(started) < 4)
        #expect(DocumentText.lastOpenedDates(under: []).isEmpty)
    }
}
