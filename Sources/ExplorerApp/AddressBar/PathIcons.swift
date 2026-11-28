import AppKit
import ExplorerCore
import ExplorerSystem
import UniformTypeIdentifiers

/// The small icons beside paths: the address bar's own and the ones in its list of suggestions.
///
/// A file's icon is read from the disk, and nothing reads the disk on the main thread (a folder on a
/// server that has stopped answering would hold up typing and every change of place). So a path gets the
/// plain icon for its kind at once, and its own icon (Desktop's, an application's, a disk's) as soon as
/// that has been read on another thread. Icons read once are kept, so a place that was shown before has
/// its own icon at once.
final class PathIcons {
    static let shared = PathIcons()

    /// The icons are drawn 16 points wide; read at twice that for a Retina display.
    static let pixelSize = 32
    /// How many icons are kept. An icon is a few kilobytes; the oldest go first.
    static let capacity = 400

    private let loader: any FileIconLoading
    private var kept: [String: NSImage] = [:]
    private var order: [String] = []

    init(loader: any FileIconLoading = IconLoader(width: 2)) {
        self.loader = loader
    }

    private static var isDark: Bool {
        NSApplication.shared.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    private static func key(_ path: String, dark: Bool) -> String { (dark ? "d:" : "l:") + path }

    /// The icon to show for `path` right now, without touching the disk: its own when it was read before,
    /// else the plain folder or the plain document.
    func immediate(for path: String, isFolder: Bool) -> NSImage {
        if let symbol = Self.placeSymbol(path) { return symbol }
        if let own = kept[Self.key(path, dark: Self.isDark)] { return own }
        return NSWorkspace.shared.icon(for: isFolder ? .folder : .item)
    }

    /// True when the path's own icon is already there (nothing more to read).
    func hasOwnIcon(for path: String) -> Bool {
        path.hasPrefix(Self.placePrefix) || kept[Self.key(path, dark: Self.isDark)] != nil
    }

    /// A suggestion for a place that is not a folder (Recents, AirDrop…) carries "place:<name>" for a path:
    /// its icon is the sidebar's symbol for it.
    static let placePrefix = "place:"

    static func placeSymbol(_ path: String) -> NSImage? {
        guard path.hasPrefix(placePrefix), let place = NamedPlace(rawValue: String(path.dropFirst(placePrefix.count))) else { return nil }
        let name: String
        switch place {
        case .recents: name = "clock"
        case .shared: name = "person.2"
        case .airDrop: name = "airdrop"
        case .network: name = "network"
        case .computer: name = "desktopcomputer"
        case .trash: name = "trash"
        default: name = "folder"
        }
        return NSImage(systemSymbolName: name, accessibilityDescription: place.name)
    }

    /// The path's own icon, read off the main thread. Nil when nothing is there or it cannot be read.
    func own(for path: String) async -> NSImage? {
        let dark = Self.isDark
        let key = Self.key(path, dark: dark)
        if let own = kept[key] { return own }
        guard let drawn = await loader.icon(forFileAt: URL(fileURLWithPath: path), pixelSize: Self.pixelSize, dark: dark) else { return nil }
        let image = NSImage(cgImage: drawn, size: NSSize(width: 16, height: 16))
        if kept[key] == nil {
            order.append(key)
            if order.count > Self.capacity { kept[order.removeFirst()] = nil }
        }
        kept[key] = image
        return image
    }
}
