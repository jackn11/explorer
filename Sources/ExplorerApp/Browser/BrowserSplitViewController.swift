import AppKit

/// The split view of a browser window: sidebar, file view, preview pane. A subclass only so that the
/// window controller hears when the user shows or hides a pane with AppKit's own commands
/// (`toggleSidebar:` from the View menu or a toolbar button, `toggleInspector:`).
final class BrowserSplitViewController: NSSplitViewController {
    /// Called after `toggleSidebar:` with whether the sidebar is shown now.
    var onSidebarToggled: ((Bool) -> Void)?
    /// Called after `toggleInspector:` with whether the preview pane is shown now.
    var onInspectorToggled: ((Bool) -> Void)?

    private var sidebarItem: NSSplitViewItem? { splitViewItems.first { $0.behavior == .sidebar } }
    private var inspectorItem: NSSplitViewItem? { splitViewItems.first { $0.behavior == .inspector } }

    override func toggleSidebar(_ sender: Any?) {
        // Read before the call: with an animated collapse the property may not have changed yet when
        // the call returns.
        let wasCollapsed = sidebarItem?.isCollapsed ?? false
        super.toggleSidebar(sender)
        onSidebarToggled?(wasCollapsed)
    }

    override func toggleInspector(_ sender: Any?) {
        let wasCollapsed = inspectorItem?.isCollapsed ?? false
        super.toggleInspector(sender)
        onInspectorToggled?(wasCollapsed)
    }
}

/// Holds the file view inside the split view and swaps it when the view style changes. The file view's
/// view fills the whole item, so that scroll views inside it reach under the toolbar and the bottom bars
/// and are inset by the safe area, as AppKit does for full-size content.
final class ContentContainerViewController: NSViewController {
    private(set) var current: NSViewController?

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 500))
    }

    func show(_ child: NSViewController) {
        if let current {
            current.view.removeFromSuperview()
            current.removeFromParent()
        }
        current = child
        addChild(child)
        child.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(child.view)
        // The item runs under the sidebar (see `BrowserWindowController`): the column strip goes under it
        // too, as Finder's columns do, and keeps its first column clear of it by an inset of its own; every
        // other view starts where the sidebar ends.
        let reachesUnderSidebar = child is ColumnStripViewController
        NSLayoutConstraint.activate([
            child.view.leadingAnchor.constraint(equalTo: reachesUnderSidebar ? view.leadingAnchor : view.safeAreaLayoutGuide.leadingAnchor),
            child.view.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            child.view.topAnchor.constraint(equalTo: view.topAnchor),
            child.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }
}
