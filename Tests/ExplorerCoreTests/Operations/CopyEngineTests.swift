import Foundation
import Testing
@testable import ExplorerCore

/// The copy engine and the copies made through `FileOperations`, on throwaway folders. "The Trash" is a
/// folder of the test's own.
@MainActor @Suite(.serialized) struct CopyEngineTests {
    private let trash: FileOperationsTests.TestTrash

    init() throws {
        trash = try FileOperationsTests.TestTrash()
    }

    private func text(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    /// The names in a folder, without the hidden ones.
    private func visibleNames(_ fixture: ListingFixture, in folder: String? = nil) throws -> Set<String> {
        try fixture.names(in: folder).filter { !$0.hasPrefix(".") }
    }

    // MARK: The engine

    @Test func aFileIsCopiedWithItsContentsDatesAndTags() throws {
        let fixture = try ListingFixture()
        let source = try fixture.file("report.txt", "the contents")
        try fixture.setTags(["Red", "Work"], on: "report.txt")
        let modified = Date(timeIntervalSince1970: 1_600_000_000)
        try FileManager.default.setAttributes([.modificationDate: modified, .posixPermissions: 0o640], ofItemAtPath: source.path)
        let copy = fixture.url("copy.txt")
        try CopyEngine.copy(source, to: copy)
        #expect(try text(copy) == "the contents")
        let attributes = try FileManager.default.attributesOfItem(atPath: copy.path)
        #expect(attributes[.modificationDate] as? Date == modified)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o640)
        #expect(try copy.resourceValues(forKeys: [.tagNamesKey]).tagNames?.sorted() == ["Red", "Work"])
        // The original is untouched, and nothing is left over from the making.
        #expect(try text(source) == "the contents")
        #expect(try fixture.names() == ["report.txt", "copy.txt"])
    }

    @Test func aFolderIsCopiedWithEverythingInItAndLinksStayLinks() throws {
        let fixture = try ListingFixture()
        let folder = try fixture.folder("Project")
        try fixture.folder("Project/Sources")
        try fixture.file("Project/readme.md", "read me")
        try fixture.file("Project/Sources/main.swift", "print(1)")
        try fixture.symbolicLink("Project/link", to: "readme.md")
        let copy = fixture.url("Project 2", isDirectory: true)
        try CopyEngine.copy(folder, to: copy)
        #expect(try fixture.names(in: "Project 2") == ["Sources", "readme.md", "link"])
        #expect(try text(copy.appendingPathComponent("Sources/main.swift")) == "print(1)")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: copy.appendingPathComponent("link").path) == "readme.md")
    }

    @Test func nothingIsEverReplacedOrCopiedIntoWhatIsThere() throws {
        let fixture = try ListingFixture()
        let source = try fixture.file("a.txt", "A")
        let taken = try fixture.file("b.txt", "B")
        #expect(throws: FileChangeError.nameTaken(taken)) { try CopyEngine.copy(source, to: taken) }
        #expect(try text(taken) == "B")
        // A folder that exists is not copied into either.
        let folder = try fixture.folder("Folder")
        let other = try fixture.folder("Other")
        try fixture.file("Folder/inside.txt")
        #expect(throws: FileChangeError.nameTaken(other)) { try CopyEngine.copy(folder, to: other) }
        #expect(try fixture.names(in: "Other").isEmpty)
        let missing = fixture.url("nothing.txt")
        #expect(throws: FileChangeError.notFound(missing)) { try CopyEngine.copy(missing, to: fixture.url("c.txt")) }
        #expect(try fixture.names() == ["a.txt", "b.txt", "Folder", "Other"])
    }

    @Test func aCopyThatIsStoppedLeavesNothingBehind() throws {
        let fixture = try ListingFixture()
        let folder = try fixture.folder("Many")
        try fixture.emptyFiles(300, in: "Many")
        let control = CopyControl()
        control.cancel()
        let copy = fixture.url("Many copy", isDirectory: true)
        do {
            try CopyEngine.copy(folder, to: copy, control: control)
            Issue.record("a cancelled copy went through")
        } catch {
            #expect(CopyEngine.wasCancelled(error))
        }
        #expect(try fixture.names() == ["Many"])
    }

    @Test func aLockedFileIsCopiedAndAFailedCopyOfOneCanStillBeCleanedUp() throws {
        let fixture = try ListingFixture()
        let source = try fixture.file("locked.txt", "kept")
        try fixture.setLocked(true, "locked.txt")
        let copy = fixture.url("locked copy.txt")
        try CopyEngine.copy(source, to: copy)
        #expect(try text(copy) == "kept")
        // The copy is locked like its original.
        #expect(try copy.resourceValues(forKeys: [.isUserImmutableKey]).isUserImmutable == true)
        // What `remove` takes away may be locked (a copy that failed half-way): it is unlocked first.
        try fixture.setLocked(false, "locked.txt")
        CopyEngine.remove(copy)
        #expect(try fixture.names() == ["locked.txt"])
    }

    @Test func progressCountsTheFilesOfACopyAcrossVolumesOrWithoutCloning() throws {
        let fixture = try ListingFixture()
        let folder = try fixture.folder("Data")
        try fixture.file("Data/one.bin", String(repeating: "x", count: 10_000))
        try fixture.file("Data/two.bin", String(repeating: "y", count: 20_000))
        let totals = CopyEngine.measure(folder)
        #expect(totals.files == 2)
        #expect(totals.bytes == 30_000)
        let control = CopyControl()
        try CopyEngine.copy(folder, to: fixture.url("Data 2", isDirectory: true), control: control)
        // On a volume that clones nothing is read, so nothing is counted beforehand; either way every
        // file is reported when it is done.
        #expect(control.progress.filesDone == 2)
        if !CopyEngine.canClone(from: folder, to: fixture.root) {
            #expect(control.progress.bytesTotal == 30_000)
        }
    }

    @Test func aFolderCannotBeCopiedOrMovedIntoItself() async throws {
        let fixture = try ListingFixture()
        let folder = try fixture.folder("Folder")
        let inner = try fixture.folder("Folder/Inner")
        try fixture.file("Folder/a.txt")
        #expect(throws: FileChangeError.intoItself(folder)) { try CopyEngine.copy(folder, to: inner.appendingPathComponent("Folder", isDirectory: true)) }
        #expect(throws: FileChangeError.intoItself(folder)) { try CopyEngine.copy(folder, to: folder.appendingPathComponent("Folder", isDirectory: true)) }
        let operations = FileOperations(trash: trash.trasher)
        await #expect(throws: FileChangeError.intoItself(folder)) { try await operations.move([folder], into: inner) { _ in .stop } }
        #expect(try fixture.names(in: "Folder") == ["Inner", "a.txt"])
        #expect(try fixture.names(in: "Folder/Inner").isEmpty)
        // Next to itself is fine.
        #expect(!FileChanges.isInside(fixture.root, folder: folder))
        #expect(FileChanges.isInside(inner, folder: folder))
        // A symbolic link holds nothing: the link itself may go into the folder it leads to.
        let link = fixture.url("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        #expect(!FileChanges.isInside(inner, folder: link))
        try await operations.move([link], into: inner) { _ in .stop }
        #expect(try fixture.names(in: "Folder/Inner") == ["link"])
    }

    /// Two names of one file (hard links) are two items to a rename: the other name is taken. (The
    /// system's own rename between them does nothing and says it worked: the rename was reported done and
    /// could be undone, with both names still there.) A change of case alone is the one name written anew.
    @Test func aFilesOtherHardLinkedNameIsATakenName() throws {
        let fixture = try ListingFixture()
        let a = try fixture.file("a.txt", "A")
        let b = fixture.url("b.txt")
        try FileManager.default.linkItem(at: a, to: b)
        #expect(FileChanges.areTwoNamesOfOneFile(a, b))
        #expect(throws: FileChangeError.self) { try FileChanges.move(a, to: b) }
        #expect(FileChanges.exists(a) && FileChanges.exists(b))
        // The same spelling in another folder is another name of the file too.
        let folder = try fixture.folder("Folder")
        let c = folder.appendingPathComponent("a.txt")
        try FileManager.default.linkItem(at: a, to: c)
        #expect(FileChanges.areTwoNamesOfOneFile(a, c))
        #expect(throws: FileChangeError.self) { try FileChanges.move(a, to: c) }
        #expect(FileChanges.exists(a) && FileChanges.exists(c))
        // Its own name in other letters is no second name: that rename goes through.
        let upper = fixture.url("A.txt")
        #expect(!FileChanges.areTwoNamesOfOneFile(a, upper))
        try FileChanges.move(a, to: upper)
        #expect(try fixture.names().contains("A.txt"))
        // A file with one name is never two.
        let single = try fixture.file("single.txt", "S")
        #expect(!FileChanges.areTwoNamesOfOneFile(single, fixture.url("other.txt")))
    }

    // MARK: Duplicate

    @Test func duplicateMakesFindersCopyNamesAndUndoSendsTheCopiesToTheTrash() async throws {
        let fixture = try ListingFixture()
        let operations = FileOperations(trash: trash.trasher)
        let report = try fixture.file("report.pdf", "pages")
        let folder = try fixture.folder("Folder")
        try fixture.file("Folder/inside.txt", "in")
        let copies = try await operations.duplicate([report, folder])
        #expect(copies.map(\.lastPathComponent) == ["report copy.pdf", "Folder copy"])
        #expect(try text(copies[0]) == "pages")
        #expect(try fixture.names(in: "Folder copy") == ["inside.txt"])
        #expect(operations.undoManager.undoMenuItemTitle == "Undo Duplicate of 2 Items")
        // Again: the next free names.
        let again = try await operations.duplicate([report])
        #expect(again.map(\.lastPathComponent) == ["report copy 2.pdf"])
        #expect(operations.undoManager.undoMenuItemTitle == "Undo Duplicate of “report.pdf”")

        operations.undoManager.undo()
        await operations.idle()
        operations.undoManager.undo()
        await operations.idle()
        #expect(try visibleNames(fixture) == ["report.pdf", "Folder"])
        #expect(trash.names == ["report copy 2.pdf", "report copy.pdf", "Folder copy"])
        operations.undoManager.redo()
        await operations.idle()
        #expect(try visibleNames(fixture) == ["report.pdf", "Folder", "report copy.pdf", "Folder copy"])
    }

    // MARK: Copy into a folder

    @Test func copyingIntoAnotherFolderAsksOnlyAboutNamesThatAreTaken() async throws {
        let fixture = try ListingFixture()
        let operations = FileOperations(trash: trash.trasher)
        let a = try fixture.file("a.txt", "new A")
        let b = try fixture.file("b.txt", "new B")
        let destination = try fixture.folder("Destination")
        try fixture.file("Destination/a.txt", "old A")
        var asked: [String] = []
        let copies = try await operations.copy([a, b], into: destination) { existing in
            asked.append(existing.lastPathComponent)
            return .keepBoth
        }
        #expect(asked == ["a.txt"])
        #expect(copies.map(\.lastPathComponent) == ["a 2.txt", "b.txt"])
        #expect(try text(destination.appendingPathComponent("a.txt")) == "old A")
        #expect(try text(destination.appendingPathComponent("a 2.txt")) == "new A")
        #expect(operations.undoManager.undoMenuItemTitle == "Undo Copy of 2 Items")
        operations.undoManager.undo()
        await operations.idle()
        #expect(try fixture.names(in: "Destination") == ["a.txt"])
    }

    @Test func replaceSendsTheOldItemToTheTrashAndUndoBringsItBack() async throws {
        let fixture = try ListingFixture()
        let operations = FileOperations(trash: trash.trasher)
        let a = try fixture.file("a.txt", "new A")
        let destination = try fixture.folder("Destination")
        let old = try fixture.file("Destination/a.txt", "old A")
        try await operations.copy([a], into: destination) { _ in .replace }
        #expect(try text(old) == "new A")
        #expect(trash.names == ["a.txt"])
        // Undo: the copy goes to the Trash, the old file is back with its contents.
        operations.undoManager.undo()
        await operations.idle()
        #expect(try text(old) == "old A")
        #expect(try fixture.names(in: "Destination") == ["a.txt"])
        // Redo: replaced again.
        operations.undoManager.redo()
        await operations.idle()
        #expect(try text(old) == "new A")
    }

    /// Finder's Merge: a folder copied onto a folder of the same name becomes one with it. What only the
    /// copied folder has is added; of two files of one name the newer stays (the older one that gives way
    /// goes to the Trash); folders inside are merged the same way; what only the folder there has is left
    /// alone. Undo takes the added items away again and brings back what gave way.
    @Test func mergeCombinesTwoFoldersKeepingTheNewerOfEachPair() async throws {
        let fixture = try ListingFixture()
        let operations = FileOperations(trash: trash.trasher)
        let old = Date(timeIntervalSince1970: 1_600_000_000)
        let new = Date(timeIntervalSince1970: 1_700_000_000)
        func dated(_ name: String, _ words: String, _ date: Date) throws {
            let url = try fixture.file(name, words)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
        try fixture.folder("From/Photos/Sub")
        try fixture.folder("To/Photos/Sub")
        // The folder that is copied.
        try dated("From/Photos/only here.txt", "added", new)
        try dated("From/Photos/both newer here.txt", "from the copy", new)
        try dated("From/Photos/both older here.txt", "from the copy", old)
        try dated("From/Photos/Sub/inner.txt", "added inside", new)
        // The folder that is there.
        try dated("To/Photos/both newer here.txt", "was there", old)
        try dated("To/Photos/both older here.txt", "was there", new)
        try dated("To/Photos/only there.txt", "untouched", old)
        try dated("To/Photos/Sub/there.txt", "untouched inside", old)
        let source = fixture.url("From/Photos", isDirectory: true)
        let destination = fixture.url("To", isDirectory: true)
        var plainQuestions = 0
        var folderQuestions: [String] = []
        let made = try await operations.copy([source], into: destination, onConflict: { _ in
            plainQuestions += 1
            return .stop
        }, onFolderConflict: { existing in
            folderQuestions.append(existing.lastPathComponent)
            return .merge
        })
        // Asked once, as a folder, with Merge on offer.
        #expect(plainQuestions == 0)
        #expect(folderQuestions == ["Photos"])
        #expect(try fixture.names(in: "To") == ["Photos"])
        #expect(try fixture.names(in: "To/Photos") == ["only here.txt", "both newer here.txt", "both older here.txt", "only there.txt", "Sub"])
        #expect(try fixture.names(in: "To/Photos/Sub") == ["inner.txt", "there.txt"])
        #expect(try text(fixture.url("To/Photos/only here.txt")) == "added")
        #expect(try text(fixture.url("To/Photos/both newer here.txt")) == "from the copy")
        #expect(try text(fixture.url("To/Photos/both older here.txt")) == "was there")
        #expect(try text(fixture.url("To/Photos/only there.txt")) == "untouched")
        // The copied folder is as it was.
        #expect(try fixture.names(in: "From/Photos") == ["only here.txt", "both newer here.txt", "both older here.txt", "Sub"])
        // The one older file that gave way is in the Trash.
        #expect(trash.names == ["both newer here.txt"])
        #expect(Set(made.map(\.lastPathComponent)) == ["only here.txt", "both newer here.txt", "inner.txt"])

        operations.undoManager.undo()
        await operations.idle()
        #expect(try fixture.names(in: "To/Photos") == ["both newer here.txt", "both older here.txt", "only there.txt", "Sub"])
        #expect(try fixture.names(in: "To/Photos/Sub") == ["there.txt"])
        #expect(try text(fixture.url("To/Photos/both newer here.txt")) == "was there")
    }

    /// Merge is offered only for a folder onto a folder: a file in the way, or a package, is asked about
    /// the plain way; and without the folder question, folders are asked about the plain way too.
    @Test func mergeIsOnlyOfferedForAFolderOntoAFolder() async throws {
        let fixture = try ListingFixture()
        let operations = FileOperations(trash: trash.trasher)
        let file = try fixture.file("report.txt", "new")
        try fixture.folder("From/Notes")
        try fixture.application("From/Tool.app")
        try fixture.folder("To/Notes")
        try fixture.application("To/Tool.app")
        try fixture.file("To/report.txt", "old")
        let destination = fixture.url("To", isDirectory: true)
        var plain: [String] = []
        var folders: [String] = []
        try await operations.copy([file, fixture.url("From/Notes", isDirectory: true), fixture.url("From/Tool.app", isDirectory: true)],
                                  into: destination, onConflict: { existing in
            plain.append(existing.lastPathComponent)
            return .skip
        }, onFolderConflict: { existing in
            folders.append(existing.lastPathComponent)
            return .skip
        })
        #expect(plain == ["report.txt", "Tool.app"])
        #expect(folders == ["Notes"])
        // No folder question given: the folder is asked about like anything else.
        plain = []
        try await operations.copy([fixture.url("From/Notes", isDirectory: true)], into: destination) { existing in
            plain.append(existing.lastPathComponent)
            return .skip
        }
        #expect(plain == ["Notes"])
    }

    @Test func skipLeavesOneOutAndStopEndsTheCopyWhereItIs() async throws {
        let fixture = try ListingFixture()
        let operations = FileOperations(trash: trash.trasher)
        let files = try ["a.txt", "b.txt", "c.txt"].map { try fixture.file($0, "new") }
        let destination = try fixture.folder("Destination")
        try fixture.file("Destination/a.txt", "old")
        try fixture.file("Destination/c.txt", "old")
        // Skip a, then stop at c: only b was copied.
        var answers: [FileOperations.ConflictAnswer] = [.skip, .stop]
        let copies = try await operations.copy(files, into: destination) { _ in answers.removeFirst() }
        #expect(copies.map(\.lastPathComponent) == ["b.txt"])
        #expect(try text(destination.appendingPathComponent("a.txt")) == "old")
        #expect(try text(destination.appendingPathComponent("c.txt")) == "old")
        #expect(operations.undoManager.undoMenuItemTitle == "Undo Copy of “b.txt”")
    }

    @Test func pastingIntoTheSameFolderMakesACopyWithoutAsking() async throws {
        let fixture = try ListingFixture()
        let operations = FileOperations(trash: trash.trasher)
        let a = try fixture.file("a.txt", "A")
        var asked = 0
        let copies = try await operations.copy([a], into: fixture.root) { _ in
            asked += 1
            return .stop
        }
        #expect(asked == 0)
        #expect(copies.map(\.lastPathComponent) == ["a copy.txt"])
    }

    // MARK: Move

    @Test func movingIntoAnotherFolderOnTheSameDiskIsUndoneByMovingBack() async throws {
        let fixture = try ListingFixture()
        let operations = FileOperations(trash: trash.trasher)
        let a = try fixture.file("a.txt", "A")
        let b = try fixture.folder("B")
        let destination = try fixture.folder("Destination")
        let moved = try await operations.move([a, b], into: destination) { _ in .stop }
        #expect(moved.map(\.lastPathComponent) == ["a.txt", "B"])
        #expect(try fixture.names() == ["Destination"])
        #expect(try fixture.names(in: "Destination") == ["a.txt", "B"])
        #expect(operations.undoManager.undoMenuItemTitle == "Undo Move of 2 Items")
        operations.undoManager.undo()
        await operations.idle()
        #expect(try fixture.names() == ["a.txt", "B", "Destination"])
        #expect(try fixture.names(in: "Destination").isEmpty)
        operations.undoManager.redo()
        await operations.idle()
        #expect(try fixture.names(in: "Destination") == ["a.txt", "B"])
    }

    @Test func aMoveOntoATakenNameAsksAndReplaceSendsTheOldItemToTheTrash() async throws {
        let fixture = try ListingFixture()
        let operations = FileOperations(trash: trash.trasher)
        let a = try fixture.file("a.txt", "new A")
        let destination = try fixture.folder("Destination")
        let old = try fixture.file("Destination/a.txt", "old A")
        var asked: [String] = []
        try await operations.move([a], into: destination) { existing in
            asked.append(existing.lastPathComponent)
            return .replace
        }
        #expect(asked == ["a.txt"])
        #expect(try text(old) == "new A")
        #expect(try fixture.names() == ["Destination"])
        #expect(trash.names == ["a.txt"])
        // Undo: the moved file goes back, and the one it replaced is back in its place.
        operations.undoManager.undo()
        await operations.idle()
        #expect(try text(a) == "new A")
        #expect(try text(old) == "old A")
        #expect(trash.names.isEmpty)
    }

    @Test func keepBothGivesTheMovedItemTheNextFreeNameAndItemsAlreadyThereStay() async throws {
        let fixture = try ListingFixture()
        let operations = FileOperations(trash: trash.trasher)
        let a = try fixture.file("a.txt", "new A")
        let destination = try fixture.folder("Destination")
        let there = try fixture.file("Destination/a.txt", "old A")
        // An item that is in the folder already is not moved (and nothing is asked about it).
        var asked = 0
        let moved = try await operations.move([there, a], into: destination) { _ in
            asked += 1
            return .keepBoth
        }
        #expect(asked == 1)
        #expect(moved.map(\.lastPathComponent) == ["a 2.txt"])
        #expect(try text(there) == "old A")
        #expect(try fixture.names(in: "Destination") == ["a.txt", "a 2.txt"])
    }

    // MARK: Trash

    @Test func itemsGoToTheTrashAndUndoPutsEachBackWhereItWas() async throws {
        let fixture = try ListingFixture()
        let operations = FileOperations(trash: trash.trasher)
        let a = try fixture.file("a.txt", "A")
        let folder = try fixture.folder("Folder")
        try fixture.file("Folder/inside.txt", "in")
        try fixture.file("stays.txt")
        let gone = try await operations.trash([a, folder])
        #expect(gone == [a, folder])
        #expect(try fixture.names() == ["stays.txt"])
        #expect(trash.names == ["a.txt", "Folder"])
        #expect(operations.undoManager.undoMenuItemTitle == "Undo Move of 2 Items")
        operations.undoManager.undo()
        await operations.idle()
        #expect(try fixture.names() == ["a.txt", "Folder", "stays.txt"])
        #expect(try text(a) == "A")
        #expect(try fixture.names(in: "Folder") == ["inside.txt"])
        #expect(trash.names.isEmpty)
        operations.undoManager.redo()
        await operations.idle()
        #expect(try fixture.names() == ["stays.txt"])
    }

    @Test func undoOfATrashIsRefusedWhenTheNameWasTakenMeanwhile() async throws {
        let fixture = try ListingFixture()
        let operations = FileOperations(trash: trash.trasher)
        var problems: [String] = []
        operations.onUndoFailure = { problems.append($0) }
        let a = try fixture.file("a.txt", "old")
        try await operations.trash([a])
        try fixture.file("a.txt", "newcomer")
        operations.undoManager.undo()
        await operations.idle()
        #expect(try text(a) == "newcomer")
        #expect(trash.names == ["a.txt"])
        #expect(problems.count == 1)
    }

    /// A list view with a folder open, Select All, Move to Trash: the folder and the items inside it are
    /// all selected. Each was trashed in turn, and the first item inside, gone with its folder by then,
    /// stopped everything with "can't be moved to the Trash". Only the outermost items are moved.
    @Test func aFolderAndItemsInsideItGoToTheTrashAsOne() async throws {
        let fixture = try ListingFixture()
        let operations = FileOperations(trash: trash.trasher)
        let folder = try fixture.folder("Folder")
        let inside = try fixture.file("Folder/inside.txt", "in")
        let deeper = try fixture.folder("Folder/Deeper")
        let deepest = try fixture.file("Folder/Deeper/deepest.txt", "deep")
        let after = try fixture.file("z.txt", "Z")
        let gone = try await operations.trash([folder, deeper, deepest, inside, after])
        #expect(gone == [folder, after])
        #expect(try fixture.names().isEmpty)
        #expect(trash.names == ["Folder", "z.txt"])
        #expect(operations.undoManager.undoMenuItemTitle == "Undo Move of 2 Items")
        operations.undoManager.undo()
        await operations.idle()
        #expect(try fixture.names() == ["Folder", "z.txt"])
        #expect(try fixture.names(in: "Folder") == ["inside.txt", "Deeper"])
        #expect(try text(deepest) == "deep")
        #expect(trash.names.isEmpty)
    }

    @Test func theOutermostItemsOfASelection() {
        func outermost(_ paths: [String]) -> [String] {
            FileOperations.outermost(paths.map { URL(fileURLWithPath: $0) }).map(\.path)
        }
        #expect(outermost([]) == [])
        #expect(outermost(["/a/b", "/a/c"]) == ["/a/b", "/a/c"])
        // Inside another one, however deep and in whatever order; the order of the rest is kept.
        #expect(outermost(["/a/z", "/a/b/c/d", "/a/b", "/a/b/c"]) == ["/a/z", "/a/b"])
        // A name that only begins like another one is not inside it.
        #expect(outermost(["/a/Folder", "/a/Folder 2", "/a/Folder 2/x", "/a/Fold"]) == ["/a/Folder", "/a/Folder 2", "/a/Fold"])
        // The same item twice is one item.
        #expect(outermost(["/a/b", "/a/b/", "/a/b"]).count == 1)
        // Everything is inside the root.
        #expect(outermost(["/", "/a", "/a/b"]) == ["/"])
    }

    /// The Trash was emptied and another item of the same name put there since: Undo does not take that
    /// other item for the one it trashed (it was moved to the first one's old place without a check).
    @Test func undoOfATrashLeavesAnotherItemOfThatNameInTheTrashAlone() async throws {
        let fixture = try ListingFixture()
        let operations = FileOperations(trash: trash.trasher)
        var problems: [String] = []
        operations.onUndoFailure = { problems.append($0) }
        let a = try fixture.file("a.txt", "mine")
        try await operations.trash([a])
        let inTrash = trash.folder.appendingPathComponent("a.txt")
        try FileManager.default.removeItem(at: inTrash)
        try "someone else's".write(to: inTrash, atomically: false, encoding: .utf8)
        operations.undoManager.undo()
        await operations.idle()
        #expect(try fixture.names().isEmpty)
        #expect(try text(inTrash) == "someone else's")
        #expect(problems.count == 1)
        #expect(problems.first?.contains("a.txt") == true)
        // An item that is simply gone from the Trash is said to be gone.
        let b = try fixture.file("b.txt", "B")
        try await operations.trash([b])
        try FileManager.default.removeItem(at: trash.folder.appendingPathComponent("b.txt"))
        operations.undoManager.undo()
        await operations.idle()
        #expect(problems.count == 2)
        #expect(problems.last?.contains("no longer in the Trash") == true)
    }

    /// An item that cannot be moved, after others that were: it was passed over in silence. It is told, and
    /// what was moved before it can still be undone.
    @Test func aMoveThatFailsPartWayIsToldAndWhatWasMovedCanBeUndone() async throws {
        let fixture = try ListingFixture()
        let operations = FileOperations(trash: trash.trasher)
        let a = try fixture.file("a.txt", "A")
        let outer = try fixture.folder("Outer")
        let inner = try fixture.folder("Outer/Inner")
        let never = try fixture.file("never.txt", "N")
        await #expect(throws: FileChangeError.intoItself(outer)) {
            try await operations.move([a, outer, never], into: inner) { _ in .stop }
        }
        #expect(try fixture.names() == ["Outer", "never.txt"])
        #expect(try fixture.names(in: "Outer/Inner") == ["a.txt"])
        #expect(operations.undoManager.undoMenuItemTitle == "Undo Move of “a.txt”")
        operations.undoManager.undo()
        await operations.idle()
        #expect(try fixture.names() == ["a.txt", "Outer", "never.txt"])
        // A folder and an item inside it: the item goes with its folder, and is no second thing to move.
        let destination = try fixture.folder("Destination")
        let box = try fixture.folder("Box")
        let inBox = try fixture.file("Box/in.txt", "in")
        let moved = try await operations.move([box, inBox], into: destination) { _ in .stop }
        #expect(moved.map(\.lastPathComponent) == ["Box"])
        #expect(try fixture.names(in: "Destination/Box") == ["in.txt"])
    }

    @Test func aDuplicateThatFailsPartWayIsToldAndTheCopiesMadeStay() async throws {
        let fixture = try ListingFixture()
        let operations = FileOperations(trash: trash.trasher)
        let a = try fixture.file("a.txt", "A")
        let missing = fixture.url("missing.txt")
        await #expect(throws: FileChangeError.notFound(missing)) {
            try await operations.duplicate([a, missing])
        }
        #expect(try visibleNames(fixture) == ["a.txt", "a copy.txt"])
        #expect(operations.undoManager.undoMenuItemTitle == "Undo Duplicate of “a.txt”")
        operations.undoManager.undo()
        await operations.idle()
        #expect(try visibleNames(fixture) == ["a.txt"])
        #expect(trash.names == ["a copy.txt"])
        // Nothing made at all: the failure, and nothing to undo.
        let other = FileOperations(trash: trash.trasher)
        await #expect(throws: FileChangeError.notFound(missing)) { try await other.duplicate([missing]) }
        #expect(!other.undoManager.canUndo)
    }

    @Test func anItemThatIsGoneCannotBeTrashed() async throws {
        let fixture = try ListingFixture()
        let operations = FileOperations(trash: trash.trasher)
        let missing = fixture.url("nothing.txt")
        await #expect(throws: FileChangeError.notFound(missing)) { try await operations.trash([missing]) }
        #expect(!operations.undoManager.canUndo)
    }
}
