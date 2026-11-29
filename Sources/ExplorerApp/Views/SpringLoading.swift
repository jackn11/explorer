import AppKit

/// Spring-loaded folders: a drag that rests on a folder, or is pressed harder on it, opens the folder, so
/// that files can be dragged into folders inside folders, as in Finder.
///
/// The system does the waiting, the pressing and the blinking (`NSSpringLoadingDestination`, with the
/// user's own spring-loading setting and speed). A view of rows only has to say whether a folder is under
/// the pointer and to open it: it keeps one of these, tells it what is under a point (`target`) and how to
/// open that (`open`), and passes the protocol's calls on.
final class SpringLoader {
    /// The folder under a point of the view, as anything that tells one folder from another (a row, a
    /// path); nil when there is none there.
    var target: ((NSPoint) -> AnyHashable?)?
    /// Opens the folder `target` named.
    var open: ((AnyHashable) -> Void)?
    /// The folder the drag is over now.
    private(set) var current: AnyHashable?
    /// Where the pointer was in the window when the drag was last looked at.
    private var pointer: NSPoint?

    /// The drag came in or moved: whether what is under it can be sprung open.
    ///
    /// The wait starts over when the pointer is moved to another folder, or off one. A list that scrolls by
    /// itself under a pointer held still (near its top or its foot) brings other folders under the pointer
    /// without starting the wait over, as in Finder: the folder under the pointer when the wait is over opens.
    /// (Started over at every new row, the wait never ended while the list scrolled.)
    func updated(_ info: any NSDraggingInfo, in view: NSView) -> NSSpringLoadingOptions {
        let location = info.draggingLocation
        let moved = pointer.map { abs($0.x - location.x) > 0.5 || abs($0.y - location.y) > 0.5 } ?? true
        pointer = location
        let folder = target?(view.convert(location, from: nil))
        if folder != current {
            current = folder
            if moved { info.resetSpringLoading() }
        }
        return folder == nil ? [] : .enabled
    }

    /// The wait is over (or the press was hard enough): the folder under the pointer now opens.
    func activated(_ isActive: Bool, _ info: any NSDraggingInfo, in view: NSView) {
        guard isActive else { return }
        if let target { current = target(view.convert(info.draggingLocation, from: nil)) }
        guard let current else { return }
        open?(current)
    }

    func ended() {
        current = nil
        pointer = nil
    }
}

extension FileTableView: NSSpringLoadingDestination {
    public func springLoadingEntered(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions { spring.updated(draggingInfo, in: self) }
    public func springLoadingUpdated(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions { spring.updated(draggingInfo, in: self) }
    public func springLoadingExited(_ draggingInfo: any NSDraggingInfo) { spring.ended() }
    public func springLoadingActivated(_ activated: Bool, draggingInfo: any NSDraggingInfo) { spring.activated(activated, draggingInfo, in: self) }
    public func springLoadingHighlightChanged(_ draggingInfo: any NSDraggingInfo) {}
}

extension FileOutlineView: NSSpringLoadingDestination {
    public func springLoadingEntered(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions { spring.updated(draggingInfo, in: self) }
    public func springLoadingUpdated(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions { spring.updated(draggingInfo, in: self) }
    public func springLoadingExited(_ draggingInfo: any NSDraggingInfo) { spring.ended() }
    public func springLoadingActivated(_ activated: Bool, draggingInfo: any NSDraggingInfo) { spring.activated(activated, draggingInfo, in: self) }
    public func springLoadingHighlightChanged(_ draggingInfo: any NSDraggingInfo) {}
}

extension FileCollectionView: NSSpringLoadingDestination {
    func springLoadingEntered(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions { spring.updated(draggingInfo, in: self) }
    func springLoadingUpdated(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions { spring.updated(draggingInfo, in: self) }
    func springLoadingExited(_ draggingInfo: any NSDraggingInfo) { spring.ended() }
    func springLoadingActivated(_ activated: Bool, draggingInfo: any NSDraggingInfo) { spring.activated(activated, draggingInfo, in: self) }
    func springLoadingHighlightChanged(_ draggingInfo: any NSDraggingInfo) {}
}

extension SidebarOutlineView: NSSpringLoadingDestination {
    func springLoadingEntered(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions { spring.updated(draggingInfo, in: self) }
    func springLoadingUpdated(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions { spring.updated(draggingInfo, in: self) }
    func springLoadingExited(_ draggingInfo: any NSDraggingInfo) { spring.ended() }
    func springLoadingActivated(_ activated: Bool, draggingInfo: any NSDraggingInfo) { spring.activated(activated, draggingInfo, in: self) }
    func springLoadingHighlightChanged(_ draggingInfo: any NSDraggingInfo) {}
}
