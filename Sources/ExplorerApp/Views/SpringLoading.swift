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

    /// The drag came in or moved: whether what is under it can be sprung open.
    func updated(_ info: any NSDraggingInfo, in view: NSView) -> NSSpringLoadingOptions {
        let folder = target?(view.convert(info.draggingLocation, from: nil))
        if folder != current {
            current = folder
            // Another folder, or none: the wait starts over.
            info.resetSpringLoading()
        }
        return folder == nil ? [] : .enabled
    }

    /// The wait is over (or the press was hard enough): the folder opens.
    func activated(_ isActive: Bool) {
        guard isActive, let current else { return }
        open?(current)
    }

    func ended() {
        current = nil
    }
}

extension FileTableView: NSSpringLoadingDestination {
    public func springLoadingEntered(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions { spring.updated(draggingInfo, in: self) }
    public func springLoadingUpdated(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions { spring.updated(draggingInfo, in: self) }
    public func springLoadingExited(_ draggingInfo: any NSDraggingInfo) { spring.ended() }
    public func springLoadingActivated(_ activated: Bool, draggingInfo: any NSDraggingInfo) { spring.activated(activated) }
    public func springLoadingHighlightChanged(_ draggingInfo: any NSDraggingInfo) {}
}

extension FileOutlineView: NSSpringLoadingDestination {
    public func springLoadingEntered(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions { spring.updated(draggingInfo, in: self) }
    public func springLoadingUpdated(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions { spring.updated(draggingInfo, in: self) }
    public func springLoadingExited(_ draggingInfo: any NSDraggingInfo) { spring.ended() }
    public func springLoadingActivated(_ activated: Bool, draggingInfo: any NSDraggingInfo) { spring.activated(activated) }
    public func springLoadingHighlightChanged(_ draggingInfo: any NSDraggingInfo) {}
}

extension FileCollectionView: NSSpringLoadingDestination {
    func springLoadingEntered(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions { spring.updated(draggingInfo, in: self) }
    func springLoadingUpdated(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions { spring.updated(draggingInfo, in: self) }
    func springLoadingExited(_ draggingInfo: any NSDraggingInfo) { spring.ended() }
    func springLoadingActivated(_ activated: Bool, draggingInfo: any NSDraggingInfo) { spring.activated(activated) }
    func springLoadingHighlightChanged(_ draggingInfo: any NSDraggingInfo) {}
}

extension SidebarOutlineView: NSSpringLoadingDestination {
    func springLoadingEntered(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions { spring.updated(draggingInfo, in: self) }
    func springLoadingUpdated(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions { spring.updated(draggingInfo, in: self) }
    func springLoadingExited(_ draggingInfo: any NSDraggingInfo) { spring.ended() }
    func springLoadingActivated(_ activated: Bool, draggingInfo: any NSDraggingInfo) { spring.activated(activated) }
    func springLoadingHighlightChanged(_ draggingInfo: any NSDraggingInfo) {}
}
