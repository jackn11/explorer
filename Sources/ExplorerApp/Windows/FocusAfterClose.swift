import AppKit
import ExplorerCore

/// Where the keyboard goes when the Explorer window that has it is closed. The system gives it to the
/// app's next window and brings that window to the front, even from behind other apps' windows. Here it
/// goes to the window that stood right behind the closed one: when that is one of Explorer's, the system's
/// choice is that window anyway; when it is another app's window, that app is made the active one, and
/// Explorer's other windows stay where they are (they cannot take the keyboard while the window closes, so
/// the system brings none of them forward). Closing a tab is left alone: the next tab takes its place.
final class FocusAfterClose: NSObject {
    private let windows: any WindowPresenting
    /// Whether Explorer is the active app (only then is a closed window the one being worked in).
    var isActive: () -> Bool = { NSApp.isActive }
    /// The app's windows, to pass over while one of them closes.
    var appWindows: () -> [NSWindow] = { NSApp.windows }
    /// How long Explorer's windows are passed over at most, should the app not become inactive.
    var passOverFor: Duration = .seconds(1)
    private var passedOver: [PassableForKeyboard] = []

    init(windows: any WindowPresenting) {
        self.windows = windows
    }

    func start() {
        NotificationCenter.default.addObserver(self, selector: #selector(willClose(_:)), name: NSWindow.willCloseNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(resignedActive), name: NSApplication.didResignActiveNotification, object: nil)
    }

    func stop() {
        NotificationCenter.default.removeObserver(self)
        restore()
    }

    /// The app whose window stands right behind `closing` in `stack` (front to back), when it is not
    /// Explorer: nil when the window behind is Explorer's, when there is none, or when its owner is unknown.
    static func appBehind(_ closing: Int, in stack: [StackedWindow]) -> pid_t? {
        guard let index = stack.firstIndex(where: { $0.number == closing }), index + 1 < stack.count else { return nil }
        let behind = stack[index + 1]
        return behind.isExplorer || behind.owner == 0 ? nil : behind.owner
    }

    @objc private func willClose(_ notification: Notification) {
        guard let window = notification.object as? PassableForKeyboard, window.isKeyWindow, isActive(),
              (window.tabbedWindows?.count ?? 0) < 2,
              let app = Self.appBehind(window.windowNumber, in: windows.windowStack) else { return }
        passedOver = appWindows().compactMap { $0 as? PassableForKeyboard }.filter { $0 !== window && !$0.passedOverForKeyboard }
        for other in passedOver { other.passedOverForKeyboard = true }
        let handed = windows.activate(processIdentifier: app)
        Log.app.info("a closed window's place goes to the app behind it: \(handed ? "made active" : "the system did not make it active", privacy: .public)")
        let wait = passOverFor
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: wait)
            self?.restore()
        }
    }

    @objc private func resignedActive() {
        restore()
    }

    private func restore() {
        for window in passedOver { window.passedOverForKeyboard = false }
        passedOver = []
    }
}
