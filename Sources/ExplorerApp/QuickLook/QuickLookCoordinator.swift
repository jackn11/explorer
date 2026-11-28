import AppKit
import ExplorerCore
import Quartz

/// Drives the system's Quick Look panel for one window: Space or Command-Y opens it on the selection, the
/// arrow keys keep moving the selection in the file view underneath, and the panel zooms out of the item
/// and back into it.
///
/// The panel is reached only through `services.quickLookPanel`. It keeps plain, unretained pointers to its
/// data source and delegate, so this object takes itself out again when control ends and when its window
/// closes.
public final class QuickLookCoordinator: NSObject, QuickLookComponent {
    private weak var source: (any QuickLookSource)?
    private let panel: any QuickLookPanelPresenting
    /// The items the panel was last told about, in view order. The panel asks for them one at a time; they
    /// must not change between its questions.
    private var items: [URL] = []
    /// True between `beginControl()` and `endControl()`: this window's selection is what the panel shows.
    public private(set) var isControlling = false

    /// - Parameters:
    ///   - source: the window the panel previews for (held weakly: the window owns this object).
    ///   - services: the app's gateway; only its Quick Look panel is used.
    public init(source: any QuickLookSource, services: AppServices) {
        self.source = source
        panel = services.quickLookPanel
        super.init()
    }

    /// Whether the panel is open.
    public var isShowing: Bool { panel.isVisible }

    /// Opens the panel on the selection, or closes it. With nothing selected there is nothing to open.
    public func toggle() {
        if panel.isVisible {
            panel.hide()
        } else if acceptsControl() {
            panel.show()
        }
    }

    /// Finder's Slideshow: the panel over the whole screen, on the selection. With nothing selected there
    /// is nothing to show.
    public func slideshow() {
        guard acceptsControl() else { return }
        panel.showFullScreen()
    }

    /// An open panel follows the selection: it reloads, and stays on the item it was showing when that is
    /// still selected, else shows the first.
    public func selectionDidChange() {
        guard isControlling else { return }
        let showing = items.indices.contains(panel.currentIndex) ? items[panel.currentIndex] : nil
        items = currentItems()
        guard panel.isVisible else { return }
        panel.reloadData()
        panel.currentIndex = showing.flatMap { items.firstIndex(of: $0) } ?? 0
    }

    /// AppKit asks the window in front whether it will drive the panel: yes while something is selected.
    public func acceptsControl() -> Bool {
        !(source?.quickLookItems.isEmpty ?? true)
    }

    /// The panel is this window's from now on.
    public func beginControl() {
        items = currentItems()
        isControlling = true
        panel.setController(self)
    }

    /// The panel goes to another window, or closes.
    public func endControl() {
        guard isControlling else { return }
        isControlling = false
        panel.setController(nil)
        items = []
    }

    /// The window is closing: the panel must not be left pointing at this object.
    public func close() {
        endControl()
    }

    private func currentItems() -> [URL] {
        source?.quickLookItems.map(\.url) ?? []
    }

    private static func url(of item: (any QLPreviewItem)?) -> URL? {
        item?.previewItemURL ?? nil
    }

    /// The arrow keys, which move the selection in the file view.
    private static let arrowKeys: Set<Int> = [NSUpArrowFunctionKey, NSDownArrowFunctionKey, NSLeftArrowFunctionKey, NSRightArrowFunctionKey]

    static func isArrowKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first else { return false }
        return arrowKeys.contains(Int(scalar.value))
    }
}

// The panel's two protocols carry no actor or nullability annotations, so their methods are nonisolated in
// Swift and their parameters implicitly unwrapped. The panel calls them on the main thread;
// `@preconcurrency` lets the main-actor methods below stand in for them, with a check at run time.
extension QuickLookCoordinator: @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    /// How many items the panel shows: the selection as last told to it.
    public func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        items.count
    }

    /// One of those items, as a file URL.
    public func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        guard items.indices.contains(index) else { return nil }
        return items[index] as NSURL
    }

    /// Keys the panel does not use itself. Arrow keys go to the file view, so the selection moves under
    /// the open panel (which then follows it); nothing else is taken.
    public func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard let event, Self.isArrowKey(event), let source else { return false }
        return source.quickLookHandleKey(event)
    }

    /// Where the item is on screen, so the panel zooms out of it and back into it. An empty rectangle
    /// (the item is not visible) makes the panel fade instead.
    public func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
        guard let url = Self.url(of: item), let frame = source?.quickLookFrame(for: url) else { return .zero }
        return frame
    }

    /// The picture the panel fades from: the icon the file view shows for the item.
    public func previewPanel(_ panel: QLPreviewPanel!, transitionImageFor item: (any QLPreviewItem)!,
                             contentRect: UnsafeMutablePointer<NSRect>!) -> Any! {
        guard let url = Self.url(of: item), let image = source?.quickLookIcon(for: url) else { return nil }
        contentRect?.pointee = NSRect(origin: .zero, size: image.size)
        return image
    }
}
