import Foundation
import Testing
@testable import ExplorerCore

/// A throwaway folder under the temporary directory (never Desktop, Documents or Downloads, so no privacy
/// prompt can appear), removed when the test ends.
private final class Fixture {
    let root: String

    init() throws {
        let fm = FileManager.default
        let made = (NSTemporaryDirectory() as NSString).appendingPathComponent("explorer-paths-\(UUID().uuidString)")
        for dir in ["A Folder/sub", "another", ".hidden", "Tool.app/Contents"] {
            try fm.createDirectory(atPath: (made as NSString).appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        #expect(fm.createFile(atPath: made + "/b.txt", contents: Data()))
        #expect(fm.createFile(atPath: made + "/Tool.app/Contents/Info.plist", contents: Data()))
        root = URL(fileURLWithPath: made).standardized.path
    }

    deinit { try? FileManager.default.removeItem(atPath: root) }
}

@Suite struct PathsTests {
    @Test func whatIsInATrashFolder() {
        #expect(Paths.isInTrash("/Users/tester/.Trash"))
        #expect(Paths.isInTrash("/Users/tester/.Trash/old.txt"))
        #expect(Paths.isInTrash("/Users/tester/.Trash/Folder/deep/file"))
        #expect(Paths.isInTrash("/Volumes/Stick/.Trashes/501/photo.jpg"))
        #expect(Paths.isInTrash("/Users/tester/Library/Mobile Documents/.Trash/doc.pages"))
        #expect(!Paths.isInTrash("/"))
        #expect(!Paths.isInTrash("/Users/tester/Trash/file"))
        #expect(!Paths.isInTrash("/Users/tester/.Trash 2/file"))
        #expect(!Paths.isInTrash("/Users/tester/my.Trash/file"))
        #expect(!Paths.isInTrash("/Users/tester/Documents/.Trashcan"))
    }

    @Test func aPathThatDoesNotFitLosesWholeFoldersFromItsStart() throws {
        let path = "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources"
        // Room counted in characters here; the address bar counts in points.
        func shortened(_ room: Int) -> String? { Paths.shortened(path) { $0.count <= room } }
        #expect(shortened(200) == path)
        #expect(shortened(path.count) == path)
        #expect(shortened(path.count - 1) == "…/Library/CoreServices/CoreTypes.bundle/Contents/Resources")
        #expect(shortened(57) == "…/CoreServices/CoreTypes.bundle/Contents/Resources")
        #expect(shortened(40) == "…/CoreTypes.bundle/Contents/Resources")
        #expect(shortened(36) == "…/Contents/Resources")
        #expect(shortened(20) == "…/Contents/Resources")
        #expect(shortened(19) == "…/Resources")
        #expect(shortened(11) == "…/Resources")
        // Not even the last name behind the dots: the caller cuts the text its own way.
        #expect(shortened(10) == nil)
        // With less room there is never more text, and what is left always ends as the path does.
        var before = path.count
        for room in stride(from: 70, through: 11, by: -1) {
            let text = try #require(shortened(room))
            #expect(text.count <= min(before, room))
            #expect(text == path || path.hasSuffix(String(text.dropFirst())))
            before = text.count
        }
        // A single name, a text that is not a path, and nothing at all.
        #expect(Paths.shortened("/Applications") { $0.count <= 5 } == nil)
        #expect(Paths.shortened("Recents") { $0.count <= 3 } == nil)
        #expect(Paths.shortened("Recents") { _ in true } == "Recents")
        #expect(Paths.shortened("") { _ in true } == "")
        #expect(Paths.shortened("/") { _ in false } == nil)
    }

    @Test func theDeepestFolderThatHoldsEveryOneOfSeveral() {
        #expect(Paths.sharedFolder([]) == nil)
        #expect(Paths.sharedFolder(["/Volumes/Garden/Papers/Bills"]) == "/Volumes/Garden/Papers/Bills")
        #expect(Paths.sharedFolder(["/Volumes/Garden/Papers/Bills", "/Volumes/Garden/Papers/Bills/"]) == "/Volumes/Garden/Papers/Bills")
        // Side by side, and one deeper than the other: the folder both are in.
        #expect(Paths.sharedFolder(["/Volumes/Garden/Papers/Bills", "/Volumes/Garden/Papers/Taxes/2031"]) == "/Volumes/Garden/Papers")
        #expect(Paths.sharedFolder(["/Volumes/Garden/Papers/Bills", "/Volumes/Garden/Papers/Taxes/2031", "/Volumes/Garden/Photos"]) == "/Volumes/Garden")
        // A folder and one inside it: the outer one.
        #expect(Paths.sharedFolder(["/Volumes/Garden/Papers", "/Volumes/Garden/Papers/Taxes"]) == "/Volumes/Garden/Papers")
        // Names are compared whole: "Papers" is not the start of "Papers 2".
        #expect(Paths.sharedFolder(["/Volumes/Garden/Papers", "/Volumes/Garden/Papers 2"]) == "/Volumes/Garden")
        #expect(Paths.sharedFolder(["/Volumes/Garden/Papers", "/Volumes/Orchard/Papers"]) == "/Volumes")
        #expect(Paths.sharedFolder(["/Volumes/Garden", "/Library"]) == "/")
        #expect(Paths.sharedFolder(["/"]) == "/")
        // "." and ".." are read away first.
        #expect(Paths.sharedFolder(["/Volumes/Garden/Papers/../Photos", "/Volumes/Garden/./Photos/Trips"]) == "/Volumes/Garden/Photos")
        // Not a path from the root: no answer.
        #expect(Paths.sharedFolder(["/Volumes/Garden", "Papers"]) == nil)
    }

    @Test func theNearestFolderThatIsThere() throws {
        let fixture = try Fixture()
        let root = fixture.root
        #expect(Paths.nearestFolder(root + "/A Folder/sub") == root + "/A Folder/sub")
        #expect(Paths.nearestFolder(root + "/A Folder/sub/") == root + "/A Folder/sub")
        // Not made yet: the folder above it, however far up that is.
        #expect(Paths.nearestFolder(root + "/A Folder/new") == root + "/A Folder")
        #expect(Paths.nearestFolder(root + "/A Folder/new/deeper/still") == root + "/A Folder")
        // A file is no folder to look in: the folder it is in.
        #expect(Paths.nearestFolder(root + "/b.txt") == root)
        #expect(Paths.nearestFolder("/") == "/")
        #expect(Paths.nearestFolder("A Folder/sub") == nil)
    }

    @Test func displayDropsTheTrailingSlash() {
        #expect(Paths.display("/Users/x/") == "/Users/x")
        #expect(Paths.display("/") == "/")
    }

    @Test func formsStripQuotesFileURLsAndEscapes() {
        #expect(Paths.forms("  '/x y'  ") == ["/x y"])
        #expect(Paths.forms("file:///Users/x%20y/") == ["/Users/x y/"])
        #expect(Paths.forms("/a\\ b") == ["/a\\ b", "/a b"])
    }

    @Test func destinationsOfFolders() throws {
        let f = try Fixture()
        let home = NSHomeDirectory()
        #expect(Paths.destination("~", base: nil) == .folder(home))
        #expect(Paths.destination(f.root + "/A Folder", base: nil) == .folder(f.root + "/A Folder"))
        #expect(Paths.destination(f.root + "/A\\ Folder/", base: nil) == .folder(f.root + "/A Folder"))
        #expect(Paths.destination("\"\(f.root)/A Folder\"", base: nil) == .folder(f.root + "/A Folder"))
        #expect(Paths.destination("A Folder/sub", base: f.root) == .folder(f.root + "/A Folder/sub"))
        #expect(Paths.destination(f.root + "/A Folder/sub/..", base: nil) == .folder(f.root + "/A Folder"))
        #expect(Paths.destination("/", base: nil) == .folder("/"))
    }

    @Test func destinationsOfFilesAndPackages() throws {
        let f = try Fixture()
        #expect(Paths.destination(f.root + "/b.txt", base: nil) == .item(folder: f.root, item: f.root + "/b.txt"))
        #expect(Paths.destination(f.root + "/Tool.app", base: nil) == .item(folder: f.root, item: f.root + "/Tool.app"))
        #expect(Paths.destination(f.root + "/Tool.app/", base: nil) == .folder(f.root + "/Tool.app"))
    }

    @Test func destinationsThatDoNotExist() throws {
        let f = try Fixture()
        #expect(Paths.destination(f.root + "/nope", base: nil) == nil)
        #expect(Paths.destination("A Folder", base: nil) == nil)
    }

    @Test func completionContext() throws {
        let f = try Fixture()
        #expect(Paths.context("A Fo", base: f.root) == Paths.Context(dir: f.root, partial: "A Fo", keep: ""))
        #expect(Paths.context(f.root + "/an", base: nil) == Paths.Context(dir: f.root, partial: "an", keep: f.root + "/"))
        #expect(Paths.context("~/", base: nil)?.dir == NSHomeDirectory())
        #expect(Paths.context("/nope/x", base: nil) == nil)
    }

    @Test func matchesAreFoldersFirstInFinderOrder() throws {
        let f = try Fixture()
        let entries = Paths.listing(f.root)
        #expect(Paths.matches(entries, partial: "a").map(\.name) == ["A Folder", "another"])
        #expect(Paths.matches(entries, partial: "").map(\.name) == ["A Folder", "another", "b.txt", "Tool.app"])
        #expect(Paths.matches(entries, partial: ".").map(\.name) == [".hidden"])
        #expect(Paths.matches(entries, partial: "A\\ F").map(\.name) == ["A Folder"])
        #expect(entries.first { $0.name == "Tool.app" }?.isFolder == false)
    }
}
