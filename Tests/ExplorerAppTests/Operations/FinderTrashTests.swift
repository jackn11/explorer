import AppKit
import CoreServices
import ExplorerCore
import Testing
@testable import ExplorerApp

/// Move to Trash through Finder: the event is built and looked at, never sent (outside the app nothing is
/// sent at all), and items are found again in a Trash by their bookmarks.
@Suite struct FinderTrashTests {
    @Test func theEventIsFindersDeleteWithTheItemsAsFileURLs() throws {
        let urls = [URL(fileURLWithPath: "/tmp/a b.txt"), URL(fileURLWithPath: "/tmp/Folder", isDirectory: true)]
        let event = FinderTrash.deleteEvent(for: urls)
        #expect(event.eventClass == AEEventClass(kAECoreSuite))
        #expect(event.eventID == AEEventID(kAEDelete))
        let list = try #require(event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)))
        #expect(list.numberOfItems == 2)
        #expect(list.atIndex(1)?.fileURLValue?.path == "/tmp/a b.txt")
        #expect(list.atIndex(2)?.fileURLValue?.path == "/tmp/Folder")
    }

    @Test func nothingIsSentOutsideTheApp() {
        #expect(FinderTrash.trash([URL(fileURLWithPath: "/tmp/nothing.txt")]) == nil)
    }

    @Test func anItemIsFoundInTheTrashByItsBookmarkAndOneThatStayedDidNotGo() throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
        let trash = folder.appendingPathComponent(".Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let item = folder.appendingPathComponent("a.txt")
        let stays = folder.appendingPathComponent("b.txt")
        let elsewhere = folder.appendingPathComponent("c.txt")
        for url in [item, stays, elsewhere] { FileManager.default.createFile(atPath: url.path, contents: Data("x".utf8)) }
        let bookmarks = try [item, stays, elsewhere].map { try $0.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) }
        // What Finder would do with the first; the third is moved somewhere that is no Trash.
        try FileManager.default.moveItem(at: item, to: trash.appendingPathComponent("a 12.30.01.txt"))
        try FileManager.default.moveItem(at: elsewhere, to: folder.appendingPathComponent("moved.txt"))
        let found = try FinderTrash.relocated(item, bookmarks[0]).get()
        #expect(found.resolvingSymlinksInPath().path == trash.appendingPathComponent("a 12.30.01.txt").resolvingSymlinksInPath().path)
        #expect(throws: FileChangeError.notPermitted(stays)) { try FinderTrash.relocated(stays, bookmarks[1]).get() }
        #expect(throws: FileChangeError.notFound(elsewhere)) { try FinderTrash.relocated(elsewhere, bookmarks[2]).get() }
        #expect(throws: FileChangeError.notFound(elsewhere)) { try FinderTrash.relocated(elsewhere, nil).get() }
    }
}
