import AppKit
import ExplorerCore

// What opening means (a double-click, Command-Down, File > Open and its variants): a folder is shown, an
// alias or a symbolic link is followed first, everything else goes to its app.
extension BrowserWindowController {
    /// Where a folder that is being opened is shown.
    nonisolated enum OpenTarget: Equatable, Sendable {
        /// In this tab.
        case here
        case newTab
        case newWindow
        /// In a new window, and this window closes (Option-double-click, Open and Close Window).
        case newWindowClosingThis
    }

    /// Finder's rule for a click with modifier keys: Option opens a new window and closes this one;
    /// Command opens a new tab, or a new window when "Open folders in tabs" is off. The folder dialog shows
    /// every folder in itself.
    func openTarget(for modifiers: NSEvent.ModifierFlags) -> OpenTarget {
        if isFolderDialog { return .here }
        if modifiers.contains(.option) { return .newWindowClosingThis }
        if modifiers.contains(.command) { return services.settings.current.opensFoldersInTabs ? .newTab : .newWindow }
        return .here
    }

    /// Opens items. Folders (that are not packages) are shown; files, apps and other packages go to their
    /// apps; an alias or a symbolic link is resolved off the main thread and its original treated the same
    /// way. A link whose original cannot be found gets Finder's dialog for it (`tellAboutBrokenAlias`).
    func open(_ items: [FileItem], in target: OpenTarget) {
        guard !items.isEmpty else { return }
        func isLink(_ item: FileItem) -> Bool { item.isAliasFile || item.isSymbolicLink }
        let folders = items.filter { !isLink($0) && $0.isFolder }.map(\.url)
        let files = items.filter { !isLink($0) && !$0.isFolder }.map(\.url)
        let links = items.filter(isLink).map(\.url)
        guard !links.isEmpty else {
            finishOpening(folders: folders, files: files, in: target)
            return
        }
        Task { [weak self, places] in
            var folders = folders
            var files = files
            var broken: [URL] = []
            for link in links {
                switch await places.resolveLink(link) {
                case .folder(let url): folders.append(url)
                case .file(let url): files.append(url)
                case .broken: broken.append(link)
                }
            }
            self?.finishOpening(folders: folders, files: files, in: target)
            // One dialog for each alias that leads nowhere, as in Finder.
            for link in broken { await self?.tellAboutBrokenAlias(link) }
        }
    }

    /// Finder's dialog for an alias whose original cannot be found (N6): "OK" leaves it, "Fix Alias…"
    /// (N175) asks for the item the alias should open (N173) and makes the alias point there, "Delete
    /// Alias" (N176) moves the alias to the Trash. A symbolic link is treated the same way.
    func tellAboutBrokenAlias(_ link: URL) async {
        let name = FileNames.shown(link.lastPathComponent)
        let alert = NSAlert()
        alert.messageText = "The alias “\(name)” can’t be opened because the original item can’t be found."
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Fix Alias…")
        alert.addButton(withTitle: "Delete Alias")
        switch await services.windows.ask(alert, in: window) {
        case .alertSecondButtonReturn:
            let message = "Select the item you want alias “\(name)” to open."
            guard let chosen = await services.windows.chooseItem(message: message, in: window) else { return }
            do throws(FileChangeError) {
                try await services.operations.fixAlias(link, to: chosen)
            } catch {
                let failed = NSAlert()
                failed.messageText = "The alias “\(name)” can’t be fixed."
                failed.informativeText = "You may not have permission to change the folder it is in."
                await tell(failed)
            }
        case .alertThirdButtonReturn:
            trashItems([link])
        default:
            break
        }
    }

    /// Files or folders dragged to the folder dialog from another window or another app: the dialog shows
    /// the first of them, a folder as the folder shown and anything else in its folder, as the system's
    /// panel does. Nothing is moved. Returns whether the drop was taken.
    @discardableResult
    func showDropped(_ urls: [URL]) -> Bool {
        guard isFolderDialog, let first = urls.first else { return false }
        Task { [weak self, places] in
            switch await places.kind(first) {
            case .folder: self?.open(.folder(first))
            case .file: self?.open(.folder(first.deletingLastPathComponent()), selecting: [first])
            case .missing: break
            }
        }
        return true
    }

    private func finishOpening(folders: [URL], files: [URL], in target: OpenTarget) {
        // The folder dialog opens no file and nothing elsewhere: a folder is shown in it, the first of several.
        if isFolderDialog {
            if let first = folders.first { open(.folder(first)) }
            return
        }
        // A smart folder opens here as a place, as Finder opens it in its own window.
        let searches = files.filter { $0.pathExtension.lowercased() == "savedsearch" }
        let files = files.filter { $0.pathExtension.lowercased() != "savedsearch" }
        if !files.isEmpty { services.workspace.open(files, withApplicationAt: nil) }
        let places = folders.map { Location.folder($0) } + searches.map { Location.savedSearch($0) }
        guard !places.isEmpty || !files.isEmpty else { return }
        var folderTarget = target
        // Several folders cannot share this tab: each gets its own, as in Finder.
        if target == .here, places.count > 1 {
            folderTarget = services.settings.current.opensFoldersInTabs ? .newTab : .newWindow
        }
        show(places, in: folderTarget)
        if target == .newWindowClosingThis, manager != nil { window?.close() }
    }

    /// Shows places in this tab, in new tabs or in new windows.
    func show(_ locations: [Location], in target: OpenTarget) {
        guard let first = locations.first else { return }
        guard let manager, target != .here else {
            open(first)
            return
        }
        switch target {
        case .here:
            break
        case .newTab:
            // Each new tab goes after the one before it, so they stand in the order of the selection.
            var last = self
            for location in locations { last = manager.newTab(in: last, at: location) }
        case .newWindow, .newWindowClosingThis:
            for location in locations { manager.newWindow(at: location) }
        }
    }
}
