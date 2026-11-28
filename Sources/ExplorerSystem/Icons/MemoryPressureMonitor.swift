import Foundation

/// Tells the app when macOS runs short of memory, so caches can be emptied.
///
/// macOS has no notification for this; the signal comes from a dispatch source. The monitor turns it into a
/// notification posted on the main thread, so the UI can observe it like any other (and tests can post one
/// themselves).
public final class MemoryPressureMonitor: Sendable {
    /// Posted on the main thread when macOS reports memory pressure (warning or critical).
    public static let didReceiveWarning = Notification.Name("ExplorerMemoryPressureDidReceiveWarning")

    private let source: any DispatchSourceMemoryPressure

    /// Starts watching. Each warning is posted to `center` as `didReceiveWarning`.
    public init(center: NotificationCenter = .default) {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler {
            center.post(name: MemoryPressureMonitor.didReceiveWarning, object: nil)
        }
        source.resume()
        self.source = source
    }

    deinit {
        source.cancel()
    }
}
