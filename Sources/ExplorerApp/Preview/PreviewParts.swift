import AppKit
import CoreText
import ExplorerCore

// The parts of the preview, set out by frame to the numbers read from a Finder window. Nothing in here is
// tied to the window by a constraint, so nothing in here can hold a window or a pane open.

/// Finder's sizes for the preview column, in points.
enum PreviewMetrics {
    /// The room left free beside what the column shows: 10 at the left, 11 at the right.
    static let margins: CGFloat = 21
    /// What the column shows is never wider than this; in a wider column it stands in the middle.
    static let widestContent: CGFloat = 560
    static let top: CGFloat = 10
    /// The picture's box is this share of the pane's height (less `boxLess`)...
    static let boxShare: CGFloat = 0.48
    static let boxLess: CGFloat = 21
    /// ...never lower than this...
    static let leastBox: CGFloat = 188
    /// ...and never higher than its width times this, plus `boxTallestExtra`.
    static let boxTallestShare: CGFloat = 1.25
    static let boxTallestExtra: CGFloat = 14.75
    static let nameGap: CGFloat = 26
    static let nameLine: CGFloat = 20
    /// How far above the name's last line its first one stands, when it has two (measured on Finder's
    /// pixels, 2026-11-26: 43 pixels at two to a point; 22 left the last line half a point low).
    static let nameSecondLine: CGFloat = 21.5
    static let kindGap: CGFloat = 2
    static let kindHeight: CGFloat = 18
    static let headingGap: CGFloat = 6
    static let headingHeight: CGFloat = 18
    static let rowsGap: CGFloat = 4
    static let rowHeight: CGFloat = 22
    static let valueLine: CGFloat = 14
    static let tagsGap: CGFloat = 10
    static let tagsFieldDrop: CGFloat = 23
    static let tagsFieldHeight: CGFloat = 33
    static let bottom: CGFloat = 10
    /// Gallery view's pane (read from a Finder window in gallery view, 2026-11-26): the item's icon and its
    /// distance under the toolbar, where the name starts, and the room between the icon (or the kind, if
    /// lower) and "Information".
    static let galleryIcon: CGFloat = 48
    static let galleryIconTop: CGFloat = 20
    /// Where the name starts in the gallery's pane, from the content's left edge (Finder's frame: 58).
    static let galleryNameLeft: CGFloat = 58
    static let galleryHeadingGap: CGFloat = 11.5
    /// The row of actions under everything.
    static let barHeight: CGFloat = 70
    static let actionSlot: CGFloat = 76
    static let actionHeight: CGFloat = 41
    /// The column is never narrower than this; a window too narrow for it shows it scrolled.
    static let leastWidth: CGFloat = 240

    /// How wide what the column shows is, and where it starts, in a column `width` wide.
    static func content(in width: CGFloat) -> (left: CGFloat, width: CGFloat) {
        let content = max(min(width - margins, widestContent), 0)
        return (((width - content) / 2).rounded(.down), content)
    }

    /// How much room the picture's box takes in a pane `paneHeight` high (toolbar's part included) whose
    /// content is `contentWidth` wide, on a display with `scale` pixels to a point. (The box itself is
    /// that rounded up to a whole point; what follows it stands 26 points under this.)
    static func boxHeight(paneHeight: CGFloat, contentWidth: CGFloat, scale: CGFloat) -> CGFloat {
        let wanted = max(boxShare * (paneHeight - boxLess), leastBox)
        let tallest = boxTallestShare * contentWidth + boxTallestExtra
        let scale = max(scale, 1)
        return (min(wanted, tallest) * scale).rounded() / scale
    }
}

enum PreviewParts {
    /// A thin line, a point thick, in the colour of the system's separators (Finder's lines between the
    /// lines of "Information" and over the row of actions).
    static func line() -> NSBox {
        let line = NSBox()
        line.boxType = .custom
        line.borderWidth = 0
        line.fillColor = .separatorColor
        line.titlePosition = .noTitle
        return line
    }

    /// How wide a label set by frame must be to show its words whole, on one line: what its cell asks for
    /// (the words and the 2 points a label keeps free at each side), up to the next half point.
    ///
    /// Not `intrinsicContentSize`: that is the words alone, without the room at the sides, and a frame of
    /// that width cuts the end of the last letter off ("Information" lost the edge of its "n" and "Tags"
    /// of its "s": seen in pictures compared with Finder's, 2026-11-26).
    static func width(of label: NSTextField) -> CGFloat {
        let wanted = label.cell?.cellSize.width ?? label.intrinsicContentSize.width + 4
        return (wanted * 2).rounded(.up) / 2
    }
}

/// A view whose origin is at its top left, so that what is in it starts at the top.
class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// A label drawn without the system's font smoothing, which thickens strokes a little and leaves the words
/// as wide as they were. Finder draws the name in its preview column so: its "Report.pdf" is 15-point
/// semibold as wide as Explorer's was, with thinner strokes. Drawn unsmoothed, the same font falls on Finder's
/// pixels (measured against Finder's picture, 2026-11-26: a difference of 509 against 52,326 smoothed, the
/// ink 1,623 pixels against Finder's 1,625). Every other line of words in the column is smoothed, in Finder's
/// and in Explorer's.
final class UnsmoothedLabel: NSTextField {
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else {
            super.draw(dirtyRect)
            return
        }
        context.saveGState()
        defer { context.restoreGState() }
        context.setShouldSmoothFonts(false)
        super.draw(dirtyRect)
    }
}

/// The preview's scroll view. It scrolls up and down itself and hands sideways gestures on, so that two
/// fingers moved sideways over the preview scroll the columns beside it, as over a column.
final class PreviewScrollView: NSScrollView {
    var sideways: ((NSEvent) -> Void)?
    /// A gesture goes one way from start to finish, the glide after the fingers lift included.
    private var gestureIsSideways = false
    /// How many wheel events were handed on (for tests: a scroll view does not move for an event made in
    /// code while its window is not on a screen).
    private(set) var eventsHandedOn = 0

    override func scrollWheel(with event: NSEvent) {
        let startsGesture = event.phase.contains(.began) || (event.phase.isEmpty && event.momentumPhase.isEmpty)
        if startsGesture {
            gestureIsSideways = sideways != nil && ColumnPaneScrollView.isMostlySideways(deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY)
        }
        if gestureIsSideways, let sideways {
            eventsHandedOn += 1
            sideways(event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

/// The box the preview is drawn in. What is in it is set out by frame, to the box's own size, and is never
/// asked how large it would like to be: the system's preview view has wishes of its own (as high as a page
/// for a PDF), and with constraints between it and the pane those reached the window, which then could not
/// be made lower.
final class PreviewBox: NSView {
    /// The preview view.
    var content: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            guard let content else { return }
            content.translatesAutoresizingMaskIntoConstraints = true
            content.autoresizingMask = []
            addSubview(content, positioned: .below, relativeTo: subviews.first)
            needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        for view in subviews where view.frame != bounds {
            view.frame = bounds
        }
    }
}

/// Everything above the row of actions: the picture's box, the name, the kind and size, "Information" with
/// its lines, "Tags". It is the document of the preview's scroll view, as high as what it holds.
final class PreviewContentView: FlippedView {
    let box = PreviewBox()
    /// The item's name. It stands on one line, or on two when it is too long for one: as many whole words
    /// as fit on the first, the rest on the second, cut in its middle when that is too long as well (as
    /// Finder writes a long name).
    var name = "" {
        didSet {
            guard name != oldValue else { return }
            needsLayout = true
        }
    }
    /// The name's only line, or its second one.
    let nameLabel: NSTextField = UnsmoothedLabel(labelWithString: "")
    /// The name's first line when it has two.
    let nameFirstLine: NSTextField = UnsmoothedLabel(labelWithString: "")
    /// Where the name stands (both lines), in this view.
    private(set) var nameFrame = NSRect.zero
    /// Beside the name of a file that is only in iCloud, as in Finder: a click fetches it.
    let downloadButton = NSButton()
    let kindLabel = NSTextField(labelWithString: "")
    let informationLabel = NSTextField(labelWithString: "Information")
    /// "Show More" / "Show Less": the words...
    let toggleLabel = NSTextField(labelWithString: "Show More")
    /// ...and what is clicked (it draws nothing itself, so the words stand exactly where a line's value ends).
    let toggle = NSButton(title: "Show More", target: nil, action: nil)
    let tagsLabel = NSTextField(labelWithString: "Tags")
    let tags = PreviewTagsView()
    /// In gallery view the item is large in the middle of the window, and the preview pane shows its icon
    /// small at the left of the name instead of the picture's box (Finder's gallery view, 2026-11-26).
    let headerIcon = DisplayImageView()
    /// True for the gallery's form: the icon beside the name, no picture's box.
    var isGalleryForm = false {
        didSet {
            guard isGalleryForm != oldValue else { return }
            box.isHidden = isGalleryForm
            headerIcon.isHidden = !isGalleryForm
            // The kind under the name is dimmer in Finder's gallery pane (its brightest pixel 75 on the pane's
            // ground of 37, the secondary colour's 119: the tertiary colour; measured 2026-11-26).
            kindLabel.textColor = isGalleryForm ? .tertiaryLabelColor : .secondaryLabelColor
            needsLayout = true
        }
    }
    private(set) var rows: [PreviewInfoRow] = []
    private var separators: [NSBox] = []
    /// Whether only dates are shown (Created, Modified, Last opened; no further lines): Finder then leaves
    /// a point more above "Tags".
    var hasOnlyTheDates = true

    static let nameFont = NSFont.systemFont(ofSize: 15, weight: .semibold)
    static let headingFont = NSFont.systemFont(ofSize: 13, weight: .semibold)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        nameLabel.font = Self.nameFont
        nameLabel.lineBreakMode = .byTruncatingMiddle
        // Finder squeezes the letters a little before it cuts a name: its cut line "not fit on one li…rsion
        // (final).txt" stands in 219 points, and needs 225 unsqueezed (measured on its pixels, 2026-11-26;
        // without this Explorer cut "one l…sion").
        nameLabel.allowsDefaultTighteningForTruncation = true
        nameFirstLine.font = Self.nameFont
        nameFirstLine.lineBreakMode = .byClipping
        nameFirstLine.isHidden = true
        downloadButton.image = NSImage(systemSymbolName: "icloud.and.arrow.down", accessibilityDescription: "Download")
        downloadButton.isBordered = false
        downloadButton.imagePosition = .imageOnly
        downloadButton.contentTintColor = .secondaryLabelColor
        downloadButton.toolTip = "Download from iCloud"
        downloadButton.isHidden = true
        kindLabel.font = .systemFont(ofSize: 13)
        kindLabel.textColor = .secondaryLabelColor
        kindLabel.lineBreakMode = .byTruncatingTail
        informationLabel.font = Self.headingFont
        tagsLabel.font = Self.headingFont
        toggleLabel.font = .systemFont(ofSize: 11)
        toggleLabel.textColor = .linkColor
        toggleLabel.alignment = .right
        toggle.isBordered = false
        toggle.isTransparent = true
        toggle.setAccessibilityLabel("Show More")
        headerIcon.imageScaling = .scaleProportionallyUpOrDown
        headerIcon.isHidden = true
        for view in [box, headerIcon, nameFirstLine, nameLabel, downloadButton, kindLabel, informationLabel, toggleLabel, toggle, tagsLabel, tags] as [NSView] {
            addSubview(view)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// The words of the toggle.
    var toggleTitle: String {
        get { toggle.title }
        set {
            toggle.title = newValue
            toggleLabel.stringValue = newValue
            toggle.setAccessibilityLabel(newValue)
        }
    }

    /// Whether the toggle is offered (it is not when there is nothing more to show).
    var showsToggle: Bool {
        get { !toggle.isHidden }
        set {
            toggle.isHidden = !newValue
            toggleLabel.isHidden = !newValue
        }
    }

    /// The lines under "Information", top to bottom.
    func setRows(_ new: [PreviewInfoRow]) {
        guard new.count != rows.count || zip(new, rows).contains(where: { $0 !== $1 }) else { return }
        rows.forEach { $0.removeFromSuperview() }
        separators.forEach { $0.removeFromSuperview() }
        rows = new
        separators = new.dropLast().map { _ in PreviewParts.line() }
        (rows as [NSView] + separators).forEach { addSubview($0) }
        needsLayout = true
    }

    /// A name too long for one line of `width`, on two: as many whole words as fit on the first (a word
    /// longer than the line is broken), the rest for the second.
    static func twoLines(of name: String, width: CGFloat) -> (first: String, rest: String) {
        let text = NSAttributedString(string: name, attributes: [.font: nameFont])
        let typesetter = CTTypesetterCreateWithAttributedString(text)
        let whole = name as NSString
        let count = max(1, min(CTTypesetterSuggestLineBreak(typesetter, 0, Double(max(width, 1))), whole.length))
        // A name with nowhere to break before the line is full is broken by syllables with a hyphen, as
        // Finder breaks it ("_AppIntents_App-" over "Kit.framework" in its gallery's pane, 2026-11-26).
        let before = whole.substring(to: count)
        if count < whole.length, !before.contains(where: { $0.isWhitespace }),
           let hyphenated = hyphenatedBreak(of: whole, before: count, width: width) {
            return (whole.substring(to: hyphenated) + "-", whole.substring(from: hyphenated))
        }
        let first = before.trimmingCharacters(in: .whitespaces)
        let rest = whole.substring(from: count).trimmingCharacters(in: .whitespaces)
        return (first, rest)
    }

    /// Where a word may be broken with a hyphen before `index`, by the system's hyphenation for the user's
    /// language, so that the part before it and the hyphen fit `width`; nil when there is no such place.
    private static func hyphenatedBreak(of name: NSString, before index: Int, width: CGFloat) -> Int? {
        let locale = Locale.current as CFLocale
        guard CFStringIsHyphenationAvailableForLocale(locale) else { return nil }
        var limit = index
        while limit > 1 {
            let found = CFStringGetHyphenationLocationBeforeIndex(name as CFString, limit, CFRange(location: 0, length: name.length), 0, locale, nil)
            guard found != kCFNotFound, found > 0, found < limit else { return nil }
            let part = name.substring(to: found) + "-"
            if (part as NSString).size(withAttributes: [.font: nameFont]).width <= width { return found }
            limit = found
        }
        return nil
    }

    /// Sets everything out for a pane `width` wide whose whole height is `paneHeight`, and returns how high
    /// it all is.
    @discardableResult
    func arrange(width: CGFloat, paneHeight: CGFloat, scale: CGFloat) -> CGFloat {
        let (left, contentWidth) = PreviewMetrics.content(in: width)
        if isGalleryForm { return arrangeGalleryForm(left: left, contentWidth: contentWidth) }
        var y = PreviewMetrics.top
        if !box.isHidden {
            let height = PreviewMetrics.boxHeight(paneHeight: paneHeight, contentWidth: contentWidth, scale: scale)
            box.frame = NSRect(x: left, y: y, width: contentWidth, height: height.rounded(.up))
            y += height + PreviewMetrics.nameGap
        }
        // Where labels stand: the words of a label of Finder's start a point nearer its frame's edge than
        // AppKit's own labels' do, and sit a point lower. So each label here is set a point further left
        // and a point lower than Finder's frame for it; the words then fall on the same pixels.
        let labelX = left - 2
        // The name. A name too long for one line takes a second one upwards, into the room under the
        // picture: what follows keeps its place.
        let cloud: CGFloat = downloadButton.isHidden ? 0 : 22
        let nameWidth = max(contentWidth + 4 - cloud, 20)
        let whole = (name as NSString).size(withAttributes: [.font: Self.nameFont]).width
        var lastLineWidth = whole
        var isCut = false
        if whole <= nameWidth - 4 {
            nameLabel.stringValue = name
            nameFirstLine.isHidden = true
        } else {
            let (first, rest) = Self.twoLines(of: name, width: nameWidth - 4)
            nameFirstLine.stringValue = first
            nameLabel.stringValue = rest
            nameFirstLine.isHidden = false
            let restWidth = (rest as NSString).size(withAttributes: [.font: Self.nameFont]).width
            isCut = restWidth > nameWidth - 4
            lastLineWidth = min(restWidth, nameWidth - 4)
        }
        let lineHeight = nameLabel.intrinsicContentSize.height
        // (In Finder's window the last line of a name on two lines stands half a point higher than a name on
        // one, and a name cut on its second line 2 points higher still: measured on its pixels, 2026-11-26.)
        let lift: CGFloat = nameFirstLine.isHidden ? 0 : (isCut ? 2.5 : 0.5)
        nameLabel.frame = NSRect(x: labelX, y: y + 1 - lift, width: nameWidth, height: lineHeight)
        nameFirstLine.frame = NSRect(x: labelX, y: y + 1 - lift - PreviewMetrics.nameSecondLine, width: nameWidth, height: lineHeight)
        nameFrame = nameFirstLine.isHidden ? nameLabel.frame : nameLabel.frame.union(nameFirstLine.frame)
        nameLabel.toolTip = nameFirstLine.isHidden ? nil : name
        if !downloadButton.isHidden {
            downloadButton.frame = NSRect(x: labelX + 4 + lastLineWidth + 2, y: y + 1 - lift, width: 20, height: 18)
        }
        y += PreviewMetrics.nameLine + PreviewMetrics.kindGap
        kindLabel.frame = NSRect(x: labelX, y: y + 1, width: contentWidth + 4, height: PreviewMetrics.kindHeight - 2)
        y += PreviewMetrics.kindHeight + PreviewMetrics.headingGap
        return arrangeDetails(from: y, left: left, contentWidth: contentWidth)
    }

    /// The gallery's form (read through Accessibility from a Finder window in gallery view, 2026-11-26): the
    /// item's icon, 50 points, `galleryIconTop` under the toolbar a point left of the content; the name, on
    /// one line or two, 58 points into the content, and the kind under it a point further left, as a block
    /// in the middle of the icon's height; "Information" and what follows 11.5 points under whichever ends
    /// lower. (Each label is set a point left of and a point under Finder's frame for it, as in `arrange`.)
    private func arrangeGalleryForm(left: CGFloat, contentWidth: CGFloat) -> CGFloat {
        // (Finder's image view is 50 points a point left of the content; the icon in it is drawn at 48 in its
        // middle, measured on its pixels: the same as an icon of 48 at the content's edge.)
        let iconSide = PreviewMetrics.galleryIcon
        headerIcon.frame = NSRect(x: left, y: PreviewMetrics.galleryIconTop, width: iconSide, height: iconSide)
        let nameX = left + PreviewMetrics.galleryNameLeft - 1
        let nameWidth = max(contentWidth - PreviewMetrics.galleryNameLeft + 2, 24)
        let textWidth = nameWidth - 4
        let whole = (name as NSString).size(withAttributes: [.font: Self.nameFont]).width
        if whole <= textWidth {
            nameLabel.stringValue = name
            nameFirstLine.isHidden = true
        } else {
            let (first, rest) = Self.twoLines(of: name, width: textWidth)
            nameFirstLine.stringValue = first
            nameLabel.stringValue = rest
            nameFirstLine.isHidden = false
        }
        let lines: CGFloat = nameFirstLine.isHidden ? 1 : 2
        // Finder's frames: a name of two lines is 22 points higher than one of one; the kind 2 under it,
        // 18 high. The block stands half a point under the icon's middle.
        let blockHeight = PreviewMetrics.nameLine + (lines - 1) * 22 + PreviewMetrics.kindGap + PreviewMetrics.kindHeight
        let blockTop = headerIcon.frame.midY - blockHeight / 2 + 0.5
        let slot = blockTop + (lines - 1) * 22
        let lineHeight = nameLabel.intrinsicContentSize.height
        let lift: CGFloat = nameFirstLine.isHidden ? 0 : 0.5
        nameLabel.frame = NSRect(x: nameX, y: slot + 1 - lift, width: nameWidth, height: lineHeight)
        nameFirstLine.frame = NSRect(x: nameX, y: slot + 1 - lift - PreviewMetrics.nameSecondLine, width: nameWidth, height: lineHeight)
        nameFrame = nameFirstLine.isHidden ? nameLabel.frame : nameLabel.frame.union(nameFirstLine.frame)
        nameLabel.toolTip = nameFirstLine.isHidden ? nil : name
        downloadButton.isHidden = true
        let kindTop = slot + PreviewMetrics.nameLine + PreviewMetrics.kindGap
        // (The kind's letters start a point after the name's underscore: at the name's own place, measured on
        // Finder's pixels.)
        kindLabel.frame = NSRect(x: nameX, y: kindTop + 1, width: nameWidth, height: PreviewMetrics.kindHeight - 2)
        let headerBottom = max(headerIcon.frame.maxY, kindTop + PreviewMetrics.kindHeight)
        // (Under the header Finder's pane sets everything a point further right than its preview column
        // does: "Information" and the captions start a point later and the values end a point later.)
        return arrangeDetails(from: headerBottom + PreviewMetrics.galleryHeadingGap, left: left + 1, contentWidth: contentWidth)
    }

    /// "Information" with its lines, then "Tags", from `top` down; returns how high it all is.
    private func arrangeDetails(from top: CGFloat, left: CGFloat, contentWidth: CGFloat) -> CGFloat {
        var y = top
        let labelX = left - 2
        informationLabel.frame = NSRect(x: labelX, y: y + 1, width: min(PreviewParts.width(of: informationLabel), contentWidth + 4),
                                        height: informationLabel.intrinsicContentSize.height)
        // (Right-aligned words end a point later in Finder's labels: the toggle's frame ends 2 points
        // after the content, as the values' frames do.)
        let toggleFrame = NSRect(x: left + contentWidth + 2 - 65, y: y + 3, width: 65, height: 14)
        toggleLabel.frame = toggleFrame
        toggle.frame = toggleFrame.insetBy(dx: 0, dy: -3)
        y += PreviewMetrics.headingHeight + PreviewMetrics.rowsGap
        for (index, row) in rows.enumerated() {
            let height = row.height(forWidth: contentWidth)
            row.frame = NSRect(x: left, y: y, width: contentWidth, height: height)
            if index < separators.count {
                separators[index].frame = NSRect(x: left, y: y + height - 1, width: contentWidth, height: 1)
            }
            y += height + 1
        }
        // (After the last line Finder leaves 10 points, and one more when only dates are shown.)
        y += PreviewMetrics.tagsGap - (hasOnlyTheDates ? 0 : 1)
        tagsLabel.frame = NSRect(x: labelX, y: y + 1, width: min(PreviewParts.width(of: tagsLabel), contentWidth + 4),
                                 height: tagsLabel.intrinsicContentSize.height)
        tags.frame = NSRect(x: left, y: y + PreviewMetrics.tagsFieldDrop, width: contentWidth, height: PreviewMetrics.tagsFieldHeight)
        return y + PreviewMetrics.tagsFieldDrop + PreviewMetrics.tagsFieldHeight + PreviewMetrics.bottom
    }
}

/// One line of the preview's "Information": a caption at the left and a value at the right, as in Finder's
/// preview column. A date is written in the longest form that fits beside its caption, and "--" when it is
/// not known; other words that do not fit go on to further lines, and the line grows with them.
final class PreviewInfoRow: FlippedView {
    static let gap: CGFloat = 6

    let captionLabel: NSTextField
    let valueLabel = NSTextField(wrappingLabelWithString: PreviewViewController.unknown)

    /// The date the line shows, or nil when it is not known.
    var date: Date? {
        didSet {
            guard date != oldValue else { return }
            fit()
        }
    }

    /// Words the line shows in place of a date ("1600 × 1200", "sRGB"); nil for a line of a date.
    var text: String? {
        didSet {
            guard text != oldValue else { return }
            fit()
            superview?.needsLayout = true
        }
    }

    /// The forms a date can take, longest first: "Thursday, September 3, 2026 at 3:34 AM",
    /// "September 3, 2026 at 3:34 AM", "Sep 3, 2026 at 3:34 AM", "9/3/26, 3:34 AM", "9/3/26".
    private static let forms: [DateFormatter] = [
        (DateFormatter.Style.full, DateFormatter.Style.short), (.long, .short), (.medium, .short), (.short, .short), (.short, .none),
    ].map { date, time in
        let formatter = DateFormatter()
        formatter.dateStyle = date
        formatter.timeStyle = time
        return formatter
    }

    /// Today and yesterday by those words, as Finder's lines write them: "Today, 9:39 PM".
    private static let relative: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    static let font = NSFont.systemFont(ofSize: 11, weight: .medium)

    init(caption: String) {
        captionLabel = NSTextField(labelWithString: caption)
        super.init(frame: NSRect(x: 0, y: 0, width: 220, height: PreviewMetrics.rowHeight))
        captionLabel.font = Self.font
        captionLabel.textColor = .secondaryLabelColor
        valueLabel.font = Self.font
        valueLabel.textColor = .labelColor
        valueLabel.alignment = .right
        valueLabel.isSelectable = false
        addSubview(captionLabel)
        addSubview(valueLabel)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// A line for one of the system's values.
    convenience init(line: PreviewDetails.Line) {
        self.init(caption: line.caption)
        show(line.value)
    }

    func show(_ value: PreviewDetails.Line.Value) {
        switch value {
        case .text(let words):
            date = nil
            text = words
        case .date(let day):
            text = nil
            date = day
        }
    }

    /// What the line shows now.
    var shownText: String { valueLabel.stringValue }

    /// The longest form of `date` no wider than `width` in the value's font; the shortest when none fits.
    /// Today and yesterday are written by those words.
    static func text(for date: Date?, width: CGFloat, font: NSFont) -> String {
        guard let date else { return PreviewViewController.unknown }
        func fits(_ text: String) -> Bool {
            (text as NSString).size(withAttributes: [.font: font]).width.rounded(.up) <= width
        }
        // "Today, 9:39 PM" where the plain short form would be "11/25/26, 9:39 PM".
        let byWord = relative.string(from: date)
        if byWord != forms[3].string(from: date), fits(byWord) { return byWord }
        var last = PreviewViewController.unknown
        for formatter in forms {
            last = formatter.string(from: date)
            if fits(last) { return last }
        }
        return last
    }

    /// Where the caption ends and how much room the value has, in a line `width` wide.
    private func room(in width: CGFloat) -> (captionWidth: CGFloat, valueX: CGFloat, valueWidth: CGFloat) {
        // (The caption's words and a point: where Finder's values start was read with this number. The
        // caption's own label is wider, see `fit`.)
        let caption = (captionLabel.intrinsicContentSize.width + 1).rounded(.up)
        // The caption's label starts a point before the line's edge, and the value's ends 2 points after
        // it: the value's words then end where Finder's do, half a point before the line's edge.
        let valueX = -1 + caption + 1 + Self.gap
        return (caption, valueX, max(width + 2 - valueX, 0))
    }

    /// How high the value is in `room`: a line, or as many as its words need.
    private func valueHeight(in room: CGFloat) -> CGFloat {
        guard text != nil else { return PreviewMetrics.valueLine }
        let natural = valueLabel.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: room, height: 10_000)).height ?? PreviewMetrics.valueLine
        return max(1, (natural / PreviewMetrics.valueLine).rounded()) * PreviewMetrics.valueLine
    }

    /// How high the line is when it is `width` wide: 22 points for one line of words, 14 more for each
    /// further one.
    func height(forWidth width: CGFloat) -> CGFloat {
        PreviewMetrics.rowHeight - PreviewMetrics.valueLine + valueHeight(in: room(in: width).valueWidth)
    }

    override func layout() {
        super.layout()
        fit()
    }

    private func fit() {
        let (captionWidth, valueX, valueWidth) = room(in: bounds.width)
        // (As wide as its words need with the room a label keeps at its sides: it ends in the gap before
        // the value, 3 points before the value's label starts.)
        captionLabel.frame = NSRect(x: -2, y: 3, width: min(max(captionWidth, PreviewParts.width(of: captionLabel)), max(valueX - 1, captionWidth)),
                                    height: PreviewMetrics.valueLine)
        // A label keeps 2 points free at each side of its words.
        // (Set only when it changes: giving a label its words again would ask for another layout.)
        let words = text ?? Self.text(for: date, width: valueWidth - 4, font: Self.font)
        if valueLabel.stringValue != words { valueLabel.stringValue = words }
        valueLabel.maximumNumberOfLines = text == nil ? 1 : 0
        valueLabel.frame = NSRect(x: valueX, y: 3, width: valueWidth, height: valueHeight(in: valueWidth))
        setAccessibilityLabel(captionLabel.stringValue)
        setAccessibilityValue(valueLabel.stringValue)
    }
}

/// The item's tags under "Tags", as Finder shows them: each a small coloured tablet with its name, and
/// "Add Tags…" where there are none. A click turns them into a field to add to and take from; Return (or
/// leaving the field) hands what it holds to `onChange`.
final class PreviewTagsView: FlippedView, NSTokenFieldDelegate {
    struct Tag: Equatable {
        var name: String
        var labelNumber: Int
    }

    var shown: [Tag] = [] {
        didSet {
            guard shown != oldValue else { return }
            if !isEditing { field.objectValue = shown.map(\.name) }
            placeholder.isHidden = !shown.isEmpty || isEditing
            needsDisplay = true
        }
    }

    /// The names the field held when editing ended.
    var onChange: (([String]) -> Void)?
    let field = NSTokenField()
    let placeholder = NSTextField(labelWithString: "Add Tags…")
    private(set) var isEditing = false
    /// Whether the field paints the list's ground behind itself (the preview does; the Info window's field
    /// stands on the window's own ground, in a thin frame the window draws).
    var drawsGround = true {
        didSet { needsDisplay = true }
    }

    /// Where "Add Tags…" starts in the field.
    var placeholderOrigin = NSPoint.zero {
        didSet { needsLayout = true }
    }

    static let font = NSFont.systemFont(ofSize: 11)
    static let tabletHeight: CGFloat = 14
    static let tabletPadding: CGFloat = 4.45
    static let tabletGap: CGFloat = 2

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        placeholder.font = .systemFont(ofSize: 13)
        placeholder.textColor = .tertiaryLabelColor
        addSubview(placeholder)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 12)
        field.placeholderString = "Add Tags…"
        field.delegate = self
        field.isHidden = true
        field.setAccessibilityLabel("Tags")
        addSubview(field)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Tags")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        placeholder.frame = NSRect(x: placeholderOrigin.x, y: placeholderOrigin.y, width: bounds.width - placeholderOrigin.x, height: 16)
        field.frame = NSRect(x: -1, y: 0, width: bounds.width + 2, height: bounds.height)
    }

    /// Where each tag's tablet stands, left to right, on as many lines as they need.
    func tabletFrames() -> [NSRect] {
        var frames: [NSRect] = []
        var x: CGFloat = 1
        var y: CGFloat = 2
        for tag in shown {
            let width = ((tag.name as NSString).size(withAttributes: [.font: Self.font]).width + 2 * Self.tabletPadding).rounded()
            if x > 1, x + width > bounds.width {
                x = 1
                y += Self.tabletHeight + Self.tabletGap
            }
            frames.append(NSRect(x: x, y: y, width: min(width, max(bounds.width - 1, 10)), height: Self.tabletHeight))
            x += width + Self.tabletGap
        }
        return frames
    }

    override func draw(_ dirtyRect: NSRect) {
        // Finder's field has the list's own ground (it shows as a darker box on the gallery's lighter pane,
        // and cannot be told from the column's ground in the preview column; seen 2026-11-26).
        if drawsGround {
            NSColor.controlBackgroundColor.setFill()
            bounds.fill()
        }
        guard !isEditing else { return }
        for (tag, frame) in zip(shown, tabletFrames()) {
            // (Finder's tablets are a shade darker than the tag's dot: its red read (207, 77, 69) where the
            // dot's red is (235, 83, 78). The words are in the label colour on every tablet.)
            let colour = TagPalette.color(forLabelNumber: tag.labelNumber)?.blended(withFraction: 0.12, of: .black)
            (colour ?? NSColor.labelColor.withAlphaComponent(0.1)).setFill()
            NSBezierPath(roundedRect: frame, xRadius: 3, yRadius: 3).fill()
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            let words = NSAttributedString(string: tag.name, attributes: [
                .font: Self.font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
            ])
            let size = words.size()
            words.draw(in: NSRect(x: frame.minX + Self.tabletPadding, y: frame.midY - size.height / 2, width: frame.width - 2 * Self.tabletPadding + 1, height: size.height))
        }
    }

    override func mouseDown(with event: NSEvent) {
        beginEditing()
    }

    /// The tablets give way to the field, which takes the keyboard.
    func beginEditing() {
        guard !isEditing else { return }
        isEditing = true
        field.objectValue = shown.map(\.name)
        field.isHidden = false
        placeholder.isHidden = true
        needsDisplay = true
        window?.makeFirstResponder(field)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard isEditing else { return }
        isEditing = false
        field.isHidden = true
        placeholder.isHidden = !shown.isEmpty
        needsDisplay = true
        onChange?(BrowserWindowController.tagNames(in: field.objectValue))
    }
}

/// One of the actions under the preview: a symbol over a word, as Finder's (read from its picture: the
/// symbol 14 points high, 2 under the button's top; the word in 11 points with its baseline 37 under it;
/// both in the middle). The button itself draws nothing; it takes the click.
final class PreviewActionButton: NSButton {
    static let titleFont = NSFont.systemFont(ofSize: 11)
    private let icon = DisplayImageView()
    /// The word under the symbol.
    let label = NSTextField(labelWithString: "")

    convenience init(title: String, symbol: String) {
        self.init(title: title, target: nil, action: nil)
        isBordered = false
        isTransparent = true
        setButtonType(.momentaryChange)
        let configuration = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?.withSymbolConfiguration(configuration)
        icon.imageScaling = .scaleNone
        icon.contentTintColor = .secondaryLabelColor
        label.stringValue = title
        label.font = Self.titleFont
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        addSubview(icon)
        addSubview(label)
        setAccessibilityLabel(title)
    }

    /// As wide as its word (with Finder's room beside it) and as high as Finder's.
    var wantedSize: NSSize {
        let words = (title as NSString).size(withAttributes: [.font: Self.titleFont]).width
        return NSSize(width: max((words + 6.5).rounded(), 30), height: PreviewMetrics.actionHeight)
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 18)
        label.frame = NSRect(x: -10, y: 26, width: bounds.width + 20, height: 14)
    }

    // The symbol and the word are for looking at: a click on them is a click on the button.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) {
        // Dimmed while it is held down, as Finder's.
        icon.alphaValue = 0.5
        label.alphaValue = 0.5
        super.mouseDown(with: event)
        icon.alphaValue = 1
        label.alphaValue = 1
    }
}

/// The row of actions at the bottom of the preview: up to two actions and "More…", each in the middle of a
/// slot 76 points wide, the slots together in the middle of the pane. A thin line stands over the row while
/// there is more above it than the pane can show.
final class PreviewActionsBar: FlippedView {
    let line = PreviewParts.line()
    private(set) var buttons: [PreviewActionButton] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        line.isHidden = true
        addSubview(line)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func setButtons(_ new: [PreviewActionButton]) {
        buttons.forEach { $0.removeFromSuperview() }
        buttons = new
        new.forEach { addSubview($0) }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        line.frame = NSRect(x: 0, y: -0.5, width: bounds.width, height: 1)
        let slot = PreviewMetrics.actionSlot
        var x = ((bounds.width - slot * CGFloat(buttons.count)) / 2 * 2).rounded() / 2
        for button in buttons {
            let size = button.wantedSize
            button.frame = NSRect(x: x + ((slot - size.width) / 2 * 2).rounded() / 2, y: ((PreviewMetrics.barHeight - size.height) / 2).rounded(.up), width: size.width,
                                  height: size.height)
            x += slot
        }
    }
}
