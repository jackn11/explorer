import Foundation

/// Keeps AppKit from ending the test process.
///
/// AppKit stops "the current run loop" as a matter of course: when it posts an event to wake its event
/// queue, when mouse tracking ends, when a window is ordered. In an app that ends one turn of the event
/// loop. In the test host there is no event loop; the only run loop running is the one Swift's `main` waits
/// in, and when that one is stopped the process exits with status 0 in the middle of a test (seen
/// 2026-11-24, at different tests on different runs).
///
/// So before the first UI test, a run loop of our own is started inside that outer one and never left. It is
/// entered from a run-loop block (not from main-queue work), which is what lets it serve the main dispatch
/// queue: from then on every test and every piece of main-thread work runs inside our loop, and a stop only
/// ends one turn of it.
enum HostRunLoop {
    private static var isRunning = false

    static func ensureRunning() async {
        guard !isRunning else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
                isRunning = true
                continuation.resume()
                while true {
                    CFRunLoopRunInMode(.defaultMode, 60, false)
                }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
    }
}
