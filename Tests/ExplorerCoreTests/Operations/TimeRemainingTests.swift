import Foundation
import Testing
@testable import ExplorerCore

/// The time a copy has left, in the words of Finder's progress window.
@Suite struct TimeRemainingTests {
    @Test func nothingIsSaidUntilTwoSecondsHaveBeenWatched() {
        var remaining = TimeRemaining()
        #expect(remaining.secondsLeft(bytesTotal: 1_000) == nil)
        remaining.note(bytesDone: 0, at: 10)
        remaining.note(bytesDone: 100, at: 11)
        #expect(remaining.secondsLeft(bytesTotal: 1_000) == nil)
        remaining.note(bytesDone: 200, at: 12)
        // 100 a second, 800 to go.
        #expect(remaining.secondsLeft(bytesTotal: 1_000) == 8)
    }

    @Test func theSpeedIsTheLastTenSecondsNotTheWholeCopy() {
        var remaining = TimeRemaining()
        // Fast for a minute (1,000 a second), then slow (10 a second) for twenty seconds.
        for second in 0...60 { remaining.note(bytesDone: Int64(second) * 1_000, at: TimeInterval(second)) }
        for second in 61...80 { remaining.note(bytesDone: 60_000 + Int64(second - 60) * 10, at: TimeInterval(second)) }
        let left = remaining.secondsLeft(bytesTotal: 61_200)
        // 1,000 still to go at 10 a second.
        #expect(left == 100)
    }

    @Test func nothingMovingSaysNothingAndACountThatFellStartsAgain() {
        var remaining = TimeRemaining()
        remaining.note(bytesDone: 500, at: 0)
        remaining.note(bytesDone: 500, at: 5)
        #expect(remaining.secondsLeft(bytesTotal: 1_000) == nil)
        remaining.note(bytesDone: 900, at: 6)
        #expect(remaining.secondsLeft(bytesTotal: 1_000) != nil)
        // Another copy begins: the count is lower than before.
        remaining.note(bytesDone: 10, at: 7)
        #expect(remaining.secondsLeft(bytesTotal: 1_000) == nil)
    }

    @Test func theWordsAreFinders() {
        #expect(TimeRemaining.words(for: 0) == "About 5 seconds")
        #expect(TimeRemaining.words(for: 8) == "About 10 seconds")
        #expect(TimeRemaining.words(for: 42) == "About 40 seconds")
        #expect(TimeRemaining.words(for: 57) == "About 55 seconds")
        #expect(TimeRemaining.words(for: 58) == "About a minute")
        #expect(TimeRemaining.words(for: 89) == "About a minute")
        #expect(TimeRemaining.words(for: 90) == "About 2 minutes")
        #expect(TimeRemaining.words(for: 60 * 12 + 10) == "About 12 minutes")
        #expect(TimeRemaining.words(for: 60 * 59.6) == "About an hour")
        #expect(TimeRemaining.words(for: 60 * 80) == "About an hour")
        #expect(TimeRemaining.words(for: 3600 * 3) == "About 3 hours")
        #expect(TimeRemaining.words(for: 3600 * 30) == "About a day")
        #expect(TimeRemaining.words(for: 86400 * 3) == "About 3 days")
        #expect(TimeRemaining.estimating == "Estimating time remaining…")
    }
}
