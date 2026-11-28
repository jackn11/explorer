import AppKit
import ExplorerCore

/// The words of Finder's status bar. The strings are Finder 27.0's own (`SB_COUNT`, `SB_1ofN`, `SB1` in its
/// `LocalizableMerged.strings`): "12 items", "1 item", "3 of 12 selected", and for a folder the free space
/// of its volume after a comma: "12 items, 120.5 GB available".
public nonisolated enum StatusText {
    /// - Parameters:
    ///   - summary: what the file view holds.
    ///   - available: free space on the folder's volume in bytes; nil for a place that is not a folder, or
    ///     while the figure has not been read yet (the count is then shown alone).
    public static func text(for summary: ContentSummary, available: Int64?) -> String {
        if case .failed = summary.state { return "" }
        let counted: String
        if summary.selectedCount > 0 {
            counted = "\(summary.selectedCount.formatted(.number)) of \(summary.itemCount.formatted(.number)) selected"
        } else if summary.itemCount == 1 {
            counted = "1 item"
        } else {
            counted = "\(summary.itemCount.formatted(.number)) items"
        }
        guard let available else { return counted }
        return "\(counted), \(ByteCountFormatter.string(fromByteCount: available, countStyle: .file)) available"
    }
}

/// The status bar at the bottom of the file view (View > Show Status Bar): how many items the place holds,
/// how many are selected, and for a folder how much space its volume has left.
public final class StatusBarController: NSSplitViewItemAccessoryViewController {
    public static let height: CGFloat = 24

    private let places: SystemPlaces
    private let label = NSTextField(labelWithString: "")
    private var summary = ContentSummary()
    private var folder: URL?
    /// Free space on the volume of `spaceFolder`, once it has been read.
    private var available: Int64?
    private var spaceFolder: URL?
    private var isReading = false
    private var readAgain = false

    /// Finder's icon-size slider at the bar's right end, there in icon view only.
    let sizeSlider = NSSlider(value: 64, minValue: 16, maxValue: 512, target: nil, action: nil)
    /// The slider was moved: the icon size wanted, in points.
    public var onIconSize: ((CGFloat) -> Void)?

    /// The words shown.
    public var text: String { label.stringValue }

    /// Shows the slider at an icon size, or takes it away (nil): only icon view has icons to size.
    public func showIconSize(_ size: CGFloat?) {
        _ = view
        sizeSlider.isHidden = size == nil
        if let size, abs(CGFloat(sizeSlider.doubleValue) - size) >= 0.5 { sizeSlider.doubleValue = Double(size) }
    }

    @objc private func sliderMoved(_ sender: Any?) {
        onIconSize?(CGFloat(sizeSlider.doubleValue.rounded()))
    }

    public init(places: SystemPlaces) {
        self.places = places
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("not used") }

    public override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: Self.height))
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.setAccessibilityIdentifier("statusBarText")
        label.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(label)
        sizeSlider.controlSize = .mini
        sizeSlider.isContinuous = true
        sizeSlider.isHidden = true
        sizeSlider.target = self
        sizeSlider.action = #selector(sliderMoved(_:))
        sizeSlider.setAccessibilityLabel("Icon size")
        sizeSlider.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(sizeSlider)
        NSLayoutConstraint.activate([
            root.heightAnchor.constraint(equalToConstant: Self.height),
            label.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            // The slider stands over the right end of the bar; the words stay in the bar's middle.
            sizeSlider.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            sizeSlider.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            sizeSlider.widthAnchor.constraint(equalToConstant: 72),
        ])
        root.setAccessibilityIdentifier("statusBar")
        view = root
    }

    /// Shows the counts of a place. For a folder the free space of its volume follows as soon as it has
    /// been read (off the main thread); it is read again whenever the counts change, since that is when
    /// the disk changed. Nothing is read while the bar is hidden.
    public func show(_ summary: ContentSummary, in location: Location) {
        let changed = summary != self.summary || location.folderURL != folder
        self.summary = summary
        folder = location.folderURL
        if folder != spaceFolder { available = nil }
        render()
        if changed { refreshAvailableSpace() }
    }

    /// Reads the free space again (also called when the bar is shown after having been hidden).
    public func refreshAvailableSpace() {
        guard !isHidden, let folder else { return }
        guard !isReading else {
            readAgain = true
            return
        }
        isReading = true
        Task { [weak self, places] in
            let space = await places.availableSpace(folder)
            guard let self else { return }
            self.isReading = false
            // The window may show another folder by now: the answer is kept only for the folder asked about.
            if self.folder == folder {
                self.available = space
                self.spaceFolder = folder
                self.render()
            }
            if self.readAgain {
                self.readAgain = false
                self.refreshAvailableSpace()
            }
        }
    }

    private func render() {
        _ = view
        label.stringValue = StatusText.text(for: summary, available: folder == nil || folder != spaceFolder ? nil : available)
    }
}
