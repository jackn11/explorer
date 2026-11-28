import AppKit
import ExplorerCore

// The path bar's own menu (a Control-click on a step of the path), and the bar showing itself while Option
// is held in a window that keeps it hidden. Both as in Finder.
extension BrowserWindowController {
    /// What a menu item of the path bar is about.
    final class PathBarTarget: NSObject {
        let url: URL
        let isFolder: Bool

        init(url: URL, isFolder: Bool) {
            self.url = url
            self.isFolder = isFolder
        }
    }

    /// Where Terminal is on every Mac.
    nonisolated static let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app", isDirectory: true)

    /// Finder's menu for a step of the path bar: Open, Open in New Tab (a folder), Show in Enclosing Folder
    /// (not for the top of a disk), Get Info, Copy “name” as Pathname, and for a folder Open in Terminal.
    func pathBarMenu(for url: URL, isFolder: Bool) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let target = PathBarTarget(url: url, isFolder: isFolder)
        func add(_ title: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = target
            menu.addItem(item)
        }
        add("Open", #selector(pathBarOpen(_:)))
        if isFolder { add("Open in New Tab", #selector(pathBarOpenInNewTab(_:))) }
        if url.standardizedFileURL.pathComponents.count > 1 { add("Show in Enclosing Folder", #selector(pathBarShowInEnclosingFolder(_:))) }
        menu.addItem(.separator())
        add("Get Info", #selector(pathBarGetInfo(_:)))
        menu.addItem(.separator())
        let name = url.path == "/" ? "/" : FileNames.shown(url.lastPathComponent)
        add("Copy “\(name)” as Pathname", #selector(pathBarCopyPathname(_:)))
        if isFolder {
            menu.addItem(.separator())
            add("Open in Terminal", #selector(pathBarOpenInTerminal(_:)))
        }
        return menu
    }

    private func pathBarTarget(_ sender: Any?) -> PathBarTarget? {
        (sender as? NSMenuItem)?.representedObject as? PathBarTarget
    }

    /// Open: a folder is shown here; the file at the end of the path goes to its app.
    @objc func pathBarOpen(_ sender: Any?) {
        guard let target = pathBarTarget(sender) else { return }
        if target.isFolder {
            open(.folder(target.url))
        } else {
            services.workspace.open([target.url], withApplicationAt: nil)
        }
    }

    @objc func pathBarOpenInNewTab(_ sender: Any?) {
        guard let target = pathBarTarget(sender), target.isFolder else { return }
        _ = manager?.newTab(in: self, at: .folder(target.url))
    }

    /// The folder the step is in, with the step selected there.
    @objc func pathBarShowInEnclosingFolder(_ sender: Any?) {
        guard let target = pathBarTarget(sender) else { return }
        open(.folder(target.url.deletingLastPathComponent()), selecting: [target.url])
    }

    @objc func pathBarGetInfo(_ sender: Any?) {
        guard let target = pathBarTarget(sender) else { return }
        services.info.showInfo(for: [target.url], services: services)
    }

    @objc func pathBarCopyPathname(_ sender: Any?) {
        guard let target = pathBarTarget(sender) else { return }
        services.pasteboard.clearContents()
        services.pasteboard.setString(Paths.display(target.url.path), forType: .string)
    }

    /// A Terminal window in the folder (Terminal opens one for a folder it is handed).
    @objc func pathBarOpenInTerminal(_ sender: Any?) {
        guard let target = pathBarTarget(sender), target.isFolder else { return }
        services.workspace.open([target.url], withApplicationAt: Self.terminal)
    }

    // MARK: The bar while Option is held

    /// The modifier keys changed in this window. Finder shows the path bar of a window that keeps it hidden
    /// for as long as Option is held (alone: with Command, Control or Shift it is a shortcut being pressed).
    func modifiersChanged(_ flags: NSEvent.ModifierFlags) {
        let held = flags.intersection([.command, .control, .option, .shift])
        peeksAtPathBar = held == [.option] && !services.settings.current.showsPathBar && !pathIsAtBottom
        // With the path along the foot of the window, the strip shows the folders while the key is held.
        foldersKeyChanged(isHeld: Self.isFoldersKey(held))
        // Under the preview, Rotate Left is Rotate Right while Option is held.
        preview.optionKeyChanged(held == [.option])
    }
}
