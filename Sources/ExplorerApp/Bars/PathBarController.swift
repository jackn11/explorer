import AppKit
import ExplorerCore
import UniformTypeIdentifiers

/// Finder's path bar (View > Show Path Bar): the folders that lead to the selected item, or to the folder
/// shown when nothing or more than one item is selected. A click on a folder goes there; a component can
/// be dragged out to other apps.
///
/// The control is Finder's own `NSPathControl`. Its items are filled in by hand instead of handing it a
/// URL, because the control would then read names and icons from disk on the main thread: here the path's
/// own text is shown at once, and the names and icons Finder shows replace it when they have been read
/// off the main thread.
/// The path control, with a menu of its own for a Control-click on a step.
final class PathControl: NSPathControl {
    var contextMenu: ((NSEvent) -> NSMenu?)?
    /// True while a click with Control held is a plain click on a step, not a call for its menu: the
    /// folders are shown for as long as the folders key is held, and that key can be Control
    /// (`BrowserWindowController.isFoldersKey`). A click of the mouse's other button still
    /// brings the menu.
    var controlClickIsAClick = false

    override func menu(for event: NSEvent) -> NSMenu? {
        if controlClickIsAClick, event.type == .leftMouseDown, event.modifierFlags.contains(.control) { return nil }
        return ContextMenus.shown(contextMenu?(event))
    }

    /// What a dragged step may do in other apps, as the control was last told. (The system's control has
    /// no way of asking it.)
    private(set) var allowedOutsideTheApp: NSDragOperation = []

    override func setDraggingSourceOperationMask(_ mask: NSDragOperation, forLocal isLocal: Bool) {
        if !isLocal { allowedOutsideTheApp = mask }
        super.setDraggingSourceOperationMask(mask, forLocal: isLocal)
    }
}

public final class PathBarController: NSSplitViewItemAccessoryViewController, NSPathControlDelegate {
    /// Finder's: its path bar is a strip 28 points tall along the foot of the window, a hairline above it
    /// (read off a picture of a Finder window, 2026-11-27; it was 26 here until then).
    public static let height: CGFloat = 28

    /// One step of the path: what it is called and where it is.
    public nonisolated struct Component: Equatable, Sendable {
        public var title: String
        public var url: URL
    }

    /// A click on a folder of the path.
    public var onChoose: ((URL) -> Void)?
    /// Files were dropped on a folder of the path: where they go and what Finder's rules say happens.
    public var onDrop: (([URL], URL, DropAction) -> Void)?
    /// What a drop would do, with the dragged files' facts read once per drag.
    let drops = FileDrops()
    /// Which step a drag is over. The control's own hit test, unless a test says where the drag is.
    var stepUnderDrag: ((any NSDraggingInfo) -> Int?)?

    /// A Control-click on a step: the menu for that folder, or for the selected file at the path's end
    /// (the URL, and whether it is a folder).
    public var onMenu: ((URL, Bool) -> NSMenu?)?

    let pathControl = PathControl()
    private let places: SystemPlaces
    private let icons: any IconProviding
    public private(set) var components: [Component] = []
    /// What the bar was last asked to show; shown as soon as the bar is no longer hidden.
    private var wanted: (url: URL, lastIsFolder: Bool)?
    /// Whether the last component is a folder that can be gone to (the selected item may be a file).
    private var lastIsFolder = true
    /// Raised on every change, so that names and icons read for an older path are dropped.
    private var generation = 0

    public init(places: SystemPlaces, icons: any IconProviding) {
        self.places = places
        self.icons = icons
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("not used") }

    public override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: Self.height))
        pathControl.pathStyle = .standard
        pathControl.isEditable = false
        pathControl.backgroundColor = .clear
        pathControl.focusRingType = .none
        pathControl.controlSize = .small
        pathControl.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        pathControl.target = self
        pathControl.action = #selector(pathClicked(_:))
        pathControl.delegate = self
        // A folder of the path can be dragged to other apps.
        pathControl.setDraggingSourceOperationMask(FileDrags.allowedOutsideTheAppForThePlaceShown, forLocal: false)
        // Files can be dropped on a folder of the path, as in Finder.
        pathControl.registerForDraggedTypes(FileDrops.draggedTypes)
        pathControl.setAccessibilityLabel("Path")
        pathControl.contextMenu = { [weak self] event in
            guard let self, let index = self.step(at: self.pathControl.convert(event.locationInWindow, from: nil)) else { return nil }
            return self.menu(forStep: index)
        }
        pathControl.translatesAutoresizingMaskIntoConstraints = false
        // A path longer than the bar is cut by the bar (the control folds steps to make room): it never
        // makes the window wider. Left to its own wish for the whole path's width, the control outranked
        // the window's size, and a window on a deep folder came up 150 points wider than it was made (seen
        // in pictures of a window made 1180 points wide, and again when the folders came up in the strip,
        // 2026-11-27).
        pathControl.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        pathControl.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        root.clipsToBounds = true
        root.addSubview(pathControl)
        NSLayoutConstraint.activate([
            root.heightAnchor.constraint(equalToConstant: Self.height),
            pathControl.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            pathControl.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            pathControl.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -8),
        ])
        view = root
    }

    /// Shows the path to `url`; nil (a place that is not a folder, with no single item selected) empties
    /// the bar. `lastIsFolder` says whether the last step can be gone to.
    public func show(_ url: URL?, lastIsFolder: Bool = true) {
        guard let url else {
            wanted = nil
            setComponents([], lastIsFolder: true)
            return
        }
        wanted = (url, lastIsFolder)
        guard !isHidden else { return }
        let steps = Self.steps(to: url)
        guard steps.map(\.url) != components.map(\.url) || lastIsFolder != self.lastIsFolder else { return }
        setComponents(steps, lastIsFolder: lastIsFolder)
        loadNamesAndIcons()
    }

    /// Brings the bar up to date after it was hidden (nothing is read while it is).
    public func refresh() {
        guard let wanted else { return }
        show(wanted.url, lastIsFolder: wanted.lastIsFolder)
    }

    /// The steps from the top of the volume down to `url`, named by the path's own text. A volume other
    /// than the startup disk starts at its own top ("/Volumes/Name"), as in Finder.
    public nonisolated static func steps(to url: URL) -> [Component] {
        let parts = url.standardizedFileURL.pathComponents      // "/", "Users", "name", …
        guard let first = parts.first, first == "/" else { return [] }
        var steps: [Component] = []
        var start = 1
        var current = URL(fileURLWithPath: "/", isDirectory: true)
        if parts.count >= 3, parts[1] == "Volumes" {
            current = URL(fileURLWithPath: "/Volumes/" + parts[2], isDirectory: true)
            steps.append(Component(title: parts[2], url: current))
            start = 3
        } else {
            steps.append(Component(title: "/", url: current))
        }
        for index in start..<parts.count {
            current = current.appendingPathComponent(parts[index], isDirectory: true)
            steps.append(Component(title: parts[index], url: current))
        }
        return steps
    }

    private func setComponents(_ steps: [Component], lastIsFolder: Bool) {
        _ = view
        generation += 1
        components = steps
        self.lastIsFolder = lastIsFolder
        let folderIcon = NSWorkspace.shared.icon(for: .folder)
        pathControl.pathItems = steps.enumerated().map { index, step in
            let item = NSPathControlItem()
            item.title = step.title
            // The type icon until the item's own has been read; a selected file gets its icon then too.
            item.image = index == steps.count - 1 && !lastIsFolder ? nil : folderIcon
            return item
        }
    }

    /// Replaces the path's own text with the names Finder shows, and the plain folder icon with each
    /// folder's own, as they are read.
    private func loadNamesAndIcons() {
        let asked = generation
        let steps = components
        let lastIsFolder = lastIsFolder
        let scale = view.window?.backingScaleFactor ?? 2
        Task { [weak self, places, icons] in
            for (index, step) in steps.enumerated() {
                let isFolder = index < steps.count - 1 || lastIsFolder
                let name = await places.displayName(step.url)
                let item = FileItem(url: step.url, name: step.url.lastPathComponent, displayName: name ?? step.title, isDirectory: isFolder)
                let icon = await icons.icon(for: item, pointSize: 16, scale: scale)
                guard let self, asked == self.generation else { return }
                let shown = self.pathControl.pathItems[index]
                if let name {
                    self.components[index].title = name
                    shown.title = name
                }
                if let icon { shown.image = icon }
            }
        }
    }

    // MARK: Clicks and drags

    @objc private func pathClicked(_ sender: Any?) {
        guard let clicked = pathControl.clickedPathItem,
              let index = pathControl.pathItems.firstIndex(where: { $0 === clicked }) else { return }
        choose(componentAt: index)
    }

    /// What a click on a step does: a folder is gone to; the selected file at the end of the path is
    /// already shown, so nothing happens.
    func choose(componentAt index: Int) {
        guard components.indices.contains(index) else { return }
        if index == components.count - 1 && !lastIsFolder { return }
        onChoose?(components[index].url)
    }

    /// The menu of a Control-click on a step.
    func menu(forStep index: Int) -> NSMenu? {
        guard components.indices.contains(index) else { return nil }
        return onMenu?(components[index].url, index < components.count - 1 || lastIsFolder)
    }

    // MARK: Drops on a step

    /// The step under a point of the control, by the control's own layout of its steps.
    func step(at point: NSPoint) -> Int? {
        guard let cell = pathControl.cell as? NSPathCell,
              let under = cell.pathComponentCell(at: point, withFrame: pathControl.bounds, in: pathControl),
              // (Asked about the empty stretch after the last step, the cell answers with the last step.)
              cell.rect(of: under, withFrame: pathControl.bounds, in: pathControl).contains(point) else { return nil }
        return cell.pathComponentCells.firstIndex { $0 === under }
    }

    /// The folder a drag is over: a step of the path that is a folder (the selected file at the end is not).
    private func folder(under info: any NSDraggingInfo) -> URL? {
        let index = stepUnderDrag.map { $0(info) } ?? step(at: pathControl.convert(info.draggingLocation, from: nil))
        guard let index, components.indices.contains(index) else { return nil }
        if index == components.count - 1 && !lastIsFolder { return nil }
        return components[index].url
    }

    public func pathControl(_ pathControl: NSPathControl, validateDrop info: any NSDraggingInfo) -> NSDragOperation {
        guard let folder = folder(under: info) else { return [] }
        return FileDrops.operation(for: drops.action(for: info, into: folder))
    }

    public func pathControl(_ pathControl: NSPathControl, acceptDrop info: any NSDraggingInfo) -> Bool {
        guard let folder = folder(under: info) else { return false }
        let action = drops.action(for: info, into: folder)
        guard action != .none else { return false }
        if drops.carriesPromises(info) {
            drops.receivePromises(info, into: folder) { _ in }
            return true
        }
        onDrop?(FileDrops.urls(in: info), folder, action)
        return true
    }

    /// A step dragged out of the bar carries its file URL. (The control puts nothing useful on the
    /// pasteboard for items that were filled in by hand.)
    public func pathControl(_ pathControl: NSPathControl, shouldDrag pathItem: NSPathControlItem, with pasteboard: NSPasteboard) -> Bool {
        guard let index = pathControl.pathItems.firstIndex(where: { $0 === pathItem }), components.indices.contains(index) else {
            return false
        }
        pasteboard.clearContents()
        return pasteboard.writeObjects([components[index].url as NSURL])
    }
}
