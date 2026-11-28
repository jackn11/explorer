import AppKit
import ExplorerCore

/// Full Disk Access: whether Explorer has it, and the one-time explanation of why it asks.
///
/// macOS has no call that says whether an app has Full Disk Access. What can be done is to try reading
/// something only that permission opens: the read is refused silently (no prompt appears), and macOS then
/// lists Explorer in the Full Disk Access pane, ready to be switched on.
public enum FullDiskAccess {
    /// What a probe found.
    public enum State: Sendable, Equatable {
        case granted
        case notGranted
        /// Nothing to probe was there, so nothing can be said.
        case unknown
    }

    /// Set in the app's store once the explanation has been dealt with (either button), or was not needed.
    public static let firstLaunchKey = WindowManager.firstLaunchKey

    /// The Full Disk Access pane of System Settings.
    public static let settingsPane = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")

    /// Tries to open, for reading, files that only Full Disk Access opens: the user's privacy database,
    /// then Safari's folder. Reads nothing from them. Touches the disk: called off the main thread.
    public nonisolated static func probe(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> State {
        let candidates = [
            home.appendingPathComponent("Library/Application Support/com.apple.TCC/TCC.db").path,
            home.appendingPathComponent("Library/Safari").path,
        ]
        for path in candidates {
            let descriptor = open(path, O_RDONLY | O_NONBLOCK)
            if descriptor >= 0 {
                close(descriptor)
                return .granted
            }
            // "Operation not permitted" is the privacy system's refusal. A missing file says nothing.
            if errno == EPERM || errno == EACCES { return .notGranted }
        }
        return .unknown
    }

    /// The probe, run away from the main thread.
    @concurrent public nonisolated static func state(home: URL = FileManager.default.homeDirectoryForCurrentUser) async -> State {
        probe(home: home)
    }

    /// At the first launch: explains, in a sheet on `window`, why Explorer asks for Full Disk Access, unless
    /// it has it already. "Open System Settings" opens the right pane. Either way the explanation is not
    /// shown again. Returns whether the sheet was shown.
    @discardableResult
    public static func explainIfNeeded(services: AppServices, on window: NSWindow?,
                                       state: @Sendable () async -> State = { await FullDiskAccess.state() }) async -> Bool {
        guard !services.store.bool(forKey: firstLaunchKey) else { return false }
        let found = await state()
        Log.system.info("first launch; full disk access: \(String(describing: found), privacy: .public)")
        guard found != .granted else {
            services.store.set(true, forKey: firstLaunchKey)
            return false
        }
        let answer = await services.windows.ask(explanation(), in: window)
        services.store.set(true, forKey: firstLaunchKey)
        if answer == .alertFirstButtonReturn, let pane = settingsPane {
            services.workspace.open([pane], withApplicationAt: nil)
        }
        return true
    }

    /// The explanation itself.
    static func explanation() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Explorer needs Full Disk Access to show every folder"
        alert.informativeText = """
        Without it, macOS asks about Desktop, Documents, Downloads and other folders one at a time, and \
        some folders (Mail, Safari, other apps’ data) can’t be shown at all.

        In System Settings, under Privacy & Security > Full Disk Access, switch Explorer on. It takes \
        effect the next time Explorer starts.
        """
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Not Now")
        return alert
    }
}
