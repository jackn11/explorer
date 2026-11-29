import Foundation

/// What Explorer does about a run of Filing's assistant when it quits. What a model has answered is paid for,
/// so a run under way, the person's or Explorer's own, is stopped and kept as far as it was answered before
/// the app is gone; only the request still being waited for is given up.
public enum FilingQuit {
    /// No longer than this is waited: a run that does not stop in that time is given up.
    public nonisolated static let patience: Duration = .seconds(3)

    /// True while a run is under way: both kinds hold the gate until what they brought has been kept.
    public static func isNeeded(_ asking: FilingAsking?) -> Bool { asking?.gate.isTaken == true }

    /// Stops the runs under way and waits, no longer than `patience`, until what they were answered is kept.
    public static func keepRuns(asking: FilingAsking, autopilot: FilingAutopilot?, patience: Duration = patience) async {
        asking.runner.stop()
        autopilot?.stop()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = Once(continuation)
            Task {
                await asking.gate.whenFree()
                once.resume()
            }
            Task {
                try? await Task.sleep(for: patience)
                once.resume()
            }
        }
    }

    /// Goes on once, with whichever comes first.
    private final class Once {
        private var continuation: CheckedContinuation<Void, Never>?
        init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }

        func resume() {
            continuation?.resume()
            continuation = nil
        }
    }
}
