import Foundation
import Testing

/// Starts every UI test inside the host run loop (see `HostRunLoop`) and ends it the same way: all windows
/// are taken down, and the test fails if any window of the test process could have been seen or the process
/// took the keyboard (`HiddenWindows.finishTest`).
///
/// Applied once, on the `UITests` parent suite; it covers every test nested in it.
struct UITestScope: TestTrait, SuiteTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        await HostRunLoop.ensureRunning()
        do {
            try await function()
        } catch {
            await Self.finish()
            throw error
        }
        await Self.finish()
    }

    @MainActor private static func finish() {
        for problem in HiddenWindows.finishTest() {
            Issue.record("\(problem)")
        }
    }
}
