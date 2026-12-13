import AppKit
import ExplorerCore

/// Explorer's own dialog for choosing one or more folders, in place of the system's Open panel: a window
/// made of Explorer's own parts (the sidebar and the file view of a browser window, `BrowserWindowController`
/// in its folder dialog form), so that it lists folders as a window does and its right-click menu is a
/// window's. Above the files it says what is asked and has Back, Forward and the path, which can be typed
/// in; below them New Folder, Cancel and Choose.
///
/// Only folders can be chosen: files are shown dimmed and cannot be selected, and opening one does nothing.
/// Choose answers the selected folders, or the folder shown when none is selected. The dialog writes none of
/// the settings windows start with (`OverlayStore`): what is changed in it lasts as long as it does. It
/// keeps one thing for the next such dialog, the folder it showed last (`lastFolderKey`).
public final class FolderDialog {
    /// The size it opens at.
    public static let defaultSize = NSSize(width: 880, height: 450)
    /// The least it can be made: room for the sidebar, two columns and the three buttons.
    public static let minimumSize = NSSize(width: 560, height: 300)
    /// The key in the app's store of the folder such a dialog showed last, as a path.
    public static let lastFolderKey = "FolderDialogLastFolder"
    /// The row above the files and the row below them, in points.
    static let topHeight: CGFloat = 90
    static let footHeight: CGFloat = 64
    /// The room on each side of the rows' contents.
    static let margin: CGFloat = 20

    /// The window's controller: the sidebar, the file view and the commands of a window.
    public let browser: BrowserWindowController
    /// The dialog's window (a sheet on the window that asked).
    public var window: NSWindow? { browser.window }
    /// What is asked, over the files.
    public let messageField: NSTextField
    /// Back and Forward.
    public let backForward: NSSegmentedControl
    public let newFolderButton: NSButton
    public let cancelButton: NSButton
    /// The default button: Return presses it.
    public let chooseButton: NSButton
    /// Hears the answer once: the folders chosen, or none when cancelled.
    public var onAnswer: (([URL]) -> Void)?
    /// True once the dialog has answered.
    public private(set) var isFinished = false
    /// Choose waiting for a name being typed to be kept first; tests wait for it.
    private(set) var choosing: Task<Void, Never>?
    /// The store the folder shown last is kept in (the app's, not the dialog's own).
    private let lastFolderStore: any KeyValueStoring
    /// Folders renamed in the dialog, old URL to new, so that Choose answers with the new name even before
    /// the view has seen the change.
    private var renames: [String: URL] = [:]
    /// Keeps the buttons' target alive and in one place.
    private let actions = FolderDialogActions()

    /// - Parameters:
    ///   - message: what is asked, one line over the files ("Choose where these go").
    ///   - folder: the folder shown first (`start(for:store:places:)` finds it).
    ///   - services: those of the window that asks; the dialog's sidebar and file view are made from them.
    public init(message: String, startingIn folder: URL, services: AppServices, places: SystemPlaces = .system()) {
        lastFolderStore = services.store
        messageField = NSTextField(labelWithString: message)
        backForward = NSSegmentedControl()
        newFolderButton = FolderDialogButton(title: "New Folder", target: nil, action: nil)
        cancelButton = FolderDialogButton(title: "Cancel", target: nil, action: nil)
        chooseButton = FolderDialogButton(title: "Choose", target: nil, action: nil)
        let top = NSView()
        let foot = NSView()
        let dialogServices = Self.services(from: services)
        let settings = dialogServices.settings.current
        let state = BrowserState(location: .folder(folder), viewStyle: .column,
                                 sort: SortRule(key: .name, foldersFirst: settings.keepsFoldersOnTop),
                                 showsHidden: settings.showsHiddenFiles)
        browser = BrowserWindowController(services: dialogServices, state: state, places: places, dialogBars: (top, foot))
        browser.folderDialog = self
        browser.sidebar.leavesOutAirDrop = true
        browser.sidebar.isInFolderDialog = true
        browser.addressBar.offersPlace = { $0 != .airDrop }
        // The right-click menus are a window's (`ContextMenus`), for the dialog's own controller.
        browser.contextMenuProvider = { [weak browser] items, folder in
            browser.map { ContextMenus.menu(for: items, in: $0, backgroundOf: folder) }
        }
        actions.dialog = self
        buildTop(top)
        buildFoot(foot)
        refresh()
        // The keyboard is the file view's, as in a window that opens.
        browser.content.focus()
    }

    /// The services the dialog's window is made from: the asking window's, with a store and settings of its
    /// own that read the app's and keep their changes to themselves, and without searching by meaning and
    /// Filing, whose sidebar rows go with them: a search by meaning finds files, which cannot be chosen, and
    /// Filing is a page of its own. Column view shows no preview column in it: a file cannot be chosen, so
    /// there is nothing to look at one for.
    static func services(from services: AppServices) -> AppServices {
        var own = services
        // (What is said or listed once for the whole app is kept by the app's store: the answer about Finder's
        // sidebar, and the servers of Connect to Server.)
        let store = OverlayStore(base: services.store,
                                 shared: [SidebarFavorites.consentKey, ConnectToServerForm.favoritesKey, ConnectToServerForm.recentsKey])
        own.store = store
        own.settings = SettingsStore(store: store, seed: services.settings.current)
        own.settings.update { $0.columnShowsPreview = false }
        own.semanticSearch = nil
        own.filing = nil
        return own
    }

    /// How long a dialog waits for the disk to say whether the folder shown last is still there. A disk that
    /// is asleep, or a server that is gone, can take many seconds to say; the dialog does not wait for them.
    static let startTimeout: Duration = .milliseconds(500)

    /// The folder a dialog starts on: the one asked for; else the folder such a dialog showed last, or the
    /// nearest folder that still exists above it; else, and when the disk does not say in time
    /// (`startTimeout`), the home folder.
    public static func start(for asked: URL?, store: any KeyValueStoring, places: SystemPlaces) async -> URL {
        if let asked { return asked }
        if let path = store.string(forKey: lastFolderKey), path.hasPrefix("/"),
           let found = await nearestFolder(URL(fileURLWithPath: path, isDirectory: true), places: places, within: startTimeout) {
            return found
        }
        return places.home
    }

    /// The nearest folder that still exists at or above `url`; nil when there is none, and when the disk has
    /// not said within `limit`: its answer is then no longer waited for.
    private static func nearestFolder(_ url: URL, places: SystemPlaces, within limit: Duration) async -> URL? {
        await withCheckedContinuation { (continuation: CheckedContinuation<URL?, Never>) in
            let first = FirstAnswer(continuation)
            Task {
                let found = await places.nearestExistingFolder(url)
                first.give(found)
            }
            Task {
                try? await Task.sleep(for: limit)
                first.give(nil)
            }
        }
    }

    /// Goes on once, with whichever answer comes first.
    private final class FirstAnswer {
        private var continuation: CheckedContinuation<URL?, Never>?
        init(_ continuation: CheckedContinuation<URL?, Never>) { self.continuation = continuation }

        func give(_ folder: URL?) {
            continuation?.resume(returning: folder)
            continuation = nil
        }
    }

    /// Asks for folders: a dialog on `folder` (with none, where such a dialog was last, else the home folder),
    /// put up by `present` and taken down by `dismiss` once it has answered. The folders chosen; none when
    /// it was cancelled. The app presents it as a sheet on the window that asks (`ScreenWindowPresenter`).
    public static func ask(message: String, startingIn folder: URL?, services: AppServices, places: SystemPlaces,
                           present: (FolderDialog) -> Void, dismiss: @escaping (FolderDialog) -> Void) async -> [URL] {
        let start = await start(for: folder, store: services.store, places: places)
        let dialog = FolderDialog(message: message, startingIn: start, services: services, places: places)
        return await withCheckedContinuation { continuation in
            // (The dialog is kept by this until it has answered.)
            dialog.onAnswer = { folders in
                dismiss(dialog)
                dialog.close()
                continuation.resume(returning: folders)
            }
            present(dialog)
        }
    }

    /// What can be chosen: folders, and symbolic links that lead to a folder, which column view browses into
    /// as it does in a window (not packages, not alias files). A link is answered as itself, under its own
    /// path.
    nonisolated static func canChoose(_ item: FileItem) -> Bool { item.isFolder || item.linksToFolder }

    // MARK: The rows

    private func buildTop(_ top: NSView) {
        messageField.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        messageField.lineBreakMode = .byTruncatingTail
        messageField.maximumNumberOfLines = 1
        messageField.cell?.truncatesLastVisibleLine = true
        messageField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        backForward.segmentCount = 2
        backForward.trackingMode = .momentary
        backForward.setImage(NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "back"), forSegment: 0)
        backForward.setImage(NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "forward"), forSegment: 1)
        backForward.setToolTip("Back", forSegment: 0)
        backForward.setToolTip("Forward", forSegment: 1)
        backForward.target = actions
        backForward.action = #selector(FolderDialogActions.backOrForward(_:))

        // The window's own address bar: the path, which can be typed in.
        let bar = browser.addressBar.view
        bar.drawsCapsule = true
        bar.isInBottomBar = false
        for view in [messageField, backForward, bar] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            top.addSubview(view)
        }
        NSLayoutConstraint.activate([
            messageField.leadingAnchor.constraint(equalTo: top.leadingAnchor, constant: Self.margin),
            messageField.trailingAnchor.constraint(lessThanOrEqualTo: top.trailingAnchor, constant: -Self.margin),
            messageField.centerYAnchor.constraint(equalTo: top.topAnchor, constant: 18),
            backForward.leadingAnchor.constraint(equalTo: top.leadingAnchor, constant: Self.margin),
            backForward.centerYAnchor.constraint(equalTo: top.topAnchor, constant: 58),
            bar.leadingAnchor.constraint(equalTo: backForward.trailingAnchor, constant: 12),
            bar.trailingAnchor.constraint(equalTo: top.trailingAnchor, constant: -Self.margin),
            bar.centerYAnchor.constraint(equalTo: backForward.centerYAnchor),
            bar.heightAnchor.constraint(equalToConstant: AddressBarView.ownHeight),
        ])
    }

    private func buildFoot(_ foot: NSView) {
        newFolderButton.target = actions
        newFolderButton.action = #selector(FolderDialogActions.newFolder(_:))
        cancelButton.target = actions
        cancelButton.action = #selector(FolderDialogActions.cancel(_:))
        cancelButton.keyEquivalent = "\u{1b}"
        chooseButton.target = actions
        chooseButton.action = #selector(FolderDialogActions.choose(_:))
        chooseButton.keyEquivalent = "\r"
        for button in [newFolderButton, cancelButton, chooseButton] {
            button.translatesAutoresizingMaskIntoConstraints = false
            foot.addSubview(button)
        }
        NSLayoutConstraint.activate([
            newFolderButton.leadingAnchor.constraint(equalTo: foot.leadingAnchor, constant: Self.margin),
            newFolderButton.centerYAnchor.constraint(equalTo: foot.centerYAnchor),
            chooseButton.trailingAnchor.constraint(equalTo: foot.trailingAnchor, constant: -Self.margin),
            chooseButton.centerYAnchor.constraint(equalTo: foot.centerYAnchor),
            cancelButton.trailingAnchor.constraint(equalTo: chooseButton.leadingAnchor, constant: -12),
            cancelButton.centerYAnchor.constraint(equalTo: foot.centerYAnchor),
            cancelButton.leadingAnchor.constraint(greaterThanOrEqualTo: newFolderButton.trailingAnchor, constant: 12),
            // Cancel and Choose as wide as each other, as in the system's dialogs.
            chooseButton.widthAnchor.constraint(greaterThanOrEqualTo: cancelButton.widthAnchor),
            cancelButton.widthAnchor.constraint(greaterThanOrEqualTo: chooseButton.widthAnchor),
        ])
    }

    /// Brings the buttons in line with the window: Choose while there is a folder to choose, New Folder
    /// where a folder can be made, Back and Forward while there is somewhere to go.
    func refresh() {
        chooseButton.isEnabled = !isFinished && !chosenFolders.isEmpty
        newFolderButton.isEnabled = !isFinished && canMakeFolder
        backForward.setEnabled(browser.state.canGoBack, forSegment: 0)
        backForward.setEnabled(browser.state.canGoForward, forSegment: 1)
    }

    private var canMakeFolder: Bool {
        let probe = NSMenuItem(title: "", action: #selector(BrowserWindowController.newFolder(_:)), keyEquivalent: "")
        // (Asked as if no text were being typed: the button stays as it is while a name is edited.)
        guard let folder = browser.commandFolder(probe) else { return false }
        return !Paths.isInTrash(folder.path)
    }

    // MARK: Answers

    /// What Choose answers now: the selected folders, or with none selected the folder shown (none in a
    /// place that is no folder, such as Recents, where a folder has to be selected). A folder renamed in the
    /// dialog goes by its new name; `choose()` reads from the disk whether that rename still holds.
    public var chosenFolders: [URL] {
        listedFolders.map { renames[Self.renameKey($0)] ?? $0 }
    }

    /// The same folders as the file view lists them: one that was renamed is still under its old name until
    /// the view has seen the change.
    private var listedFolders: [URL] {
        let selected = browser.content.selectedItems.filter(Self.canChoose).map(\.url)
        return selected.isEmpty ? (browser.location.folderURL.map { [$0] } ?? []) : selected
    }

    /// A folder's key in `renames`: its path as it is written. (Nothing is read from the disk for it, so a
    /// path gives the same key whether or not something is there.)
    static func renameKey(_ url: URL) -> String { url.standardized.path }

    /// A folder was renamed in the dialog. (The new name is that folder's now: whatever was renamed away
    /// from that name before is another folder.)
    func noteRename(from old: URL, to new: URL) {
        renames[Self.renameKey(new)] = nil
        renames[Self.renameKey(old)] = new
        refresh()
    }

    /// A listed folder under the name it has now. One renamed in the dialog goes by its new name for as long
    /// as the view lists it under the old one: while nothing is at the old name, or what is there is the
    /// renamed folder itself (only the case of its name changed, on a volume that ignores case). Anything
    /// else at the old name is the folder the view lists (the rename was undone, or another folder was made
    /// or renamed to that name), and the rename is forgotten.
    private func current(_ folder: URL) async -> URL {
        let key = Self.renameKey(folder)
        guard let renamed = renames[key] else { return folder }
        guard let listed = await browser.places.itemID(folder) else { return renamed }
        if await browser.places.itemID(renamed) == listed { return renamed }
        if renames[key] == renamed { renames[key] = nil }
        return folder
    }

    /// Choose (the button, Return): answers with the chosen folders. A name being typed is kept first, as
    /// Return in the name would, and the dialog answers with the folder under its new name. A path being
    /// typed is gone to first, as Return in the path would, and the dialog does not answer yet: Choose
    /// pressed again answers with the place it then shows.
    public func choose() {
        guard !isFinished, choosing == nil else { return }
        if browser.addressBar.goToTypedText() { return }
        choosing = Task { [weak self] in
            guard let self else { return }
            defer { self.choosing = nil }
            if self.isEditingText { self.browser.content.focus() }
            // (Only a change to names is waited for: the name just kept, a rename or a new folder still under
            // way. A copy started in the dialog goes on by itself.)
            await self.browser.nameChange?.value
            // (A name that could not be given is being typed again, or a question is up: not yet.)
            guard self.canAnswer else { return }
            var folders: [URL] = []
            for folder in self.listedFolders { folders.append(await self.current(folder)) }
            guard self.canAnswer, !folders.isEmpty else { return }
            self.finish(with: folders)
        }
    }

    /// False once the dialog has answered, while text is being typed in it and while a question is up on it.
    private var canAnswer: Bool { !isFinished && !isEditingText && window?.attachedSheet == nil }

    /// Cancel (the button, Escape, Command-Period, Command-W or Close Window): answers with no folder.
    public func cancel() {
        guard !isFinished else { return }
        choosing?.cancel()
        finish(with: [])
    }

    /// New Folder (the button, Shift-Command-N): a folder in the folder shown, named in place, as in a window.
    /// A path being typed is gone to first, as for Choose: the folder is made where the dialog is seen to be.
    public func newFolder() {
        guard !isFinished else { return }
        if browser.addressBar.goToTypedText() { return }
        guard canMakeFolder else { return }
        browser.newFolder(nil)
    }

    private func finish(with folders: [URL]) {
        guard !isFinished else { return }
        isFinished = true
        if let folder = browser.location.folderURL { lastFolderStore.set(folder.path, forKey: Self.lastFolderKey) }
        refresh()
        let answer = onAnswer
        onAnswer = nil
        answer?(folders)
    }

    /// Closes the dialog's window (after it has answered).
    public func close() {
        browser.close()
    }

    private var isEditingText: Bool { window?.firstResponder is NSText }

    // MARK: Keys

    /// The dialog's own keys, before the file view's: Return and Enter choose, Escape, Command-Period and
    /// Command-W cancel (Close Window cancels too, where the menu takes that key first), Shift-Command-N
    /// makes a folder. While a name or the path is being typed the keys are the text's. Returns whether the
    /// key was the dialog's.
    func handleKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, !isEditingText else { return false }
        let held = event.modifierFlags.intersection([.command, .control, .option, .shift])
        switch (event.keyCode, held) {
        case (36, []), (76, []):
            choose()
            return true
        case (53, []):
            cancel()
            return true
        default:
            break
        }
        let key = event.charactersIgnoringModifiers?.lowercased()
        if held == [.command], key == "." || key == "w" {
            cancel()
            return true
        }
        if held == [.command, .shift], key == "n" {
            newFolder()
            return true
        }
        return false
    }
}

/// The buttons' target (the dialog is no responder of its own).
private final class FolderDialogActions: NSObject {
    weak var dialog: FolderDialog?

    @objc func choose(_ sender: Any?) { dialog?.choose() }
    @objc func cancel(_ sender: Any?) { dialog?.cancel() }
    @objc func newFolder(_ sender: Any?) { dialog?.newFolder() }

    @objc func backOrForward(_ sender: NSSegmentedControl) {
        guard let browser = dialog?.browser else { return }
        if sender.selectedSegment == 0 { browser.goBack(sender) } else if sender.selectedSegment == 1 { browser.goForward(sender) }
    }
}

/// A button of the dialog's foot. Its key (Return, Escape) gives it its look; the dialog takes those keys
/// itself, before the views (`handleKey`), and leaves them to a name or a path that is being typed: Return
/// there keeps the name, Escape gives it up, and neither answers the dialog. So the button never acts on a
/// key by itself. (The Return that ends the typing of a name is offered to the window's default button once
/// the typing has ended; by then nothing tells it from a Return pressed with no name being typed.)
private final class FolderDialogButton: NSButton {
    override func performKeyEquivalent(with event: NSEvent) -> Bool { false }
}

/// The right part of the dialog's window: the row above the files, the file view, and the row below them,
/// with a hairline between each.
final class DialogContentViewController: NSViewController {
    let content: ContentContainerViewController
    let top: NSView
    let foot: NSView

    init(content: ContentContainerViewController, top: NSView, foot: NSView) {
        self.content = content
        self.top = top
        self.foot = foot
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        let root = NSView(frame: NSRect(origin: .zero, size: FolderDialog.defaultSize))
        addChild(content)
        let files = content.view
        let topLine = HairlineView()
        let footLine = HairlineView()
        for view in [top, files, foot, topLine, footLine] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: root.topAnchor),
            top.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            top.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            top.heightAnchor.constraint(equalToConstant: FolderDialog.topHeight),
            files.topAnchor.constraint(equalTo: top.bottomAnchor),
            files.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            files.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            files.bottomAnchor.constraint(equalTo: foot.topAnchor),
            foot.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            foot.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            foot.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            foot.heightAnchor.constraint(equalToConstant: FolderDialog.footHeight),
            // A line along the top of the files and one along the top of the foot.
            topLine.topAnchor.constraint(equalTo: files.topAnchor),
            topLine.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            topLine.heightAnchor.constraint(equalToConstant: 1),
            footLine.topAnchor.constraint(equalTo: foot.topAnchor),
            footLine.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footLine.heightAnchor.constraint(equalToConstant: 1),
        ])
        view = root
    }
}

/// A store that reads another one and keeps what is written to it for itself: the folder dialog's, so that
/// what is changed in the dialog (its view, its widths, a list's columns) is never what windows start with.
final class OverlayStore: KeyValueStoring {
    private let base: any KeyValueStoring
    /// The keys that are not the dialog's own: what is written under them goes to the store that is read.
    private let shared: Set<String>
    /// What was written or removed here, by key (a removed key holds nil).
    private(set) var written: [String: Any?] = [:]

    init(base: any KeyValueStoring, shared: Set<String> = []) {
        self.base = base
        self.shared = shared
    }

    func object(forKey key: String) -> Any? {
        if let entry = written[key] { return entry }
        return base.object(forKey: key)
    }

    func set(_ value: Any?, forKey key: String) {
        if shared.contains(key) { base.set(value, forKey: key) } else { written[key] = .some(value) }
    }

    func removeObject(forKey key: String) {
        if shared.contains(key) { base.removeObject(forKey: key) } else { written[key] = .some(nil) }
    }
}
