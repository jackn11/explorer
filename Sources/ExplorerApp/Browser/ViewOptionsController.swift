import AppKit
import ExplorerCore
import UniformTypeIdentifiers

/// View > Show View Options (Command-J): Finder's small window of options for the view the front window
/// shows, with Finder's words (from its `ViewOptionsWindow.nib`): for column view "Text size:", "Show icon
/// preview" and "Show preview column"; for list view "Text size:", "Use relative dates" and "Show icon
/// preview"; for icon view "Icon size:", "Grid spacing:", "Text size:" and "Show icon preview".
///
/// A change applies at once. The options of a list, of icons and of a gallery are the place's own once one
/// is changed there, as Finder keeps them with each folder: other places keep theirs, "Use as Defaults"
/// makes this folder's the ones of every folder without its own, and "Restore to Defaults" gives the
/// place the general ones back. Column view's options, and "Show preview column", are every place's: a
/// change of one applies in every window, and from then on that setting is Explorer's own, Finder's being
/// no longer followed for it (`BrowserSettings.ownSettings`). Finder's settings are never written. The
/// window follows the front browser window and is titled with its place, as Finder's is.
final class ViewOptionsController: NSObject {
    /// The one window of View Options in the app.
    private(set) static var shared: ViewOptionsController?

    private let services: AppServices
    private(set) var panel: ExplorerPanel?
    private(set) weak var window: BrowserWindowController?
    /// The controls shown now, by Finder's caption (for tests).
    private(set) var controls: [String: NSControl] = [:]
    /// The question about the Library folder under way; tests wait for it.
    private(set) var libraryTask: Task<Void, Never>?
    /// The choosing of a background picture under way (for tests).
    private(set) var pictureTask: Task<Void, Never>?

    init(services: AppServices) {
        self.services = services
        super.init()
    }

    /// Shows the window for `window`, or hides it when it is up.
    static func toggle(for window: BrowserWindowController, services: AppServices) {
        // (One per set of settings: the app has one; each test has its own.)
        if let current = shared, current.services.settings !== services.settings {
            current.panel?.close()
            shared = nil
        }
        let controller = shared ?? ViewOptionsController(services: services)
        shared = controller
        if controller.isShown {
            controller.hide()
        } else {
            controller.show(for: window)
        }
    }

    /// True while the window is up.
    var isShown: Bool { panel != nil && !isHidden }
    private var isHidden = true

    func show(for window: BrowserWindowController) {
        self.window = window
        let panel = self.panel ?? makePanel()
        self.panel = panel
        fill(for: window)
        isHidden = false
        services.windows.show(panel)
    }

    func hide() {
        isHidden = true
        panel?.orderOut(nil)
    }

    /// The front window changed: the window shows its options.
    func follow(_ window: BrowserWindowController) {
        guard !isHidden, window !== self.window else { return }
        self.window = window
        fill(for: window)
    }

    /// Something of `window` changed that the options show (its place, its view, its grouping or order):
    /// when it is the window whose options are up, they are shown anew.
    func refresh(for window: BrowserWindowController) {
        guard !isHidden, window === self.window else { return }
        fill(for: window)
    }

    private func makePanel() -> ExplorerPanel {
        let panel = ExplorerPanel(contentRect: NSRect(x: 0, y: 0, width: 270, height: 200), styleMask: [.titled, .closable, .utilityWindow],
                                  backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = true
        panel.becomesKeyOnlyIfNeeded = true
        NotificationCenter.default.addObserver(self, selector: #selector(panelClosed(_:)), name: NSWindow.willCloseNotification, object: panel)
        return panel
    }

    @objc private func panelClosed(_ notification: Notification) {
        isHidden = true
    }

    // MARK: The controls

    /// Finder's text sizes, and the one in use when it is not among them.
    static func textSizes(including current: CGFloat) -> [CGFloat] {
        var sizes: [CGFloat] = [10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20]
        if !sizes.contains(current) { sizes.append(current) }
        return sizes.sorted()
    }

    private func fill(for window: BrowserWindowController) {
        guard let panel else { return }
        panel.title = PlaceTitle.name(of: window.location)
        controls = [:]
        // (What the controls of the last filling did goes with them: they are gone.)
        actions = [:]
        // What is in force for the place and the view shown: the place's own options over the general ones.
        let settings = window.settingsInForce
        var rows: [NSView] = []
        // Finder's top of the window: the folder's own view, then what the items are grouped and sorted by.
        if window.showsFiles {
            rows += folderViewRows(for: window)
            let groupKeys = window.groupKeys
            rows.append(choiceRow("Group By:", groupKeys.map(\.title), groupKeys.firstIndex(of: window.state.group) ?? 0) { [weak window] index in
                window?.state.setGroup(groupKeys[index])
            })
            let sortKeys = window.sortKeysOffered
            // Icon view has Finder's None and Snap to Grid before the keys (icons put by hand).
            let placement = window.content.iconPlacement
            let byHand: [(title: String, mode: IconPlacementMode)] = placement == nil ? [] : [("None", .free), ("Snap to Grid", .grid)]
            var chosen = byHand.count + (sortKeys.firstIndex(of: window.state.sort.key) ?? 0)
            if let placement, let index = byHand.firstIndex(where: { $0.mode == placement }) { chosen = index }
            rows.append(choiceRow("Sort By:", byHand.map(\.title) + sortKeys.map(BrowserToolbarController.title(of:)), chosen) { [weak self, weak window] index in
                guard let self, let window else { return }
                if index < byHand.count {
                    window.content.setIconPlacement(byHand[index].mode)
                } else {
                    let key = sortKeys[index - byHand.count]
                    if window.content.iconPlacement?.isByHand == true { window.content.setIconPlacement(.sorted) }
                    if window.state.sort.key != key { window.state.chooseSort(by: key) }
                }
                self.fill(for: window)
            })
        }
        switch window.viewStyle {
        case .column:
            rows.append(textSizeRow(settings.columnTextSize, key: "columnTextSize", \.columnTextSize))
            rows.append(checkbox("Show icon preview", settings.columnShowsThumbnails, key: "columnShowsThumbnails", \.columnShowsThumbnails))
            rows.append(checkbox("Show preview column", settings.columnShowsPreview, key: "columnShowsPreview", \.columnShowsPreview))
            rows.append(checkbox("Resize columns to fit filenames", settings.columnResizesToFitNames, key: "columnResizesToFitNames",
                                 \.columnResizesToFitNames))
        case .list:
            rows.append(textSizeRow(settings.listTextSize, key: "listTextSize", \.listTextSize))
            rows.append(checkbox("Use relative dates", settings.usesRelativeDates, key: "usesRelativeDates", \.usesRelativeDates))
            rows.append(checkbox("Calculate all sizes", settings.listCalculatesAllSizes, key: "listCalculatesAllSizes", \.listCalculatesAllSizes))
            rows.append(checkbox("Show icon preview", settings.listShowsThumbnails, key: "listShowsThumbnails", \.listShowsThumbnails))
            // Finder's "Show Columns:": a box for every column but Name (the header's own menu does the same).
            let columns = window.content.listColumnChoices
            if !columns.isEmpty {
                let heading = NSTextField(labelWithString: "Show Columns:")
                rows.append(heading)
                for column in columns {
                    let box = NSButton(checkboxWithTitle: column.title, target: nil, action: nil)
                    box.state = column.isShown ? .on : .off
                    wire(box, caption: "Column: " + column.title) { [weak self, weak window, weak box] in
                        guard let window, let box else { return }
                        window.content.setListColumn(column.id, shown: box.state == .on)
                        self?.showWhetherThereIsSomethingToRestore()
                    }
                    rows.append(box)
                }
            }
        case .icon:
            rows.append(slider("Icon size:", settings.iconViewIconSize, range: 16...512, key: "iconViewIconSize", \.iconViewIconSize))
            rows.append(slider("Grid spacing:", settings.iconGridSpacing, range: 1...100, key: "iconGridSpacing", \.iconGridSpacing))
            rows.append(textSizeRow(settings.iconTextSize, key: "iconTextSize", \.iconTextSize))
            rows.append(choiceRow("Label position:", ["Bottom", "Right"], settings.iconLabelOnBottom ? 0 : 1) { [weak self] index in
                self?.set(\.iconLabelOnBottom, to: index == 0, key: "iconLabelOnBottom")
            })
            rows.append(checkbox("Show item info", settings.iconShowsItemInfo, key: "iconShowsItemInfo", \.iconShowsItemInfo))
            rows.append(checkbox("Show icon preview", settings.iconShowsThumbnails, key: "iconShowsThumbnails", \.iconShowsThumbnails))
            rows.append(backgroundRow(settings.iconBackground, for: window))
        case .gallery:
            rows.append(slider("Thumbnail size:", settings.galleryThumbnailSize, range: 24...128, key: "galleryThumbnailSize", \.galleryThumbnailSize))
            rows.append(checkbox("Show preview column", settings.galleryShowsPreview, key: "galleryShowsPreview", \.galleryShowsPreview))
            rows.append(checkbox("Show icon preview", settings.galleryShowsThumbnails, key: "galleryShowsThumbnails", \.galleryShowsThumbnails))
        }
        // Finder's button at the foot: folders without an order, a grouping, options and columns of their
        // own are shown like this one from now on. (Not in column view, whose order and options are every
        // folder's already, as Finder's has no such button there.)
        if window.showsFiles, window.canUseViewAsDefaults {
            let defaults = NSButton(title: "Use as Defaults", target: nil, action: nil)
            defaults.controlSize = .small
            defaults.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            wire(defaults, caption: "Use as Defaults") { [weak self, weak window] in
                window?.useViewAsDefaults()
                if let self, let window { self.fill(for: window) }
            }
            rows.append(defaults)
        }
        // Finder's other button at the foot (its Option form): the place is shown in the default order,
        // grouping, options and columns again. Where the place has nothing of its own, the general options
        // changed in Explorer are Finder's again.
        let restore = NSButton(title: "Restore to Defaults", target: nil, action: nil)
        restore.controlSize = .small
        restore.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        restore.isEnabled = Self.hasSomethingToRestore(window, services: services)
        wire(restore, caption: "Restore to Defaults") { [weak self, weak window] in
            guard let self else { return }
            if let window, window.showsFiles, window.hasViewOfItsOwn {
                window.forgetViewOfItsOwn()
            } else {
                let finder = self.services.finderPreferences()
                self.services.settings.update { settings in
                    settings.ownSettings = []
                    if let finder { settings.follow(finder) }
                }
            }
            if let window { self.fill(for: window) }
        }
        rows.append(restore)
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 18, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 270),
        ])
        panel.contentView = content
        panel.setContentSize(content.fittingSize)
    }

    /// Changes one setting: the place's own where the place keeps the option for itself, else every
    /// place's and Explorer's own.
    private func set<Value>(_ path: WritableKeyPath<BrowserSettings, Value>, to value: Value, key: String) {
        if let window {
            window.changeViewOption(key) { $0[keyPath: path] = value }
        } else {
            services.settings.update { settings in
                settings[keyPath: path] = value
                settings.ownSettings.insert(key)
            }
        }
        showWhetherThereIsSomethingToRestore()
    }

    /// True when "Restore to Defaults" would change something: the place has an order, a grouping, options
    /// or columns of its own, or general options were changed in Explorer.
    private static func hasSomethingToRestore(_ window: BrowserWindowController, services: AppServices) -> Bool {
        !services.settings.current.ownSettings.isEmpty || (window.showsFiles && window.hasViewOfItsOwn)
    }

    /// There may be something to restore now (the button was made before the change).
    private func showWhetherThereIsSomethingToRestore() {
        guard let window else { return }
        (controls["Restore to Defaults"] as? NSButton)?.isEnabled = Self.hasSomethingToRestore(window, services: services)
    }

    private var actions: [ObjectIdentifier: () -> Void] = [:]

    @objc private func controlChanged(_ sender: NSControl) {
        actions[ObjectIdentifier(sender)]?()
    }

    private func wire(_ control: NSControl, caption: String, _ action: @escaping () -> Void) {
        control.target = self
        control.action = #selector(controlChanged(_:))
        actions[ObjectIdentifier(control)] = action
        controls[caption] = control
    }

    /// Finder's words for the two boxes about a folder's own view (VO14 to VO21).
    static func viewName(_ style: ViewStyle) -> String {
        switch style {
        case .icon: return "icon view"
        case .list: return "list view"
        case .column: return "column view"
        case .gallery: return "gallery view"
        }
    }

    /// "Always open in … view" and, under it, "Browse in … view": for a folder only. The first makes the
    /// folder open in the view shown now, always; the second says whether folders opened from it keep it.
    private func folderViewRows(for window: BrowserWindowController) -> [NSView] {
        guard let folder = window.location.folderURL else { return [] }
        let rule = window.folderViewRules.rule(for: folder)
        let view = Self.viewName(window.viewStyle)
        let always = NSButton(checkboxWithTitle: "Always open in \(view)", target: nil, action: nil)
        always.state = rule == nil ? .off : .on
        let browse = NSButton(checkboxWithTitle: "Browse in \(view)", target: nil, action: nil)
        browse.state = rule?.browses == true ? .on : .off
        browse.isEnabled = rule != nil
        // In the home folder: Finder's "Show Library Folder".
        var library: [NSView] = []
        if Location.folder(folder) == .folder(window.places.home) {
            let box = NSButton(checkboxWithTitle: "Show Library Folder", target: nil, action: nil)
            box.state = window.showsLibraryFolder ? .on : .off
            wire(box, caption: "Show Library Folder") { [weak self, weak window, weak box] in
                guard let self, let window, let box else { return }
                let wanted = box.state == .on
                self.libraryTask = Task { [weak self, weak window] in
                    guard let window else { return }
                    await window.setShowsLibraryFolder(wanted)
                    self?.fill(for: window)
                }
            }
            library = [box]
        }
        wire(always, caption: "Always open in") { [weak self, weak window, weak always] in
            guard let self, let window, let always else { return }
            window.setAlwaysOpensInThisView(always.state == .on)
            self.fill(for: window)
        }
        wire(browse, caption: "Browse in") { [weak window, weak browse] in
            guard let window, let browse else { return }
            window.setBrowsesInThisView(browse.state == .on)
        }
        let indented = NSStackView(views: [browse])
        indented.edgeInsets = NSEdgeInsets(top: 0, left: 18, bottom: 0, right: 0)
        return [always, indented] + library
    }

    /// Finder's "Background:" for icon view: Default (the window's own), a colour chosen in the well beside
    /// it, or a picture chosen in an Open panel (Finder's VO4 over it), which stands behind the icons.
    private func backgroundRow(_ value: String?, for window: BrowserWindowController) -> NSView {
        let popup = NSPopUpButton()
        popup.addItems(withTitles: ["Default", "Color", "Picture"])
        let isPicture = IconViewController.picturePath(from: value) != nil
        popup.selectItem(at: value == nil ? 0 : (isPicture ? 2 : 1))
        let well = NSColorWell(style: .minimal)
        well.color = IconViewController.colour(fromHex: value) ?? .white
        well.isHidden = value == nil || isPicture
        well.widthAnchor.constraint(equalToConstant: 38).isActive = true
        wire(popup, caption: "Background:") { [weak self, weak popup, weak well, weak window] in
            guard let self, let popup, let well else { return }
            guard popup.indexOfSelectedItem == 2 else {
                let chosen: String? = popup.indexOfSelectedItem == 0 ? nil : IconViewController.hex(of: well.color)
                self.set(\.iconBackground, to: chosen, key: "iconBackground")
                if let window { self.fill(for: window) }
                return
            }
            // Picture: asked for in an Open panel on the window; anything that is not a picture is refused.
            let place = window.map { PlaceTitle.name(of: $0.location) } ?? ""
            self.pictureTask = Task { [weak self, weak window] in
                guard let self else { return }
                let chosen = await self.services.windows.chooseItem(
                    message: "Select the picture that will appear in the background of “\(place)”.", in: window?.window)
                if let chosen {
                    if UTType(filenameExtension: chosen.pathExtension)?.conforms(to: .image) == true {
                        self.set(\.iconBackground, to: chosen.path, key: "iconBackground")
                    } else {
                        self.services.feedback.errorSound()
                    }
                }
                // (Cancelled, or refused: the pop-up says again what the background is.)
                if let window { self.fill(for: window) }
            }
        }
        wire(well, caption: "Background color") { [weak self, weak well] in
            guard let self, let well else { return }
            self.set(\.iconBackground, to: IconViewController.hex(of: well.color), key: "iconBackground")
        }
        let row = NSStackView(views: [NSTextField(labelWithString: "Background:"), popup, well])
        row.spacing = 8
        return row
    }

    /// A caption with a pop-up of choices.
    private func choiceRow(_ caption: String, _ titles: [String], _ selected: Int, _ chosen: @escaping (Int) -> Void) -> NSView {
        let popup = NSPopUpButton()
        popup.addItems(withTitles: titles)
        popup.selectItem(at: selected)
        wire(popup, caption: caption) { [weak popup] in
            guard let popup, titles.indices.contains(popup.indexOfSelectedItem) else { return }
            chosen(popup.indexOfSelectedItem)
        }
        let row = NSStackView(views: [NSTextField(labelWithString: caption), popup])
        row.spacing = 8
        return row
    }

    private func textSizeRow(_ current: CGFloat, key: String, _ path: WritableKeyPath<BrowserSettings, CGFloat>) -> NSView {
        let popup = NSPopUpButton()
        let sizes = Self.textSizes(including: current)
        popup.addItems(withTitles: sizes.map { String(format: "%g", $0) })
        popup.selectItem(at: sizes.firstIndex(of: current) ?? 0)
        wire(popup, caption: "Text size:") { [weak self, weak popup] in
            guard let self, let popup, sizes.indices.contains(popup.indexOfSelectedItem) else { return }
            self.set(path, to: sizes[popup.indexOfSelectedItem], key: key)
        }
        let row = NSStackView(views: [NSTextField(labelWithString: "Text size:"), popup])
        row.spacing = 8
        return row
    }

    private func checkbox(_ title: String, _ on: Bool, key: String, _ path: WritableKeyPath<BrowserSettings, Bool>) -> NSView {
        let box = NSButton(checkboxWithTitle: title, target: nil, action: nil)
        box.state = on ? .on : .off
        wire(box, caption: title) { [weak self, weak box] in
            guard let self, let box else { return }
            self.set(path, to: box.state == .on, key: key)
        }
        return box
    }

    private func slider(_ title: String, _ value: CGFloat, range: ClosedRange<Double>, key: String,
                        _ path: WritableKeyPath<BrowserSettings, CGFloat>) -> NSView {
        let slider = NSSlider(value: Double(value), minValue: range.lowerBound, maxValue: range.upperBound, target: nil, action: nil)
        slider.isContinuous = true
        slider.widthAnchor.constraint(equalToConstant: 140).isActive = true
        let shown = NSTextField(labelWithString: "\(Int(value)) × \(Int(value))")
        shown.textColor = .secondaryLabelColor
        if title != "Icon size:" { shown.stringValue = "\(Int(value))" }
        wire(slider, caption: title) { [weak self, weak slider, weak shown] in
            guard let self, let slider else { return }
            let chosen = CGFloat(slider.doubleValue.rounded())
            shown?.stringValue = title == "Icon size:" ? "\(Int(chosen)) × \(Int(chosen))" : "\(Int(chosen))"
            self.set(path, to: chosen, key: key)
        }
        let label = NSTextField(labelWithString: title)
        let row = NSStackView(views: [label, slider, shown])
        row.spacing = 8
        return row
    }
}
