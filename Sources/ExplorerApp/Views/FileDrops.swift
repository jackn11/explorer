import AppKit
import ExplorerCore
import ExplorerSystem

/// Files dropped on a file view: what a drop would do (`DropDecision`, Finder's rules) and the facts it
/// needs, read once per drag. Every file view keeps one of these.
final class FileDrops {
    /// The dragged items' facts, read the first time a drag is looked at (by its sequence number): asking
    /// the disk for every movement of the pointer would be too slow, a folder on a server above all.
    private var draggedFor: Int?
    private var dragged: [DraggedItem] = []
    /// The folders looked at during that drag.
    private var targets: [String: DropTarget] = [:]
    /// The keys held now (tests hold their own).
    var modifiers: () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags }

    /// The folder dialog a drag is held over, whatever is dragged and wherever the drag began.
    private static func folderDialog(over info: any NSDraggingInfo) -> BrowserWindowController? {
        guard let browser = info.draggingDestinationWindow?.windowController as? BrowserWindowController, browser.isFolderDialog else { return nil }
        return browser
    }

    /// The folder dialog a drag is held over, when the drag began somewhere else: in another window, or in
    /// another app. A window that is asked for a folder changes nothing that is brought to it: what is
    /// dropped on its files is shown in it, as the system's panel does, and no other part of it takes the
    /// files. (What is dragged within the dialog is moved as in any window.)
    static func folderDialog(takingFromElsewhere info: any NSDraggingInfo) -> BrowserWindowController? {
        guard let browser = folderDialog(over: info) else { return nil }
        let source = info.draggingSource
        let origin = (source as? NSView)?.window ?? (source as? NSWindow)
        return origin === browser.window ? nil : browser
    }

    /// The file URLs a drag carries.
    static func urls(in info: any NSDraggingInfo) -> [URL] {
        let objects = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ?? []
        return objects.compactMap { $0 as? URL }
    }

    /// The types a file view registers for: files, and files another app promises (a Mail attachment, a
    /// photo from Photos).
    static var draggedTypes: [NSPasteboard.PasteboardType] { [.fileURL] + PromisedFiles.pasteboardTypes }

    /// True when the drag carries no file but another app's promise of files, which that app writes
    /// where they are dropped.
    func carriesPromises(_ info: any NSDraggingInfo) -> Bool {
        Self.urls(in: info).isEmpty && !PromisedFiles.receivers(on: info.draggingPasteboard).isEmpty
    }

    /// Has the promised files of a drag written into `folder`. `done` hears where they are, once they are
    /// all there. Called while the drop is answered: the promising app is told the place right here (AppKit
    /// takes that request at no other time), and only the waiting happens afterwards.
    func receivePromises(_ info: any NSDraggingInfo, into folder: URL, done: @escaping @MainActor ([URL]) -> Void) {
        let receivers = PromisedFiles.receivers(on: info.draggingPasteboard)
        guard !receivers.isEmpty else { return }
        let reception = PromisedFiles.begin(receivers, into: folder)
        promises = Task {
            let urls = await reception.files()
            done(urls)
        }
    }

    /// The promised files being written, if any; tests wait for it.
    private(set) var promises: Task<Void, Never>?

    /// What dropping the drag's files in `folder` does now, with the keys held now.
    func action(for info: any NSDraggingInfo, into folder: URL) -> DropAction {
        // Nothing is put in the Trash by hand: Move to Trash is what puts things there (and remembers where
        // they came from).
        if Paths.isInTrash(folder.path) { return .none }
        // The folder dialog takes nothing that is brought to it from elsewhere.
        if Self.folderDialog(takingFromElsewhere: info) != nil { return .none }
        // Promised files can only be written into the folder: a copy, as far as the pointer's badge goes.
        if carriesPromises(info) {
            // (What is known of the folders is kept for one drag, as for dragged files: a folder that was
            // made writable since the last drag is read again.)
            if draggedFor != info.draggingSequenceNumber {
                draggedFor = info.draggingSequenceNumber
                dragged = []
                targets = [:]
            }
            let key = Location.key(folder)
            let target = targets[key] ?? DropTarget.read(folder)
            targets[key] = target
            return target.isWritable && Self.allowance(info.draggingSourceOperationMask).contains(.copy) ? .copy : .none
        }
        if draggedFor != info.draggingSequenceNumber {
            draggedFor = info.draggingSequenceNumber
            dragged = DraggedItem.read(Self.urls(in: info))
            targets = [:]
        }
        let key = Location.key(folder)
        let target = targets[key] ?? DropTarget.read(folder)
        targets[key] = target
        let keys = modifiers()
        return DropDecision.action(items: dragged, target: target, option: keys.contains(.option), command: keys.contains(.command),
                                   allowed: Self.allowance(info.draggingSourceOperationMask))
    }

    /// Whether the drag's files can go to the Trash: each can leave its folder, and none is in a Trash
    /// already.
    func canTrash(_ info: any NSDraggingInfo) -> Bool {
        if Self.folderDialog(takingFromElsewhere: info) != nil { return false }
        if draggedFor != info.draggingSequenceNumber {
            draggedFor = info.draggingSequenceNumber
            dragged = DraggedItem.read(Self.urls(in: info))
            targets = [:]
        }
        let allowed = Self.allowance(info.draggingSourceOperationMask)
        return allowed.contains(.move) && !dragged.isEmpty
            && dragged.allSatisfy { $0.canLeave && $0.volume != nil && !Paths.isInTrash($0.url.path) }
    }

    /// Whether the drag's files can be opened with the application at `app`, as when they are dropped on
    /// its icon: there are files, and the application is not one of them. Never in the folder dialog, which
    /// opens no file.
    func canOpen(_ info: any NSDraggingInfo, with app: URL) -> Bool {
        if Self.folderDialog(over: info) != nil { return false }
        let urls = Self.urls(in: info)
        let key = Location.key(app)
        return !urls.isEmpty && !urls.contains { Location.key($0) == key }
    }

    /// What the source allows, in the decision's terms.
    static func allowance(_ mask: NSDragOperation) -> DropAllowance {
        var allowed: DropAllowance = []
        if mask.contains(.copy) { allowed.insert(.copy) }
        if mask.contains(.move) || mask.contains(.generic) { allowed.insert(.move) }
        if mask.contains(.link) { allowed.insert(.alias) }
        return allowed
    }

    /// The operation AppKit is told (it chooses the pointer's badge from it).
    static func operation(for action: DropAction) -> NSDragOperation {
        switch action {
        case .none: return []
        case .copy: return .copy
        case .move: return .move
        case .alias: return .link
        }
    }
}
