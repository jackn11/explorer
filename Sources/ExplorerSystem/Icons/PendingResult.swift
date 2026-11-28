import Foundation
import Synchronization

/// The meeting point between a caller that waits for an answer and whatever gives it: work finishing on
/// another thread, or the caller's task being cancelled. Whichever comes first resumes the caller, once;
/// what comes later is dropped.
final class PendingResult<Value: Sendable>: Sendable {
    private struct State {
        var continuation: CheckedContinuation<Value?, Never>?
        var isCancelled = false
        var cancelAction: (@Sendable () -> Void)?
    }

    private let state = Mutex(State())

    /// Whether the caller's task has been cancelled.
    var isCancelled: Bool {
        state.withLock { $0.isCancelled }
    }

    /// Hands over the waiting caller. Returns false, having answered nil, when the caller was cancelled
    /// before it began to wait: nothing should be started then.
    func begin(_ continuation: CheckedContinuation<Value?, Never>) -> Bool {
        let accepted = state.withLock { state -> Bool in
            guard !state.isCancelled else { return false }
            state.continuation = continuation
            return true
        }
        if !accepted {
            continuation.resume(returning: nil)
        }
        return accepted
    }

    /// Says how to stop the work that is under way. Runs it at once when the caller is already cancelled.
    func setCancelAction(_ action: @escaping @Sendable () -> Void) {
        let runNow = state.withLock { state -> Bool in
            guard !state.isCancelled else { return true }
            state.cancelAction = action
            return false
        }
        if runNow {
            action()
        }
    }

    /// Answers the caller, if it has not been answered yet.
    func finish(_ value: Value?) {
        let continuation = state.withLock { state -> CheckedContinuation<Value?, Never>? in
            defer { state.continuation = nil }
            return state.continuation
        }
        continuation?.resume(returning: value)
    }

    /// The caller's task was cancelled: stops the work (when it said how) and answers nil.
    func cancel() {
        let action = state.withLock { state -> (@Sendable () -> Void)? in
            state.isCancelled = true
            defer { state.cancelAction = nil }
            return state.cancelAction
        }
        action?()
        finish(nil)
    }
}
