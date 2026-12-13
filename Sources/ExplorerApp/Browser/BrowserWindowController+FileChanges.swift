import AppKit
import ExplorerCore

// Changing files from a window: rename in place, new folder, new folder with the selection. The checks and
// the questions are Finder's (`FileNames`, `RenameMessages`); the changes themselves are made by
// `services.operations`, which also keeps them on the undo list.

extension BrowserWindowController {
    // MARK: Commands

    /// File > Rename, and Return in a file view: the selected item's name becomes an editor.
    @objc public func renameSelection(_ sender: Any?) {
        let selected = content.selectedItems
        if selected.count > 1 {
            renameSeveral(selected)
            return
        }
        content.beginRename(with: nil)
    }

    /// File > Rename N Items… (several selected): Finder's window for renaming them at once (Replace Text,
    /// Add Text, Format), then every name checked before anything is renamed. One undo step for all.
    func renameSeveral(_ items: [FileItem]) {
        guard let folder = Self.commonFolder(of: items.map(\.url)) else { return }
        let form = BatchRenameForm(first: items[0])
        let alert = NSAlert()
        alert.messageText = "Rename \(items.count) Items"
        alert.accessoryView = form.view
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        fileChange = Task { [weak self] in
            guard let self else { return }
            let answer = await self.services.windows.ask(alert, in: self.window)
            guard answer == .alertFirstButtonReturn else { return }
            let old = items.map { FileNames.shown($0.name) }
            let new = BatchRename.newNames(for: old, isFolder: items.map(\.isFolder), rule: form.rule)
            let existing = await Task.detached {
                ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).map(FileNames.shown)
            }.value
            if let refusal = BatchRename.refusal(old: old, new: new, existing: existing) {
                await self.tell(RenameMessages.alert(for: refusal))
                return
            }
            do throws(FileChangeError) {
                let moved = try await self.services.operations.renameAll(zip(items, new).map { ($0.url, $1) })
                self.content.select(moved)
            } catch {
                await self.tell(RenameMessages.cannotRename(items[0], because: error))
            }
        }
    }

    /// File > New Folder (Shift-Command-N): an "untitled folder" in the folder shown, selected, with its
    /// name ready to be typed over.
    @objc public func newFolder(_ sender: Any?) {
        guard let folder = commandFolder(sender) else { return }
        fileChange = Task { [weak self] in
            guard let self else { return }
            do throws(FileChangeError) {
                let made = try await self.services.operations.makeFolder(in: folder)
                self.content.reveal(made, renaming: true)
            } catch {
                await self.tell(RenameMessages.cannotMakeFolder(in: folder, because: error))
            }
        }
        nameChange = fileChange
    }

    /// File > New Folder with Selection (Control-Command-N): the selected items go into a new folder next
    /// to them.
    @objc public func newFolderWithSelection(_ sender: Any?) {
        let items = content.selectedItems.map(\.url)
        guard let folder = Self.commonFolder(of: items) else { return }
        fileChange = Task { [weak self] in
            guard let self else { return }
            do throws(FileChangeError) {
                let made = try await self.services.operations.makeFolder(in: folder, holding: items)
                self.content.reveal(made, renaming: true)
            } catch {
                await self.tell(RenameMessages.cannotMakeFolder(in: folder, because: error))
            }
        }
        nameChange = fileChange
    }

    /// File > Duplicate (Command-D): a copy of each selected item next to it, named as Finder names them.
    @objc public func duplicateSelection(_ sender: Any?) {
        let items = content.selectedItems.map(\.url)
        guard !items.isEmpty else { return }
        fileChange = Task { [weak self] in
            guard let self else { return }
            // A copy that takes a while shows its progress, with a way to stop it.
            let control = CopyControl()
            let progress = CopyProgressController(services: self.services)
            progress.begin(title: Self.copyTitle(items), control: control)
            defer { progress.finish() }
            do throws(FileChangeError) {
                let copies = try await self.services.operations.duplicate(items, control: control)
                if let first = copies.first { self.content.reveal(first, renaming: false) }
            } catch {
                progress.finish()
                if !CopyEngine.wasCancelled(error) { await self.tell(RenameMessages.cannotCopy(items, because: error)) }
            }
        }
    }

    /// File > Compress (Finder's "Compress “report.pdf”", "Compress 3 Items"): a zip archive of the selected
    /// items next to them, "report.pdf.zip" or "Archive.zip", selected when it is made. A compression that
    /// takes a while shows its progress, with a way to stop it. Undo moves the archive to the Trash.
    @objc public func compressSelection(_ sender: Any?) {
        let items = FileOperations.outermost(content.selectedItems.map(\.url))
        guard let folder = Self.commonFolder(of: items) else { return }
        fileChange = Task { [weak self] in
            guard let self else { return }
            let control = CopyControl()
            let progress = CopyProgressController(services: self.services)
            let archiveName = Archives.archiveName(for: items) { FileChanges.exists(folder.appendingPathComponent($0)) }
            progress.begin(title: Self.compressingTitle(items, to: archiveName), control: control, panelTitle: "Compress",
                           waiting: "Preparing to compress “\(archiveName)”.")
            defer { progress.finish() }
            do throws(FileChangeError) {
                let archive = try await self.services.operations.compress(items, control: control)
                if let shown = self.content.location.folderURL, Location.key(archive.deletingLastPathComponent()) == Location.key(shown) {
                    self.content.reveal(archive, renaming: false)
                }
            } catch {
                progress.finish()
                if !CopyEngine.wasCancelled(error) { await self.tell(RenameMessages.cannotCompress(items, because: error)) }
            }
        }
    }

    /// Finder's line while it compresses (AR3): "Compressing “report.pdf” to “report.pdf.zip”",
    /// "Compressing 3 items to “Archive.zip”".
    static func compressingTitle(_ items: [URL], to archive: String) -> String {
        items.count == 1 ? "Compressing “\(FileNames.shown(items[0].lastPathComponent))” to “\(archive)”"
                         : "Compressing \(items.count) items to “\(archive)”"
    }

    /// Finder's menu title for Compress (N168): "Compress “report.pdf”", "Compress 3 Items", or "Compress".
    static func compressTitle(_ items: [FileItem]) -> String {
        switch items.count {
        case 0: return "Compress"
        case 1: return "Compress “\(items[0].displayName)”"
        default: return "Compress \(items.count) Items"
        }
    }

    /// File > Delete Immediately… (Option-Command-Delete): after Finder's question the selected items are
    /// removed for good, without going to the Trash. Not undoable, as in Finder. A disk, the startup disk's
    /// top and the home folder are never removed.
    @objc public func deleteImmediately(_ sender: Any?) {
        let items = FileOperations.outermost(content.selectedItems.map(\.url))
        guard !items.isEmpty else { return }
        guard !items.contains(where: ImmediateDeletion.isProtected) else {
            services.feedback.errorSound()
            return
        }
        let probe = services.trashProbe
        fileChange = Task { [weak self] in
            // Items in iCloud Drive leave every device: Finder's question says so.
            let inCloud = await Task.detached { items.contains(where: probe.isInCloud) }.value
            guard let self else { return }
            let answer = await self.services.windows.ask(TrashMessages.reallyDelete(items, fromICloud: inCloud), in: self.window)
            guard answer == .alertFirstButtonReturn else { return }
            let kept = await self.deleteForGood(items)
            if !kept.isEmpty { await self.tell(TrashMessages.notDeleted(kept)) }
        }
    }

    /// File > Make Alias (Control-Command-A): an alias of each selected item next to it ("report.pdf
    /// alias"), the first selected.
    @objc public func makeAlias(_ sender: Any?) {
        let items = content.selectedItems.map(\.url)
        guard !items.isEmpty else { return }
        makeAliases(of: items, in: nil)
    }

    /// Makes aliases: next to each item, or in `folder` (a drop with Option and Command). The first is
    /// selected when it is in the folder shown.
    func makeAliases(of items: [URL], in folder: URL?) {
        fileChange = Task { [weak self] in
            guard let self else { return }
            do throws(FileChangeError) {
                let made = try await self.services.operations.makeAliases(of: items, in: folder)
                if let first = made.first, let shown = self.content.location.folderURL,
                   Location.key(first.deletingLastPathComponent()) == Location.key(shown) {
                    self.content.reveal(first, renaming: false)
                }
            } catch {
                await self.tell(RenameMessages.cannotMakeAlias(items, because: error))
            }
        }
    }

    /// The files on the clipboard (put there by Copy here, in Finder, or in another app).
    var filesOnPasteboard: [URL] {
        let found = services.pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return found ?? []
    }

    /// Edit > Paste (Command-V): copies the files on the clipboard into the folder shown. A name that is
    /// taken there is asked about, as in Finder; pasted where the original is, an item becomes "X copy".
    @objc public func paste(_ sender: Any?) {
        let items = filesOnPasteboard
        guard !items.isEmpty, let folder = commandFolder(sender) else { return }
        copyItems(items, into: folder)
    }

    /// The folder a command for the place is for: the one its menu item names (the background of a column
    /// that is not the place shown: `ContextMenus.menu(for:in:backgroundOf:)`), else the folder shown. Nil
    /// where the place shown is not a folder.
    func commandFolder(_ sender: Any?) -> URL? {
        if let folder = (sender as? NSMenuItem)?.representedObject as? URL { return folder }
        if case .folder(let folder) = content.location { return folder }
        return nil
    }

    /// Edit > Paste Exactly (Option-Shift-Command-V) and File > Duplicate Exactly (Option-Shift-Command-D).
    /// Finder's plain copies give the copy to the user who makes it and its "exactly" ones keep the owner
    /// and permissions. Explorer's copies already keep everything a copy made without an administrator can
    /// keep (permissions, access lists, dates, tags and other attributes); the owner can only be kept by
    /// an administrator, which Explorer never is. So the two commands do what Paste and Duplicate do.
    @objc public func pasteExactly(_ sender: Any?) { paste(sender) }

    @objc public func duplicateExactly(_ sender: Any?) { duplicateSelection(sender) }

    /// What the progress window says is being copied: Finder's wording.
    static func copyTitle(_ items: [URL]) -> String {
        items.count == 1 ? "Copying “\(FileNames.shown(items[0].lastPathComponent))”" : "Copying \(items.count) items"
    }

    /// Edit > Move Item Here (Option-Command-V): moves the files on the clipboard into the folder shown,
    /// instead of copying them.
    @objc public func moveItemsHere(_ sender: Any?) {
        let items = filesOnPasteboard
        guard !items.isEmpty, let folder = commandFolder(sender) else { return }
        moveItems(items, into: folder)
    }

    /// Files dropped on the file view: copied or moved as Finder's rules said.
    public func content(_ content: any BrowserContentView, drop urls: [URL], into folder: URL, action: DropAction) {
        guard content === self.content else { return }
        carryOutDrop(urls, into: folder, action: action)
    }

    /// Does what a drop was decided to do (on the file view, a sidebar row or a step of the path bar).
    func carryOutDrop(_ urls: [URL], into folder: URL, action: DropAction) {
        // A drop in this window: a place a drag had sprung open stays shown.
        springBack.dropped()
        guard !urls.isEmpty else { return }
        switch action {
        case .copy: copyItems(urls, into: folder)
        case .move: moveItems(urls, into: folder)
        case .alias: makeAliases(of: urls, in: folder)
        case .none: break
        }
    }

    /// Files another app promised (a Mail attachment, a photo from Photos) have been written where they
    /// were dropped: the first is selected, as after a copy.
    public func content(_ content: any BrowserContentView, receivedPromisedFiles urls: [URL]) {
        guard content === self.content, let first = urls.first else { return }
        content.reveal(first, renaming: false)
    }

    /// Files dropped on an application in the file view: opened with it, as in Finder.
    public func content(_ content: any BrowserContentView, open urls: [URL], withApplication app: URL) {
        springBack.dropped()
        guard content === self.content, !urls.isEmpty else { return }
        services.workspace.open(urls, withApplicationAt: app)
    }

    /// Copies items into a folder, asking about names that are taken there, with progress and Stop; the
    /// first copy is selected.
    func copyItems(_ items: [URL], into folder: URL) {
        let several = items.count > 1
        fileChange = Task { [weak self] in
            guard let self else { return }
            // "Apply to All" answers the questions that follow the same way.
            let remembered = RememberedAnswer()
            let control = CopyControl()
            let progress = CopyProgressController(services: self.services)
            progress.begin(title: Self.copyTitle(items), control: control)
            defer { progress.finish() }
            do throws(FileChangeError) {
                // A folder copied onto a folder of the same name: Finder's question with Merge. Its "Apply
                // to All" answers for the folders that follow, apart from the answer for plain items.
                let rememberedForFolders = RememberedAnswer()
                let copies = try await self.services.operations.copy(items, into: folder, control: control, onConflict: { [weak self] existing in
                    if let forAll = remembered.answer { return forAll }
                    guard let self else { return .stop }
                    let alert = RenameMessages.conflict(existing, several: several)
                    let choice = Self.conflictChoice(await self.services.windows.ask(alert, in: self.window))
                    if alert.suppressionButton?.state == .on { remembered.answer = choice }
                    return choice
                }, onFolderConflict: { [weak self] existing in
                    if let forAll = rememberedForFolders.answer { return forAll }
                    guard let self else { return .stop }
                    let alert = RenameMessages.folderConflict(existing, several: several)
                    let choice = Self.folderConflictChoice(await self.services.windows.ask(alert, in: self.window))
                    if alert.suppressionButton?.state == .on { rememberedForFolders.answer = choice }
                    return choice
                })
                if let first = copies.first { self.content.reveal(first, renaming: false) }
            } catch {
                progress.finish()
                if !CopyEngine.wasCancelled(error) { await self.tell(RenameMessages.cannotCopy(items, because: error)) }
            }
        }
    }

    /// Moves items into a folder (to another disk too), asking about names that are taken there, with
    /// progress and Stop; the first item moved is selected.
    func moveItems(_ items: [URL], into folder: URL) {
        let several = items.count > 1
        let probe = services.trashProbe
        fileChange = Task { [weak self] in
            guard let self else { return }
            // Items moved out of iCloud Drive to a folder that is not in it are deleted from their other
            // devices: asked first, unless Finder's "Show warning before removing from iCloud Drive" is off.
            if self.services.settings.current.warnsBeforeRemovingFromICloudDrive {
                let leaving = await Task.detached { probe.isInCloud(folder) ? [] : items.filter(probe.isInCloud) }.value
                if !leaving.isEmpty {
                    let answer = await self.services.windows.ask(TrashMessages.movesOutOfICloud(leaving), in: self.window)
                    guard answer == .alertFirstButtonReturn else { return }
                }
            }
            let remembered = RememberedAnswer()
            // Items from another disk are copied here and then removed there: that can take a while, and
            // it shows its progress, with a way to stop it.
            let control = CopyControl()
            let progress = CopyProgressController(services: self.services)
            progress.begin(title: Self.moveTitle(items), control: control)
            defer { progress.finish() }
            do throws(FileChangeError) {
                let moved = try await self.services.operations.move(items, into: folder, control: control) { [weak self] existing in
                    if let forAll = remembered.answer { return forAll }
                    guard let self else { return .stop }
                    let alert = RenameMessages.conflict(existing, several: several, moving: true)
                    let choice = Self.conflictChoice(await self.services.windows.ask(alert, in: self.window))
                    if alert.suppressionButton?.state == .on { remembered.answer = choice }
                    return choice
                }
                if let first = moved.first { self.content.reveal(first, renaming: false) }
            } catch {
                progress.finish()
                if !CopyEngine.wasCancelled(error) { await self.tell(RenameMessages.cannotMove(items, because: error)) }
            }
        }
    }

    /// What the progress window says is being moved: Finder's wording.
    static func moveTitle(_ items: [URL]) -> String {
        items.count == 1 ? "Moving “\(FileNames.shown(items[0].lastPathComponent))”" : "Moving \(items.count) items"
    }

    /// Which answer a button of the folder question (`RenameMessages.folderConflict`) stands for.
    static func folderConflictChoice(_ response: NSApplication.ModalResponse) -> FileOperations.ConflictAnswer {
        switch response.rawValue {
        case NSApplication.ModalResponse.alertFirstButtonReturn.rawValue: return .keepBoth
        case NSApplication.ModalResponse.alertSecondButtonReturn.rawValue: return .stop
        case NSApplication.ModalResponse.alertThirdButtonReturn.rawValue: return .replace
        case NSApplication.ModalResponse.alertThirdButtonReturn.rawValue + 1: return .merge
        case NSApplication.ModalResponse.alertThirdButtonReturn.rawValue + 2: return .skip
        default: return .stop
        }
    }

    /// Which answer a button of the conflict question stands for. Anything else (a sheet that was
    /// dismissed) stops.
    static func conflictChoice(_ response: NSApplication.ModalResponse) -> FileOperations.ConflictAnswer {
        switch response {
        case .alertFirstButtonReturn: return .keepBoth
        case .alertThirdButtonReturn: return .replace
        case NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertThirdButtonReturn.rawValue + 1): return .skip
        default: return .stop
        }
    }

    /// Download Now (Finder's N153.3): the selected items that are only in iCloud are fetched to this Mac.
    @objc public func downloadNow(_ sender: Any?) {
        for item in content.selectedItems where Self.canDownload(item) {
            services.workspace.startDownloading(item.url)
        }
    }

    /// Remove Download (N153.4): the selected items stay in iCloud and their copies on this Mac are let
    /// go, so they take no room here; a click on one fetches it again.
    @objc public func removeDownload(_ sender: Any?) {
        let items = content.selectedItems.filter(Self.canRemoveDownload).map(\.url)
        guard !items.isEmpty else { return }
        fileChange = Task { [weak self] in
            guard let self else { return }
            for url in items where !(await self.services.workspace.removeDownload(url)) {
                let alert = NSAlert()
                alert.messageText = "The download of “\(FileNames.shown(url.lastPathComponent))” couldn’t be removed."
                alert.informativeText = "A file with changes that are not in iCloud yet, or that is open in an app, stays on this Mac."
                await self.tell(alert)
                return
            }
        }
    }

    /// An item in iCloud that is not on this Mac (a folder in iCloud Drive: what it holds may not be).
    static func canDownload(_ item: FileItem) -> Bool {
        guard let cloud = item.cloud else { return false }
        return item.isFolder || (cloud.download == .notDownloaded && !cloud.isDownloading)
    }

    /// An item in iCloud with a copy on this Mac.
    static func canRemoveDownload(_ item: FileItem) -> Bool {
        guard let cloud = item.cloud else { return false }
        return item.isFolder || cloud.download != .notDownloaded
    }

    /// File > Move to Trash (Command-Delete): the selected items go to the Trash. Undo brings them back.
    @objc public func moveToTrash(_ sender: Any?) {
        // In the Trash the same key (and the same menu item, retitled) puts things back.
        if let folder = content.location.folderURL, Paths.isInTrash(folder.path) {
            putBack(sender)
            return
        }
        if trashOnFilingPage(sender) { return }
        trashItems(content.selectedItems.map(\.url))
    }

    /// On Filing's To Review, Move to Trash is the page's own (as its right-click menu's is): the selected
    /// suggestions' items go to the Trash and their suggestions are decided with them. True when it was that.
    private func trashOnFilingPage(_ sender: Any?) -> Bool {
        guard let filing = content as? FilingViewController, filing.mode == .review else { return false }
        filing.trashSelected(sender)
        return true
    }

    /// The Delete key (forward delete; fn-Delete on a Mac keyboard): the selected items go to the Trash,
    /// as with Command-Delete. Only while the file view has the keyboard, so that the key stays a text box's
    /// or a dialog's own everywhere else; and never in the Trash, where Command-Delete puts back.
    @objc public func moveToTrashWithDeleteKey(_ sender: Any?) {
        let selected = content.selectedItems.map(\.url)
        guard deleteKeyMovesToTrash, !selected.isEmpty, !selected.contains(where: { Paths.isInTrash($0.path) }) else { return }
        if trashOnFilingPage(sender) { return }
        trashItems(selected)
    }

    /// True while the file view has the keyboard and no name is being typed in it.
    var deleteKeyMovesToTrash: Bool {
        guard let window, window.attachedSheet == nil, let focused = window.firstResponder as? NSView, !(focused is NSText) else { return false }
        return focused.isDescendant(of: content.viewController.view)
    }

    /// Files dropped on a sidebar row: copied or moved there.
    public func sidebar(_ sidebar: any SidebarComponent, drop urls: [URL], into folder: URL, action: DropAction) {
        carryOutDrop(urls, into: folder, action: action)
    }

    /// Files dropped on a tag in the sidebar: they get the tag (undoable, like any change of tags).
    public func sidebar(_ sidebar: any SidebarComponent, tag urls: [URL], with name: String) {
        guard !urls.isEmpty else { return }
        changeTags(.add(name), of: urls)
    }

    /// Files dropped on the sidebar's Filing row: the window shows the Filing page, which asks where they
    /// belong as it does for files dropped on it.
    public func sidebar(_ sidebar: any SidebarComponent, suggestPlacesFor urls: [URL]) {
        guard !urls.isEmpty else { return }
        open(.filing)
        (content as? FilingViewController)?.suggest(for: urls)
    }

    /// Files dropped on the sidebar's Trash.
    public func sidebar(_ sidebar: any SidebarComponent, trash urls: [URL]) {
        trashItems(urls)
    }

    /// Items dragged out of the file view and dropped on the Trash in the Dock.
    public func content(_ content: any BrowserContentView, draggedToTrash urls: [URL]) {
        trashItems(urls)
    }

    /// Moves items to the Trash, saying which could not go.
    ///
    /// What Finder asks first is asked here, in Finder's words, before anything moves (`TrashPlan`): each
    /// locked item ("Stop" ends it all, as in Finder), and items that leave iCloud Drive and every other
    /// device with it (unless Finder's warning for that is off). Whoever then moves the items (Finder,
    /// through its delete event, or the system's own call) has nothing left to ask.
    ///
    /// Items on a disk that keeps no Trash (most servers) are found by the move itself, which is the one
    /// thing that knows: Finder's question about removing them for good is asked then, after the others
    /// have gone.
    func trashItems(_ urls: [URL]) {
        // Of a folder and items inside it (a list with the folder open, Select All) only the folder goes:
        // the items go with it. (Each was tried in turn, and the second, gone with its folder by then,
        // stopped everything with "can't be moved to the Trash".)
        let items = FileOperations.outermost(urls)
        // What is in the Trash already is not moved there once more.
        guard !items.isEmpty, !items.contains(where: { Paths.isInTrash($0.path) }) else { return }
        let probe = services.trashProbe
        fileChange = Task { [weak self] in
            let plan = await Task.detached { TrashPlan.make(for: items, probe: probe) }.value
            guard let self else { return }
            // Locked items: one question each, or one for all of them.
            var unlocking: Set<URL> = []
            for item in plan.locked where !unlocking.contains(item) {
                let alert = TrashMessages.locked(item, several: plan.locked.count > 1)
                guard await self.services.windows.ask(alert, in: self.window) == .alertFirstButtonReturn else { return }
                if alert.suppressionButton?.state == .on {
                    unlocking.formUnion(plan.locked)
                } else {
                    unlocking.insert(item)
                }
            }
            if !plan.inCloud.isEmpty, self.services.settings.current.warnsBeforeRemovingFromICloudDrive {
                let answer = await self.services.windows.ask(TrashMessages.leavesICloud(plan.inCloud), in: self.window)
                guard answer == .alertFirstButtonReturn else { return }
            }
            // An item on a disk that cannot be written stays where it is.
            var stayed = plan.onReadOnlyDisk
            var withoutTrash: [URL] = []
            let bound = plan.bound
            if !bound.isEmpty {
                do throws(FileChangeError) {
                    let result = try await self.services.operations.trashReporting(bound, unlocking: unlocking)
                    let settled = Set((result.went + result.withoutTrash).map(Location.key))
                    withoutTrash = result.withoutTrash
                    // Some went and some did not: say which.
                    stayed += bound.filter { !settled.contains(Location.key($0)) }
                } catch {
                    stayed += bound
                }
            }
            if !stayed.isEmpty { await self.tell(RenameMessages.cannotTrash(stayed)) }
            // Their disk keeps no Trash: Finder's question, then they are removed for good (never a disk,
            // the startup disk's top or the home folder).
            if !withoutTrash.isEmpty {
                guard !withoutTrash.contains(where: ImmediateDeletion.isProtected) else {
                    self.services.feedback.errorSound()
                    return
                }
                let answer = await self.services.windows.ask(TrashMessages.reallyDelete(withoutTrash), in: self.window)
                guard answer == .alertFirstButtonReturn else { return }
                let kept = await self.deleteForGood(withoutTrash)
                if !kept.isEmpty { await self.tell(TrashMessages.notDeleted(kept)) }
            }
        }
    }

    /// Removes items for good, with Finder's progress lines and Stop. Returns the ones that stayed.
    func deleteForGood(_ items: [URL]) async -> [URL] {
        let control = CopyControl()
        let progress = CopyProgressController(services: services)
        progress.begin(title: items.count == 1 ? "Deleting “\(FileNames.shown(items[0].lastPathComponent))”" : "Deleting \(items.count) items",
                       control: control, panelTitle: "Delete", waiting: "Preparing to delete immediately")
        let outcome = await Task.detached { ImmediateDeletion.delete(items, control: control) }.value
        progress.finish()
        return outcome.kept
    }

    /// The folder all of these are in, or nil when there are none or they are in different folders (the
    /// results of a search).
    static func commonFolder(of items: [URL]) -> URL? {
        guard let first = items.first else { return nil }
        let folder = first.deletingLastPathComponent()
        let key = Location.key(folder)
        return items.allSatisfy { Location.key($0.deletingLastPathComponent()) == key } ? folder : nil
    }

    // MARK: A name was typed

    /// The file view's name editor was committed with `typed`.
    public func content(_ content: any BrowserContentView, rename item: FileItem, to typed: String) {
        fileChange = Task { [weak self] in
            await self?.rename(item, to: typed, in: content)
        }
        nameChange = fileChange
    }

    /// Checks the name, asks what Finder asks, renames, and tells the view how it ended.
    func rename(_ item: FileItem, to typed: String, in content: any BrowserContentView) async {
        // Where extensions are hidden the editor showed the name without it; the extension stays.
        let onDisk = FileNames.shown(item.name)
        let hiddenExtension = onDisk != item.displayName && onDisk.hasPrefix(item.displayName) ? String(onDisk.dropFirst(item.displayName.count)) : ""
        var name = typed + hiddenExtension
        guard name != onDisk else {
            content.renameEnded(for: item.url, at: nil)
            return
        }
        if let refusal = FileNames.refusal(of: name, showsHiddenFiles: state.showsHidden) {
            if refusal != .empty { await tell(RenameMessages.alert(for: refusal)) }
            content.renameEnded(for: item.url, at: nil)
            if refusal != .empty { content.beginRename(with: typed) }
            return
        }
        let warnsAboutExtensions = services.settings.current.warnsBeforeChangingExtension
        for question in FileNames.questions(renaming: onDisk, to: name, isPlainFolder: item.isDirectory && !item.isPackage) {
            // Finder's "Show warning before changing an extension" switches the extension questions off.
            if question != .beginsWithDot, !warnsAboutExtensions { continue }
            let (alert, keeps) = RenameMessages.alert(for: question, item: item)
            let answer = await services.windows.ask(alert, in: window)
            // Anything but one of the two buttons (a sheet that was dismissed) changes nothing.
            guard answer == .alertFirstButtonReturn || answer == .alertSecondButtonReturn else {
                content.renameEnded(for: item.url, at: nil)
                return
            }
            let choseFirst = answer == .alertFirstButtonReturn
            switch question {
            case .beginsWithDot:
                // First button: Cancel.
                if choseFirst {
                    content.renameEnded(for: item.url, at: nil)
                    content.beginRename(with: typed)
                    return
                }
            case .changesExtension(let from, _):
                if choseFirst { name = FileNames.stem(of: name) + from }
            case .addsExtension:
                if choseFirst { name = FileNames.stem(of: name) }
            case .removesExtension(let old):
                if choseFirst { name += old }
            }
            _ = keeps
        }
        guard name != onDisk else {
            content.renameEnded(for: item.url, at: nil)
            return
        }
        do throws(FileChangeError) {
            let renamed = try await services.operations.rename(item.url, to: name)
            content.renameEnded(for: item.url, at: renamed)
            // (The dialog answers with the folder's new name, also before its view has seen the change.)
            folderDialog?.noteRename(from: item.url, to: renamed)
        } catch {
            content.renameEnded(for: item.url, at: nil)
            switch error {
            case .nameTaken:
                await tell(RenameMessages.nameTaken(name))
                content.beginRename(with: typed)
            case .notFound:
                services.feedback.errorSound()
            default:
                await tell(RenameMessages.cannotRename(item, because: error))
            }
        }
    }

    /// Shows a message with one button, as a sheet on this window.
    func tell(_ alert: NSAlert) async {
        _ = await services.windows.ask(alert, in: window)
    }
}

/// The answer given with "Apply to All" ticked, for the conflicts that follow in the same copy.
final class RememberedAnswer {
    var answer: FileOperations.ConflictAnswer?
}

/// Finder's own wording for what can go wrong with a name (from Finder 27.0's `LocalizableMerged.strings`;
/// the key of each string is given).
enum RenameMessages {
    private static func message(_ text: String, _ detail: String = "") -> NSAlert {
        let alert = NSAlert()
        alert.messageText = text
        alert.informativeText = detail
        return alert
    }

    /// Why the new names of a batch rename cannot be used (Finder's NE74-like wording where it has one).
    static func alert(for refusal: BatchRename.Refusal) -> NSAlert {
        switch refusal {
        case .empty:
            return message("The name can’t be empty.")
        case .notAllowed(let name):
            // RN31, RN32, as for one name typed in place.
            return message("The name “\(name)” can’t be used.", "Try using a name with fewer characters, or with no punctuation marks.")
        case .beginsWithDot:
            return message("You can’t use a name that begins with a dot “.”, because these names are reserved for the system. Please choose another name.")
        case .sameNameTwice(let name):
            return message("The name “\(name)” would be given to more than one item.", "Nothing was renamed. Choose a format that gives each item a name of its own.")
        case .taken(let name):
            return message("The name “\(name)” is already taken.", "Nothing was renamed. Please choose a different name.")
        }
    }

    static func alert(for refusal: FileNames.Refusal) -> NSAlert {
        switch refusal {
        case .empty:
            return message("The name can’t be empty.")
        case .notAllowed(let name):
            // RN31, RN32.
            return message("The name “\(name)” can’t be used.", "Try using a name with fewer characters, or with no punctuation marks.")
        case .tooLong(let name):
            // NE74.
            return message("The name “\(name)” can’t be used because it’s too long.")
        case .beginsWithDot:
            // RN4.
            return message("You can’t use a name that begins with a dot “.”, because these names are reserved for the system. Please choose another name.")
        }
    }

    /// The question, and what its first (default) button keeps. The buttons are Finder's: the first one
    /// is the careful choice.
    static func alert(for question: FileNames.Question, item: FileItem) -> (NSAlert, keeps: String) {
        switch question {
        case .beginsWithDot:
            // RN3, FI16.
            let alert = message("Are you sure you want to use a name that begins with a dot “.”?",
                                "If you decide to go ahead and use a name which begins with a dot the file will be hidden.")
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Use Dot")
            return (alert, "")
        case .changesExtension(let from, let to):
            // RN12, RN13; RN20 "Keep ^0", RN19 "Use ^0".
            let alert = message("Are you sure you want to change the extension from “\(from)” to “\(to)”?",
                                "If you make this change, your document may open in a different application.")
            alert.addButton(withTitle: "Keep \(from)")
            alert.addButton(withTitle: "Use \(to)")
            return (alert, from)
        case .addsExtension(let added):
            // RN8; RN9 for a file, RN10 for a folder.
            let detail = item.isDirectory && !item.isPackage ? "If you make this change, your folder may appear as a single file."
                                                             : "If you make this change, your document may open in a different application."
            let alert = message("Are you sure you want to add the extension “\(added)” to the end of the name?", detail)
            alert.addButton(withTitle: "Don’t Add")
            alert.addButton(withTitle: "Add")
            return (alert, "")
        case .removesExtension(let old):
            // RN14; RN15 for a document, RN16 for an application.
            let detail = item.isApplication ? "If you make this change, your application may appear as a folder."
                                            : "If you make this change, your document may open in a different application."
            let alert = message("Are you sure you want to remove the extension “\(old)”?", detail)
            alert.addButton(withTitle: "Keep \(old)")
            alert.addButton(withTitle: "Remove")
            return (alert, old)
        }
    }

    /// RN17, and RN18 when the name has an extension.
    static func nameTaken(_ name: String) -> NSAlert {
        let ext = FileNames.fileExtension(of: name)
        if ext.isEmpty {
            return message("The name “\(name)” is already taken. Please choose a different name.")
        }
        return message("The name “\(FileNames.stem(of: name))” with extension “\(ext)” is already taken. Please choose a different name.")
    }

    static func cannotRename(_ item: FileItem, because error: FileChangeError) -> NSAlert {
        message("“\(item.displayName)” can’t be renamed.", reason(error))
    }

    /// Compress failed (Finder: "Could not compress the items.").
    static func cannotCompress(_ items: [URL], because error: FileChangeError) -> NSAlert {
        message(items.count == 1 ? "“\(FileNames.shown(items[0].lastPathComponent))” couldn’t be compressed."
                                 : "Could not compress the items.", reason(error))
    }

    static func cannotMakeAlias(_ items: [URL], because error: FileChangeError) -> NSAlert {
        let what = items.count == 1 ? "of “\(FileNames.shown(items[0].lastPathComponent))”" : "of the items"
        return message("The alias \(what) can’t be made.", reason(error))
    }

    static func cannotCopy(_ items: [URL], because error: FileChangeError) -> NSAlert {
        // Finder's own sentence (PE4) for an item that does not fit on the disk it should go to.
        if case .notEnoughSpace(let url) = error { return notEnoughSpace(for: url) }
        let what = items.count == 1 ? "“\(FileNames.shown(items[0].lastPathComponent))”" : "The items"
        return message("\(what) can’t be copied.", reason(error))
    }

    /// Finder's wording (PE4).
    static func notEnoughSpace(for item: URL) -> NSAlert {
        message("The item “\(FileNames.shown(item.lastPathComponent))” can’t be copied because there isn’t enough free space.",
                "Nothing was copied. Make room on the disk it should go to, or copy fewer items.")
    }

    /// Finder's question when a name is taken where something is being copied to. The buttons, in order:
    /// Keep Both (the careful one, and the default), Stop, Replace, and Skip when several items are being
    /// copied, with "Apply to All" for the rest of them.
    static func conflict(_ existing: URL, several: Bool, moving: Bool = false) -> NSAlert {
        let name = FileNames.shown(existing.lastPathComponent)
        let alert = message("An item named “\(name)” already exists in this location. Do you want to replace it with the one you’re \(moving ? "moving" : "copying")?",
                            "A replaced item is moved to the Trash.")
        alert.addButton(withTitle: "Keep Both")
        alert.addButton(withTitle: "Stop")
        alert.addButton(withTitle: "Replace")
        if several {
            alert.addButton(withTitle: "Skip")
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Apply to All"
        }
        return alert
    }

    /// Finder's question when a folder is copied to where a folder of that name is (PE103, with PE106
    /// under it). The buttons, in order: Keep Both (the careful one, and the default), Stop, Replace, Merge,
    /// and Skip when several items are being copied, with "Apply to All" for the folders that follow.
    static func folderConflict(_ existing: URL, several: Bool) -> NSAlert {
        let name = FileNames.shown(existing.lastPathComponent)
        let alert = message("A folder named “\(name)” already exists in this location. Do you want to merge or replace it with the one you’re copying?",
                            "Merge will combine the two folders, preserving all the newer items. A replaced item is moved to the Trash.")
        alert.addButton(withTitle: "Keep Both")
        alert.addButton(withTitle: "Stop")
        alert.addButton(withTitle: "Replace")
        alert.addButton(withTitle: "Merge")
        if several {
            alert.addButton(withTitle: "Skip")
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Apply to All"
        }
        return alert
    }

    static func cannotMove(_ items: [URL], because error: FileChangeError) -> NSAlert {
        let what = items.count == 1 ? "“\(FileNames.shown(items[0].lastPathComponent))”" : "The items"
        if case .sourceNotRemoved(let url) = error {
            return message("“\(FileNames.shown(url.lastPathComponent))” is now in both places.", reason(error))
        }
        // Moving to another disk copies first: the same sentence as for a copy.
        if case .notEnoughSpace(let url) = error { return notEnoughSpace(for: url) }
        return message("\(what) can’t be moved.", reason(error))
    }

    /// Finder's wording (MT2), for one item or several.
    static func cannotTrash(_ items: [URL]) -> NSAlert {
        let text = items.count == 1
            ? "The item “\(FileNames.shown(items[0].lastPathComponent))” can’t be moved to the Trash because it can’t be deleted."
            : "\(items.count) items can’t be moved to the Trash because they can’t be deleted."
        return message(text, items.count == 1
            ? "It may be on a disk that can’t be changed, or you may not have permission to change the folder it is in."
            : "They may be on a disk that can’t be changed, or you may not have permission to change the folder they are in.")
    }

    static func cannotMakeFolder(in folder: URL, because error: FileChangeError) -> NSAlert {
        message("A folder can’t be made in “\(PlaceTitle.folderName(folder))”.", reason(error))
    }

    private static func reason(_ error: FileChangeError) -> String {
        switch error {
        case .notPermitted: return "You don’t have permission to change it, or it is locked."
        case .notFound: return "It is no longer there."
        case .nameTaken: return "Something with that name is already there."
        case .nameTooLong: return "The name is too long."
        case .otherVolume: return "It would have to go to another disk."
        case .intoItself(let url): return "The folder “\(FileNames.shown(url.lastPathComponent))” can’t be put into itself."
        case .locked(let url):
            return "“\(FileNames.shown(url.lastPathComponent))” is locked. A locked item can be copied to another disk but not moved there: unlock it in its Get Info window first."
        case .changedWhileMoving:
            return "It changed while it was being copied to the other disk, so it was left where it was and the copy was taken away. Try again once it has stopped changing."
        case .sourceNotRemoved:
            return "It was copied to the other disk, but it could not be removed from where it was."
        case .notEnoughSpace:
            return "There isn’t enough free space on the disk it should go to."
        case .other(let description): return description
        }
    }
}
