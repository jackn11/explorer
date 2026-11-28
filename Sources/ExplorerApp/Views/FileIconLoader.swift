import AppKit
import ExplorerCore

/// Gets the icon for one place that shows an item (a table cell, an icon view item).
///
/// The icon for the item's type, or the item's own icon when it was loaded before, is handed over at once.
/// The item's own icon is then read off the main thread by the icon provider and handed over when it
/// arrives, unless the place shows another item by then or the load was cancelled. Nothing here reads the
/// disk on the main thread.
public final class FileIconLoader {
    private var task: Task<Void, Never>?
    /// Goes up with every load and every cancel, so an icon that arrives late is recognised and dropped.
    private var generation = 0

    public init() {}

    /// Starts showing `item`'s icon. `show` is called once before this returns (with the cached or the type
    /// icon), and once more if the item's own icon turns out to be another image. Any earlier load is
    /// cancelled first.
    ///
    /// With `thumbnail`, a picture of the file's contents is asked for after that and shown in the icon's
    /// place when the file has one (Finder's "Show icon preview"): a photo shows the photo, a PDF its first
    /// page. Folders, and files without such a picture, keep their icon.
    public func load(_ item: FileItem, pointSize: CGFloat, scale: CGFloat, from icons: any IconProviding,
                     thumbnail: Bool = false, show: @escaping (NSImage) -> Void) {
        cancel()
        let token = generation
        let first = icons.cachedIcon(for: item, pointSize: pointSize, scale: scale) ?? icons.typeIcon(for: item)
        show(first)
        let wantsThumbnail = thumbnail && !item.isDirectory
        task = Task { [weak self] in
            let own = await icons.icon(for: item, pointSize: pointSize, scale: scale)
            guard let self, !Task.isCancelled, self.generation == token else { return }
            if !wantsThumbnail { self.task = nil }
            if let own, own !== first { show(own) }
            guard wantsThumbnail else { return }
            let picture = await icons.thumbnail(for: item, pointSize: CGSize(width: pointSize, height: pointSize), scale: scale)
            guard !Task.isCancelled, self.generation == token else { return }
            self.task = nil
            if let picture { show(picture) }
        }
    }

    /// Gives up the load in progress: its icon is not shown when it arrives.
    public func cancel() {
        generation += 1
        task?.cancel()
        task = nil
    }

    /// True while the item's own icon is still on its way.
    public var isLoading: Bool { task != nil }
}
