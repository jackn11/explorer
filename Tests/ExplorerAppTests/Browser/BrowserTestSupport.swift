import AppKit
import ExplorerCore
import Testing
@testable import ExplorerApp

// What the window shell's tests share: places with no disk behind them, a scratch folder for the tests that
// need real files, a fake clock, and a file view with a real scroll view in it.

extension SystemPlaces {
    /// The standard folders under a made-up home, with every read answered from the path alone: nothing
    /// has a display name, the Mac is called "Test Mac", every volume has 5 GB free, a URL written as a
    /// directory is a folder and anything else a file, no link resolves, and every folder exists.
    static func fixture(home: String = "/fixtures/home") -> SystemPlaces {
        var places = SystemPlaces(home: URL(fileURLWithPath: home, isDirectory: true))
        places.displayName = { _ in nil }
        places.computerName = { "Test Mac" }
        places.availableSpace = { _ in 5_000_000_000 }
        places.kind = { url in url.hasDirectoryPath ? .folder : .file }
        places.resolveLink = { _ in .broken }
        places.nearestExistingFolder = { url in url }
        return places
    }
}

/// A folder place for a path that exists only in the test.
func folderPlace(_ path: String) -> Location {
    .folder(URL(fileURLWithPath: path, isDirectory: true))
}

/// A world whose windows have the address bar in the toolbar and Finder's path bar as a bar of its own: the
/// layout the app had until 2026-11-27. It is still built (nothing in the app switches to it), and the tests
/// of that layout, and of Finder's path bar where it stands by itself, run in it.
@MainActor func worldWithTheBarInTheToolbar(_ change: (inout BrowserSettings) -> Void = { _ in }) -> TestWorld {
    var settings = BrowserSettings().withTheBarInTheToolbar
    change(&settings)
    return TestWorld(settings: settings)
}

extension BrowserSettings {
    /// The same settings with the address bar in the toolbar.
    var withTheBarInTheToolbar: BrowserSettings {
        var copy = self
        copy.showsPathAtBottom = false
        return copy
    }
}

/// A window on stub parts, as most tests need it: the controller and the file view it shows.
@MainActor func makeBrowser(_ world: TestWorld, at path: String = "/fixtures/a",
                            places: SystemPlaces = .fixture()) -> (BrowserWindowController, StubContentView) {
    let controller = BrowserWindowController(services: world.services, location: folderPlace(path), places: places)
    return (controller, world.components.contentViews[world.components.contentViews.count - 1])
}

/// The file view a window shows now, when the test's world makes stub parts.
@MainActor func stubContent(of controller: BrowserWindowController) -> StubContentView? {
    controller.content as? StubContentView
}

/// A clock a test moves by hand.
final class FakeClock {
    var time: TimeInterval = 1000
    func advance(_ seconds: TimeInterval) { time += seconds }
}

/// A throwaway folder under the temporary directory, removed when the test lets go of it. Its URL is the
/// real path (the temporary directory is reached through a symbolic link), so URLs built from it equal
/// the ones a listing returns.
final class BrowserScratch {
    let url: URL

    init() throws {
        let fm = FileManager.default
        let made = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: made, withIntermediateDirectories: true)
        let real = made.withUnsafeFileSystemRepresentation { path -> String in
            guard let path, let resolved = realpath(path, nil) else { return made.path }
            defer { free(resolved) }
            return String(cString: resolved)
        }
        url = URL(fileURLWithPath: real, isDirectory: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    @discardableResult func makeFolder(_ name: String) throws -> URL {
        let folder = url.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @discardableResult func makeFile(_ name: String, contents: String = "x") -> URL {
        let file = url.appendingPathComponent(name, isDirectory: false)
        FileManager.default.createFile(atPath: file.path, contents: Data(contents.utf8))
        return file
    }

    /// A Finder alias file to `original` (a bookmark file, which is what Finder's Make Alias writes).
    @discardableResult func makeAlias(_ name: String, to original: URL) throws -> URL {
        let alias = url.appendingPathComponent(name, isDirectory: false)
        let bookmark = try original.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
        try URL.writeBookmarkData(bookmark, to: alias)
        return alias
    }

    @discardableResult func makeSymbolicLink(_ name: String, to original: URL) throws -> URL {
        let link = url.appendingPathComponent(name, isDirectory: false)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: original)
        return link
    }
}

/// A file view whose view is a real scroll view over a tall document, for the test that the bars never
/// cover the last row. Everything else about it is inert.
final class ScrollingContentView: BrowserContentView {
    let viewController = NSViewController()
    weak var delegate: (any BrowserContentDelegate)?
    private(set) var location: Location = .computer
    var sort = SortRule()
    var showsHidden = false
    var selectedItems: [FileItem] { [] }
    var summary: ContentSummary { ContentSummary(state: .loaded, itemCount: ScrollingContentView.rows) }
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    let document: FlippedView

    static let rows = 200
    static let rowHeight: CGFloat = 24

    /// Top-left origin, as tables and outline views have.
    final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }

    init() {
        document = FlippedView(frame: NSRect(x: 0, y: 0, width: 400, height: CGFloat(Self.rows) * Self.rowHeight))
        document.autoresizingMask = [.width]
        scroll.documentView = document
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        viewController.view = scroll
    }

    /// The last row's rectangle, in the document's coordinates.
    var lastRow: NSRect {
        NSRect(x: 0, y: CGFloat(Self.rows - 1) * Self.rowHeight, width: document.bounds.width, height: Self.rowHeight)
    }

    func show(_ location: Location, selecting urls: [URL]) { self.location = location }
    func select(_ urls: [URL]) {}
    func focus() {}
    func screenFrame(for url: URL) -> NSRect? { nil }
    func displayedIcon(for url: URL) -> NSImage? { nil }
    func handleKey(_ event: NSEvent) -> Bool { false }
    func close() {}
}

/// Makes `ScrollingContentView`s as the file view and stub parts for the rest.
final class ScrollingComponents: BrowserComponentFactory {
    let stubs = StubComponents()
    private(set) var contentViews: [ScrollingContentView] = []

    func makeContentView(_ style: ViewStyle, services: AppServices) -> any BrowserContentView {
        let view = ScrollingContentView()
        contentViews.append(view)
        return view
    }

    func makeSidebar(services: AppServices) -> any SidebarComponent { stubs.makeSidebar(services: services) }
    func makePreview(services: AppServices) -> any PreviewComponent { stubs.makePreview(services: services) }
    func makeQuickLook(for source: any QuickLookSource, services: AppServices) -> any QuickLookComponent {
        stubs.makeQuickLook(for: source, services: services)
    }
}
