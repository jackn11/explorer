import Foundation
import Testing
@testable import ExplorerSystem

/// A throwaway folder named `explorer-tests-<uuid>` under the temporary directory (never a personal folder).
/// `scripts/mac-clean.sh` looks for that name, so a test that forgets to remove it is found.
struct TestFolder {
    let url: URL

    init() throws {
        url = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}

/// Waits until `condition` holds, looking every few milliseconds, for at most `timeout`. Returns whether it
/// came to hold. Other test runs may share the machine, so the limits are generous; a wait
/// that succeeds returns at once.
@MainActor
func waitUntil(timeout: Duration = .seconds(10), _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        if ContinuousClock.now >= deadline { return false }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return true
}

/// Gives work that was already queued for the main actor a chance to run, then waits a little longer, to
/// show that something does *not* happen.
@MainActor
func settle(_ duration: Duration = .milliseconds(150)) async {
    try? await Task.sleep(for: duration)
}

/// Runs blocking work off the main thread and returns its result.
func offMain<Result: Sendable>(_ work: @escaping @Sendable () -> Result) async -> Result {
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
            continuation.resume(returning: work())
        }
    }
}

/// Holds callers at one point until they are let through: for a test that needs a read to be under way.
final class Gate: @unchecked Sendable {
    // `@unchecked Sendable`: both values are read and written under `condition`.
    private let condition = NSCondition()
    private var closed = false
    private var waitingCount = 0

    func close() { condition.withLock { closed = true } }

    func open() {
        condition.withLock {
            closed = false
            condition.broadcast()
        }
    }

    /// How many callers are being held right now.
    var waiting: Int { condition.withLock { waitingCount } }

    /// Returns at once while the gate is open, otherwise when it opens.
    func pass() {
        condition.lock()
        waitingCount += 1
        while closed { condition.wait() }
        waitingCount -= 1
        condition.unlock()
    }
}

/// Collects what a callback delivered, on the main actor.
@MainActor
final class Collected<Value> {
    private(set) var values: [Value] = []

    func add(_ value: Value) {
        values.append(value)
    }

    var count: Int { values.count }
    var last: Value? { values.last }
}
