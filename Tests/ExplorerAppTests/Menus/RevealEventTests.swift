import AppKit
import ExplorerCore
import Testing
@testable import ExplorerApp

extension UITests {
    /// "Show in Finder" arriving at Explorer (once Explorer is the system's file viewer,
    /// other apps' requests to show a file come here as the event Finder is sent). Nothing here changes a
    /// system setting or sends an event anywhere: the event is made in the test and handed to the app's
    /// own handler.
    @Suite struct RevealEventTests {
        private func event(_ direct: NSAppleEventDescriptor?) -> NSAppleEventDescriptor {
            let event = NSAppleEventDescriptor(eventClass: AppDelegate.revealEventClass, eventID: AppDelegate.revealEventID,
                                               targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
                                               transactionID: AETransactionID(kAnyTransactionID))
            if let direct { event.setParam(direct, forKeyword: keyDirectObject) }
            return event
        }

        @Test func theFilesAnEventNamesAreReadFromItsDirectParameter() {
            let a = URL(fileURLWithPath: "/fixtures/a/Report.pdf"), b = URL(fileURLWithPath: "/fixtures/b", isDirectory: true)
            func paths(_ direct: NSAppleEventDescriptor?) -> [String] { AppDelegate.fileURLs(in: event(direct)).map(\.path) }
            // One item.
            #expect(paths(NSAppleEventDescriptor(fileURL: a)) == ["/fixtures/a/Report.pdf"])
            // A list of them, in order.
            let list = NSAppleEventDescriptor.list()
            list.insert(NSAppleEventDescriptor(fileURL: a), at: 0)
            list.insert(NSAppleEventDescriptor(fileURL: b), at: 0)
            #expect(paths(list) == ["/fixtures/a/Report.pdf", "/fixtures/b"])
            // A path written as text counts; other text, and an event that names nothing, do not.
            #expect(paths(NSAppleEventDescriptor(string: "/fixtures/a/Report.pdf")) == ["/fixtures/a/Report.pdf"])
            #expect(paths(NSAppleEventDescriptor(string: "hello")).isEmpty)
            #expect(paths(nil).isEmpty)
            #expect(paths(NSAppleEventDescriptor.list()).isEmpty)
        }

        /// With Explorer as the system's file viewer, "Show in Finder" arrives as a request to open the
        /// items with one parameter more ("aapd"); a plain open has none. Only the first is a request to
        /// show.
        @Test func aRequestToOpenWithTheExtraParameterAsksToShow() {
            func open(_ extra: Bool) -> NSAppleEventDescriptor {
                let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenDocuments),
                                                   targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
                                                   transactionID: AETransactionID(kAnyTransactionID))
                event.setParam(NSAppleEventDescriptor(fileURL: URL(fileURLWithPath: "/fixtures/a")), forKeyword: keyDirectObject)
                if extra { event.setParam(NSAppleEventDescriptor.record(), forKeyword: AppDelegate.showParameter) }
                return event
            }
            #expect(AppDelegate.asksToShow(open(true)))
            #expect(!AppDelegate.asksToShow(open(false)))
            #expect(!AppDelegate.asksToShow(nil))
            // The same parameter on another kind of event means nothing here.
            let other = event(NSAppleEventDescriptor(fileURL: URL(fileURLWithPath: "/fixtures/a")))
            other.setParam(NSAppleEventDescriptor.record(), forKeyword: AppDelegate.showParameter)
            #expect(!AppDelegate.asksToShow(other))
        }

        /// Explorer opened again while it runs (Spotlight, its icon in a folder): a new window every time.
        /// The Dock's click is Finder's: a window only when none is open.
        @Test func openedAgainItShowsANewWindowUnlessTheDockAsks() throws {
            #expect(AppDelegate.opensWindowOnReopen(askedBy: "com.apple.Spotlight", hasVisibleWindows: true, windowCount: 2))
            #expect(AppDelegate.opensWindowOnReopen(askedBy: nil, hasVisibleWindows: true, windowCount: 1))
            #expect(!AppDelegate.opensWindowOnReopen(askedBy: "com.apple.dock", hasVisibleWindows: true, windowCount: 1))
            #expect(!AppDelegate.opensWindowOnReopen(askedBy: "com.apple.dock", hasVisibleWindows: false, windowCount: 1))
            #expect(AppDelegate.opensWindowOnReopen(askedBy: "com.apple.dock", hasVisibleWindows: false, windowCount: 0))

            let world = TestWorld()
            let folder = try BrowserScratch()        // removes itself when the test lets go of it
            let delegate = AppDelegate(services: { world.services }, places: .fixture(),
                                       sessionFile: folder.url.appendingPathComponent("Session.json"),
                                       initialSearchScope: { .thisMac }, fullDiskAccess: { .granted })
            defer { delegate.windows?.controllers.forEach { $0.window?.close() } }
            // Before the app has started there is nothing to open in.
            delegate.reopen(askedBy: "com.apple.Spotlight", hasVisibleWindows: false)
            #expect(delegate.windows == nil)
            delegate.newWindow(nil)
            #expect(delegate.windows?.controllers.count == 1)
            delegate.reopen(askedBy: "com.apple.dock", hasVisibleWindows: true)
            #expect(delegate.windows?.controllers.count == 1)
            delegate.reopen(askedBy: "com.apple.Spotlight", hasVisibleWindows: true)
            #expect(delegate.windows?.controllers.count == 2)
            // Through the app's own entry point, with no event in hand: counted as a launch.
            #expect(delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: true))
            #expect(delegate.windows?.controllers.count == 3)
        }

        /// The event shows the file as a file handed over to be opened is shown: its folder, the file
        /// selected. An event that names nothing opens nothing.
        @Test func theEventShowsTheFileSelectedInItsFolder() async throws {
            let world = TestWorld()
            let folder = try BrowserScratch()        // removes itself when the test lets go of it
            let delegate = AppDelegate(services: { world.services }, places: .fixture(),
                                       sessionFile: folder.url.appendingPathComponent("Session.json"),
                                       initialSearchScope: { .thisMac }, fullDiskAccess: { .granted })
            defer { delegate.windows?.controllers.forEach { $0.window?.close() } }
            delegate.handleReveal(event(nil), reply: NSAppleEventDescriptor.null())
            #expect(delegate.windows == nil)
            let file = URL(fileURLWithPath: "/fixtures/d/report.pdf", isDirectory: false)
            delegate.handleReveal(event(NSAppleEventDescriptor(fileURL: file)), reply: NSAppleEventDescriptor.null())
            #expect(await HiddenWindows.waitUntil(5) { delegate.windows?.controllers.isEmpty == false })
            let shown = try #require(delegate.windows?.controllers.last)
            #expect(shown.location == folderPlace("/fixtures/d"))
            #expect(world.components.contentViews.last?.shown.last?.selecting.map(\.lastPathComponent) == ["report.pdf"])
            // A folder is shown too, not opened: selected in the folder it is in. Two items of one folder
            // share a window; an item elsewhere gets its own.
            let list = NSAppleEventDescriptor.list()
            for path in ["/fixtures/e/Sub", "/fixtures/e/notes.txt", "/fixtures/f/other.txt"] {
                list.insert(NSAppleEventDescriptor(fileURL: URL(fileURLWithPath: path, isDirectory: path.hasSuffix("Sub"))), at: 0)
            }
            delegate.handleReveal(event(list), reply: NSAppleEventDescriptor.null())
            #expect(await HiddenWindows.waitUntil(5) { delegate.windows?.controllers.count == 3 })
            let places = delegate.windows?.controllers.map(\.location) ?? []
            #expect(places.suffix(2) == [folderPlace("/fixtures/e"), folderPlace("/fixtures/f")])
            let selections = world.components.contentViews.suffix(2).map { $0.shown.last?.selecting.map(\.lastPathComponent) ?? [] }
            #expect(selections == [["Sub", "notes.txt"], ["other.txt"]])
        }
    }
}
