import AppKit
import ExplorerCore
import UniformTypeIdentifiers

/// Get Info (Command-I): a small window of the item's own, set out as Finder's is: the item's picture, name,
/// size and date at the top, its tags, then "General", "More Info", "Name & Extension", "Comments", "Open
/// with", "Preview" and "Sharing & Permissions", each of which folds away.
///
/// Everything in it is read and changed by Explorer itself (`InfoReader`, the app's file operations). It used
/// to be Finder's own window, opened through a service, which brought Finder forward.
///
/// The measures are Finder's (`Metrics`): every part stands where Finder 27.0 puts it.
final class InfoWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    /// Finder's measures: its Info window on macOS 27.0, each part's frame read through Accessibility and
    /// its picture measured (2026-11-26, for a font, a folder, an application, a picture, a document and
    /// the startup disk). In points from the top left of the window's content; "a frame of Finder's" is
    /// the frame Accessibility gives for the part.
    enum Metrics {
        static let width: CGFloat = 265
        static let icon = NSRect(x: 11, y: 11, width: 32, height: 32)
        /// The name: a 13-point line from here to four points before the size.
        static let name = NSPoint(x: 48, y: 8)
        static let headerLine: CGFloat = 18
        /// The size ends here: its frame starts at the nearest whole point that leaves its words and a
        /// point at each side before this (which is why Finder's ends at 258 for one size and 259 for another).
        static let sizeRight: CGFloat = 258
        static let nameToSize: CGFloat = 4
        /// Where the name ends when there is no size (a disk).
        static let nameRightAlone: CGFloat = 240
        static let modified = NSPoint(x: 48, y: 27)
        static let modifiedGap: CGFloat = 2
        static let tags = NSRect(x: 4, y: 51, width: 257, height: 33)
        /// The first section's heading; a line is drawn 3.5 points above every heading.
        static let firstHeading: CGFloat = 91
        static let lineAboveHeading: CGFloat = 3.5
        static let disclosure = NSRect(x: 6, y: 0, width: 15, height: 15)
        static let titleX: CGFloat = 21
        /// From a folded section's heading to the next.
        static let foldedPitch: CGFloat = 20
        /// From a heading to the first thing under it.
        static let bodyTop: CGFloat = 21
        static let captionX: CGFloat = 13
        /// A caption's column is this much wider than its widest caption.
        static let captionSpare: CGFloat = 4
        static let captionToValue: CGFloat = 2
        static let valueRight: CGFloat = 252
        /// One line of 11-point words.
        static let line: CGFloat = 14
        /// The checkboxes' squares stand this far left of the values' frames (Finder's frame for a checkbox
        /// starts a point before its square; a checkbox's own frame starts at the square).
        static let checkboxBeforeValue: CGFloat = 16
        static let checkboxPitch: CGFloat = 20
        static let checkboxHeight: CGFloat = 16
        /// From the last checkbox to the next heading.
        static let afterCheckbox: CGFloat = 26
        /// From where a further line would start to the next heading, when no checkbox follows the lines.
        static let afterLines: CGFloat = 12
        static let previewTop: CGFloat = 22
        static let previewX: CGFloat = 16
        static let previewWidth: CGFloat = 233
        /// The icon shown for what has no picture of its contents (a folder, an application, a disk).
        static let previewIcon: CGFloat = 128
        static let afterPreview: CGFloat = 11
        static let fieldX: CGFloat = 11
        static let fieldWidth: CGFloat = 243
        /// From the bottom of a field or a button to the next heading.
        static let afterField: CGFloat = 10
        /// The page ends this far above where a further heading would stand.
        static let pageEnd: CGFloat = 2
        /// Where the window stands on the screen: Finder's first Info window is 10 points from the left
        /// edge and 10 under the menu bar.
        static let screenMargin: CGFloat = 10
    }

    /// The sections, in Finder's order, by their headings.
    enum Section: String, CaseIterable {
        case general = "General:"
        case more = "More Info:"
        case name = "Name & Extension:"
        case comments = "Comments:"
        case opensWith = "Open with:"
        case preview = "Preview:"
        case sharing = "Sharing & Permissions:"
    }

    /// Where the open sections are remembered, for every Info window. Unset: General and Preview, as in a
    /// Finder that was never told otherwise.
    static let openSectionsKey = "InfoOpenSections"
    static let openAtFirst: Set<Section> = [.general, .preview]

    /// The item the window is about. It changes when the item is renamed here.
    private(set) var url: URL
    private let services: AppServices
    private(set) var details = InfoDetails()
    private var item: FileItem?
    /// Called when the window has closed.
    var onClose: ((InfoWindowController) -> Void)?
    /// True once the item has been read and shown.
    private(set) var isLoaded = false

    let page = InfoPageView()
    let iconView = DisplayImageView()
    let nameLabel = NSTextField(labelWithString: "")
    let sizeLabel = NSTextField(labelWithString: "")
    let modifiedCaption = NSTextField(labelWithString: "Modified:")
    let modifiedLabel = NSTextField(labelWithString: "")
    let tagsView = PreviewTagsView()
    let generalRows = InfoRowsView()
    let stationeryBox = InfoWindowController.checkbox("Stationery pad")
    let lockedBox = InfoWindowController.checkbox("Locked")
    let moreRows = InfoRowsView()
    let nameField = NSTextField(string: "")
    let hideExtensionBox = InfoWindowController.checkbox("Hide extension")
    let commentField = NSTextField(wrappingLabelWithString: "")
    let appsButton = NSPopUpButton(frame: .zero, pullsDown: false)
    let changeAllLabel = NSTextField(wrappingLabelWithString: "Use this application to open all documents like this one.")
    let changeAllButton = NSButton(title: "Change All…", target: nil, action: nil)
    let previewView = InfoPreviewView()
    let accessLabel = NSTextField(labelWithString: "")
    let partiesView = InfoPartiesView()
    private(set) var headings: [Section: InfoHeading] = [:]
    private(set) var openSections: Set<Section>
    private let scrollView = NSScrollView()
    private var reading: Task<Void, Never>?
    private var measuring: Task<Void, Never>?
    private var generation = 0
    /// Where the item is found again after something else renamed or moved it.
    private var bookmark: Data?
    /// How long adding up the folder took the last time. A folder that takes long is not added up again
    /// each time the window comes forward.
    private var measureTook: TimeInterval = 0
    static let quickMeasure: TimeInterval = 2
    /// The height of everything the page holds.
    private(set) var pageHeight: CGFloat = 0

    private static let longDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .long
        formatter.timeStyle = .short
        return formatter
    }()

    private static let shortDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    init(url: URL, services: AppServices) {
        self.url = url
        self.services = services
        if let kept = services.store.object(forKey: Self.openSectionsKey) as? [String] {
            openSections = Set(kept.compactMap(Section.init(rawValue:)))
        } else {
            openSections = Self.openAtFirst
        }
        let window = ExplorerWindow(contentRect: NSRect(x: 0, y: 0, width: Metrics.width, height: 420),
                                    styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.delegate = self
        build()
        window.title = FileNames.shown(url.lastPathComponent) + " Info"
        window.representedURL = url
        layOut()
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private static func checkbox(_ title: String) -> NSButton {
        let box = NSButton(checkboxWithTitle: title, target: nil, action: nil)
        box.controlSize = .small
        box.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        box.sizeToFit()
        return box
    }

    // MARK: Building

    private func build() {
        guard let window else { return }
        iconView.imageScaling = .scaleProportionallyUpOrDown
        nameLabel.font = .boldSystemFont(ofSize: 13)
        nameLabel.textColor = .textColor
        nameLabel.lineBreakMode = .byTruncatingMiddle
        sizeLabel.font = .systemFont(ofSize: 13)
        sizeLabel.textColor = .textColor
        sizeLabel.alignment = .right
        for label in [modifiedCaption, modifiedLabel] {
            label.font = InfoText.font
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
        }
        // (Finder's "Modified:" ends at its frame's right edge, as the captions under "General" do: its
        // letters begin half a point further right than a label that starts at the left edge puts them.)
        modifiedCaption.alignment = .right
        // The tags: Finder's field stands in a thin frame on the window's own ground, its "Add Tags…" in
        // 12-point words of the second label colour.
        tagsView.drawsGround = false
        tagsView.placeholder.font = .systemFont(ofSize: 12)
        tagsView.placeholder.textColor = .secondaryLabelColor
        tagsView.placeholderOrigin = NSPoint(x: -2, y: 0)
        tagsView.onChange = { [weak self] names in self?.tagsEdited(names) }

        stationeryBox.target = self
        stationeryBox.action = #selector(stationeryChanged(_:))
        lockedBox.target = self
        lockedBox.action = #selector(lockedChanged(_:))
        hideExtensionBox.target = self
        hideExtensionBox.action = #selector(hideExtensionChanged(_:))

        nameField.font = InfoText.font
        nameField.controlSize = .small
        nameField.delegate = self
        nameField.lineBreakMode = .byTruncatingMiddle
        nameField.setAccessibilityLabel("Name & Extension")

        commentField.isEditable = true
        commentField.isSelectable = true
        commentField.isBezeled = true
        commentField.drawsBackground = true
        commentField.font = InfoText.font
        commentField.delegate = self
        commentField.setAccessibilityLabel("Comments")

        appsButton.font = InfoText.font
        appsButton.controlSize = .small
        appsButton.target = self
        appsButton.action = #selector(appChosen(_:))
        appsButton.setAccessibilityLabel("Open with")
        changeAllLabel.font = InfoText.font
        changeAllLabel.textColor = .textColor
        changeAllButton.controlSize = .small
        changeAllButton.font = InfoText.font
        changeAllButton.bezelStyle = .rounded
        changeAllButton.target = self
        changeAllButton.action = #selector(changeAll(_:))
        changeAllButton.sizeToFit()

        accessLabel.font = InfoText.font
        accessLabel.textColor = .textColor
        partiesView.onChange = { [weak self] party, access in self?.accessChanged(party: party, to: access) }

        for view in [iconView, nameLabel, sizeLabel, modifiedCaption, modifiedLabel, tagsView, generalRows, stationeryBox, lockedBox,
                     moreRows, nameField, hideExtensionBox, commentField, appsButton, changeAllLabel, changeAllButton, previewView,
                     accessLabel, partiesView] as [NSView] {
            page.addSubview(view)
        }
        for section in Section.allCases {
            let heading = InfoHeading(title: section.rawValue)
            heading.onToggle = { [weak self] in self?.toggle(section) }
            heading.add(to: page)
            headings[section] = heading
        }

        scrollView.documentView = page
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.verticalScrollElasticity = .none
        scrollView.frame = NSRect(x: 0, y: 0, width: Metrics.width, height: 420)
        scrollView.autoresizingMask = [.width, .height]
        let root = NSView(frame: scrollView.frame)
        root.addSubview(scrollView)
        window.contentView = root
    }

    // MARK: Reading

    /// Reads the item afresh and shows what it is now. An item that something else renamed or moved is
    /// found again where it is (the window follows it, as Finder's does).
    func refresh() {
        generation += 1
        let asked = generation
        let url = self.url
        let bookmark = self.bookmark
        reading?.cancel()
        reading = Task { [weak self] in
            let read = await BackgroundWork.run { () -> (URL, InfoDetails, FileItem?, Data?) in
                var place = url
                if !FileChanges.exists(place), let bookmark {
                    var stale = false
                    if let now = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &stale),
                       FileChanges.exists(now) {
                        place = now
                    }
                }
                let mark = (try? place.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)) ?? bookmark
                return (place, InfoReader.read(place), try? FileItemReader.read(place), mark)
            }
            guard let self, asked == self.generation else { return }
            self.url = read.0
            self.bookmark = read.3
            // A folder's sizes, once added up, stay shown while it is read again.
            var fresh = read.1
            let known = self.details.itemCount != nil && self.details.name == fresh.name
            if fresh.isDirectory, !fresh.isVolume, known {
                fresh.size = self.details.size
                fresh.sizeOnDisk = self.details.sizeOnDisk
                fresh.itemCount = self.details.itemCount
            }
            self.details = fresh
            self.item = read.2
            self.isLoaded = true
            self.show()
            self.loadPictures()
            if fresh.isDirectory, !fresh.isVolume, !known || self.measureTook < Self.quickMeasure { self.measure() }
        }
    }

    /// A folder's files added up, after everything else is shown; stopped when the window closes.
    private func measure() {
        let asked = generation
        let url = self.url
        measuring?.cancel()
        measuring = Task { [weak self] in
            let started = Date()
            let measured = await BackgroundWork.run(stoppable: { stop in InfoReader.measure(url, stop: { stop.isSet }) })
            guard let self, asked == self.generation, let measured else { return }
            self.measureTook = Date().timeIntervalSince(started)
            self.details.size = measured.size
            self.details.sizeOnDisk = measured.onDisk
            self.details.itemCount = measured.count
            self.showSizes()
            self.layOut()
        }
    }

    private func loadPictures() {
        guard let item else { return }
        let icons = services.icons
        let asked = generation
        let scale = window?.backingScaleFactor ?? 2
        let quick = icons.cachedIcon(for: item, pointSize: Metrics.icon.width, scale: scale) ?? icons.typeIcon(for: item)
        iconView.image = quick
        if previewView.image == nil { previewView.show(quick, as: .icon) }
        let wantsPicture = details.isPlainFile && item.cloud?.download != .notDownloaded
        let isPicture = item.contentType?.conforms(to: .image) == true
        let isFont = item.contentType?.conforms(to: .font) == true
        Task { [weak self] in
            if let icon = await icons.icon(for: item, pointSize: Metrics.icon.width, scale: scale) {
                guard let self, asked == self.generation else { return }
                self.iconView.image = icon
            }
            if let large = await icons.icon(for: item, pointSize: Metrics.previewIcon, scale: scale) {
                guard let self, asked == self.generation else { return }
                if self.previewView.kind == .icon { self.previewView.show(large, as: .icon) }
            }
            // A picture of the contents, where the file has one and it is on this Mac. A photograph is read
            // from the file itself (the system's thumbnail of one has a margin and corners of its own).
            guard wantsPicture else { return }
            let room = CGSize(width: Metrics.previewWidth, height: Metrics.previewWidth)
            let url = item.url
            if isPicture, let read = await BackgroundWork.run({ InfoReader.picture(of: url, longestSide: 1024) }) {
                guard let self, asked == self.generation else { return }
                self.previewView.show(NSImage(cgImage: read, size: NSSize(width: read.width, height: read.height)), as: .picture)
                self.layOut()
                return
            }
            // A font is shown by its letters, as Finder shows one.
            if isFont, let strip = await BackgroundWork.run({ InfoReader.fontSpecimen(of: url, width: room.width, scale: scale) }) {
                guard let self, asked == self.generation else { return }
                let size = NSSize(width: Metrics.previewWidth, height: CGFloat(strip.height) / scale)
                self.previewView.show(NSImage(cgImage: strip, size: size), as: .page)
                self.layOut()
                return
            }
            let picture = await icons.thumbnail(for: item, pointSize: room, scale: scale)
            guard let self, asked == self.generation, let picture else { return }
            self.previewView.show(picture, as: .page)
            self.layOut()
        }
    }

    // MARK: Showing

    private func show() {
        let details = self.details
        window?.title = FileNames.shown(details.displayName) + " Info"
        window?.representedURL = url
        nameLabel.stringValue = FileNames.shown(details.displayName)
        nameLabel.toolTip = nameLabel.stringValue
        modifiedLabel.stringValue = details.modified.map(Self.shortDate.string(from:)) ?? "--"
        tagsView.shown = details.tags.map { PreviewTagsView.Tag(name: $0, labelNumber: services.tagColors.labelNumber(forTag: $0)) }

        generalRows.show(Self.generalLines(details))
        let mayChange = details.canWrite && !details.isLocked
        stationeryBox.state = details.isStationery ? .on : .off
        stationeryBox.isEnabled = mayChange
        lockedBox.state = details.isLocked ? .on : .off
        lockedBox.isEnabled = details.ownedByUser

        moreRows.show(details.more.isEmpty ? [InfoRowsView.Line(caption: "", value: "--")] : details.more.map { line in
            switch line.value {
            case .text(let text): return InfoRowsView.Line(caption: line.caption, value: text)
            case .date(let date): return InfoRowsView.Line(caption: line.caption, value: Self.longDate.string(from: date))
            }
        })

        if !isEditing(nameField) { nameField.stringValue = details.name }
        nameField.isEditable = mayChange
        hideExtensionBox.state = details.hidesExtension ? .on : .off
        hideExtensionBox.isEnabled = details.hasExtension && mayChange
        if !isEditing(commentField) { commentField.stringValue = details.comment }
        commentField.isEditable = details.canWrite

        showApps()

        switch details.parties.first?.access {
        case .readWrite?: accessLabel.stringValue = "You can read and write"
        case .readOnly?: accessLabel.stringValue = "You can only read"
        case .writeOnly?: accessLabel.stringValue = "You can only write"
        case .some(.none): accessLabel.stringValue = "You have no access"
        case nil: accessLabel.stringValue = "You have unknown access"
        }
        if !details.ownedByUser {
            accessLabel.stringValue = details.canWrite ? "You can read and write" : "You can only read"
        }
        partiesView.show(details.parties, isFolder: details.isDirectory, canChange: details.ownedByUser && !details.isLocked)
        showSizes()
        layOut()
    }

    private func showSizes() {
        sizeLabel.stringValue = details.size.map(InfoReader.size) ?? ""
        sizeLabel.isHidden = details.isVolume || details.size == nil
        generalRows.setValue(Self.sizeLine(details), forCaption: "Size")
    }

    /// The lines of "General", in Finder's order: the kind, the size and the place (a disk has neither),
    /// the two dates, the version when there is one, a disk's own lines, and after an empty line what only
    /// some kinds have (a font's full name, a copyright notice).
    static func generalLines(_ details: InfoDetails) -> [InfoRowsView.Line] {
        var lines = [InfoRowsView.Line(caption: "Kind", value: details.kind ?? "--")]
        if !details.isVolume {
            lines.append(.init(caption: "Size", value: sizeLine(details), isDim: true))
            lines.append(.init(caption: "Where", value: details.place))
        }
        lines.append(.init(caption: "Created", value: details.created.map(longDate.string(from:)) ?? "--"))
        lines.append(.init(caption: "Modified", value: details.modified.map(longDate.string(from:)) ?? "--"))
        if let version = details.version { lines.append(.init(caption: "Version", value: version)) }
        for line in details.volume { lines.append(.init(caption: line.caption, value: text(of: line))) }
        for (index, line) in details.extra.enumerated() {
            lines.append(.init(caption: line.caption, value: text(of: line), spaceBefore: index == 0))
        }
        return lines
    }

    private static func text(of line: PreviewDetails.Line) -> String {
        switch line.value {
        case .text(let text): return text
        case .date(let date): return longDate.string(from: date)
        }
    }

    /// Finder's Size line: "1,437,632 bytes (1.4 MB on disk)", and for a folder "… for 23 items".
    static func sizeLine(_ details: InfoDetails) -> String {
        guard let size = details.size else { return details.isDirectory ? "Calculating…" : "--" }
        var line = InfoReader.bytes(size)
        if let onDisk = details.sizeOnDisk { line += " (" + InfoReader.size(onDisk) + " on disk)" }
        if let items = details.itemCount, details.isDirectory, !details.isPackage {
            let number = NumberFormatter.localizedString(from: NSNumber(value: items), number: .decimal)
            line += " for " + number + (items == 1 ? " item" : " items")
        }
        return line
    }

    /// The applications that can open the item, the one that does first.
    private func showApps() {
        appsButton.removeAllItems()
        guard details.isPlainFile else { return }
        let apps = OpenWithMenu.applications(for: url)
        for app in apps {
            let entry = NSMenuItem(title: app.name + (app.isDefault && apps.count > 1 ? " (default)" : ""), action: nil, keyEquivalent: "")
            entry.representedObject = app.url
            let picture = NSWorkspace.shared.icon(forFile: app.url.path)
            picture.size = NSSize(width: 16, height: 16)
            entry.showPicture(picture)
            appsButton.menu?.addItem(entry)
        }
        appsButton.isEnabled = !apps.isEmpty
        changeAllButton.isEnabled = !apps.isEmpty && details.hasExtension
        if !apps.isEmpty { appsButton.selectItem(at: 0) }
    }

    private func isEditing(_ field: NSTextField) -> Bool {
        field.currentEditor() != nil
    }

    // MARK: Layout

    /// Which sections the item has: a folder, an application and a disk have no "Open with".
    var sections: [Section] {
        Section.allCases.filter { $0 != .opensWith || !isLoaded || details.isPlainFile }
    }

    /// Sets everything out by Finder's measures and makes the window as high as the page (or as the screen
    /// has room for), its top edge where it was.
    func layOut() {
        // The top.
        iconView.frame = Metrics.icon
        let sizeWidth = sizeLabel.isHidden ? 0 : InfoText.frameWidth(of: sizeLabel)
        let sizeX = (Metrics.sizeRight - InfoText.width(of: sizeLabel.stringValue, font: sizeLabel.font) - 2).rounded()
        if !sizeLabel.isHidden {
            InfoText.place(sizeLabel, at: NSRect(x: sizeX, y: Metrics.name.y, width: sizeWidth, height: Metrics.headerLine))
        }
        let nameRight = sizeLabel.isHidden ? Metrics.nameRightAlone : sizeX - Metrics.nameToSize
        InfoText.place(nameLabel, at: NSRect(x: Metrics.name.x, y: Metrics.name.y, width: nameRight - Metrics.name.x, height: Metrics.headerLine))
        let captionWidth = InfoText.frameWidth(of: modifiedCaption)
        InfoText.place(modifiedCaption, at: NSRect(x: Metrics.modified.x, y: Metrics.modified.y, width: captionWidth, height: Metrics.line + 2))
        let dateX = Metrics.modified.x + captionWidth + Metrics.modifiedGap
        InfoText.place(modifiedLabel, at: NSRect(x: dateX, y: Metrics.modified.y, width: 259 - dateX, height: Metrics.line + 2))
        page.tagsFrame = Metrics.tags
        tagsView.frame = Metrics.tags.insetBy(dx: 1, dy: 1)

        // The sections, each under the one before.
        var heading = Metrics.firstHeading
        var lines: [CGFloat] = []
        let shown = sections
        for section in Section.allCases {
            let isShown = shown.contains(section)
            headings[section]?.isHidden = !isShown
            guard isShown, let part = headings[section] else {
                body(of: section).forEach { $0.isHidden = true }
                continue
            }
            lines.append(heading - Metrics.lineAboveHeading)
            part.place(at: heading)
            let isOpen = openSections.contains(section)
            part.isOpen = isOpen
            body(of: section).forEach { $0.isHidden = !isOpen }
            heading = isOpen ? layOut(section, under: heading) : heading + Metrics.foldedPitch
        }
        page.lines = lines
        pageHeight = heading - Metrics.pageEnd
        page.frame = NSRect(x: 0, y: 0, width: Metrics.width, height: pageHeight)
        fitWindow()
    }

    /// The views a section shows under its heading.
    private func body(of section: Section) -> [NSView] {
        switch section {
        case .general: return [generalRows, stationeryBox, lockedBox]
        case .more: return [moreRows]
        case .name: return [nameField, hideExtensionBox]
        case .comments: return [commentField]
        case .opensWith: return [appsButton, changeAllLabel, changeAllButton]
        case .preview: return [previewView]
        case .sharing: return [accessLabel, partiesView]
        }
    }

    /// Sets out an open section under its heading and says where the next heading stands.
    private func layOut(_ section: Section, under heading: CGFloat) -> CGFloat {
        let top = heading + Metrics.bodyTop
        switch section {
        case .general:
            generalRows.frame = NSRect(x: 0, y: top, width: Metrics.width, height: generalRows.height + 2)
            let afterLines = top + generalRows.height
            var boxes: [NSButton] = []
            if details.isPlainFile, isLoaded { boxes.append(stationeryBox) }
            if !details.isVolume { boxes.append(lockedBox) }
            stationeryBox.isHidden = !boxes.contains(stationeryBox)
            lockedBox.isHidden = !boxes.contains(lockedBox)
            guard !boxes.isEmpty else { return afterLines + Metrics.afterLines }
            var y = afterLines + Metrics.line
            for box in boxes {
                box.frame = NSRect(x: generalRows.valueX - Metrics.checkboxBeforeValue, y: y, width: box.frame.width, height: Metrics.checkboxHeight)
                y += Metrics.checkboxPitch
            }
            return y - Metrics.checkboxPitch + Metrics.afterCheckbox
        case .more:
            moreRows.frame = NSRect(x: 0, y: top, width: Metrics.width, height: moreRows.height + 2)
            return top + moreRows.height + Metrics.afterLines
        case .name:
            nameField.frame = NSRect(x: Metrics.fieldX, y: top, width: Metrics.fieldWidth, height: 19)
            let y = nameField.frame.maxY + 6
            hideExtensionBox.frame = NSRect(x: Metrics.fieldX + 2, y: y, width: hideExtensionBox.frame.width, height: Metrics.checkboxHeight)
            return y + Metrics.afterCheckbox
        case .comments:
            commentField.frame = NSRect(x: Metrics.fieldX, y: top, width: Metrics.fieldWidth, height: 58)
            return commentField.frame.maxY + Metrics.afterField
        case .opensWith:
            appsButton.frame = NSRect(x: Metrics.fieldX, y: top, width: Metrics.fieldWidth, height: 22)
            let words = NSRect(x: Metrics.captionX, y: appsButton.frame.maxY + 6, width: Metrics.valueRight - Metrics.captionX, height: 2 * Metrics.line + 2)
            InfoText.place(changeAllLabel, at: words)
            changeAllButton.frame.origin = NSPoint(x: Metrics.fieldX, y: words.maxY + 4)
            return changeAllButton.frame.maxY + Metrics.afterField
        case .preview:
            let size = previewView.fittingSize(in: Metrics.previewWidth)
            previewView.frame = NSRect(x: ((Metrics.width - size.width) / 2).rounded(), y: heading + Metrics.previewTop, width: size.width, height: size.height)
            return previewView.frame.maxY + Metrics.afterPreview
        case .sharing:
            InfoText.place(accessLabel, at: NSRect(x: Metrics.captionX, y: top, width: Metrics.valueRight - Metrics.captionX, height: Metrics.line + 2))
            partiesView.frame = NSRect(x: Metrics.fieldX, y: top + Metrics.line + 8, width: Metrics.fieldWidth, height: partiesView.height)
            return partiesView.frame.maxY + Metrics.afterField
        }
    }

    /// The window is as high as its page, up to the screen's room, its top edge where it was.
    private func fitWindow() {
        guard let window else { return }
        let screenRoom = (window.screen ?? NSScreen.main)?.visibleFrame.height ?? 900
        let chrome = window.frame.height - window.contentRect(forFrameRect: window.frame).height
        let height = max(min(pageHeight, screenRoom - chrome - 2 * Metrics.screenMargin), 60)
        window.contentMinSize = NSSize(width: Metrics.width, height: 60)
        window.contentMaxSize = NSSize(width: Metrics.width, height: pageHeight)
        var frame = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: Metrics.width, height: height))
        frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        if frame != window.frame { window.setFrame(frame, display: true) }
        scrollView.frame = window.contentView?.bounds ?? scrollView.frame
    }

    /// Opens or folds a section; every Info window opened afterwards starts the same way.
    func toggle(_ section: Section) {
        if openSections.contains(section) { openSections.remove(section) } else { openSections.insert(section) }
        services.store.set(Section.allCases.filter(openSections.contains).map(\.rawValue), forKey: Self.openSectionsKey)
        layOut()
    }

    // MARK: Changes

    private func tagsEdited(_ names: [String]) {
        guard names != details.tags else { return }
        details.tags = names
        tagsView.shown = names.map { PreviewTagsView.Tag(name: $0, labelNumber: services.tagColors.labelNumber(forTag: $0)) }
        let operations = services.operations
        let feedback = services.feedback
        let url = self.url
        Task {
            do throws(FileChangeError) {
                try await operations.changeTags(.set(names), of: [url])
            } catch {
                feedback.errorSound()
            }
        }
    }

    /// Makes a change off the main thread, then reads the item again; the error sound when it was refused.
    private func change(_ work: @escaping @Sendable (URL) -> Bool) {
        let url = self.url
        Task { [weak self] in
            let changed = await BackgroundWork.run { work(url) }
            guard let self else { return }
            if !changed { self.services.feedback.errorSound() }
            self.refresh()
        }
    }

    @objc func lockedChanged(_ sender: Any?) {
        let locked = lockedBox.state == .on
        change { InfoReader.setLocked(locked, $0) }
    }

    @objc func stationeryChanged(_ sender: Any?) {
        let on = stationeryBox.state == .on
        change { InfoReader.setStationery(on, $0) }
    }

    @objc func hideExtensionChanged(_ sender: Any?) {
        let hides = hideExtensionBox.state == .on
        change { InfoReader.setHidesExtension(hides, $0) }
    }

    private func accessChanged(party: Int, to access: InfoDetails.Access) {
        change { InfoReader.setAccess(access, forParty: party, of: $0) }
    }

    /// Another application was chosen under "Open with": it opens this one file from now on.
    @objc func appChosen(_ sender: Any?) {
        guard let app = appsButton.selectedItem?.representedObject as? URL else { return }
        let workspace = services.workspace
        let url = self.url
        Task { [weak self] in
            let changed = await workspace.setDefaultApplication(app, toOpen: url)
            guard let self else { return }
            if !changed { self.services.feedback.errorSound() }
            self.showApps()
        }
    }

    /// "Change All…": after Finder's question, the chosen application opens every file of this kind.
    @objc func changeAll(_ sender: Any?) {
        guard let app = appsButton.selectedItem?.representedObject as? URL, let type = item?.contentType else { return }
        let name = FileManager.default.displayName(atPath: app.path)
        let alert = NSAlert()
        alert.messageText = "Are you sure you want to change all similar documents to open with the application “\(name)”?"
        alert.informativeText = "This change will apply to all documents with extension “.\(url.pathExtension)”."
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        let services = self.services
        Task { [weak self] in
            guard await services.windows.ask(alert, in: self?.window) == .alertFirstButtonReturn else { return }
            let changed = await services.workspace.setDefaultApplication(app, toOpenFilesOfType: type)
            guard let self else { return }
            if !changed { services.feedback.errorSound() }
            self.showApps()
        }
    }

    /// The name or the comment was edited and the keyboard left the field (or Return was pressed).
    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        if field === nameField {
            rename(to: field.stringValue)
        } else if field === commentField {
            saveComment(field.stringValue)
        }
    }

    /// The name field was left with another name. What a file view asks is asked here too, as sheets on
    /// this window (an extension changed, added or taken away; a name that begins with a dot), then the
    /// item is renamed. A name that cannot be used is said so, and the field shows the item's name again.
    private func rename(to typed: String) {
        let onDisk = FileNames.shown(details.name)
        guard typed != onDisk, let item else {
            nameField.stringValue = onDisk
            return
        }
        let services = self.services
        let place = url
        Task { [weak self] in
            guard let self else { return }
            var name = typed
            @MainActor func giveUp() { self.nameField.stringValue = FileNames.shown(self.details.name) }
            if let refusal = FileNames.refusal(of: name, showsHiddenFiles: true) {
                if refusal != .empty { _ = await services.windows.ask(RenameMessages.alert(for: refusal), in: self.window) }
                giveUp()
                return
            }
            let warnsAboutExtensions = services.settings.current.warnsBeforeChangingExtension
            for question in FileNames.questions(renaming: onDisk, to: name, isPlainFolder: item.isDirectory && !item.isPackage) {
                if question != .beginsWithDot, !warnsAboutExtensions { continue }
                let (alert, _) = RenameMessages.alert(for: question, item: item)
                let answer = await services.windows.ask(alert, in: self.window)
                // Anything but one of the two buttons changes nothing. The first button is the careful one.
                guard answer == .alertFirstButtonReturn || answer == .alertSecondButtonReturn else {
                    giveUp()
                    return
                }
                let careful = answer == .alertFirstButtonReturn
                switch question {
                case .beginsWithDot:
                    if careful {
                        giveUp()
                        return
                    }
                case .changesExtension(let from, _):
                    if careful { name = FileNames.stem(of: name) + from }
                case .addsExtension:
                    if careful { name = FileNames.stem(of: name) }
                case .removesExtension(let old):
                    if careful { name += old }
                }
            }
            guard name != onDisk else {
                giveUp()
                return
            }
            do throws(FileChangeError) {
                let new = try await services.operations.rename(place, to: name)
                self.url = new
                self.refresh()
            } catch {
                giveUp()
                switch error {
                case .nameTaken: _ = await services.windows.ask(RenameMessages.nameTaken(name), in: self.window)
                case .notFound: services.feedback.errorSound()
                default: _ = await services.windows.ask(RenameMessages.cannotRename(item, because: error), in: self.window)
                }
            }
        }
    }

    private func saveComment(_ text: String) {
        guard text != details.comment else { return }
        let url = self.url
        Task { [weak self] in
            let saved = await BackgroundWork.run { InfoReader.setComment(text, of: url) }
            guard let self else { return }
            if saved {
                self.details.comment = text
            } else {
                self.services.feedback.errorSound()
                self.commentField.stringValue = self.details.comment
            }
        }
    }

    // MARK: NSWindowDelegate

    /// The window comes forward: what it says is read again, since the item may have been changed
    /// elsewhere meanwhile (renamed in a file view, written to by another app).
    func windowDidBecomeKey(_ notification: Notification) {
        if isLoaded { refresh() }
    }

    func windowWillClose(_ notification: Notification) {
        generation += 1
        reading?.cancel()
        measuring?.cancel()
        onClose?(self)
    }
}

/// Get Info: a window about each item. `InfoWindows` in the app; tests record what was asked for.
public protocol InfoShowing: AnyObject {
    func showInfo(for urls: [URL], services: AppServices)
    /// Get Summary Info: one window about the whole selection ("Multiple Item Info").
    func showSummary(for urls: [URL], services: AppServices)
    /// Show Inspector: one Info window that shows the front window's selection and follows it. Asked
    /// again while it is up, it goes away.
    func toggleInspector(for urls: [URL], services: AppServices)
    /// Whether the inspector is up.
    var isInspecting: Bool { get }
    /// The front window's selection changed (or another window came to the front): the inspector, when it
    /// is up, shows these items now.
    func inspect(_ urls: [URL], services: AppServices)
}

/// The Info windows that are open: one for an item, brought forward when asked for again.
public final class InfoWindows: InfoShowing {
    private var open: [InfoWindowController] = []
    /// At most this many windows are opened by one Get Info; a larger selection gets one summary window.
    static let most = 10

    public init() {}

    /// The windows open now, oldest first.
    var controllers: [InfoWindowController] { open }

    /// The summary windows that are open.
    private(set) var summaries: [SummaryInfoWindowController] = []

    /// One window about the whole selection.
    public func showSummary(for urls: [URL], services: AppServices) {
        guard !urls.isEmpty else { return }
        let controller = SummaryInfoWindowController(urls: urls, services: services)
        controller.onClose = { [weak self] closed in self?.summaries.removeAll { $0 === closed } }
        if let window = controller.window {
            place(window, among: services.windows.screenFrames)
            services.windows.show(window)
        }
        summaries.append(controller)
    }

    // MARK: The inspector

    /// The inspector's window: an item's Info window, or the summary of several items.
    private(set) var inspector: NSWindowController?
    private(set) var inspected: [URL] = []
    public var isInspecting: Bool { inspector != nil }

    public func toggleInspector(for urls: [URL], services: AppServices) {
        if let shown = inspector {
            inspector = nil
            inspected = []
            shown.window?.close()
            return
        }
        showInspector(urls, services: services, at: nil)
    }

    public func inspect(_ urls: [URL], services: AppServices) {
        guard let shown = inspector, urls.map(Location.key) != inspected.map(Location.key) else { return }
        // Several items after several: the same window shows the new ones. Otherwise the new window takes
        // the old one's place on screen.
        if urls.count > 1, let summary = shown as? SummaryInfoWindowController {
            inspected = urls
            summary.show(urls)
            return
        }
        let corner = shown.window.map { NSPoint(x: $0.frame.minX, y: $0.frame.maxY) }
        inspector = nil
        shown.window?.close()
        showInspector(urls, services: services, at: corner)
    }

    private func showInspector(_ urls: [URL], services: AppServices, at corner: NSPoint?) {
        guard !urls.isEmpty else { return }
        let controller: NSWindowController
        if urls.count == 1 {
            let info = InfoWindowController(url: urls[0], services: services)
            info.onClose = { [weak self] closed in self?.inspectorClosed(closed) }
            controller = info
        } else {
            let summary = SummaryInfoWindowController(urls: urls, services: services)
            summary.onClose = { [weak self] closed in self?.inspectorClosed(closed) }
            controller = summary
        }
        inspector = controller
        inspected = urls
        guard let window = controller.window else { return }
        // It floats over the file windows and leaves the keyboard with them, as Finder's inspector does.
        window.level = .floating
        window.hidesOnDeactivate = true
        if let corner {
            window.setFrameTopLeftPoint(corner)
        } else {
            place(window, among: services.windows.screenFrames)
        }
        services.windows.show(window)
    }

    /// The user closed the inspector's window: it is no longer followed.
    private func inspectorClosed(_ closed: NSWindowController) {
        guard inspector === closed else { return }
        inspector = nil
        inspected = []
    }

    /// Shows an Info window for each item: its own when it has one already, else a new one beside the
    /// last, as Finder sets them side by side from the screen's top left. More than ten items get one
    /// window for all of them, as in Finder.
    public func showInfo(for urls: [URL], services: AppServices) {
        if urls.count > Self.most {
            showSummary(for: urls, services: services)
            return
        }
        for url in urls.prefix(Self.most) {
            if let known = open.first(where: { Location.key($0.url) == Location.key(url) }), let window = known.window {
                services.windows.show(window)
                continue
            }
            let controller = InfoWindowController(url: url, services: services)
            controller.onClose = { [weak self] closed in self?.open.removeAll { $0 === closed } }
            if let window = controller.window {
                place(window, among: services.windows.screenFrames)
                services.windows.show(window)
            }
            open.append(controller)
        }
    }

    /// The first window stands at the screen's top left; each further one to the right of those open, and
    /// when the row is full, a step down and right from the first.
    private func place(_ window: NSWindow, among screens: [CGRect]) {
        guard let screen = screens.first else { return }
        let margin = InfoWindowController.Metrics.screenMargin
        let step = window.frame.width + margin
        var x = screen.minX + margin
        let taken = Set(open.compactMap { $0.window?.frame.minX.rounded() })
        var tries = 0
        while taken.contains(x.rounded()), tries < 40 {
            x += step
            if x + window.frame.width > screen.maxX { x = screen.minX + margin + CGFloat(tries + 1) * 22 }
            tries += 1
        }
        window.setFrameTopLeftPoint(NSPoint(x: x, y: screen.maxY - margin))
    }
}

/// How the Info window's words are set: 11-point lines 14 points apart, as Finder's are.
enum InfoText {
    static let font = NSFont.systemFont(ofSize: 11)

    static func words(_ text: String, color: NSColor = .textColor, alignment: NSTextAlignment = .left, font: NSFont = InfoText.font) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = InfoWindowController.Metrics.line
        paragraph.maximumLineHeight = InfoWindowController.Metrics.line
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byWordWrapping
        return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
    }

    /// How many lines the words take in a width.
    static func lineCount(_ text: NSAttributedString, width: CGFloat) -> Int {
        let storage = NSTextStorage(attributedString: text)
        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        let manager = NSLayoutManager()
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        var count = 0
        var index = 0
        while index < manager.numberOfGlyphs {
            var range = NSRange()
            manager.lineFragmentRect(forGlyphAt: index, effectiveRange: &range)
            index = NSMaxRange(range)
            count += 1
        }
        return max(count, 1)
    }

    /// How wide words are in a font.
    static func width(of text: String, font: NSFont?) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font ?? InfoText.font]).width
    }

    /// The width of the frame Finder gives a label: its words, to the next whole point, and a point at
    /// each side. (Read from its frames: "Modified:", 49.2 points of words, has 52; "2.3 MB" has 45; the
    /// seven headings have 47, 56, 101, 62, 59, 47 and 123.)
    static func frameWidth(of text: String, font: NSFont?) -> CGFloat {
        width(of: text, font: font).rounded(.up) + 2
    }

    static func frameWidth(of label: NSTextField) -> CGFloat {
        frameWidth(of: label.stringValue, font: label.font)
    }

    /// Puts a label where Finder's has the frame `finder`. Finder's words stand one point inside the frame
    /// Accessibility gives for them (at the left when they start there, at the right when they end there)
    /// and a label's two points inside its own, so the label is a point wider at each side; and its lines
    /// stand a point lower.
    static func place(_ label: NSTextField, at finder: NSRect) {
        label.frame = NSRect(x: finder.minX - 1, y: finder.minY + 1, width: finder.width + 2, height: finder.height - 2)
    }
}

/// The page of the Info window: flipped, with Finder's thin lines above the headings and around the tags.
final class InfoPageView: FlippedView {
    /// Where the lines above the headings stand.
    var lines: [CGFloat] = [] {
        didSet { needsDisplay = true }
    }

    /// The frame around the tags.
    var tagsFrame: NSRect = .zero {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        for y in lines {
            NSRect(x: 0, y: y, width: bounds.width, height: 1).fill(using: .sourceOver)
        }
        guard !tagsFrame.isEmpty else { return }
        // (Finder's frame is fainter than its lines: 53 on a ground of 37 where the lines are 58.)
        NSColor.labelColor.withAlphaComponent(0.074).setFill()
        let frame = tagsFrame
        for edge in [NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: 1),
                     NSRect(x: frame.minX, y: frame.maxY - 1, width: frame.width, height: 1),
                     NSRect(x: frame.minX, y: frame.minY + 1, width: 1, height: frame.height - 2),
                     NSRect(x: frame.maxX - 1, y: frame.minY + 1, width: 1, height: frame.height - 2)] {
            edge.fill(using: .sourceOver)
        }
    }
}

/// A section's heading: the arrow that opens and folds it, and its name.
final class InfoHeading: NSObject {
    let disclosure = NSButton()
    let title = NSTextField(labelWithString: "")
    var onToggle: (() -> Void)?

    var isOpen = true {
        didSet { disclosure.state = isOpen ? .on : .off }
    }

    var isHidden = false {
        didSet {
            disclosure.isHidden = isHidden
            title.isHidden = isHidden
        }
    }

    init(title text: String) {
        super.init()
        disclosure.setButtonType(.pushOnPushOff)
        disclosure.bezelStyle = .disclosure
        disclosure.title = ""
        disclosure.state = .on
        disclosure.target = self
        disclosure.action = #selector(toggle(_:))
        disclosure.setAccessibilityLabel(text)
        title.stringValue = text
        // (Not bold: Finder's headings are the 11-point font of the lines under them. Their frames are
        // exactly as wide as the plain font makes them, 44.0 points of words for "General:" in a frame of 47.)
        title.font = InfoText.font
        title.textColor = .textColor
    }

    func add(to page: NSView) {
        page.addSubview(disclosure)
        page.addSubview(title)
    }

    /// Stands the heading at a height of the page (the top of Finder's frames for the arrow and the name).
    func place(at y: CGFloat) {
        let metrics = InfoWindowController.Metrics.self
        disclosure.frame = metrics.disclosure.offsetBy(dx: 0, dy: y)
        InfoText.place(title, at: NSRect(x: metrics.titleX, y: y, width: InfoText.frameWidth(of: title), height: metrics.line + 2))
    }

    @objc private func toggle(_ sender: Any?) {
        onToggle?()
    }
}

/// Lines of a caption and its value, as Finder's Info window sets them: the captions end where the widest
/// of them ends, the values start two points on and wrap before the page's right margin, 14 points a line.
final class InfoRowsView: FlippedView {
    struct Line: Equatable {
        /// Without its colon.
        var caption: String
        var value: String
        /// The size's line is a shade dimmer in Finder's window (the label colour, where the others are
        /// the text colour).
        var isDim = false
        /// An empty line stands before this one.
        var spaceBefore = false
    }

    private(set) var lines: [Line] = []
    private var captions: [NSTextField] = []
    private var values: [NSTextField] = []
    /// The height the lines take.
    private(set) var height: CGFloat = 0
    /// Where Finder's frames of the values start (the checkboxes under the lines are set by it).
    private(set) var valueX: CGFloat = 71

    func value(forCaption caption: String) -> String? {
        lines.first { $0.caption == caption }?.value
    }

    /// The captions as they are written, with their colons.
    var captionsShown: [String] { captions.map(\.stringValue) }

    func setValue(_ value: String, forCaption caption: String) {
        guard let index = lines.firstIndex(where: { $0.caption == caption }), lines[index].value != value else { return }
        var changed = lines
        changed[index].value = value
        show(changed)
    }

    func show(_ lines: [Line]) {
        guard lines != self.lines || captions.isEmpty else { return }
        self.lines = lines
        (captions + values).forEach { $0.removeFromSuperview() }
        captions = []
        values = []
        let metrics = InfoWindowController.Metrics.self
        // The caption column: as wide as the widest caption's label and four points more ("Modified:" makes
        // it 56, a font's "Copyright:" 61).
        let widest = lines.map { $0.caption.isEmpty ? 0 : InfoText.frameWidth(of: $0.caption + ":", font: InfoText.font) }.max() ?? 0
        let captionWidth = widest == 0 ? 0 : widest + metrics.captionSpare
        valueX = widest == 0 ? metrics.captionX : metrics.captionX + captionWidth + metrics.captionToValue
        let valueWidth = metrics.valueRight - valueX
        var y: CGFloat = 0
        for line in lines {
            if line.spaceBefore { y += metrics.line }
            let words = InfoText.words(line.value, color: line.isDim ? .labelColor : .textColor)
            // The words wrap a point inside each side of Finder's frame.
            let count = CGFloat(InfoText.lineCount(words, width: valueWidth - 2))
            let caption = NSTextField(labelWithAttributedString: InfoText.words(line.caption.isEmpty ? "" : line.caption + ":", alignment: .right))
            InfoText.place(caption, at: NSRect(x: metrics.captionX, y: y, width: captionWidth, height: metrics.line + 2))
            let value = NSTextField(wrappingLabelWithString: "")
            value.attributedStringValue = words
            value.isSelectable = true
            value.allowsEditingTextAttributes = true
            value.setAccessibilityLabel(line.caption)
            InfoText.place(value, at: NSRect(x: valueX, y: y, width: valueWidth, height: count * metrics.line + 2))
            addSubview(caption)
            addSubview(value)
            captions.append(caption)
            values.append(value)
            y += count * metrics.line
        }
        height = y
    }
}

/// "Preview": the item's icon, or a picture of its contents. A photograph fills a square with rounded
/// corners, as Finder shows one; a page (a document's first page) is shown whole.
final class InfoPreviewView: NSView {
    enum Kind {
        case icon
        case picture
        case page
    }

    private(set) var image: NSImage?
    private(set) var kind = Kind.icon

    func show(_ image: NSImage?, as kind: Kind) {
        self.image = image
        self.kind = kind
        needsDisplay = true
    }

    /// The room the preview takes in a width.
    func fittingSize(in width: CGFloat) -> NSSize {
        let icon = InfoWindowController.Metrics.previewIcon
        guard let image, image.size.width > 0, image.size.height > 0 else { return NSSize(width: icon, height: icon) }
        switch kind {
        case .icon: return NSSize(width: icon, height: icon)
        case .picture: return NSSize(width: width, height: width)
        case .page:
            let scale = min(width / image.size.width, width / image.size.height)
            return NSSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let image else { return }
        switch kind {
        case .icon, .page:
            image.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
        case .picture:
            // The middle of the picture, as much of it as fills the square.
            let scale = max(bounds.width / image.size.width, bounds.height / image.size.height)
            let shown = NSSize(width: bounds.width / scale, height: bounds.height / scale)
            let from = NSRect(x: (image.size.width - shown.width) / 2, y: (image.size.height - shown.height) / 2, width: shown.width, height: shown.height)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).addClip()
            image.draw(in: bounds, from: from, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityLabel() -> String? { "Preview" }
}

/// "Sharing & Permissions": who may do what with the item, one line each for its owner, its group and
/// everyone else, in a thin frame. The item's owner chooses each line's privilege from a menu.
final class InfoPartiesView: FlippedView {
    static let rowHeight: CGFloat = 20
    private(set) var parties: [InfoDetails.Party] = []
    private(set) var names: [NSTextField] = []
    private(set) var menus: [NSPopUpButton] = []
    /// The line (0 the owner, 1 the group, 2 everyone) and the privilege chosen for it.
    var onChange: ((Int, InfoDetails.Access) -> Void)?

    var height: CGFloat { CGFloat(max(parties.count, 1)) * Self.rowHeight + 2 }

    func show(_ parties: [InfoDetails.Party], isFolder: Bool, canChange: Bool) {
        self.parties = parties
        (names + menus).forEach { $0.removeFromSuperview() }
        names = []
        menus = []
        // A folder may also be a drop box; nobody takes the owner's own way in away.
        let choices: [InfoDetails.Access] = isFolder ? [.readWrite, .readOnly, .writeOnly, .none] : [.readWrite, .readOnly, .none]
        for (index, party) in parties.enumerated() {
            let name = NSTextField(labelWithString: party.name)
            name.font = InfoText.font
            name.textColor = .textColor
            name.lineBreakMode = .byTruncatingTail
            let menu = NSPopUpButton(frame: .zero, pullsDown: false)
            menu.controlSize = .small
            menu.font = InfoText.font
            menu.isBordered = false
            for choice in choices where index != 0 || choice != .none {
                menu.addItem(withTitle: choice.rawValue)
                menu.lastItem?.representedObject = choice.rawValue
            }
            if !menu.itemTitles.contains(party.access.rawValue) {
                menu.addItem(withTitle: party.access.rawValue)
                menu.lastItem?.representedObject = party.access.rawValue
            }
            menu.selectItem(withTitle: party.access.rawValue)
            menu.isEnabled = canChange
            menu.tag = index
            menu.target = self
            menu.action = #selector(chosen(_:))
            menu.setAccessibilityLabel("Privilege of " + party.name)
            addSubview(name)
            addSubview(menu)
            names.append(name)
            menus.append(menu)
        }
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        for (index, name) in names.enumerated() {
            let y = 1 + CGFloat(index) * Self.rowHeight
            let menuWidth: CGFloat = 122
            name.frame = NSRect(x: 5, y: y + 3, width: bounds.width - menuWidth - 10, height: 14)
            menus[index].frame = NSRect(x: bounds.width - menuWidth - 3, y: y + 1, width: menuWidth, height: 18)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.086).setFill()
        for edge in [NSRect(x: 0, y: 0, width: bounds.width, height: 1), NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1),
                     NSRect(x: 0, y: 1, width: 1, height: bounds.height - 2), NSRect(x: bounds.width - 1, y: 1, width: 1, height: bounds.height - 2)] {
            edge.fill(using: .sourceOver)
        }
    }

    /// Chooses a privilege for a line, as its menu does.
    func choose(_ access: InfoDetails.Access, forParty index: Int) {
        guard parties.indices.contains(index), parties[index].access != access else { return }
        onChange?(index, access)
    }

    @objc private func chosen(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String, let access = InfoDetails.Access(rawValue: raw) else { return }
        choose(access, forParty: sender.tag)
    }
}
