import AppKit
import ExplorerCore
import ExplorerSystem

/// The app: its services, its windows and its session, from launch to quit.
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private let makeServices: () -> AppServices
    private let places: SystemPlaces
    private let sessionFile: URL
    private(set) var services: AppServices?
    /// Asks about new loose files in the background, when the user has set that up.
    private(set) var filingAutopilot: FilingAutopilot?
    private(set) var windows: WindowManager?
    /// The folders opened last, and the object that writes them into Go > Recent Folders.
    private(set) var recentFolders: RecentFolders?
    private var recentFoldersMenu: RecentFoldersMenu?
    private(set) var session: SessionStore?
    /// Puts the other windows back where they were when a launch opens a new one.
    private(set) var stacking: WindowStackKeeper?
    private(set) var closing: FocusAfterClose?
    /// Folders and files other apps handed over that are still being looked at.
    private var opening: [Task<Void, Never>] = []
    /// Ends when the windows of the launch are open (the restored session, or the first window).
    private(set) var launch: Task<Void, Never>?

    private let initialSearchScope: () -> SearchScope
    private let fullDiskAccess: @Sendable () async -> FullDiskAccess.State
    /// Reads Finder's settings again, for the ones Explorer follows. Nil: they are not followed (tests).
    private let finderSettings: (@Sendable () async -> FinderPreferences)?
    /// What Explorer was started with (`resumeArgument` is looked for).
    private let arguments: [String]

    /// Tests pass their own services, places, session file and search setting; the app uses the live ones.
    init(services: @escaping () -> AppServices = { AppServices.live() }, places: SystemPlaces = .system(),
         sessionFile: URL = SessionStore.defaultFile,
         initialSearchScope: @escaping () -> SearchScope = { FinderPreferences.load().initialSearchScope },
         fullDiskAccess: @escaping @Sendable () async -> FullDiskAccess.State = { await FullDiskAccess.state() },
         finderSettings: (@Sendable () async -> FinderPreferences)? = nil,
         arguments: [String] = ProcessInfo.processInfo.arguments) {
        self.finderSettings = finderSettings
        self.arguments = arguments
        makeServices = services
        self.places = places
        self.sessionFile = sessionFile
        self.initialSearchScope = initialSearchScope
        self.fullDiskAccess = fullDiskAccess
    }

    /// Builds the services, the window manager and the session store, once. Whichever comes first needs
    /// them: a file to open can arrive before the launch has finished.
    @discardableResult
    private func start() -> WindowManager {
        if let windows { return windows }
        let services = makeServices()
        self.services = services
        stacking = WindowStackKeeper(windows: services.windows)
        closing = FocusAfterClose(windows: services.windows)
        // The real app only (tests keep their windows to themselves).
        if services.savesInterfaceState {
            stacking?.start()
            closing?.start()
        }
        let windows = WindowManager(services: services, places: places)
        // Where a search that starts in a folder looks: Finder's "When performing a search" setting.
        windows.initialSearchScope = initialSearchScope()
        // Every window gets its right-click menu and its Action menu (the same menu, for the selection).
        windows.configureWindow = { controller in
            controller.contextMenuProvider = { [weak controller] items, folder in
                controller.map { ContextMenus.menu(for: items, in: $0, backgroundOf: folder) }
            }
            controller.actionMenuProvider = { [weak controller] in
                controller.map { ContextMenus.menu(for: $0.content.selectedItems, in: $0) }
            }
        }
        // An undo or a redo of a file change that could not be carried out says so, on the window in front.
        services.operations.onUndoFailure = { [weak windows] sentence in
            let alert = NSAlert()
            alert.messageText = "The change couldn’t be undone."
            alert.informativeText = sentence
            let window = windows?.frontController?.window
            Task { _ = await services.windows.ask(alert, in: window) }
        }
        // Go > Recent Folders: every folder the user asks for, in any window.
        let recent = RecentFolders(store: services.store, persists: services.savesInterfaceState)
        windows.onExplicitNavigation = { recent.note($0) }
        windows.recentFolders = { recent.folders }
        let recentMenu = RecentFoldersMenu(recent: recent, icons: services.icons) { [weak windows] url in
            guard let windows else { return }
            if let front = windows.frontController {
                front.open(.folder(url))
            } else {
                windows.newWindow(at: .folder(url))
            }
        }
        if let bar = NSApp.mainMenu { recentMenu.attach(to: bar) }
        recentFolders = recent
        recentFoldersMenu = recentMenu
        let session = SessionStore(file: sessionFile)
        windows.session = session
        self.windows = windows
        self.session = session
        return windows
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.make()
        // "Show in Finder" from another app, should it ever be sent here (it is, once Explorer is the
        // system's file viewer): the event Finder itself is sent for it.
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleReveal(_:reply:)),
                                                     forEventClass: Self.revealEventClass, andEventID: Self.revealEventID)
    }

    /// The Apple event that asks a file viewer to show items: class "misc", id "mvis" (make visible), the
    /// items in its direct parameter. (That this is what the system sends the file viewer it is set to is
    /// from other file managers' accounts of it; it is confirmed only once the switch has been made.)
    static let revealEventClass = AEEventClass(0x6D69_7363)
    static let revealEventID = AEEventID(0x6D76_6973)

    /// The files an event names in its direct parameter: one item or a list, each as a file URL or as
    /// something the system can turn into one (an alias, a bookmark, a path).
    nonisolated static func fileURLs(in event: NSAppleEventDescriptor) -> [URL] {
        guard let direct = event.paramDescriptor(forKeyword: keyDirectObject) else { return [] }
        func url(_ descriptor: NSAppleEventDescriptor) -> URL? {
            switch descriptor.descriptorType {
            case typeUnicodeText, typeUTF8Text, typeUTF16ExternalRepresentation, typeChar:
                // Text counts only as a whole path (the system would read other text as an old-style path).
                guard let text = descriptor.stringValue, text.hasPrefix("/") else { return nil }
                return URL(fileURLWithPath: text)
            default:
                return descriptor.fileURLValue ?? descriptor.coerce(toDescriptorType: typeFileURL)?.fileURLValue
            }
        }
        if direct.descriptorType == typeAEList {
            guard direct.numberOfItems > 0 else { return [] }
            return (1...direct.numberOfItems).compactMap { direct.atIndex($0).flatMap(url) }
        }
        return url(direct).map { [$0] } ?? []
    }

    /// Shows the items where they are: each selected in the folder it is in (`WindowManager.reveal`).
    @objc func handleReveal(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        let urls = Self.fileURLs(in: event)
        Log.app.info("asked to show \(urls.count, privacy: .public) items; \(Self.eventInHand(), privacy: .public)")
        guard !urls.isEmpty else { return }
        opening.append(start().reveal(urls))
    }

    /// How a request reached the app: the Apple event being handled, by its four-letter names and those of
    /// its parameters (never their values), and the app that sent it. For the log.
    static func eventInHand() -> String {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return "no event in hand" }
        func name(_ code: UInt32) -> String {
            String(bytes: [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }, encoding: .macOSRoman) ?? "????"
        }
        var parameters: [String] = []
        if event.numberOfItems > 0 {
            for index in 1...event.numberOfItems {
                let keyword = event.keywordForDescriptor(at: index)
                var words = name(keyword)
                // What kind of thing the marker of a "show" request is (its type and, for a record, the
                // names of its fields), so that a change in a later macOS can be read from the log.
                if keyword == showParameter, let marker = event.paramDescriptor(forKeyword: keyword) {
                    var fields: [String] = []
                    if marker.numberOfItems > 0 {
                        for field in 1...marker.numberOfItems { fields.append(name(marker.keywordForDescriptor(at: field))) }
                    }
                    words += "(\(name(marker.descriptorType)): \(fields.joined(separator: " ")))"
                }
                parameters.append(words)
            }
        }
        return "event \(name(event.eventClass))/\(name(event.eventID)) with [\(parameters.joined(separator: " "))] from \(reopenSender() ?? "an app that cannot be told")"
    }

    /// What an install passes when it starts Explorer again in place of the copy that was open
    /// (`scripts/build-app.sh --install`): the windows that were open at that moment come back as they were.
    nonisolated static let resumeArgument = "--resume-windows"

    /// Whether a launch opens the windows and tabs of the session file. Not unless "Reopen windows from
    /// last time" is on in Explorer's Settings (off by default: opening Explorer never brings old tabs
    /// back); always when Explorer was just replaced by an update while it was open.
    nonisolated static func bringsBackWindows(setting: Bool, arguments: [String]) -> Bool {
        setting || arguments.contains(resumeArgument)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let windows = start()
        showUpdatesItem(in: NSApp.mainMenu)
        launch = Task { [weak self] in
            guard let self, let services = self.services else { return }
            var restored = false
            if Self.bringsBackWindows(setting: services.settings.current.reopensWindows, arguments: self.arguments),
               let saved = await SessionStore.load(from: self.sessionFile) {
                restored = await windows.restore(saved)
            }
            // What was handed over to be opened comes on top of the session.
            for task in self.opening { await task.value }
            self.opening = []
            if windows.controllers.isEmpty { windows.newWindow() }
            Log.app.info("launched; session restored: \(restored, privacy: .public), windows: \(windows.controllers.count, privacy: .public)")
            // The semantic index keeps itself up to date from now on, page shown or not, and transcribes
            // films and recordings in the background.
            services.semanticSearch?.startWatching()
            // Suggest Places for new loose files, once the user has set it up (a key, and the box ticked).
            if let filing = services.filing, let asking = filing.asking {
                let autopilot = FilingAutopilot(filing: filing, asking: asking)
                autopilot.start()
                self.filingAutopilot = autopilot
            }
            // Once, at the first launch: why Explorer asks for Full Disk Access.
            let shown = await FullDiskAccess.explainIfNeeded(services: services, on: windows.frontController?.window, state: self.fullDiskAccess)
            // At every other launch the answer goes to the log only.
            if !shown { LaunchFacts.recordAccess(await self.fullDiskAccess()) }
            // Once: whether Explorer should be the Mac's file viewer.
            await FileViewerQuestion.askIfNeeded(services: services, on: windows.frontController?.window)
        }
    }

    /// A folder opens in a window (or a tab); a file opens its folder with the file selected.
    func application(_ application: NSApplication, open urls: [URL]) {
        let shows = Self.asksToShow(NSAppleEventManager.shared().currentAppleEvent)
        Log.app.info("handed \(urls.count, privacy: .public) items to \(shows ? "show" : "open", privacy: .public); \(Self.eventInHand(), privacy: .public)")
        let files = urls.filter(\.isFileURL)
        opening.append(shows ? start().reveal(files) : start().open(files))
    }

    /// The parameter that marks a request to show items rather than open them ("aapd").
    ///
    /// With Explorer as the system's file viewer, another app's "Show in Finder" arrives as an ordinary
    /// request to open the items, with this one parameter more on the event (seen on macOS 27.0 with
    /// `open -R`, which arrived as aevt/odoc with [---- aapd]; a plain `open` of the same folder arrived
    /// with [----] alone). What the parameter holds is not looked at.
    nonisolated static let showParameter = AEKeyword(0x6161_7064)

    /// True for a request to open documents that asks for them to be shown where they are.
    nonisolated static func asksToShow(_ event: NSAppleEventDescriptor?) -> Bool {
        guard let event, event.eventClass == AEEventClass(kCoreEventClass), event.eventID == AEEventID(kAEOpenDocuments) else { return false }
        return event.paramDescriptor(forKeyword: showParameter) != nil
    }

    /// Explorer is opened while it is already running. From Spotlight (or any other launch: its icon opened
    /// in a folder, `open -a Explorer`) it opens a new window every time. A click on its Dock icon is
    /// Finder's: a window only when none is open.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        reopen(askedBy: Self.reopenSender(), hasVisibleWindows: flag)
        return true
    }

    /// What a reopen does, for the app that asked (its bundle identifier; nil when it cannot be told).
    func reopen(askedBy asker: String?, hasVisibleWindows: Bool) {
        guard let windows else { return }
        let opens = Self.opensWindowOnReopen(askedBy: asker, hasVisibleWindows: hasVisibleWindows, windowCount: windows.controllers.count)
        Log.app.info("opened again by \(asker ?? "an app that cannot be told", privacy: .public); new window: \(opens, privacy: .public)")
        if opens {
            let made = windows.newWindow()
            // Spotlight's launch brought every window forward; only the new one stays in front.
            if asker != Self.dockIdentifier, let window = made.window { stacking?.putBack(except: window) }
        }
    }

    func applicationDidResignActive(_ notification: Notification) {
        stacking?.appResignedActive()
    }

    func applicationWillBecomeActive(_ notification: Notification) {
        stacking?.appWillBecomeActive()
    }

    /// The Dock asks for a window only when there is none; every other launch opens one.
    nonisolated static func opensWindowOnReopen(askedBy asker: String?, hasVisibleWindows: Bool, windowCount: Int) -> Bool {
        guard asker == dockIdentifier else { return true }
        return !hasVisibleWindows && windowCount == 0
    }

    nonisolated static let dockIdentifier = "com.apple.dock"

    /// The app whose request is being handled now (the sender of the Apple event in hand).
    static func reopenSender() -> String? {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              let pid = event.attributeDescriptor(forKeyword: keySenderPIDAttr)?.int32Value, pid > 0 else { return nil }
        return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    /// Like Finder, the app stays running with no windows open.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// The settings only Finder has a place for (text sizes, folders on top, folders in tabs, the
    /// new-window target, relative dates) are followed: read again each time Explorer becomes the active
    /// app, since that is when a change made in Finder's Settings can first matter here.
    func applicationDidBecomeActive(_ notification: Notification) {
        stacking?.appDidBecomeActive()
        followFinderSettings()
    }

    /// Returns the task so a test can wait for it.
    @discardableResult
    func followFinderSettings() -> Task<Void, Never>? {
        guard let finderSettings, let services else { return nil }
        return Task {
            let finder = await finderSettings()
            services.settings.update { $0.follow(finder) }
            // Where a search that starts in a folder looks is read fresh by each search; nothing to do.
        }
    }

    /// Before Explorer quits, a run of Filing's assistant under way is stopped and kept as far as it was answered
    /// (`FilingQuit`), and what is being done to files is finished and written down (`FileWorkQuit`). Both at
    /// once, each for no longer than its patience; with neither under way nothing is waited for.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let wait = FileWorkQuit.beforeQuitting(asking: services?.filing?.asking, autopilot: filingAutopilot, operations: services?.operations) else {
            return .terminateNow
        }
        Task {
            await wait()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// The windows and tabs as they are now are what comes back at the next launch.
    func applicationWillTerminate(_ notification: Notification) {
        session?.saveNow()
    }

    /// File > New Window.
    @objc func newWindow(_ sender: Any?) {
        start().newWindow()
    }

    /// Explorer > Settings… (Command-comma): the window of Explorer's own settings.
    @objc func showSettings(_ sender: Any?) {
        _ = start()
        guard let services else { return }
        SettingsWindowController.show(services: services)
    }

    /// Explorer > Check for Updates…: looks for a newer Explorer now and says what it found.
    @objc func checkForUpdates(_ sender: Any?) {
        _ = start()
        services?.updates?.checkNow()
    }

    /// Shows Check for Updates… in the app's menu when there is something to look for.
    func showUpdatesItem(in bar: NSMenu?) {
        let item = bar?.items.first?.submenu?.items.first { $0.action == #selector(checkForUpdates(_:)) }
        item?.isHidden = services?.updates == nil
    }

    /// Edit > Show Clipboard / Hide Clipboard: Finder's small window of what is on the clipboard.
    @objc func toggleClipboard(_ sender: Any?) {
        _ = start()
        guard let services else { return }
        ClipboardWindowController.toggle(services: services)
    }

    /// File > Close All (Option-Command-W): every browser window and tab, each asked to close.
    @objc func closeAllWindows(_ sender: Any?) {
        for controller in windows?.controllers ?? [] {
            controller.window?.performClose(sender)
        }
    }

    /// Close All is there only while a window is open; the delegate's other commands always work.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(closeAllWindows(_:)) {
            return !(windows?.controllers.isEmpty ?? true)
        }
        if menuItem.action == #selector(checkForUpdates(_:)) {
            return services?.updates?.canCheck ?? false
        }
        if menuItem.action == #selector(toggleClipboard(_:)) {
            // Finder's titles for the two states.
            menuItem.title = ClipboardWindowController.shared?.isShown == true ? "Hide Clipboard" : "Show Clipboard"
        }
        return true
    }

    /// Command-T with no window open (a window in front handles it itself): a new window.
    @objc func newTab(_ sender: Any?) {
        let windows = start()
        if let front = windows.frontController {
            windows.newTab(in: front)
        } else {
            windows.newWindow()
        }
    }
}
