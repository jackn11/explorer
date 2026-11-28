import AppKit
import ExplorerCore
import ExplorerSystem

// The Trash from a window: Put Back.
extension BrowserWindowController {
    /// True for a Trash folder itself: the home folder's (`.Trash`), or the one a disk keeps for this user
    /// (`.Trashes/<user number>`).
    static func isTrashFolder(_ url: URL?) -> Bool {
        guard let url else { return false }
        if url.lastPathComponent == ".Trash" { return true }
        return url.deletingLastPathComponent().lastPathComponent == ".Trashes" && Int(url.lastPathComponent) != nil
    }

    /// File > Put Back (Command-Delete in the Trash): the selected items go back where they were. Where that
    /// was comes from Finder's notes (for what Finder moved to the Trash, `TrashRecords`) and from
    /// Explorer's own journal (for what Explorer moved there itself).
    @objc public func putBack(_ sender: Any?) {
        let items = content.selectedItems.map(\.url)
        guard !items.isEmpty, let shown = location.folderURL, Self.isTrashFolder(shown) else { return }
        let journal = services.trashJournal
        let several = items.count > 1
        fileChange = Task { [weak self] in
            // The Trash window shows every disk's Trash: each item's notes are in the Trash folder it is in.
            let trashes = Set(items.map { $0.deletingLastPathComponent() }).filter { Self.isTrashFolder($0) }
            let finderPlaces = await Task.detached { () -> [String: TrashRecords.Place] in
                var places: [String: TrashRecords.Place] = [:]
                for trash in trashes {
                    for (name, place) in TrashRecords.places(in: trash, volumeRoot: TrashRecords.volumeRoot(of: trash)) {
                        places[trash.appendingPathComponent(name).standardizedFileURL.path] = place
                    }
                }
                return places
            }.value
            var known: [(inTrash: URL, original: URL)] = []
            var unknown: [URL] = []
            for item in items {
                if let place = finderPlaces[item.standardizedFileURL.path] {
                    known.append((item, place.original))
                } else if let original = await journal?.original(of: item) {
                    known.append((item, original))
                } else {
                    unknown.append(item)
                }
            }
            guard let self else { return }
            if !known.isEmpty {
                let remembered = RememberedAnswer()
                do throws(FileChangeError) {
                    try await self.services.operations.putBack(known) { [weak self] existing in
                        if let forAll = remembered.answer { return forAll }
                        guard let self else { return .stop }
                        let alert = RenameMessages.conflict(existing, several: several, moving: true)
                        let choice = Self.conflictChoice(await self.services.windows.ask(alert, in: self.window))
                        if alert.suppressionButton?.state == .on { remembered.answer = choice }
                        return choice
                    }
                    await journal?.forget(known.map(\.inTrash))
                } catch {
                    await self.tell(RenameMessages.cannotPutBack(known.map(\.inTrash), because: error))
                }
            }
            if let first = unknown.first {
                await self.tell(RenameMessages.unknownPlace(of: first, count: unknown.count))
            }
        }
    }
}

extension BrowserWindowController {
    /// Explorer > Empty Trash… (Shift-Command-Delete; with Option, without the question): everything in the
    /// Trash is erased for good: the user's own Trash, every other disk's, and iCloud Drive's. Finder's
    /// question is asked first, unless Finder's "Show warning before emptying the Trash" is off. Only what
    /// is inside a Trash folder is ever touched (`TrashEmptier`). Not undoable, as in Finder.
    @objc public func emptyTrash(_ sender: Any?) {
        emptyTrash(asking: services.settings.current.warnsBeforeEmptyingTrash)
    }

    /// "Empty Trash" in the menu of the sidebar's Trash row.
    public func sidebarEmptyTrash(_ sidebar: any SidebarComponent) {
        emptyTrash(nil)
    }

    /// Option held: Finder's "Empty Trash" without the question.
    @objc public func emptyTrashWithoutAsking(_ sender: Any?) {
        emptyTrash(asking: false)
    }

    func emptyTrash(asking: Bool) {
        fileChange = Task { [weak self] in
            guard let self else { return }
            let folders = await self.services.trashFolders()
            let items = await Task.detached { TrashEmptier.items(in: folders) }.value
            guard !items.isEmpty else {
                // Finder dims the command while the Trash is empty; here the sound says so.
                self.services.feedback.errorSound()
                return
            }
            if asking {
                let answer = await self.services.windows.ask(TrashMessages.reallyEmpty(items), in: self.window)
                guard answer == .alertFirstButtonReturn else { return }
            }
            let control = CopyControl()
            let progress = CopyProgressController(services: self.services)
            progress.begin(title: "Emptying the Trash…", control: control)
            let outcome = await Task.detached { TrashEmptier.empty(items, control: control) }.value
            progress.finish()
            if !outcome.kept.isEmpty { await self.tell(TrashMessages.kept(outcome.kept)) }
        }
    }
}

enum TrashMessages {
    /// Finder's question before emptying the Trash.
    static func reallyEmpty(_ items: [URL]) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = items.count == 1
            ? "Are you sure you want to permanently erase “\(FileNames.shown(items[0].lastPathComponent))”?"
            : "Are you sure you want to permanently erase the items in the Trash?"
        alert.informativeText = "You can’t undo this action."
        alert.addButton(withTitle: "Empty Trash")
        alert.addButton(withTitle: "Cancel")
        return alert
    }

    /// Finder's question before Delete Immediately (MT16, MT18), with Finder's button; for items in iCloud
    /// Drive, its question about deleting everywhere (MT25, MT26, MT27).
    static func reallyDelete(_ items: [URL], fromICloud: Bool = false) -> NSAlert {
        let alert = NSAlert()
        let name = FileNames.shown(items[0].lastPathComponent)
        if fromICloud {
            alert.messageText = items.count == 1
                ? "Are you sure you want to delete “\(name)” everywhere?"
                : "Are you sure you want to delete \(items.count) items everywhere?"
            alert.informativeText = items.count == 1
                ? "This item will be deleted immediately from iCloud\u{a0}Drive and all your iCloud devices.\nYou can’t undo this action."
                : "\(items.count) items will be deleted immediately from iCloud\u{a0}Drive and all your iCloud devices.\nYou can’t undo this action."
        } else {
            alert.messageText = items.count == 1
                ? "Are you sure you want to delete “\(name)”?"
                : "Are you sure you want to delete the \(items.count) selected items?"
            alert.informativeText = items.count == 1
                ? "This item will be deleted immediately. You can’t undo this action."
                : "\(items.count) items will be deleted immediately. You can’t undo this action."
        }
        let delete = alert.addButton(withTitle: "Delete")
        delete.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        return alert
    }

    /// Finder's question about a locked item on its way to the Trash (MT15). "Stop" ends the whole move.
    /// With several locked items, "Apply to All" answers for the rest.
    static func locked(_ item: URL, several: Bool) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Item “\(FileNames.shown(item.lastPathComponent))” is locked. Do you want to move it to the Trash anyway?"
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Stop")
        if several {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Apply to All"
        }
        return alert
    }

    /// Finder's question before items in iCloud Drive go to the Trash (MT22 with MT23 and MT24), asked
    /// unless Finder's "Show warning before removing from iCloud Drive" is off.
    static func leavesICloud(_ items: [URL]) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = items.count == 1
            ? "Are you sure you want to delete “\(FileNames.shown(items[0].lastPathComponent))” from iCloud?"
            : "Are you sure you want to delete these \(items.count) items from iCloud?"
        alert.informativeText = items.count == 1
            ? "This item will be moved to the Trash on this Mac and deleted from iCloud\u{a0}Drive and your other iCloud devices."
            : "These \(items.count) items will be moved to the Trash on this Mac and deleted from iCloud\u{a0}Drive and your other iCloud devices."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        return alert
    }

    /// The question before items are moved out of iCloud Drive to a folder that is not in it, asked unless
    /// Finder's "Show warning before removing from iCloud Drive" is off. (The system's own words for it are
    /// not in Finder's table of strings; these follow Finder's sentence for the Trash, MT23 and MT24.)
    static func movesOutOfICloud(_ items: [URL]) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = items.count == 1
            ? "Are you sure you want to remove “\(FileNames.shown(items[0].lastPathComponent))” from iCloud\u{a0}Drive?"
            : "Are you sure you want to remove these \(items.count) items from iCloud\u{a0}Drive?"
        alert.informativeText = items.count == 1
            ? "This item will be moved to this Mac and deleted from iCloud\u{a0}Drive and your other iCloud devices."
            : "These \(items.count) items will be moved to this Mac and deleted from iCloud\u{a0}Drive and your other iCloud devices."
        alert.addButton(withTitle: "Move")
        alert.addButton(withTitle: "Cancel")
        return alert
    }

    /// Some items could not be deleted (locked, not permitted, or a disk or the home folder).
    static func notDeleted(_ items: [URL]) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = items.count == 1
            ? "“\(FileNames.shown(items[0].lastPathComponent))” couldn’t be deleted."
            : "\(items.count) items couldn’t be deleted."
        alert.informativeText = "An item that is locked, or that you don’t have permission to remove, stays."
        return alert
    }

    static func kept(_ items: [URL]) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = items.count == 1
            ? "“\(FileNames.shown(items[0].lastPathComponent))” couldn’t be erased and is still in the Trash."
            : "\(items.count) items couldn’t be erased and are still in the Trash."
        alert.informativeText = "An item that is locked, or that you don’t have permission to remove, stays. Unlock it in its Get Info window and empty the Trash again."
        return alert
    }
}

extension RenameMessages {
    static func cannotPutBack(_ items: [URL], because error: FileChangeError) -> NSAlert {
        let alert = NSAlert()
        let what = items.count == 1 ? "“\(FileNames.shown(items[0].lastPathComponent))”" : "The items"
        alert.messageText = "\(what) can’t be put back."
        switch error {
        case .notFound(let folder):
            alert.informativeText = "The folder it was in, “\(FileNames.shown(folder.lastPathComponent))”, is no longer there. Drag it to where it belongs instead."
        default:
            alert.informativeText = "You don’t have permission to put it there, or something is in the way."
        }
        return alert
    }

    static func unknownPlace(of item: URL, count: Int) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = count == 1
            ? "Explorer doesn’t know where “\(FileNames.shown(item.lastPathComponent))” was before it went to the Trash."
            : "Explorer doesn’t know where \(count) of the items were before they went to the Trash."
        alert.informativeText = "Neither Finder nor Explorer noted it. Drag it to where it belongs instead."
        return alert
    }
}
