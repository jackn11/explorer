import AppKit
import UniformTypeIdentifiers
import ExplorerCore

/// The mark a row shows for an item kept in iCloud Drive or by another cloud provider.
public nonisolated enum CloudMark: Equatable, Sendable {
    /// Only in the cloud: its contents are not on this Mac.
    case notDownloaded
    case downloading
    case uploading
    /// Two versions disagree and nobody has chosen between them.
    case conflict

    /// The mark for a cloud state, or nil for an item that needs none (not in the cloud, or on this Mac
    /// and up to date). When several things are true at once, the one that needs attention most wins.
    public init?(_ state: CloudState?) {
        guard let state else { return nil }
        if state.hasUnresolvedConflicts {
            self = .conflict
        } else if state.isDownloading {
            self = .downloading
        } else if state.isUploading {
            self = .uploading
        } else if state.download == .notDownloaded {
            self = .notDownloaded
        } else {
            return nil
        }
    }

    /// The system symbol drawn for the mark.
    public var symbolName: String {
        switch self {
        case .notDownloaded: return "icloud.and.arrow.down"
        case .downloading: return "arrow.down.circle"
        case .uploading: return "icloud.and.arrow.up"
        case .conflict: return "exclamationmark.icloud"
        }
    }

    /// What VoiceOver says for the mark: Finder's own words for its badges where it has them.
    public var spokenName: String {
        switch self {
        case .notDownloaded: return "Not downloaded"
        case .downloading: return "Downloading"
        case .uploading: return "Uploading"
        case .conflict: return "In conflict"
        }
    }
}

/// Up to three overlapping colour dots for an item's tags, as Finder draws them beside a name.
public final class TagDotsView: NSView {
    /// Finder never shows more than three dots beside a name.
    public static let limit = 3

    /// The dots, left to right; each one after the first overlaps the one before it.
    public var colors: [NSColor] = [] {
        didSet {
            guard colors != oldValue else { return }
            needsDisplay = true
        }
    }

    var diameter: CGFloat = 8 { didSet { needsDisplay = true } }
    var step: CGFloat = 4 { didSet { needsDisplay = true } }
    /// The ring that keeps overlapping dots apart: the row's own background colour.
    var ringColor: NSColor = .textBackgroundColor { didSet { needsDisplay = true } }

    /// The width the dots need.
    var fittingWidth: CGFloat {
        colors.isEmpty ? 0 : diameter + CGFloat(colors.count - 1) * step
    }

    /// The colours of an item's tags, in the item's own tag order: only tags that have a colour, at most
    /// three.
    public static func colors(for item: FileItem, using tagColors: any TagColorProviding) -> [NSColor] {
        var found: [NSColor] = []
        for name in item.tags {
            guard let color = TagPalette.color(forLabelNumber: tagColors.labelNumber(forTag: name)) else { continue }
            found.append(color)
            if found.count == limit { break }
        }
        return found
    }

    public override func draw(_ dirtyRect: NSRect) {
        let y = ((bounds.height - diameter) / 2).rounded()
        for (index, color) in colors.enumerated() {
            let dot = NSRect(x: CGFloat(index) * step, y: y, width: diameter, height: diameter)
            if index > 0 {
                ringColor.setFill()
                NSBezierPath(ovalIn: dot.insetBy(dx: -1, dy: -1)).fill()
            }
            color.setFill()
            NSBezierPath(ovalIn: dot).fill()
        }
    }
}

/// What Finder shows for a file in a row: icon, name, tag dots, cloud status and, in a column pane, the
/// arrow that says a folder can be gone into. The list view's Name column and every column pane use this
/// one cell, as Finder's do.
///
/// The name cuts in the middle when it does not fit. Hidden files are drawn dimmed. The icon is the type's
/// icon at once and the file's own as soon as it has been read off the main thread.
public final class FileNameCellView: NSTableCellView {
    /// The identifier tables reuse these cells under.
    public static let reuseIdentifier = NSUserInterfaceItemIdentifier("FileNameCell")

    /// The item shown, as it was when the cell was last filled in.
    public private(set) var item: FileItem?
    /// The sizes the cell is laid out with.
    public private(set) var metrics = FileRowMetrics(textSize: 13)
    public let iconView = DisplayImageView()
    public let nameField = NSTextField(labelWithString: "")
    public let tagDots = TagDotsView()
    /// The cloud status mark; hidden when the item needs none.
    public let cloudView = DisplayImageView()
    /// The arrow at the right edge of a folder's row in a column pane; hidden everywhere else.
    public let folderArrow = DisplayImageView()
    /// The size the folder arrow is drawn at now (see `FileRowMetrics.arrowPointSize`).
    public private(set) var arrowPointSize: CGFloat = 0
    /// True in a column pane: the room for the folder arrow is kept on every row, arrow or not.
    private var keepsArrowRoom = false
    /// For a copy or a download in progress. Nothing drives it yet, so it stays hidden.
    public let progressIndicator = NSProgressIndicator()
    /// The cloud mark shown, if any.
    public private(set) var cloudMark: CloudMark?
    /// True when the item is a hidden file, or one that cannot be selected here, and is therefore drawn
    /// dimmed.
    public private(set) var isDimmed = false

    private let iconLoader = FileIconLoader()
    /// The rename in progress in this cell, if any.
    let nameEditor = NameEditor()

    /// True while the name is being edited.
    public var isRenaming: Bool { nameEditor.isEditing }

    /// Starts renaming the item in place. `text`: what the editor starts with (the item's name when nil).
    /// `onEnd` hears what was typed, or nil when the edit was given up. Returns whether the editor opened.
    @discardableResult
    public func beginRename(text: String? = nil, onEnd: @escaping (String?) -> Void) -> Bool {
        // What is in the Trash keeps its name, as in Finder (Finder's Put Back finds an item by it).
        guard let item, !Paths.isInTrash(item.url.path) else { return false }
        return nameEditor.begin(in: nameField, text: text ?? item.displayName, onEnd: onEnd)
    }

    /// Gives up the rename in progress, if there is one.
    public func cancelRename() {
        nameEditor.cancel()
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseIdentifier

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.imageAlignment = .alignCenter
        // The name says what the icon is; an image of its own would only be noise to VoiceOver.
        iconView.setAccessibilityElement(false)

        nameField.lineBreakMode = .byTruncatingMiddle
        nameField.maximumNumberOfLines = 1
        nameField.cell?.truncatesLastVisibleLine = true
        // Hovering a name that was cut shows all of it, as in Finder.
        nameField.allowsExpansionToolTips = true
        // The name is a label; it becomes an editor only while it is being renamed (`beginRename`).
        nameField.isEditable = false
        nameField.isSelectable = false

        cloudView.imageScaling = .scaleProportionallyUpOrDown
        cloudView.isHidden = true

        folderArrow.imageScaling = .scaleNone
        folderArrow.imageAlignment = .alignRight
        folderArrow.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
        folderArrow.setAccessibilityElement(false)
        folderArrow.isHidden = true

        progressIndicator.style = .bar
        progressIndicator.isIndeterminate = false
        progressIndicator.controlSize = .small
        progressIndicator.isHidden = true

        tagDots.isHidden = true

        for view in [iconView, nameField, tagDots, cloudView, progressIndicator, folderArrow] as [NSView] {
            addSubview(view)
        }
        // Standard outlets: AppKit then draws the name in the right colour on a selected row.
        imageView = iconView
        textField = nameField
        updateTints()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Filling in

    /// Shows `item`. `showsFolderArrow` is true in column panes, where a folder's row ends in an arrow.
    /// `showsThumbnail`: Finder's "Show icon preview" for the view the row is in.
    /// `showsCloudMark`: false in the places that are searches (Recents, Shared, a tag, a search), where
    /// Finder's rows carry no cloud mark (seen side by side in Recents, 2026-11-25).
    /// `dimmed`: the item cannot be selected here (a file in the folder dialog); it is drawn as a hidden
    /// file is.
    public func show(_ item: FileItem, metrics: FileRowMetrics, showsFolderArrow: Bool, showsThumbnail: Bool = false,
                     showsCloudMark: Bool = true, dimmed: Bool = false, icons: any IconProviding, tagColors: any TagColorProviding) {
        // A rename in progress is left alone while the cell keeps showing the same item (its size or dates
        // changed); a cell that is given another item has lost its edit.
        let keepsEdit = nameEditor.isEditing && self.item?.url == item.url
        if nameEditor.isEditing, !keepsEdit { nameEditor.cancel() }
        self.item = item
        self.metrics = metrics
        objectValue = item.url as NSURL

        nameField.font = metrics.font
        isDimmed = item.isHidden || dimmed
        if !keepsEdit {
            nameField.stringValue = item.displayName
            nameField.textColor = isDimmed ? .secondaryLabelColor : .labelColor
        }
        iconView.alphaValue = isDimmed ? 0.5 : 1

        let colors = TagDotsView.colors(for: item, using: tagColors)
        tagDots.diameter = metrics.dotDiameter
        tagDots.step = metrics.dotStep
        tagDots.colors = colors
        tagDots.isHidden = colors.isEmpty

        let mark = showsCloudMark ? CloudMark(item.cloud) : nil
        if mark != cloudMark || (mark != nil && cloudView.image == nil) {
            cloudMark = mark
            cloudView.image = mark.flatMap { NSImage(systemSymbolName: $0.symbolName, accessibilityDescription: $0.spokenName) }
        }
        cloudView.isHidden = mark == nil

        folderArrow.isHidden = !(showsFolderArrow && (item.isFolder || item.linksToFolder))
        keepsArrowRoom = showsFolderArrow
        if arrowPointSize != metrics.arrowPointSize {
            arrowPointSize = metrics.arrowPointSize
            folderArrow.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: arrowPointSize, weight: .bold)
        }

        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        // In a row Finder shows a font as its type's icon; the picture of its letters is for large icons
        // (seen side by side in /System/Library/Fonts, 2026-11-25).
        let previews = showsThumbnail && !(item.contentType?.conforms(to: .font) ?? false)
        iconLoader.load(item, pointSize: metrics.iconSize, scale: scale, from: icons, thumbnail: previews) { [weak self] image in
            self?.iconView.image = image
        }
        needsLayout = true
    }

    /// The width a row needs to show `name` in full, with every mark the item has.
    public static func fittingWidth(for item: FileItem, metrics: FileRowMetrics, showsFolderArrow: Bool,
                                    showsCloudMark: Bool = true, tagColors: any TagColorProviding) -> CGFloat {
        let text = (item.displayName as NSString).size(withAttributes: [.font: metrics.font]).width
        var width = metrics.leadingPadding + metrics.iconSize + metrics.iconGap + text.rounded(.up) + metrics.trailingPadding
        // A label keeps two points clear on each side of its text.
        width += 4
        let dots = TagDotsView.colors(for: item, using: tagColors).count
        if dots > 0 { width += metrics.markGap + metrics.dotDiameter + CGFloat(dots - 1) * metrics.dotStep }
        if showsCloudMark, CloudMark(item.cloud) != nil { width += metrics.markGap + metrics.cloudSize }
        // In a column the arrow's room is kept on every row (see `layout`).
        if showsFolderArrow { width += metrics.markGap + metrics.arrowWidth }
        return width
    }

    // MARK: Layout

    public override func layout() {
        super.layout()
        let height = bounds.height
        var right = bounds.maxX - metrics.trailingPadding
        func place(_ view: NSView, width: CGFloat, height viewHeight: CGFloat, gap: CGFloat? = nil) {
            right -= width
            view.frame = NSRect(x: right, y: ((height - viewHeight) / 2).rounded(), width: width, height: viewHeight)
            right -= gap ?? metrics.markGap
        }
        // No gap after the arrow: its box already holds the space Finder leaves before it.
        if !folderArrow.isHidden {
            place(folderArrow, width: metrics.arrowWidth, height: metrics.iconSize, gap: 0)
            // Finder's arrow stands half a point higher and half a point further left than the box's middle
            // (measured pixel by pixel in a column, 2026-11-26); the name and the marks before it end half a
            // point sooner with it, which is also the room Finder's name has (see `FinderTruncation`).
            folderArrow.frame = folderArrow.frame.offsetBy(dx: -0.5, dy: 0.5)
            right -= 0.5
        } else if keepsArrowRoom {
            // In a column a file's name ends where a folder's does, before the arrow's place, as in Finder.
            right -= metrics.arrowWidth + 0.5
        }
        if !progressIndicator.isHidden { place(progressIndicator, width: 48, height: 12) }
        if !cloudView.isHidden { place(cloudView, width: metrics.cloudSize, height: metrics.cloudSize) }
        if !tagDots.isHidden { place(tagDots, width: tagDots.fittingWidth, height: metrics.dotDiameter + 2) }

        // In a column Finder's icon stands half a point above the row's middle; in the list, in it (measured
        // pixel by pixel at 17-point text, 2026-11-26: 2.5 points under a column row's top, 2 under a list
        // row's).
        let raise: CGFloat = metrics.kind == .column ? 0.5 : 0
        iconView.frame = NSRect(x: metrics.leadingPadding, y: ((height - metrics.iconSize) / 2).rounded() + raise,
                                width: metrics.iconSize, height: metrics.iconSize)
        let nameX = iconView.frame.maxX + metrics.iconGap
        let lineHeight = (nameField.cell?.cellSize.height ?? metrics.textSize + 3).rounded(.up)
        // One point above the middle: where Finder's names sit in a row (measured in both views).
        nameField.frame = NSRect(x: nameX, y: ((height - lineHeight) / 2).rounded() + 1,
                                 width: max(0, right - nameX), height: lineHeight)
        // A name too long for its row is cut as Finder cuts it (`FinderTruncation`), not as the field would.
        if let item, !nameEditor.isEditing {
            let full = item.displayName
            // (A label keeps 2 points clear at each side of its text.)
            let shown = FinderTruncation.middle(full, font: nameField.font ?? metrics.font, room: nameField.frame.width - 4)
            if nameField.stringValue != shown { nameField.stringValue = shown }
            nameField.toolTip = shown == full ? nil : full
            // VoiceOver reads the whole name, not the cut one shown.
            nameField.setAccessibilityValue(full)
        }
    }

    // MARK: Colours

    /// The arrow and the cloud mark are grey on a plain row and take the selection's text colour on a
    /// selected one.
    public override var backgroundStyle: NSView.BackgroundStyle {
        didSet { updateTints() }
    }

    private func updateTints() {
        let emphasized = backgroundStyle == .emphasized
        // Finder's arrow is as grey as the values of a list row (measured: the secondary label colour).
        folderArrow.contentTintColor = emphasized ? .alternateSelectedControlTextColor : .secondaryLabelColor
        cloudView.contentTintColor = emphasized ? .alternateSelectedControlTextColor : .secondaryLabelColor
        tagDots.ringColor = emphasized ? .selectedContentBackgroundColor : .textBackgroundColor
    }

    // MARK: Reuse

    /// A cell that leaves its table stops waiting for an icon: only rows on screen load icons.
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { iconLoader.cancel() }
    }

    public override func prepareForReuse() {
        super.prepareForReuse()
        iconLoader.cancel()
    }

    /// True while the item's own icon is still being read.
    var isLoadingIcon: Bool { iconLoader.isLoading }
}


/// How Finder cuts a name too long for its row, worked out from 23 names cut in a Finder column (2026-11-26):
/// of every rule tried, only this one gave all 23 letter for letter. The start of the name gets the longest
/// part that fits in half of the room beside the ellipsis, and the end gets all the rest
/// ("_AppInten…framework", "_Composi….framework"). The text field's own middle cut kept a letter more at
/// one end now and then. (The rule gives all 23 names with a room of 176.25 to 176.75 points; the name
/// field in that column has 176.5 points of text.)
nonisolated enum FinderTruncation {
    static let ellipsis = "…"
    /// How much less room Finder's cut works with than the field's text has.
    static let finderRoomShortfall: CGFloat = 0

    static func middle(_ name: String, font: NSFont, room fieldRoom: CGFloat) -> String {
        func width(_ text: String) -> CGFloat {
            (text as NSString).size(withAttributes: [.font: font]).width
        }
        guard fieldRoom > 0, width(name) > fieldRoom else { return name }
        let room = fieldRoom - finderRoomShortfall
        let characters = Array(name)
        let mark = width(ellipsis)
        let available = room
        let half = (available - mark) / 2
        var start = 0
        while start < characters.count, width(String(characters[0...start])) <= half { start += 1 }
        let left = available - mark - width(String(characters[0..<start]))
        var end = 0
        while end < characters.count - start, width(String(characters[(characters.count - end - 1)...])) <= left { end += 1 }
        return String(characters[0..<start]) + ellipsis + String(characters[(characters.count - end)...])
    }
}
