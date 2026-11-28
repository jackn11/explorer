import AppKit
import ExplorerCore
import ExplorerSystem
import UniformTypeIdentifiers

/// The icons file views show: the icon of a file's type at once, the file's own icon and a thumbnail of its
/// contents read off the main thread and kept in a cache.
///
/// The cache holds what was last loaded for a file at one size. An entry is dropped when the file's
/// modification date is no longer the one it was loaded for, and the whole cache is emptied when macOS
/// reports memory pressure and when the app's appearance changes (an application's icon differs between
/// the light and the dark appearance; macOS has no notification of its own for the icon style).
public final class SystemIcons: IconProviding {
    /// One cached picture, or the knowledge that the file has none (`image` nil: a file without a
    /// thumbnail is not asked about again until it changes).
    private final class Entry {
        let image: NSImage?
        let modified: Date?

        init(image: NSImage?, modified: Date?) {
            self.image = image
            self.modified = modified
        }
    }

    private let loader: any FileIconLoading
    private let thumbnails: any ThumbnailLoading
    private let folderIcons: (any ThumbnailLoading)?
    private let notifications: NotificationCenter
    private let cache = NSCache<NSString, Entry>()
    /// The icon of each type asked for so far, by type identifier. A few dozen small images at most.
    private var typeIcons: [String: NSImage] = [:]
    private var pressureObserver: (any NSObjectProtocol)?
    private var appearanceObservation: NSKeyValueObservation?
    /// Kept alive so memory pressure reaches `notifications` (nil when the caller posts warnings itself).
    private let pressureMonitor: MemoryPressureMonitor?

    /// How many times the cache has been emptied; tests read it.
    private(set) var emptyCount = 0

    /// Creates the icon provider.
    ///
    /// - Parameters:
    ///   - loader: reads a file's own icon (`IconLoader()` in the app).
    ///   - thumbnails: makes thumbnails (`ThumbnailLoader()` in the app).
    ///   - folderIcons: draws a folder's icon knowing whether it holds anything (`ThumbnailLoader.icons()`
    ///     in the app); nil, or no answer from it, and the folder's icon comes from `loader`.
    ///   - notifications: where memory-pressure warnings are posted (`MemoryPressureMonitor.didReceiveWarning`).
    ///   - watchesMemoryPressure: whether to start the system's memory-pressure signal and post it to
    ///     `notifications`. Tests post the notification themselves.
    ///   - costLimit: the most bytes of pictures the cache keeps.
    public init(loader: any FileIconLoading = IconLoader(), thumbnails: any ThumbnailLoading = ThumbnailLoader(),
                folderIcons: (any ThumbnailLoading)? = ThumbnailLoader.icons(),
                notifications: NotificationCenter = .default, watchesMemoryPressure: Bool = true,
                costLimit: Int = 96 * 1024 * 1024) {
        self.loader = loader
        self.thumbnails = thumbnails
        self.folderIcons = folderIcons
        self.notifications = notifications
        pressureMonitor = watchesMemoryPressure ? MemoryPressureMonitor(center: notifications) : nil
        cache.totalCostLimit = costLimit
        pressureObserver = notifications.addObserver(forName: MemoryPressureMonitor.didReceiveWarning, object: nil,
                                                     queue: .main) { [weak self] _ in
            // Posted on the main thread, which is where this object lives.
            MainActor.assumeIsolated { self?.removeAll() }
        }
        // The app's appearance changes on the main thread (the user switches between light and dark, or
        // the app sets its own); should it ever be reported from another thread, the main actor is asked.
        appearanceObservation = NSApplication.shared.observe(\.effectiveAppearance) { [weak self] _, _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.removeAll() }
            } else {
                Task { @MainActor in self?.removeAll() }
            }
        }
    }

    isolated deinit {
        if let pressureObserver {
            notifications.removeObserver(pressureObserver)
        }
        appearanceObservation?.invalidate()
    }

    /// Forgets every icon and thumbnail loaded so far.
    public func removeAll() {
        cache.removeAllObjects()
        emptyCount += 1
    }

    // MARK: IconProviding

    /// The icon of the item's type, from `NSWorkspace.shared.icon(for:)`: a folder's for folders, the
    /// content type's for files. Applications and volumes have no telling type icon (every application
    /// would look the same), so for them this is only what shows until `icon(for:)` has read their own.
    /// Decided from the item's attributes alone: the file itself is not looked at.
    public func typeIcon(for item: FileItem) -> NSImage {
        let type = Self.iconType(for: item)
        if let known = typeIcons[type.identifier] {
            return known
        }
        let icon = NSWorkspace.shared.icon(for: type)
        typeIcons[type.identifier] = icon
        return icon
    }

    /// The item's own icon if it was loaded before and the file has not changed since, else nil. Never
    /// reads anything.
    public func cachedIcon(for item: FileItem, pointSize: CGFloat, scale: CGFloat) -> NSImage? {
        entry(forKey: iconKey(item, pixels: Self.pixels(pointSize, scale)), item: item)?.image
    }

    /// The item's own icon, `pointSize` points wide and high with `scale` pixels per point, drawn for the
    /// app's appearance: from the cache, else read off the main thread. Nil when it could not be read.
    public func icon(for item: FileItem, pointSize: CGFloat, scale: CGFloat) async -> NSImage? {
        let pixels = Self.pixels(pointSize, scale)
        guard pixels > 0, !Self.isDrawnAsPlainFolder(item), !Self.isDrawnAsUnknown(item) else { return nil }
        let dark = Self.isDark
        let key = iconKey(item, pixels: pixels, dark: dark)
        if let cached = entry(forKey: key, item: item) {
            return cached.image
        }
        // A folder is drawn by the renderer that knows whether it holds anything (Finder's folders have a
        // sheet of paper in them when they do); everything else, and a folder it has no answer for, by the
        // workspace.
        var drawn: CGImage?
        if Self.isDrawnWithItsContents(item), let folderIcons {
            drawn = await folderIcons.thumbnail(forFileAt: item.url, size: CGSize(width: pointSize, height: pointSize), scale: scale)
            if Task.isCancelled { return nil }
        }
        if drawn == nil {
            drawn = await loader.icon(forFileAt: item.url, pixelSize: pixels, dark: dark)
        }
        guard let rendered = drawn else { return nil }
        let image = NSImage(cgImage: rendered, size: NSSize(width: pointSize, height: pointSize))
        store(image, forKey: key, item: item, cost: rendered.bytesPerRow * rendered.height)
        return image
    }

    /// A thumbnail of the item's contents that fits `pointSize`, in its own proportions: from the cache,
    /// else made by the system off the main thread. Nil when the file has none.
    public func thumbnail(for item: FileItem, pointSize: CGSize, scale: CGFloat) async -> NSImage? {
        guard pointSize.width > 0, pointSize.height > 0, scale > 0, !Self.isDrawnAsUnknown(item) else { return nil }
        // A link to a folder has no picture of its contents: Finder's gallery strip shows the link's own icon
        // (a folder with the link's badge), where the system's thumbnail is the target's icon with another
        // arrow (seen pixel by pixel, 2026-11-26).
        if item.linksToFolder { return nil }
        let key = "t|\(Self.base(item))|\(Int((pointSize.width * scale).rounded()))x\(Int((pointSize.height * scale).rounded()))" as NSString
        if let cached = entry(forKey: key, item: item) {
            return cached.image
        }
        guard let rendered = await thumbnails.thumbnail(forFileAt: item.url, size: pointSize, scale: scale) else {
            // No thumbnail. Remembered, so the file is not asked about again until it changes; but a
            // request that was cancelled says nothing about the file.
            if !Task.isCancelled {
                store(nil, forKey: key, item: item, cost: 0)
            }
            return nil
        }
        let image = NSImage(cgImage: rendered, size: NSSize(width: CGFloat(rendered.width) / scale, height: CGFloat(rendered.height) / scale))
        store(image, forKey: key, item: item, cost: rendered.bytesPerRow * rendered.height)
        return image
    }

    // MARK: The cache

    /// Whether the app is drawn dark right now.
    private static var isDark: Bool {
        NSApplication.shared.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    private static func pixels(_ pointSize: CGFloat, _ scale: CGFloat) -> Int {
        Int((pointSize * scale).rounded())
    }

    /// What tells one file from another in the cache: its identity on its volume when the listing gave
    /// one (the entry then survives a move), else its path. The extension is part of it either way,
    /// because a file's icon follows its extension and a rename leaves the identity as it was.
    private static func base(_ item: FileItem) -> String {
        if let identity = item.identity {
            return "\(identity.volume):\(identity.file).\(item.url.pathExtension)"
        }
        return item.url.path
    }

    private func iconKey(_ item: FileItem, pixels: Int, dark: Bool = SystemIcons.isDark) -> NSString {
        "i|\(Self.base(item))|\(pixels)|\(dark ? "d" : "l")" as NSString
    }

    /// The entry under `key`, unless it was loaded for another modification date: that one is dropped.
    private func entry(forKey key: NSString, item: FileItem) -> Entry? {
        guard let entry = cache.object(forKey: key) else { return nil }
        guard entry.modified == item.modified else {
            cache.removeObject(forKey: key)
            return nil
        }
        return entry
    }

    private func store(_ image: NSImage?, forKey key: NSString, item: FileItem, cost: Int) {
        cache.setObject(Entry(image: image, modified: item.modified), forKey: key, cost: cost)
    }

    /// The type whose icon stands for the item until its own icon is read.
    /// True for a folder that has a type of its own without being a package, such as a framework. Finder
    /// draws it as a plain folder (seen in a Finder window on `/System/Library/Frameworks`, 2026-11-25),
    /// while the system's icon for the file is its type's picture (a brick), so that icon is not asked for.
    static func isDrawnAsPlainFolder(_ item: FileItem) -> Bool {
        guard item.isFolder, !item.isVolume, let type = item.contentType else { return false }
        return !type.conforms(to: .folder)
    }

    /// True for an ordinary folder: its icon says whether it holds anything. Not a disk, a package, a
    /// folder with a type of its own (see `isDrawnAsPlainFolder`), nor a link or an alias to a folder
    /// (whose icon carries its arrow, which the workspace draws).
    static func isDrawnWithItsContents(_ item: FileItem) -> Bool {
        item.isFolder && !item.isVolume && !item.isSymbolicLink && !item.isAliasFile && !isDrawnAsPlainFolder(item)
    }

    /// True for a file the system knows nothing about: its type is plain "data", with nothing more telling
    /// from an extension or its contents. Finder draws it as a page with a question mark (seen in a Finder
    /// window on a file without an extension in `/System/Library/Fonts`, 2026-11-25), which is the system's
    /// icon for the type "item". The system's icon for the file itself is a blank page, so that one is not
    /// asked for.
    static func isDrawnAsUnknown(_ item: FileItem) -> Bool {
        !item.isDirectory && item.contentType == .data
    }

    static func iconType(for item: FileItem) -> UTType {
        if isDrawnAsUnknown(item) { return .item }
        if item.isVolume { return .volume }
        if item.isApplication { return .applicationBundle }
        if item.isFolder { return .folder }
        return item.contentType ?? (item.isDirectory ? .package : .data)
    }
}
