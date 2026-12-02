import AppKit
import ExplorerCore

/// Explorer > Settings… (Command-comma): the few settings that are Explorer's own, and nothing else.
///
/// Everything Finder has a setting for (what new windows show, folders in tabs, folders on top, the
/// warnings, extensions, the favourite tags, what the sidebar lists) is followed from Finder and changed
/// in Finder's settings: Explorer never writes those. This window holds the rest, as boxes to tick, with no
/// words about it. The folders Semantic Search reads are not here: they have a window of their own, behind
/// that page's "Folders…" button (`SemanticFoldersWindowController`); whether it reads pictures by what
/// they show is.
final class SettingsWindowController: NSObject {
    /// The one Settings window of the app.
    private(set) static var shared: SettingsWindowController?

    private let services: AppServices
    private(set) var window: ExplorerWindow?
    let reopensWindowsBox = NSButton(checkboxWithTitle: "Reopen windows from last time", target: nil, action: nil)
    let hiddenFilesBox = NSButton(checkboxWithTitle: "Show hidden files", target: nil, action: nil)
    let returnOpensBox = NSButton(checkboxWithTitle: "Return opens the selected item (F2 renames), as in Windows", target: nil, action: nil)
    let sidebarBox = NSButton(checkboxWithTitle: "Let Explorer change Finder’s sidebar favourites", target: nil, action: nil)
    /// Explorer or Finder as the Mac's file viewer (asked once at the first launch, `FileViewerQuestion`).
    let fileViewerBox = NSButton(checkboxWithTitle: "Use Explorer as the default file viewer", target: nil, action: nil)
    let updatesBox = NSButton(checkboxWithTitle: "Check for updates automatically", target: nil, action: nil)
    /// Semantic Search reads pictures and videos by what they show (`SemanticSearchPictures`).
    let picturesBox = NSButton(checkboxWithTitle: "Semantic Search finds pictures and videos by what they show", target: nil, action: nil)

    init(services: AppServices) {
        self.services = services
        super.init()
        fileViewerBox.toolTip = "Folders you open, and “Show in Finder” in other apps, go to Explorer. Folders follow from the next login."
        picturesBox.toolTip = "Uses a second model, downloaded once (about 870 MB on the disk). On by itself when the disk has more than 10 GB free."
        for box in [reopensWindowsBox, hiddenFilesBox, returnOpensBox, sidebarBox, fileViewerBox, updatesBox, picturesBox] {
            box.target = self
            box.action = #selector(boxChanged(_:))
        }
        services.settings.observe(self) { [weak self] _ in self?.refresh() }
    }

    /// Shows the app's Settings window, making it the first time.
    static func show(services: AppServices) {
        // (One per set of settings: the app has one; each test has its own.)
        if let current = shared, current.services.settings !== services.settings {
            current.window?.close()
            shared = nil
        }
        let controller = shared ?? SettingsWindowController(services: services)
        shared = controller
        controller.show()
    }

    func show() {
        let made = window == nil
        let window = self.window ?? makeWindow()
        self.window = window
        refresh()
        if made, let content = window.contentView {
            // Sized once the boxes that do not apply here are hidden (`refresh`): the window is as tall as
            // the boxes it shows, with the same margin under the last as over the first.
            window.setContentSize(content.fittingSize)
            window.center()
        }
        services.windows.show(window)
    }

    /// The boxes say what the settings are now.
    func refresh() {
        let settings = services.settings.current
        reopensWindowsBox.state = settings.reopensWindows ? .on : .off
        hiddenFilesBox.state = settings.showsHiddenFiles ? .on : .off
        returnOpensBox.state = settings.returnOpens ? .on : .off
        // The yes given once to changing Finder's Favorites list; taking the tick away makes Explorer ask
        // again before the next change. Off where the list cannot be changed at all.
        sidebarBox.state = services.store.object(forKey: SidebarFavorites.consentKey) as? Bool == true ? .on : .off
        sidebarBox.isEnabled = services.sidebarFavorites != nil
        // Hidden where the setting can be neither told nor changed.
        let isExplorer = services.fileViewer.isExplorer
        fileViewerBox.isHidden = isExplorer == nil
        fileViewerBox.state = isExplorer == true ? .on : .off
        // Hidden where there is nothing to look for.
        updatesBox.isHidden = services.updates == nil
        updatesBox.state = services.updates?.checksAutomatically == true ? .on : .off
        // Hidden where there is no search by meaning.
        picturesBox.isHidden = services.semanticSearch == nil
        picturesBox.state = services.semanticSearch?.readsPictures == true ? .on : .off
    }

    @objc func boxChanged(_ sender: NSButton) {
        let on = sender.state == .on
        if sender === reopensWindowsBox {
            services.settings.update { $0.reopensWindows = on }
        } else if sender === hiddenFilesBox {
            services.settings.update { $0.showsHiddenFiles = on }
        } else if sender === returnOpensBox {
            services.settings.update { $0.returnOpens = on }
        } else if sender === fileViewerBox {
            if on { services.fileViewer.makeExplorer() } else { services.fileViewer.restoreFinder() }
            refresh()
        } else if sender === picturesBox {
            SemanticSearchPictures.choose(on, services: services)
        } else if sender === updatesBox {
            services.updates?.checksAutomatically = on
        } else if sender === sidebarBox {
            if on {
                services.store.set(true, forKey: SidebarFavorites.consentKey)
            } else {
                services.store.removeObject(forKey: SidebarFavorites.consentKey)
            }
        }
    }

    private func makeWindow() -> ExplorerWindow {
        let window = ExplorerWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 220), styleMask: [.titled, .closable],
                                    backing: .buffered, defer: true)
        window.title = "Explorer Settings"
        window.isReleasedWhenClosed = false
        let stack = NSStackView(views: [reopensWindowsBox, hiddenFilesBox, returnOpensBox, sidebarBox, picturesBox, updatesBox, fileViewerBox])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 460),
        ])
        window.contentView = content
        return window
    }
}
