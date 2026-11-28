import AppKit

/// The path along the foot of the window: the address bar in the place of Finder's path bar, and of its
/// height.
///
/// The strip is Finder's: 28 points tall, from the sidebar's edge to the window's, flush with the window's
/// foot, a hairline above it (read off a picture of a Finder window, 2026-11-27; an earlier version kept the
/// margins the system gives such a strip, and stood 8 points higher than Finder's). It holds the window's one address bar, and Finder's own path bar (the
/// folders, each to be clicked) for as long as its key is held (`showsFolders`).
public final class AddressBarAccessoryController: NSSplitViewItemAccessoryViewController {
    /// What ties the bar to this strip while it is held here.
    private var holding: [NSLayoutConstraint] = []
    /// The hairline along the strip's top.
    private let line = HairlineView()
    /// Finder's path bar, shown in the strip in place of the address bar while `showsFolders` is true.
    private var folders: NSView?
    private weak var bar: AddressBarView?

    public override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: AddressBarView.bottomHeight))
        root.heightAnchor.constraint(equalToConstant: AddressBarView.bottomHeight).isActive = true
        root.setAccessibilityIdentifier("addressBarAtBottom")
        line.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            line.topAnchor.constraint(equalTo: root.topAnchor),
            line.heightAnchor.constraint(equalToConstant: 1),
        ])
        view = root
        // Edge to edge and flush with the window's foot, as Finder's strip is: none of the margins the
        // system keeps around such a strip by default.
        automaticallyAppliesContentInsets = false
    }

    /// True while `bar` is held here.
    func holds(_ bar: AddressBarView) -> Bool {
        isViewLoaded && bar.superview === view
    }

    /// Takes the bar from wherever it is and holds it, from edge to edge of the strip.
    func hold(_ bar: AddressBarView) {
        _ = view
        self.bar = bar
        guard bar.superview !== view else { return }
        bar.removeFromSuperview()
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar, positioned: .below, relativeTo: line)
        holding = [
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bar.topAnchor.constraint(equalTo: view.topAnchor),
            bar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ]
        NSLayoutConstraint.activate(holding)
        bar.isHidden = showsFolders
    }

    /// Lets the bar go (it is about to stand in the toolbar again).
    func release(_ bar: AddressBarView) {
        NSLayoutConstraint.deactivate(holding)
        holding = []
        bar.isHidden = false
        if isViewLoaded, bar.superview === view { bar.removeFromSuperview() }
        if self.bar === bar { self.bar = nil }
    }

    /// Puts Finder's path bar into the strip, under the address bar and out of sight until `showsFolders`.
    func install(folders: NSViewController) {
        _ = view
        addChild(folders)
        let shown = folders.view
        shown.translatesAutoresizingMaskIntoConstraints = false
        shown.isHidden = !showsFolders
        view.addSubview(shown, positioned: .below, relativeTo: line)
        NSLayoutConstraint.activate([
            shown.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            shown.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            shown.topAnchor.constraint(equalTo: view.topAnchor),
            shown.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        self.folders = shown
    }

    /// True while the strip shows Finder's path bar (the folders on the way, each to be clicked) in place of
    /// the path as text.
    var showsFolders = false {
        didSet {
            guard showsFolders != oldValue else { return }
            folders?.isHidden = !showsFolders
            bar?.isHidden = showsFolders
        }
    }
}

/// A line one pixel thick along the top of its bounds, in the system's colour for such lines.
final class HairlineView: NSView {
    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let thickness = 1 / max(window?.backingScaleFactor ?? 2, 1)
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.minX, y: isFlipped ? bounds.minY : bounds.maxY - thickness, width: bounds.width, height: thickness).fill()
    }

    /// Nothing to press: a click on the line is a click on what is under it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
