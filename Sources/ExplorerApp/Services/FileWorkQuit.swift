import ExplorerCore
import Foundation

/// What Explorer finishes before it quits: files it is moving, and what it writes down about them (the record of
/// each change, what a filing decided about its suggestions).
///
/// Quitting let go of all of it at once. A filing whose files were still being moved stopped where it was, with
/// nothing on record of what it had moved and its suggestions still waiting; and a change made a moment before
/// could miss its record, which is written just after the change.
public enum FileWorkQuit {
    /// What is under way is given this long to finish.
    public nonisolated static let patience: Duration = .seconds(3)
    /// A filing that is still under way then is told to end after the item it is moving, and given this long
    /// more to do so and to be written down. Work that outlasts that too is left where it is, as it always was.
    public nonisolated static let grace: Duration = .seconds(1.5)

    /// True while something is being done to files or written down about it.
    public static func isNeeded(_ operations: FileOperations) -> Bool { operations.activeCount > 0 }

    /// Waits until nothing is under way: no longer than `patience`; then, with filings told to end after the item
    /// they are moving (`FileOperations.endFilingsAfterTheItemBeingMoved`), no longer than `grace` more.
    public static func finish(_ operations: FileOperations, patience: Duration = patience, grace: Duration = grace) async {
        let clock = ContinuousClock()
        var end = clock.now + patience
        while operations.activeCount > 0, clock.now < end {
            try? await Task.sleep(for: .milliseconds(5))
        }
        guard operations.activeCount > 0 else { return }
        operations.endFilingsAfterTheItemBeingMoved()
        end = clock.now + grace
        while operations.activeCount > 0, clock.now < end {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Everything Explorer waits for before it quits, or nil when there is nothing: a run of Filing's assistant
    /// stopped and kept as far as it was answered (`FilingQuit`), and what is being done to files finished and
    /// written down. Both at once, each for no longer than its own patience.
    public static func beforeQuitting(asking: FilingAsking?, autopilot: FilingAutopilot?, operations: FileOperations?) -> (@MainActor () async -> Void)? {
        let asking = asking.flatMap { FilingQuit.isNeeded($0) ? $0 : nil }
        let operations = operations.flatMap { isNeeded($0) ? $0 : nil }
        guard asking != nil || operations != nil else { return nil }
        return {
            await withTaskGroup(of: Void.self) { group in
                if let asking { group.addTask { await FilingQuit.keepRuns(asking: asking, autopilot: autopilot) } }
                if let operations { group.addTask { await finish(operations) } }
            }
        }
    }
}
