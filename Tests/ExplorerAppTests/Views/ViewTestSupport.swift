import AppKit
import ExplorerCore
import Testing
@testable import ExplorerApp

// What the file views' tests share: a window nobody can see that still takes clicks, a recorder for what a
// view tells its window, fixture folders, and the events the shared harness does not make.

/// A test window that says it is the key window.
///
/// A table ignores a plain click while its window is not key (seen on macOS 27.0: only a Command-click
/// got through), and the test process is never activated, so no window of it ever is key. This one says
/// it is, which is all a table asks. Nothing is activated and nothing takes the keyboard: the window sits
/// outside every display like every other test window.
final class KeyLookingWindow: ExplorerWindow {
    /// Set to false by the tests of a click on a window that is not the active one (`FirstClickTests`):
    /// then the window answers as the app's windows do.
    var looksKey = true
    override var isKeyWindow: Bool { looksKey || super.isKeyWindow }
}

/// The content view of a test window. Key presses that nothing in the view under test took end here and
/// are kept, instead of reaching the window, which would answer with the alert sound.
final class KeySink: NSView {
    private(set) var leftovers: [String] = []

    override func keyDown(with event: NSEvent) {
        leftovers.append(event.characters ?? "")
    }
}

/// Records what a file view tells its window.
final class ContentSpy: BrowserContentDelegate {
    private(set) var selectionChanges = 0
    private(set) var summaryChanges = 0
    private(set) var moves: [(location: Location, reason: LocationChangeReason)] = []
    private(set) var opens: [(items: [FileItem], modifiers: NSEvent.ModifierFlags)] = []
    private(set) var menuRequests: [[FileItem]] = []
    private(set) var pathEntries: [String] = []
    private(set) var quickLookToggles = 0
    /// The menu handed back for a right-click.
    let menu = NSMenu(title: "Test menu")
    /// When the summary last changed, by the clock (performance tests read it).
    private(set) var lastSummaryChange: ContinuousClock.Instant?

    func contentSelectionDidChange(_ content: any BrowserContentView) { selectionChanges += 1 }

    func contentSummaryDidChange(_ content: any BrowserContentView) {
        summaryChanges += 1
        lastSummaryChange = ContinuousClock().now
    }

    func content(_ content: any BrowserContentView, didMoveTo location: Location, because reason: LocationChangeReason) {
        moves.append((location, reason))
    }

    func content(_ content: any BrowserContentView, open items: [FileItem], modifiers: NSEvent.ModifierFlags) {
        opens.append((items, modifiers))
    }

    func content(_ content: any BrowserContentView, menuFor items: [FileItem]) -> NSMenu? {
        menuRequests.append(items)
        return menu
    }

    func content(_ content: any BrowserContentView, beginPathEntryWith text: String) { pathEntries.append(text) }

    func contentToggleQuickLook(_ content: any BrowserContentView) { quickLookToggles += 1 }

    private(set) var renames: [(item: FileItem, name: String)] = []
    func content(_ content: any BrowserContentView, rename item: FileItem, to name: String) { renames.append((item, name)) }

    /// The folders a drag sprang open, what closes again the ones a view opened in place, and the drags a
    /// view said were over (true: dropped on it).
    private(set) var sprung: [FileItem] = []
    private(set) var sprungInPlace: [() -> Void] = []
    private(set) var dragsEnded: [Bool] = []
    func content(_ content: any BrowserContentView, dragSprangOpen item: FileItem) { sprung.append(item) }
    func content(_ content: any BrowserContentView, dragSprangOpenInPlace undo: @escaping () -> Void) { sprungInPlace.append(undo) }
    func content(_ content: any BrowserContentView, dragEndedWithDrop dropped: Bool) { dragsEnded.append(dropped) }

    /// The drops a view handed over: what was dropped, and the folder it goes into.
    private(set) var drops: [(urls: [URL], folder: URL)] = []
    func content(_ content: any BrowserContentView, drop urls: [URL], into folder: URL, action: DropAction) { drops.append((urls, folder)) }

    /// What a view said was dragged out of it onto the Trash in the Dock, one list per drag.
    private(set) var trashed: [[URL]] = []
    func content(_ content: any BrowserContentView, draggedToTrash urls: [URL]) { trashed.append(urls) }
}

/// An icon provider whose own icons arrive only when the test lets them.
final class GatedIcons: IconProviding {
    let typeImage = NSImage(size: NSSize(width: 16, height: 16))
    private(set) var requests: [URL] = []
    private var waiting: [URL: [CheckedContinuation<Void, Never>]] = [:]
    private var answers: [URL: NSImage] = [:]

    func typeIcon(for item: FileItem) -> NSImage { typeImage }

    func cachedIcon(for item: FileItem, pointSize: CGFloat, scale: CGFloat) -> NSImage? { nil }

    func icon(for item: FileItem, pointSize: CGFloat, scale: CGFloat) async -> NSImage? {
        requests.append(item.url)
        await withCheckedContinuation { waiting[item.url, default: []].append($0) }
        return answers[item.url]
    }

    func thumbnail(for item: FileItem, pointSize: CGSize, scale: CGFloat) async -> NSImage? { nil }

    /// Lets the icon for `url` arrive (nil: the file has none of its own).
    func deliver(_ image: NSImage?, for url: URL) {
        answers[url] = image
        for continuation in waiting.removeValue(forKey: url) ?? [] { continuation.resume() }
    }

    var pendingCount: Int { waiting.values.reduce(0) { $0 + $1.count } }
}

/// A factory that hands out the real file views and stub versions of everything else.
final class RealViewComponents: BrowserComponentFactory {
    let stubs = StubComponents()

    func makeContentView(_ style: ViewStyle, services: AppServices) -> any BrowserContentView {
        switch style {
        case .list: return ListViewController(services: services)
        case .icon: return IconViewController(services: services)
        default: return ColumnStripViewController(services: services)
        }
    }

    func makeSidebar(services: AppServices) -> any SidebarComponent { stubs.makeSidebar(services: services) }
    func makePreview(services: AppServices) -> any PreviewComponent { stubs.makePreview(services: services) }
    func makeQuickLook(for source: any QuickLookSource, services: AppServices) -> any QuickLookComponent {
        stubs.makeQuickLook(for: source, services: services)
    }
}

/// The views in `root`'s tree that have signed up for drags while lying inside another view that has, each as
/// "Inner inside Outer". A drag goes to the innermost view under the pointer that has signed up, so such a view
/// takes the drag away from the list or the page it lies in.
///
/// The text view a window lends to the field that is being typed in (its field editor) is left out: text and
/// files dropped on a field while it is edited go into it, as everywhere on the Mac, and it is there only for
/// as long as the field is edited. (On macOS 26 a page shown in a test window has its first field edited at
/// once; on macOS 27 it has not.)
@MainActor func dragTakersInsideDragTakers(in root: NSView) -> [String] {
    var found: [String] = []
    func walk(_ view: NSView, owner: NSView?) {
        if (view as? NSTextView)?.isFieldEditor == true { return }
        let takes = !view.registeredDraggedTypes.isEmpty
        if takes, let owner { found.append("\(type(of: view)) inside \(type(of: owner))") }
        for sub in view.subviews { walk(sub, owner: takes ? view : owner) }
    }
    walk(root, owner: nil)
    return found
}

/// Folders that exist only in the test.
enum Fixtures {
    static func folder(_ path: String) -> URL { URL(fileURLWithPath: path, isDirectory: true) }
    static func place(_ path: String) -> Location { .folder(folder(path)) }

    /// A small tree under "/fixtures/root" (names chosen so that folders come first in name order):
    ///
    ///     Alpha/        Inner/ (Deeper/, leaf.txt), one.txt, two.txt
    ///     Beta/         b1.txt
    ///     Empty/
    ///     notes.txt, zebra.pdf, .secret (hidden)
    ///
    /// The root is a sidebar place, so column view starts there.
    static func tree(in world: TestWorld) {
        world.places.roots = [folder("/fixtures/root")]
        world.sources.folders[folder("/fixtures/root")] = [
            .fixture("/fixtures/root/Alpha", isDirectory: true, file: 1),
            .fixture("/fixtures/root/Beta", isDirectory: true, file: 2),
            .fixture("/fixtures/root/Empty", isDirectory: true, file: 3),
            .fixture("/fixtures/root/notes.txt", size: 1_500, kind: "Plain Text Document", file: 4),
            .fixture("/fixtures/root/zebra.pdf", size: 5_000_000, kind: "PDF Document", tags: ["Red"], file: 5),
            .fixture("/fixtures/root/.secret", isHidden: true, file: 6),
        ]
        world.sources.folders[folder("/fixtures/root/Alpha")] = [
            .fixture("/fixtures/root/Alpha/Inner", isDirectory: true, file: 10),
            .fixture("/fixtures/root/Alpha/one.txt", file: 11),
            .fixture("/fixtures/root/Alpha/two.txt", file: 12),
        ]
        world.sources.folders[folder("/fixtures/root/Alpha/Inner")] = [
            .fixture("/fixtures/root/Alpha/Inner/Deeper", isDirectory: true, file: 20),
            .fixture("/fixtures/root/Alpha/Inner/leaf.txt", file: 21),
        ]
        world.sources.folders[folder("/fixtures/root/Beta")] = [
            .fixture("/fixtures/root/Beta/b1.txt", file: 30),
        ]
    }

    /// `count` files named "item 00001.dat" and so on in `folder`, every tenth one a folder.
    static func many(_ count: Int, in folder: String) -> [FileItem] {
        (0..<count).map { index in
            let name = String(format: "item %06d", index)
            return index % 10 == 0
                ? FileItem.fixture("\(folder)/\(name)", isDirectory: true, file: UInt64(index + 1))
                : FileItem.fixture("\(folder)/\(name).dat", size: Int64(index) * 17, file: UInt64(index + 1))
        }
    }
}

/// A file view in a window nobody can see.
struct ViewRig<Content: BrowserContentView> {
    let world: TestWorld
    let window: KeyLookingWindow
    let sink: KeySink
    let spy: ContentSpy
    let content: Content

    /// Lets layout and drawing happen, so rows exist as views.
    func display() {
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
    }

    func key(_ characters: String, code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) {
        HiddenWindows.key(characters, keyCode: code, modifiers: modifiers, in: window)
    }

    func type(_ text: String) { HiddenWindows.type(text, into: window) }
    func right() { arrow(NSRightArrowFunctionKey, 124) }
    func left() { arrow(NSLeftArrowFunctionKey, 123) }
    func down() { arrow(NSDownArrowFunctionKey, 125) }
    func up() { arrow(NSUpArrowFunctionKey, 126) }
    func tab() { key("\t", code: 48) }
    func shiftTab() { key("\u{19}", code: 48, [.shift]) }
    func space() { key(" ", code: 49) }
    func returnKey() { key("\r", code: 36) }
    func f2() { key("\u{F705}", code: 120) }

    func arrow(_ function: Int, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) {
        guard let scalar = UnicodeScalar(function) else { return }
        key(String(Character(scalar)), code: code, modifiers.union([.function, .numericPad]))
    }
}

enum ViewRigs {
    /// Puts a file view in a window outside every display and gives it the keyboard.
    static func make<Content: BrowserContentView>(_ content: Content, in world: TestWorld,
                                                   size: NSSize = NSSize(width: 900, height: 520),
                                                   placement: HiddenPlacement = .offDisplay) throws -> ViewRig<Content> {
        let window = KeyLookingWindow(contentRect: NSRect(origin: .zero, size: size),
                                      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        let sink = KeySink(frame: NSRect(origin: .zero, size: size))
        window.contentView = sink
        let view = content.viewController.view
        view.frame = sink.bounds
        view.autoresizingMask = [.width, .height]
        sink.addSubview(view)
        let spy = ContentSpy()
        content.delegate = spy
        try HiddenWindows.show(window, placement)
        window.displayIfNeeded()
        return ViewRig(world: world, window: window, sink: sink, spy: spy, content: content)
    }

    static func columns(_ world: TestWorld, size: NSSize = NSSize(width: 900, height: 520),
                        placement: HiddenPlacement = .offDisplay) throws -> ViewRig<ColumnStripViewController> {
        try make(ColumnStripViewController(services: world.services), in: world, size: size, placement: placement)
    }

    static func list(_ world: TestWorld, size: NSSize = NSSize(width: 900, height: 520),
                     placement: HiddenPlacement = .offDisplay) throws -> ViewRig<ListViewController> {
        try make(ListViewController(services: world.services), in: world, size: size, placement: placement)
    }
}

/// Events the shared harness has no call for. Like its own, they are handed to a view directly; nothing
/// goes through the system.
enum ViewEvents {
    static func mouse(_ type: NSEvent.EventType, in view: NSView, at point: NSPoint, clickCount: Int = 1,
                      modifiers: NSEvent.ModifierFlags = []) -> NSEvent? {
        guard let window = view.window else { return nil }
        return NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: modifiers,
                                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                  context: nil, eventNumber: 0, clickCount: clickCount, pressure: 1)
    }

    /// Presses the mouse on `view` at `from`, moves it in steps to `to` and lets go. For views that follow
    /// a drag with `mouseDown`, `mouseDragged` and `mouseUp` (the column divider). The path is worked out
    /// in the window's coordinates once, at the start, as a real mouse moves: the view itself may move
    /// while it is being dragged.
    static func drag(_ view: NSView, from: NSPoint, to: NSPoint, modifiers: NSEvent.ModifierFlags = [], steps: Int = 4) {
        guard let window = view.window else { return }
        let start = view.convert(from, to: nil)
        let end = view.convert(to, to: nil)
        func event(_ type: NSEvent.EventType, at point: NSPoint) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers,
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        guard let down = event(.leftMouseDown, at: start) else { return }
        view.mouseDown(with: down)
        for step in 1...steps {
            let fraction = CGFloat(step) / CGFloat(steps)
            let point = NSPoint(x: start.x + (end.x - start.x) * fraction, y: start.y + (end.y - start.y) * fraction)
            if let moved = event(.leftMouseDragged, at: point) { view.mouseDragged(with: moved) }
        }
        if let up = event(.leftMouseUp, at: end) { view.mouseUp(with: up) }
    }

    /// The menu a right-click at `point` asks for. Nothing is popped up: the menu is only returned.
    static func rightClickMenu(in view: NSView, at point: NSPoint) -> NSMenu? {
        guard let event = mouse(.rightMouseDown, in: view, at: point) else { return nil }
        return view.menu(for: event)
    }

    /// A scroll-wheel event that is made and never posted.
    static func scroll(deltaX: Int32, deltaY: Int32) -> NSEvent? {
        guard let made = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: deltaY, wheel2: deltaX, wheel3: 0) else { return nil }
        return NSEvent(cgEvent: made)
    }

    /// Clicks the triangle of an outline row the way AppKit handles a real click: the button's action
    /// runs, and AppKit reads the Option key from the app's current event. `HiddenWindows.click` cannot do
    /// it: a button handed a mouse-down directly does not fire (seen on macOS 27.0).
    static func clickTriangle(ofRow row: Int, in outline: NSOutlineView, option: Bool = false) {
        guard let window = outline.window, let rowView = outline.rowView(atRow: row, makeIfNecessary: true),
              let button = rowView.subviews.compactMap({ $0 as? NSButton }).first(where: { $0.identifier == NSOutlineView.disclosureButtonIdentifier }),
              let current = NSEvent.mouseEvent(with: .leftMouseUp, location: button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil),
                                               modifierFlags: option ? [.option] : [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0) else {
            Issue.record("row \(row) has no triangle")
            return
        }
        HiddenWindows.nested {
            NSApplication.shared.postEvent(current, atStart: false)
            _ = NSApplication.shared.nextEvent(matching: .leftMouseUp, until: nil, inMode: .default, dequeue: true)
            button.performClick(nil)
        }
    }
}

extension NSTableView {
    /// The middle of a row, for clicking it.
    func center(ofRow row: Int) -> NSPoint {
        let rect = rect(ofRow: row)
        return NSPoint(x: rect.midX, y: rect.midY)
    }

    /// The items a table of file names shows on screen, top to bottom, by the names in its cells.
    func visibleNames(column: Int = 0) -> [String] {
        let range = rows(in: visibleRect)
        guard range.length > 0 else { return [] }
        return (range.location..<(range.location + range.length)).compactMap {
            (view(atColumn: column, row: $0, makeIfNecessary: true) as? FileNameCellView)?.nameField.stringValue
        }
    }
}
