import Foundation
import Testing
@testable import ExplorerCore

/// Make Alias, and aliases dropped with Option and Command. "The Trash" is a folder of the test's own.
@MainActor @Suite(.serialized) struct AliasTests {
    private let trash: FileOperationsTests.TestTrash

    init() throws {
        trash = try FileOperationsTests.TestTrash()
    }

    private func isAlias(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isAliasFileKey]))?.isAliasFile == true
    }

    private func original(of alias: URL) throws -> URL {
        try URL(resolvingAliasFileAt: alias, options: [.withoutUI, .withoutMounting])
    }

    @Test func anAliasGoesNextToItsOriginalWithFindersNameAndUndoTakesItAway() async throws {
        let fixture = try ListingFixture()
        let report = try fixture.file("report.pdf", "R")
        let operations = FileOperations(trash: trash.trasher)
        let first = try #require(try await operations.makeAliases(of: [report]).first)
        #expect(first.lastPathComponent == "report.pdf alias")
        #expect(isAlias(first))
        #expect(try original(of: first).resolvingSymlinksInPath().path == report.resolvingSymlinksInPath().path)
        #expect(operations.undoManager.undoMenuItemTitle == "Undo Make Alias of “report.pdf”")
        // A second one takes the next free name.
        let second = try #require(try await operations.makeAliases(of: [report]).first)
        #expect(second.lastPathComponent == "report.pdf alias 2")
        // Undo moves the alias to the Trash; the original stays.
        operations.undoManager.undo()
        await operations.idle()
        #expect(!FileManager.default.fileExists(atPath: second.path))
        #expect(FileManager.default.fileExists(atPath: report.path))
        // Nothing hidden is left behind.
        let names = try FileManager.default.contentsOfDirectory(atPath: fixture.root.path)
        #expect(!names.contains { $0.hasPrefix(".explorer-") })
    }

    @Test func anAliasDroppedInAnotherFolderKeepsTheNameWhileItIsFree() async throws {
        let fixture = try ListingFixture()
        let report = try fixture.file("report.pdf", "R")
        let elsewhere = try fixture.folder("Elsewhere")
        let operations = FileOperations(trash: trash.trasher)
        let made = try await operations.makeAliases(of: [report], in: elsewhere)
        #expect(made.map(\.lastPathComponent) == ["report.pdf"])
        #expect(isAlias(made[0]))
        let again = try await operations.makeAliases(of: [report], in: elsewhere)
        #expect(again.map(\.lastPathComponent) == ["report.pdf alias"])
    }

    /// Finder's Fix Alias…: an alias whose original is gone is made to point at another item. It stays
    /// an alias under the same name; the old one goes to the Trash, and Undo brings it back.
    @Test func fixAliasMakesABrokenAliasPointAtAnotherItem() async throws {
        let fixture = try ListingFixture()
        let report = try fixture.file("report.pdf", "R")
        let operations = FileOperations(trash: trash.trasher)
        let alias = try #require(try await operations.makeAliases(of: [report]).first)
        try FileManager.default.removeItem(at: report)
        #expect((try? original(of: alias)) == nil)
        let other = try fixture.file("other.pdf", "O")
        try await operations.fixAlias(alias, to: other)
        #expect(isAlias(alias))
        #expect(try original(of: alias).resolvingSymlinksInPath().path == other.resolvingSymlinksInPath().path)
        #expect(trash.names == ["report.pdf alias"])
        #expect(operations.undoManager.undoMenuItemTitle == "Undo Fix Alias")
        // Nothing hidden is left behind.
        #expect(!(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path)).contains { $0.hasPrefix(".explorer-") })
        operations.undoManager.undo()
        await operations.idle()
        // The old alias is back (it leads nowhere, as before).
        #expect(FileManager.default.fileExists(atPath: alias.path))
        #expect((try? original(of: alias)) == nil)
        // An item that is not there cannot be pointed at, and the alias is left as it is.
        let gone = fixture.url("gone.pdf")
        await #expect(throws: FileChangeError.notFound(gone)) { try await operations.fixAlias(alias, to: gone) }
        #expect(FileManager.default.fileExists(atPath: alias.path))
    }

    /// A symbolic link that leads nowhere is fixed as a symbolic link.
    @Test func fixAliasKeepsASymbolicLinkASymbolicLink() async throws {
        let fixture = try ListingFixture()
        try fixture.symbolicLink("link", to: fixture.path("missing.txt"))
        let link = fixture.url("link")
        let other = try fixture.file("other.txt", "O")
        let operations = FileOperations(trash: trash.trasher)
        try await operations.fixAlias(link, to: other)
        #expect((try link.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink == true)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == other.path)
        #expect(try String(contentsOf: link, encoding: .utf8) == "O")
        #expect(trash.names == ["link"])
    }

    @Test func anItemThatIsGoneMakesNoAlias() async throws {
        let fixture = try ListingFixture()
        let operations = FileOperations(trash: trash.trasher)
        let gone = fixture.url("gone.txt")
        await #expect(throws: FileChangeError.notFound(gone)) { try await operations.makeAliases(of: [gone]) }
    }

    @Test func aliasNamesFollowFinder() {
        let taken: Set<String> = ["a.txt alias", "a.txt alias 2", "b"]
        #expect(FileOperations.aliasName(of: "a.txt", inAnotherFolder: false) { taken.contains($0) } == "a.txt alias 3")
        #expect(FileOperations.aliasName(of: "b", inAnotherFolder: true) { taken.contains($0) } == "b alias")
        #expect(FileOperations.aliasName(of: "c", inAnotherFolder: true) { taken.contains($0) } == "c")
    }
}
