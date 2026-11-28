import AppKit
import Quartz

/// The view that draws the preview of one item. `QuickLookPreviewSurface` is the system's preview view;
/// tests that count calls pass a stand-in.
protocol PreviewSurface: AnyObject {
    var view: NSView { get }
    /// The file previewed, or nil for none.
    var item: URL? { get set }
    /// Draws the file again: it has changed on disk (a picture turned, a PDF marked up).
    func refresh()
    /// Lets go of the preview for good. Called once; the surface is not used afterwards.
    func close()
}

/// A `QLPreviewView` in the compact style, the view Finder's preview pane and preview column are made of.
///
/// It does not start playing movies or sound by itself, and it is closed by its owner, not when its
/// window closes: the same view moves between windows' panes when the view style changes. Once closed, a
/// preview view takes no more items, so nothing is passed to it then.
final class QuickLookPreviewSurface: PreviewSurface {
    private let preview: QLPreviewView?
    private let placeholder = NSView()
    private var isClosed = false

    init() {
        preview = QLPreviewView(frame: NSRect(x: 0, y: 0, width: 240, height: 240), style: .compact)
        preview?.autostarts = false
        preview?.shouldCloseWithWindow = false
    }

    var view: NSView { preview ?? placeholder }

    var item: URL? {
        get { (preview?.previewItem as? NSURL) as URL? }
        set {
            guard !isClosed else { return }
            preview?.previewItem = newValue.map { $0 as NSURL }
        }
    }

    func refresh() {
        guard !isClosed, preview?.previewItem != nil else { return }
        preview?.refreshPreviewItem()
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        preview?.close()
    }
}
