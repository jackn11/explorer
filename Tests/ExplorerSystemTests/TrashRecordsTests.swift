import Foundation
import Testing
@testable import ExplorerSystem

/// Finder's notes on where the items in a Trash came from, in a `.DS_Store` written out by hand.
@Suite struct TrashRecordsTests {
    private let root = URL(fileURLWithPath: "/", isDirectory: true)

    @Test func eachItemGoesBackToTheFolderAndNameFinderNoted() throws {
        let file = DSStoreFixture.file(nodes: [DSStoreFixture.leaf([
            DSStoreFixture.string("report 12.30.01.pdf", "ptbL", "Users/tester/Documents/"),
            DSStoreFixture.string("report 12.30.01.pdf", "ptbN", "report.pdf"),
            DSStoreFixture.string("Photos", "ptbL", "/Users/tester/Desktop"),
            DSStoreFixture.string("Photos", "ptbN", "Photos"),
            // A note without the name: the item goes back under the name it has in the Trash.
            DSStoreFixture.string("notes.txt", "ptbL", "Users/tester/"),
            // Other records are not about putting back.
            DSStoreFixture.string("notes.txt", "cmmt", "a comment"),
        ])])
        let places = try TrashRecords.places(from: file, volumeRoot: root)
        #expect(places.count == 3)
        #expect(places["report 12.30.01.pdf"]?.original.path == "/Users/tester/Documents/report.pdf")
        #expect(places["Photos"]?.original.path == "/Users/tester/Desktop/Photos")
        #expect(places["notes.txt"]?.original.path == "/Users/tester/notes.txt")
        // On another disk the folder is under that disk's top.
        let stick = URL(fileURLWithPath: "/Volumes/Stick", isDirectory: true)
        #expect(try TrashRecords.places(from: file, volumeRoot: stick)["Photos"]?.original.path == "/Volumes/Stick/Users/tester/Desktop/Photos")
    }

    @Test func notesThatLeadOutOfTheirFolderAreNotFollowed() throws {
        let file = DSStoreFixture.file(nodes: [DSStoreFixture.leaf([
            DSStoreFixture.string("a", "ptbL", "Users/tester/../../etc/"),
            DSStoreFixture.string("b", "ptbL", "Users/tester/"),
            DSStoreFixture.string("b", "ptbN", "../escape"),
            DSStoreFixture.string("c", "ptbL", "Users/tester/"),
            DSStoreFixture.string("c", "ptbN", ".."),
        ])])
        #expect(try TrashRecords.places(from: file, volumeRoot: root).isEmpty)
    }

    @Test func aFolderWithoutNotesOrWithAnotherKindOfFileHasNone() throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(TrashRecords.places(in: folder, volumeRoot: root).isEmpty)
        try Data("not a .DS_Store".utf8).write(to: folder.appendingPathComponent(".DS_Store"))
        #expect(TrashRecords.places(in: folder, volumeRoot: root).isEmpty)
    }
}
