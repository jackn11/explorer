import AppKit
import ExplorerCore

/// Asked once, at the first launch: whether Explorer should be the Mac's file viewer, so that folders open
/// in it and "Show in Finder" in other apps comes to it. Not asked where it is already, or where the setting
/// cannot be told (`NoFileViewerSetting`). Either answer settles the question; the box in Explorer's Settings
/// changes it later, and takes it back to Finder.
public enum FileViewerQuestion {
    /// Set in the app's store once the question has been dealt with, or was not needed.
    public static let askedKey = "AskedToBeTheFileViewer"

    /// Returns whether the question was asked.
    @discardableResult
    public static func askIfNeeded(services: AppServices, on window: NSWindow?) async -> Bool {
        guard !services.store.bool(forKey: askedKey), let isExplorer = services.fileViewer.isExplorer else { return false }
        services.store.set(true, forKey: askedKey)
        guard !isExplorer else { return false }
        let answer = await services.windows.ask(question(), in: window)
        guard answer == .alertFirstButtonReturn else { return true }
        if !services.fileViewer.makeExplorer() {
            _ = await services.windows.ask(failure(), in: window)
        }
        return true
    }

    static func question() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Make Explorer your default file viewer?"
        alert.informativeText = """
        Folders you open, and “Show in Finder” in other apps, will go to Explorer instead of Finder. Folders \
        follow from the next time you log in.

        You can switch back to Finder any time in Explorer’s Settings.
        """
        alert.addButton(withTitle: "Make Default")
        alert.addButton(withTitle: "Not Now")
        return alert
    }

    static func failure() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Explorer could not be made the default file viewer"
        alert.informativeText = "macOS did not take the change. You can try again in Explorer’s Settings."
        alert.addButton(withTitle: "OK")
        return alert
    }
}
