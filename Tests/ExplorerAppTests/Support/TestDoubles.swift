import AppKit
import UniformTypeIdentifiers
import os
import ExplorerCore
import ExplorerSystem
import Quartz
import Synchronization
@testable import ExplorerApp

// Stand-ins for everything a UI test would otherwise reach on a Mac. With a `TestWorld`, nothing a test does
// can make a sound, replace the clipboard, start an app, put a window or a dialog on screen, or write a
// settings file. Every UI test builds its objects from `TestWorld.services`.

/// One test's world: the services gateway filled with recorders and fakes, each reachable for assertions.
/// AirDrop's discovery setting without AirDrop: records what was asked and answers as told.
final class RecordingAirDropReceiving: AirDropReceivingSetting, @unchecked Sendable {
    // `@unchecked Sendable`: used from the main actor only, in tests.
    var installed = true
    /// Whether the shortcut appears once it was put in front of the user.
    var addedWhenInstalling = true
    var accepts = true
    private(set) var installs = 0
    private(set) var set: [AirDropReceiving] = []
    func isInstalled() async -> Bool { await MainActor.run { installed } }
    func install() async -> Bool {
        await MainActor.run {
            installs += 1
            if addedWhenInstalling { installed = true }
        }
        return true
    }
    func set(_ mode: AirDropReceiving) async -> Bool {
        await MainActor.run { set.append(mode) }
        return accepts
    }
}

/// The Mac's file viewer without the Mac: says what a test sets, records what was asked, and answers as told.
/// Updates that only count: how often a check was asked for, and the automatic-check switch.
final class RecordingUpdates: AppUpdating {
    var checksAutomatically = true
    var canCheck = true
    private(set) var checks = 0
    func checkNow() { checks += 1 }
}

final class RecordingFileViewer: FileViewerSetting {
    /// What it says now: nil (cannot be told), false (Finder) or true (Explorer).
    var isExplorer: Bool? = false
    /// Whether making Explorer the file viewer works.
    var succeeds = true
    private(set) var madeExplorer = 0
    private(set) var restoredFinder = 0
    func makeExplorer() -> Bool {
        madeExplorer += 1
        if succeeds { isExplorer = true }
        return succeeds
    }
    func restoreFinder() -> Bool {
        restoredFinder += 1
        isExplorer = false
        return true
    }
}

/// Connect to Server without a server: records the addresses and answers as told.
final class RecordingServers: ServerMounting, @unchecked Sendable {
    // `@unchecked Sendable`: used from the main actor only, in tests.
    private(set) var mounted: [URL] = []
    var answer: Result<[URL], ServerMountError> = .failure(.cancelled)
    func mount(_ url: URL) async -> Result<[URL], ServerMountError> {
        await MainActor.run { mounted.append(url) }
        return answer
    }
}

final class TestWorld {
    let feedback = RecordingFeedback()
    let workspace = RecordingWorkspace()
    let info = RecordingInfo()
    let windows = RecordingWindows()
    let store = MemoryStore()
    let sources = FakeSources()
    let icons = FakeIcons()
    let places = FakePlaces()
    let tagColors = FakeTagColors()
    let quickLookPanel = RecordingQuickLookPanel()
    let components = StubComponents()
    let openDialogs = RecordingOpenDialogs()
    /// A private clipboard; the real one is never read or written.
    let pasteboard = NSPasteboard.withUniqueName()
    let settings: SettingsStore
    /// Pass this to the code under test. A test that needs a real part instead of a stub replaces the
    /// field first (`world.services.components = …`).
    var services: AppServices
    let servers = RecordingServers()
    let airDropReceiving = RecordingAirDropReceiving()
    let fileViewer = RecordingFileViewer()

    init(settings seed: BrowserSettings = BrowserSettings()) {
        settings = SettingsStore(store: store, seed: seed)
        services = AppServices(feedback: feedback, pasteboard: pasteboard, workspace: workspace, info: info, windows: windows,
                               store: store, savesInterfaceState: false, settings: settings, sources: sources,
                               icons: icons, places: places, tagColors: tagColors, quickLookPanel: quickLookPanel,
                               components: components, operations: FileOperations(trash: trash.trasher))
        // A made-up person: the test never reads who runs it.
        // (A plain picture, as an account's is: a symbol in its place is laid out with margins of its own.)
        services.account = { AirDropViewController.Account(name: "Test Person", picture: NSImage(size: NSSize(width: 48, height: 48))) }
        // No folder has view options of its own unless a test says so; nothing is read from a disk.
        services.folderViewSettings = { _ in nil }
        services.openDialogs = openDialogs
        services.servers = servers
        services.airDropReceiving = airDropReceiving
        services.fileViewer = fileViewer
        // The Trash journal of this world is kept in memory: no file to leave behind. (A test of the
        // journal's own file makes its own in a scratch folder.)
        services.useTrashJournal(TrashJournal())
    }

    isolated deinit {
        pasteboard.releaseGlobally()
    }

    /// Where "Move to the Trash" puts things in this world: a folder of the test's own.
    let trash = TestTrash()
    /// The file changes of this world (rename, new folder), with their undo list.
    var operations: FileOperations { services.operations }
}

/// A Trash for one test: a throwaway folder, so that nothing a test trashes lands in the user's Trash.
nonisolated final class TestTrash: Sendable {
    let folder: URL

    init() {
        folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("explorer-tests-trash-\(UUID().uuidString)", isDirectory: true)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    var names: Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []) }

    /// The closure keeps this Trash, and so its folder, for as long as anything can still trash into it: a test
    /// that does not keep its world would otherwise have the folder removed before the first file lands in it,
    /// and left behind after.
    var trasher: FileOperations.Trasher {
        { [self] url in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let name = FileNames.firstFree(url.lastPathComponent, hasExtension: !url.hasDirectoryPath) {
                FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
            }
            let place = folder.appendingPathComponent(name, isDirectory: url.hasDirectoryPath)
            try FileManager.default.moveItem(at: url, to: place)
            return place
        }
    }
}

// MARK: Recorders

final class RecordingFeedback: UserFeedback {
    private(set) var errorSounds = 0
    func errorSound() { errorSounds += 1 }
}

final class RecordingWorkspace: WorkspaceOpening {
    /// Everything handed to another app. (There is no other way out of Explorer: nothing starts an app by
    /// its name, and nothing is shown in Finder.)
    private(set) var opened: [(urls: [URL], application: URL?)] = []

    func open(_ urls: [URL], withApplicationAt application: URL?) { opened.append((urls, application)) }

    private(set) var printed: [[URL]] = []
    func printFiles(_ urls: [URL]) { printed.append(urls) }

    /// The items whose copies on this Mac were let go (Remove Download), and what the system answers.
    private(set) var downloadsRemoved: [URL] = []
    var removesDownloads = true
    func removeDownload(_ url: URL) async -> Bool {
        downloadsRemoved.append(url)
        return removesDownloads
    }

    /// The files made to open with an app from then on (Always Open With), and what the system answers.
    private(set) var defaultsSet: [(application: URL, file: URL)] = []
    var defaultsAccepted = true
    func setDefaultApplication(_ application: URL, toOpen file: URL) async -> Bool {
        defaultsSet.append((application, file))
        return defaultsAccepted
    }

    /// The kinds of file made to open with an app from then on (Get Info's "Change All…").
    private(set) var kindDefaultsSet: [(application: URL, type: UTType)] = []
    func setDefaultApplication(_ application: URL, toOpenFilesOfType type: UTType) async -> Bool {
        kindDefaultsSet.append((application, type))
        return defaultsAccepted
    }

    /// What was handed to AirDrop, and what AirDrop answers (false: it cannot take the files).
    private(set) var airDropped: [[URL]] = []
    var airDropAccepts = true
    func sendWithAirDrop(_ urls: [URL]) -> Bool {
        airDropped.append(urls)
        return airDropAccepts && !urls.isEmpty
    }

    /// What the Markup editor was asked for, and whether it takes files.
    private(set) var markedUp: [URL] = []
    var markupAccepts = true
    func markUp(_ url: URL, over window: NSWindow?) -> Bool {
        markedUp.append(url)
        return markupAccepts
    }

    /// What the system's sharing window was asked for, and whether it takes items.
    private(set) var sharingManaged: [URL] = []
    var managesSharing = true
    func manageSharing(of url: URL) -> Bool {
        sharingManaged.append(url)
        return managesSharing
    }

    private(set) var quickActionSettingsOpened = 0
    func openQuickActionSettings() { quickActionSettingsOpened += 1 }

    private(set) var downloadsStarted: [URL] = []
    func startDownloading(_ url: URL) { downloadsStarted.append(url) }
    /// Whether a file asked for from iCloud arrives.
    var downloadsArrive = true
    func whenDownloaded(_ url: URL) async -> Bool { downloadsArrive }
}

/// Stands in for other apps' Open dialogs: says what a test tells it to and records what it was given.
/// Nothing here looks at another app.
nonisolated final class RecordingOpenDialogs: OpenDialogHandingOff, Sendable {
    struct State {
        var allowed = true
        var dialog: WaitingOpenDialog? = WaitingOpenDialog(processIdentifier: 4242, applicationName: "Browser", buttonTitle: "Upload")
        var outcome: OpenDialogHandOffError?
        var permissionRequests = 0
        var given: [URL] = []
    }

    private let state = Mutex(State())

    var allowed: Bool {
        get { state.withLock { $0.allowed } }
        set { state.withLock { $0.allowed = newValue } }
    }
    var dialog: WaitingOpenDialog? {
        get { state.withLock { $0.dialog } }
        set { state.withLock { $0.dialog = newValue } }
    }
    var outcome: OpenDialogHandOffError? {
        get { state.withLock { $0.outcome } }
        set { state.withLock { $0.outcome = newValue } }
    }
    var permissionRequests: Int { state.withLock { $0.permissionRequests } }
    var given: [URL] { state.withLock { $0.given } }

    func isAllowed() -> Bool { allowed }
    func askToBeAllowed() { state.withLock { $0.permissionRequests += 1 } }
    func waitingDialog() async -> WaitingOpenDialog? { allowed ? dialog : nil }
    func give(_ url: URL, to dialog: WaitingOpenDialog) async -> OpenDialogHandOffError? {
        state.withLock { $0.given.append(url) }
        return outcome
    }
}

/// Records what would have been handed to Finder.
/// Records which items Get Info was asked for, instead of opening windows about them.
final class RecordingInfo: InfoShowing {
    private(set) var requests: [[URL]] = []
    func showInfo(for urls: [URL], services: AppServices) { requests.append(urls) }

    private(set) var summaries: [[URL]] = []
    func showSummary(for urls: [URL], services: AppServices) { summaries.append(urls) }

    /// The inspector: up or not, and every selection it was shown.
    private(set) var isInspecting = false
    private(set) var inspected: [[URL]] = []
    func toggleInspector(for urls: [URL], services: AppServices) {
        isInspecting.toggle()
        if isInspecting { inspected.append(urls) }
    }

    func inspect(_ urls: [URL], services: AppServices) {
        if isInspecting { inspected.append(urls) }
    }
}

/// Records what the app wanted to put on screen instead of doing it.
final class RecordingWindows: WindowPresenting {
    /// The screens the app is told there are. None by default: windows keep the frames they are given.
    var screenFrames: [CGRect] = []
    /// The windows on screen the app is told of, front to back, and the orderings it asked for.
    var windowStack: [StackedWindow] = []
    private(set) var orders: [(window: Int, below: Int)] = []
    func order(_ window: NSWindow, below other: Int) { orders.append((window.windowNumber, other)) }
    private(set) var sentBack: [Int] = []
    func orderBack(_ window: NSWindow) { sentBack.append(window.windowNumber) }
    /// The apps the app asked to make active (by process), instead of making them active.
    private(set) var activated: [pid_t] = []
    func activate(processIdentifier: pid_t) -> Bool { activated.append(processIdentifier); return true }
    private(set) var shown: [NSWindow] = []
    private(set) var tabs: [(window: NSWindow, of: NSWindow)] = []
    private(set) var asked: [NSAlert] = []
    /// The buttons "pressed" for the questions asked, in order. When it runs out the answer is `.abort`,
    /// which no alert button returns, so code under test must treat it as "do nothing".
    var answers: [NSApplication.ModalResponse] = []
    /// Set to true when a test needs the window really ordered in: it is then parked outside every display
    /// through the test harness (never visible, never key).
    var parksWindows = false
    /// Anything that went wrong while parking a window. Tests assert this stays empty.
    private(set) var problems: [String] = []

    func show(_ window: NSWindow) {
        shown.append(window)
        park(window)
    }

    func addTab(_ window: NSWindow, to existing: NSWindow) {
        tabs.append((window, existing))
        park(window)
    }

    private(set) var selectedTabs: [NSWindow] = []

    func selectTab(_ window: NSWindow) { selectedTabs.append(window) }

    /// The menus that would have been opened (none is: a menu on screen waits for the user).
    private(set) var poppedMenus: [NSMenu] = []
    func popUp(_ menu: NSMenu, at point: NSPoint, in view: NSView) { poppedMenus.append(menu) }

    /// The apps "chosen" in Open With > Other…, in order (nil: cancelled), and the messages the panel had.
    var chosenApplications: [(app: URL, always: Bool)?] = []
    private(set) var applicationQuestions: [(message: String, alwaysTicked: Bool)] = []
    func chooseApplication(message: String, alwaysTicked: Bool, in window: NSWindow?) async -> (app: URL, always: Bool)? {
        applicationQuestions.append((message, alwaysTicked))
        return chosenApplications.isEmpty ? nil : chosenApplications.removeFirst()
    }

    /// The items "chosen" in an Open panel for one item (Fix Alias…), in order (nil: cancelled), and the
    /// messages the panel had.
    var chosenItems: [URL?] = []
    private(set) var itemQuestions: [String] = []
    func chooseItem(message: String, in window: NSWindow?) async -> URL? {
        itemQuestions.append(message)
        return chosenItems.isEmpty ? nil : chosenItems.removeFirst()
    }

    /// The folders "chosen" in the folder dialog (the scope bar's "Other…"), in order (empty: cancelled), the
    /// messages the dialog had, and the folder each was to show to begin with (nil: none was asked for).
    var chosenFolders: [[URL]] = []
    private(set) var folderQuestions: [String] = []
    private(set) var folderStarts: [URL?] = []
    /// When set, a folder question is answered in Explorer's own dialog, made and answered as the app does it
    /// (`FolderDialog.ask`) on these places, its window parked outside every display and taken as the window
    /// being worked in; the test works it through `folderDialogs`. Unset, `chosenFolders` answers.
    var folderDialogPlaces: SystemPlaces?
    /// The dialogs put up while `folderDialogPlaces` was set, in order.
    private(set) var folderDialogs: [FolderDialog] = []
    func chooseFolders(message: String, startingIn folder: URL?, in window: NSWindow?, services: AppServices) async -> [URL] {
        folderQuestions.append(message)
        folderStarts.append(folder)
        guard let places = folderDialogPlaces else { return chosenFolders.isEmpty ? [] : chosenFolders.removeFirst() }
        return await FolderDialog.ask(message: message, startingIn: folder, services: services, places: places, present: { dialog in
            self.folderDialogs.append(dialog)
            guard let window = dialog.window as? ExplorerWindow else {
                self.problems.append("a folder dialog without its window")
                dialog.cancel()
                return
            }
            do {
                try HiddenWindows.show(window, .offDisplay, size: FolderDialog.defaultSize)
                window.drawAsFocusedWindow()
            } catch {
                self.problems.append("\(error)")
                dialog.cancel()
            }
        }, dismiss: { dialog in dialog.window?.orderOut(nil) })
    }

    /// When true, the "Apply to All" (suppression) box of every question is ticked before it is answered.
    var ticksSuppression = false
    /// Does what the user would do in the question before answering it (types into its field).
    var beforeAnswering: ((NSAlert) -> Void)?

    func ask(_ alert: NSAlert, in window: NSWindow?) async -> NSApplication.ModalResponse {
        asked.append(alert)
        if ticksSuppression { alert.suppressionButton?.state = .on }
        beforeAnswering?(alert)
        return answers.isEmpty ? .abort : answers.removeFirst()
    }

    /// How often the app wanted to come to the front (it never does in a test).
    private(set) var activations = 0

    func activateApp() { activations += 1 }

    private func park(_ window: NSWindow) {
        guard parksWindows else { return }
        guard let placeable = window as? any HiddenPlaceable else {
            problems.append("a window that cannot be parked was shown: \(type(of: window))")
            return
        }
        do {
            try HiddenWindows.show(placeable, .offDisplay)
        } catch {
            problems.append("\(error)")
        }
    }
}

/// Settings kept in memory.
final class MemoryStore: KeyValueStoring {
    private(set) var values: [String: Any] = [:]
    func object(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
    func removeObject(forKey key: String) { values[key] = nil }
}

// MARK: Fakes

/// A source of items that a test scripts. By default it delivers `items` and finishes as soon as it is
/// started; with `manual` set it delivers nothing until the test calls `send`.
/// (Marked `@MainActor` by hand: a class that conforms to a `Sendable` protocol does not get the module's
/// default main-actor isolation.)
@MainActor final class FakeItemSource: ItemSource {
    var items: [FileItem]
    /// When set, the listing fails with this instead of delivering items.
    var failure: ListingFailure?
    var manual = false
    private(set) var starts = 0
    private(set) var stops = 0
    private var handler: (@MainActor (ItemSourceEvent) -> Void)?

    var isRunning: Bool { handler != nil }

    init(_ items: [FileItem] = []) {
        self.items = items
    }

    func start(_ handler: @escaping @MainActor (ItemSourceEvent) -> Void) {
        starts += 1
        self.handler = handler
        guard !manual else { return }
        handler(.reset)
        if let failure {
            handler(.failed(failure))
            return
        }
        if !items.isEmpty { handler(.added(items)) }
        handler(.finishedInitialLoad)
    }

    func stop() {
        stops += 1
        handler = nil
    }

    /// Delivers an event as a real source would after its first listing (nothing arrives once stopped).
    func send(_ event: ItemSourceEvent) {
        handler?(event)
    }
}

/// Hands out fake sources: what each folder holds is set in `folders`; every request is recorded.
final class FakeSources: ItemSourceProviding {
    /// The contents of each folder. A folder that is not listed here is empty.
    var folders: [URL: [FileItem]] = [:]
    /// Items for places that are not folders (Recents, Computer).
    var places: [Location: [FileItem]] = [:]
    /// Places whose listing fails.
    var failures: [Location: ListingFailure] = [:]
    /// When true, new sources deliver nothing until the test sends events.
    var manual = false
    private(set) var made: [(location: Location, source: FakeItemSource)] = []
    /// Stands in for Spotlight's record of when files were last opened. Nil: no reader (the default).
    var lastOpened: FakeLastOpenedDates?
    var lastOpenedReader: ItemList.LastOpenedReader? { lastOpened?.reader }

    func source(for location: Location) -> any ItemSource {
        let items: [FileItem]
        if case .folder(let url) = location {
            items = folders[url.standardizedFileURL] ?? folders[url] ?? []
        } else {
            items = places[location] ?? []
        }
        let source = FakeItemSource(items)
        source.failure = failures[location]
        source.manual = manual
        made.append((location, source))
        return source
    }

    /// The newest source handed out for a place.
    func latest(for location: Location) -> FakeItemSource? {
        made.last { $0.location == location }?.source
    }

    /// The places asked for, in order.
    var requested: [Location] { made.map(\.location) }
}

/// The dates files were last opened, as a made-up Spotlight has them, and what was asked of it.
nonisolated final class FakeLastOpenedDates: Sendable {
    private struct State {
        var dates: [URL: Date] = [:]
        var requests: [[URL]] = []
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(_ dates: [URL: Date] = [:]) {
        state.withLock { $0.dates = dates }
    }

    var requests: [[URL]] { state.withLock { $0.requests } }
    var askedURLs: Set<URL> { Set(requests.flatMap { $0 }) }

    var reader: ItemList.LastOpenedReader {
        { [state] urls in
            state.withLock { held in
                held.requests.append(urls)
                return held.dates.filter { urls.contains($0.key) }
            }
        }
    }
}

final class FakeIcons: IconProviding {
    /// One blank image stands in for every icon.
    let blank = NSImage(size: NSSize(width: 16, height: 16))
    /// When true, `icon(for:)` returns an image of its own (a different object from `blank`).
    var hasOwnIcons = false
    let own = NSImage(size: NSSize(width: 16, height: 16))
    private(set) var typeIconRequests = 0
    private(set) var iconRequests: [URL] = []
    private(set) var thumbnailRequests: [URL] = []

    func typeIcon(for item: FileItem) -> NSImage {
        typeIconRequests += 1
        return blank
    }

    func cachedIcon(for item: FileItem, pointSize: CGFloat, scale: CGFloat) -> NSImage? { nil }

    func icon(for item: FileItem, pointSize: CGFloat, scale: CGFloat) async -> NSImage? {
        iconRequests.append(item.url)
        return hasOwnIcons ? own : nil
    }

    /// Pictures of files' contents, for the files that have one.
    var thumbnails: [URL: NSImage] = [:]

    func thumbnail(for item: FileItem, pointSize: CGSize, scale: CGFloat) async -> NSImage? {
        thumbnailRequests.append(item.url)
        return thumbnails[item.url]
    }
}

/// Sidebar places for column view's first column: the deepest of `roots` that contains the folder, else "/".
final class FakePlaces: PlacesProviding {
    var roots: [URL] = []
    /// The names of the sidebar's rows, by the path of the folder each is.
    var rowNames: [String: String] = [:]

    func rowName(of folder: URL) -> String? { rowNames[folder.standardizedFileURL.path] }

    func root(for folder: URL) -> URL {
        let path = folder.standardizedFileURL.path
        let containing = roots.filter { root in
            let prefix = root.standardizedFileURL.path
            return path == prefix || path.hasPrefix(prefix.hasSuffix("/") ? prefix : prefix + "/")
        }
        return containing.max { $0.path.count < $1.path.count } ?? URL(fileURLWithPath: "/", isDirectory: true)
    }
}

final class FakeTagColors: TagColorProviding {
    var numbers: [String: Int] = ["Gray": 1, "Green": 2, "Purple": 3, "Blue": 4, "Yellow": 5, "Red": 6, "Orange": 7]
    func labelNumber(forTag name: String) -> Int { numbers[name] ?? 0 }
}

/// Stands in for the system's Quick Look panel: nothing is created or shown.
final class RecordingQuickLookPanel: QuickLookPanelPresenting {
    private(set) var isVisible = false
    private(set) var showCount = 0
    private(set) var hideCount = 0
    private(set) var reloadCount = 0
    /// Held weakly, as the real panel holds its data source and delegate without retaining them.
    private(set) weak var controller: (any QLPreviewPanelDataSource & QLPreviewPanelDelegate)?
    private(set) var controllerWasSet = 0
    private(set) var controllerWasCleared = 0
    var currentIndex = 0

    func show() {
        showCount += 1
        isVisible = true
    }

    private(set) var fullScreenCount = 0
    func showFullScreen() {
        fullScreenCount += 1
        isVisible = true
    }

    func hide() {
        hideCount += 1
        isVisible = false
    }

    func setController(_ controller: (any QLPreviewPanelDataSource & QLPreviewPanelDelegate)?) {
        if controller == nil { controllerWasCleared += 1 } else { controllerWasSet += 1 }
        self.controller = controller
    }

    func reloadData() { reloadCount += 1 }
}

// MARK: Stub parts of a window

/// Makes stub parts and keeps them, so a window can be tested without real views.
final class StubComponents: BrowserComponentFactory {
    private(set) var contentViews: [StubContentView] = []
    private(set) var sidebars: [StubSidebar] = []
    private(set) var previews: [StubPreview] = []
    private(set) var quickLooks: [StubQuickLook] = []

    func makeContentView(_ style: ViewStyle, services: AppServices) -> any BrowserContentView {
        let view = StubContentView(style: style)
        contentViews.append(view)
        return view
    }

    func makeSidebar(services: AppServices) -> any SidebarComponent {
        let sidebar = StubSidebar()
        sidebars.append(sidebar)
        return sidebar
    }

    func makePreview(services: AppServices) -> any PreviewComponent {
        let preview = StubPreview()
        previews.append(preview)
        return preview
    }

    func makeQuickLook(for source: any QuickLookSource, services: AppServices) -> any QuickLookComponent {
        let quickLook = StubQuickLook(source: source)
        quickLooks.append(quickLook)
        return quickLook
    }
}

final class StubContentView: BrowserContentView {
    let style: ViewStyle
    let viewController = NSViewController()
    weak var delegate: (any BrowserContentDelegate)?
    private(set) var shown: [(location: Location, selecting: [URL])] = []
    private(set) var location: Location = .computer
    var sort = SortRule()
    var showsHidden = false
    var group = GroupKey.none
    /// Icons put by hand: what the view says of itself (nil: not an icon view), and what it was asked.
    var iconPlacement: IconPlacementMode?
    private(set) var cleanUps: [String] = []
    func setIconPlacement(_ mode: IconPlacementMode) { iconPlacement = mode }
    func cleanUpIcons(selectionOnly: Bool) { cleanUps.append(selectionOnly ? "selection" : "all") }
    func cleanUpIcons(by key: SortKey) { cleanUps.append("by " + key.rawValue) }
    private(set) var selectedItems: [FileItem] = []
    private(set) var selectRequests: [[URL]] = []
    var summary = ContentSummary(state: .loaded)
    private(set) var focusCount = 0
    private(set) var keys: [NSEvent] = []
    var frames: [URL: NSRect] = [:]

    init(style: ViewStyle) {
        self.style = style
        viewController.view = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    }

    func show(_ location: Location, selecting urls: [URL]) {
        shown.append((location, urls))
        self.location = location
        selectedItems = []
    }

    func select(_ urls: [URL]) { selectRequests.append(urls) }
    func focus() { focusCount += 1 }
    func screenFrame(for url: URL) -> NSRect? { frames[url] }
    func displayedIcon(for url: URL) -> NSImage? { nil }

    func handleKey(_ event: NSEvent) -> Bool {
        keys.append(event)
        return true
    }

    private(set) var closeCount = 0
    func close() { closeCount += 1 }

    // What a real view would do on user input:

    func userSelects(_ items: [FileItem]) {
        selectedItems = items
        summary.selectedCount = items.count
        delegate?.contentSelectionDidChange(self)
    }

    func userOpens(_ items: [FileItem], modifiers: NSEvent.ModifierFlags = []) {
        delegate?.content(self, open: items, modifiers: modifiers)
    }

    func userBrowses(to location: Location) {
        self.location = location
        delegate?.content(self, didMoveTo: location, because: .browsed)
    }

    func folderMoved(to location: Location) {
        self.location = location
        delegate?.content(self, didMoveTo: location, because: .relocated)
    }

    func userTypes(pathStart text: String) {
        delegate?.content(self, beginPathEntryWith: text)
    }

    func userRightClicks(_ items: [FileItem]) -> NSMenu? {
        delegate?.content(self, menuFor: items)
    }

    func userPressesSpace() {
        delegate?.contentToggleQuickLook(self)
    }
}

final class StubSidebar: SidebarComponent {
    let viewController = NSViewController()
    weak var delegate: (any SidebarComponentDelegate)?
    private(set) var current: [Location] = []

    init() {
        viewController.view = NSView(frame: NSRect(x: 0, y: 0, width: 180, height: 300))
    }

    func showCurrent(_ location: Location) { current.append(location) }

    func userChooses(_ location: Location, modifiers: NSEvent.ModifierFlags = []) {
        delegate?.sidebar(self, didChoose: location, modifiers: modifiers)
    }

    /// The volumes that can be ejected, by where they are mounted (none unless a test says so), and the
    /// ones File > Eject asked to have ejected.
    var ejectableVolumes: [(url: URL, name: String)] = []
    private(set) var ejected: [String] = []

    func ejectableVolume(containing url: URL) -> (url: URL, name: String)? {
        ejectableVolumes.first { url.path == $0.url.path || url.path.hasPrefix($0.url.path + "/") }
    }

    func ejectVolume(at url: URL, named name: String) { ejected.append(name) }

    /// Whether a server is connected (no, unless a test says so).
    var hasServerVolumes = false

    /// Whether favourites can be added (no, unless a test says so), and what File > Add to Sidebar handed over.
    var canAddFavorites = false
    private(set) var addedFavorites: [[URL]] = []
    func addFavorites(_ urls: [URL]) { addedFavorites.append(urls) }
}

/// Finder's Favorites list for tests: what would have been changed is recorded, and the real list is
/// never touched. Added entries get the identifiers 100, 101, …
final class RecordingFavorites: SidebarFavoritesEditing, @unchecked Sendable {
    enum Change: Equatable, Sendable {
        case add(URL, SidebarListPosition)
        case remove(UInt32)
        case move(UInt32, SidebarListPosition)
    }

    private struct State: Sendable {
        var changes: [Change] = []
        var nextID: UInt32 = 100
        var accepts = true
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var changes: [Change] { state.withLock { $0.changes } }
    /// False: the list refuses every change (and records none).
    var accepts: Bool {
        get { state.withLock { $0.accepts } }
        set { state.withLock { $0.accepts = newValue } }
    }

    func addFavorite(_ url: URL, at position: SidebarListPosition) -> UInt32? {
        state.withLock { state -> UInt32? in
            guard state.accepts else { return nil }
            state.changes.append(.add(url, position))
            defer { state.nextID += 1 }
            return state.nextID
        }
    }

    func removeFavorite(_ id: UInt32) -> Bool {
        state.withLock { state in
            guard state.accepts else { return false }
            state.changes.append(.remove(id))
            return true
        }
    }

    func moveFavorite(_ id: UInt32, to position: SidebarListPosition) -> Bool {
        state.withLock { state in
            guard state.accepts else { return false }
            state.changes.append(.move(id, position))
            return true
        }
    }
}

final class StubPreview: PreviewComponent {
    let viewController = NSViewController()
    private(set) var shown: [[FileItem]] = []
    private(set) var closeCount = 0

    init() {
        viewController.view = NSView(frame: NSRect(x: 0, y: 0, width: 250, height: 300))
    }

    func show(_ items: [FileItem]) { shown.append(items) }
    func close() { closeCount += 1 }
    /// What Show Preview Options offers for what is previewed; a test sets it.
    var previewOptions: (kind: String, captions: [String])?
}

final class StubQuickLook: QuickLookComponent {
    weak var source: (any QuickLookSource)?
    private(set) var isShowing = false
    private(set) var selectionChanges = 0
    private(set) var closeCount = 0

    init(source: any QuickLookSource) {
        self.source = source
    }

    func toggle() { isShowing.toggle() }
    func selectionDidChange() { selectionChanges += 1 }
    func acceptsControl() -> Bool { isShowing }
    func beginControl() {}
    func endControl() {}
    func close() { closeCount += 1 }
}

// MARK: Items without a disk

extension FileItem {
    /// An item that exists only in the test: `fixture("/a/b/Notes.txt")`, `fixture("/a/b/Folder", isDirectory: true)`.
    static func fixture(_ path: String, isDirectory: Bool = false, isHidden: Bool = false, size: Int64? = nil,
                        modified: Date? = nil, kind: String? = nil, tags: [String] = [], file: UInt64? = nil) -> FileItem {
        let url = URL(fileURLWithPath: path, isDirectory: isDirectory)
        return FileItem(url: url, name: url.lastPathComponent, displayName: url.lastPathComponent,
                        isDirectory: isDirectory, isHidden: isHidden, size: isDirectory ? nil : (size ?? 0),
                        modified: modified, kind: kind ?? (isDirectory ? "Folder" : "Document"), tags: tags,
                        identity: file.map { FileIdentity(volume: "test", file: $0) })
    }
}
