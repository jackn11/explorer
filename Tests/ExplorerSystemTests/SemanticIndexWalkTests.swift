import CryptoKit
import Foundation
import Testing
@testable import ExplorerSystem

/// How a look goes through the folders: what it passes over, that it keeps no more on the way than the index
/// could take (however many files there are), and how a file's stamp is told.
@Suite struct SemanticIndexWalkTests {
    private func scratch() throws -> URL {
        let made = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        // (Its real path: a walk hands over real paths, and the temporary folder is reached through a link.)
        guard let real = realpath(made.path, nil) else { return made }
        defer { free(real) }
        return URL(fileURLWithPath: String(cString: real), isDirectory: true)
    }

    private func write(_ text: String, _ name: String, in folder: URL, daysOld: Double = 0) throws {
        let file = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
        if daysOld > 0 {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -daysOld * 86400)], ofItemAtPath: file.path)
        }
    }

    /// A model that answers at once.
    private final class Quick: TextEmbedding, @unchecked Sendable {
        let name = "quick"
        let dimension = 4
        let needsCentring = false
        let closeScore: Float? = nil
        let passageBudget = 60
        func cost(of text: String) -> Int { text.split(whereSeparator: { $0.isWhitespace }).count }
        func vector(for text: String, isQuery: Bool) -> [Float]? { [1, 0, 0, 0] }
    }

    private func walked(_ folder: URL) -> [String: DocumentText.Found] {
        var found: [String: DocumentText.Found] = [:]
        DocumentText.walk([folder]) { document in
            found[String(document.path.dropFirst(folder.path.count + 1))] = document
            return true
        }
        return found
    }

    // MARK: The walk

    @Test func theWalkPassesOverWhatIsHiddenAndFollowsNoLinks() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = FileManager.default
        try write("a note about the heron", "notes.txt", in: folder)
        try write("more about the kettle", "sub/deep/more.md", in: folder)
        try write("a picture, were it one", "sub/Snap.PNG", in: folder)
        try write("nothing to read here", "sub/thing.bin", in: folder)
        // Hidden: by the name, and by the flag (a file, and a folder with a file in it).
        try write("unseen", ".hidden.txt", in: folder)
        try write("unseen", ".git/config.txt", in: folder)
        try write("unseen", "flagged.txt", in: folder)
        try write("unseen", "unseen/inside.txt", in: folder)
        #expect(chflags(folder.appendingPathComponent("flagged.txt").path, UInt32(UF_HIDDEN)) == 0)
        #expect(chflags(folder.appendingPathComponent("unseen").path, UInt32(UF_HIDDEN)) == 0)
        // What tools fill.
        try write("fetched", "node_modules/left/pad.js", in: folder)
        try write("made", "sub/build/out.txt", in: folder)
        // Packages: a document that is a folder, and one that is no document.
        try write("a slide", "Deck.key/Index/slide.txt", in: folder)
        try write("inside an application", "Thing.app/Contents/notes.txt", in: folder)
        // A folder the Finder was told is a package (no ending says so): not gone into either.
        try write("inside a folder marked as a package", "Marked/inside.txt", in: folder)
        var mark = [UInt8](repeating: 0, count: 32)
        mark[8] = 0x20
        #expect(setxattr(folder.appendingPathComponent("Marked").path, "com.apple.FinderInfo", mark, 32, 0, 0) == 0)
        // A folder with an ending that is no package is gone into.
        try write("a note in a folder with a dot in its name", "v1.2/inside.txt", in: folder)
        // Links, to a file and to a folder.
        try files.createSymbolicLink(at: folder.appendingPathComponent("link.txt"), withDestinationURL: folder.appendingPathComponent("notes.txt"))
        try files.createSymbolicLink(at: folder.appendingPathComponent("linked"), withDestinationURL: folder.appendingPathComponent("sub"))

        let found = walked(folder)
        #expect(found.keys.sorted() == ["Deck.key", "notes.txt", "sub/Snap.PNG", "sub/deep/more.md", "v1.2/inside.txt"])
        #expect(found["notes.txt"]?.kind == .plain && found["sub/Snap.PNG"]?.kind == .picture && found["Deck.key"]?.kind == .iWork)
        #expect(found["notes.txt"]?.stamp.size == 22 && found["Deck.key"]?.stamp.size == -1)
        #expect(found.values.allSatisfy { !$0.isElsewhere } && found["Deck.key"]?.url.hasDirectoryPath == true && found["notes.txt"]?.url.hasDirectoryPath == false)
        // Each with the stamp its file has when asked by itself.
        for (name, document) in found { #expect(document.stamp == SemanticIndex.Stamp.of(folder.appendingPathComponent(name)), "\(name)") }
        // The same documents as a list, in the order of their paths.
        #expect(DocumentText.documents(under: [folder]).map(\.lastPathComponent) == ["Deck.key", "notes.txt", "Snap.PNG", "more.md", "inside.txt"])
        // A folder to walk that is itself a link gives nothing; one reached through a link gives real paths.
        #expect(walked(folder.appendingPathComponent("linked")).isEmpty)
        let through = folder.appendingPathComponent("linked/deep", isDirectory: true)
        var paths: [String] = []
        DocumentText.walk([through]) { paths.append($0.path); return true }
        #expect(paths == [folder.appendingPathComponent("sub/deep/more.md").path])
        // A folder that is not there gives nothing, and the walk ends when it is told to.
        #expect(walked(folder.appendingPathComponent("missing")).isEmpty)
        var met = 0
        DocumentText.walk([folder]) { _ in met += 1; return false }
        #expect(met == 1)
    }

    // MARK: What is kept on the way

    @Test func noMoreIsKeptOnTheWayThanTwiceWhatTheIndexTakesAndItIsTheMostRecent() {
        var gathered = SemanticIndex.Gathered(most: 3)
        var most = 0
        // Forty documents of each sort, met in no order of their dates (date 1 is the oldest, 40 the newest).
        for step in 0..<40 {
            let age = Double((step * 17) % 40 + 1)
            for (name, kind) in [("letter \(step).txt", DocumentText.Kind.plain), ("reader \(step).swift", .plain), ("rows \(step).csv", .data)] {
                let document = DocumentText.Found(path: "/fixtures/desk/" + name, kind: kind, stamp: SemanticIndex.Stamp(size: 1, modified: age + (kind == .data ? 0.5 : 0)), isElsewhere: false)
                if gathered.add(document, held: false) { gathered.thin() }
                most = max(most, gathered.all.count)
            }
        }
        // Never more than twice three of each of the two sorts (writing; code and rows).
        #expect(most <= 12)
        func newest(_ ending: String) -> [Double] { gathered.all.filter { $0.path.hasSuffix(ending) }.map(\.stamp.modified).sorted().suffix(3).map { $0 } }
        #expect(newest(".txt") == [38, 39, 40])
        // Code and rows are one sort: its three most recent are the rows of dates 39.5 and 40.5 and the code of 40.
        let others = gathered.all.filter { !$0.path.hasSuffix(".txt") }.map(\.stamp.modified).sorted().suffix(3).map { $0 }
        #expect(others == [39.5, 40, 40.5])

        // Where Spotlight says when a file was last opened, that counts for how recent it is.
        var opened = SemanticIndex.Gathered(most: 2)
        opened.setOrder(opened: ["/fixtures/desk/old favourite.txt": 500], heldFirst: false)
        for (name, date) in [("old favourite.txt", 1.0), ("a.txt", 10), ("b.txt", 20), ("c.txt", 30), ("d.txt", 40), ("e.txt", 50)] {
            if opened.add(DocumentText.Found(path: "/fixtures/desk/" + name, kind: .plain, stamp: SemanticIndex.Stamp(size: 1, modified: date), isElsewhere: false), held: false) { opened.thin() }
        }
        opened.thin()
        #expect(Set(opened.all.map { ($0.path as NSString).lastPathComponent }).isSuperset(of: ["old favourite.txt", "e.txt"]))

        // Where it has not said, and an index is kept, what the index holds stays before what it does not.
        var kept = SemanticIndex.Gathered(most: 2)
        kept.setOrder(opened: nil, heldFirst: true)
        for (name, date, held) in [("held one.txt", 1.0, true), ("held two.txt", 2, true), ("new a.txt", 30, false), ("new b.txt", 40, false)] {
            if kept.add(DocumentText.Found(path: "/fixtures/desk/" + name, kind: .plain, stamp: SemanticIndex.Stamp(size: 1, modified: date), isElsewhere: false), held: held) { kept.thin() }
        }
        #expect(Set(kept.all.map { ($0.path as NSString).lastPathComponent }) == ["held one.txt", "held two.txt"])
    }

    @Test func withFarMoreFilesThanItTakesTheIndexHoldsTheMostRecentOfThem() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Sixty notes and sixty files of code, of every age from one day to sixty, in no order of their names.
        for number in 0..<60 {
            let days = Double((number * 37) % 60 + 1)
            try write("a note about the heron, written \(Int(days)) days ago", String(format: "notes/note %02d.txt", number), in: folder, daysOld: days)
            try write("func kettle\(number)() {}", String(format: "code/tool %02d.swift", number), in: folder, daysOld: days / 100)
        }
        func held(_ index: SemanticIndex) -> [String] {
            index.search("anything", limit: 20, holdingBackAlike: nil).map(\.url.lastPathComponent).sorted()
        }
        // The five notes changed most recently are those of one to five days ago.
        let newest = (0..<60).filter { ($0 * 37) % 60 + 1 <= 5 }.map { String(format: "note %02d.txt", $0) }.sorted()
        let index = SemanticIndex(embedding: Quick(), folder: nil)
        index.lastOpened = { _ in [:] }
        let built = index.build(roots: [folder], maxDocuments: 5)
        #expect(built.files == 5 && built.filesLeftOut == 115)
        #expect(held(index) == newest)
        // Another look reads nothing and says the same.
        let again = index.build(roots: [folder], maxDocuments: 5)
        #expect(again.filesFound == 0 && again.files == 5 && again.filesLeftOut == 115)
        // An old note written again is among the most recent now: it is read, and the oldest of the five goes.
        let oldest = String(format: "note %02d.txt", (0..<60).first { ($0 * 37) % 60 + 1 == 60 } ?? 0)
        let fifth = String(format: "note %02d.txt", (0..<60).first { ($0 * 37) % 60 + 1 == 5 } ?? 0)
        try write("the note about the heron, written again", "notes/" + oldest, in: folder)
        let after = index.build(roots: [folder], maxDocuments: 5)
        #expect(after.files == 5 && after.filesRead == 1)
        #expect(held(index).contains(oldest) && !held(index).contains(fifth))
    }

    // MARK: The rest after a look that took long

    @Test func whereGoingThroughTheFoldersTakesLongTheyRestBetweenLooks() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let docs = folder.appendingPathComponent("docs", isDirectory: true)
        try write("a note about the heron", "docs/first.txt", in: folder)
        let service = LiveSemanticSearch(folders: [docs], store: folder.appendingPathComponent("store", isDirectory: true), models: nil, download: nil,
                                         modelIn: { _ in nil }, fallback: { Quick() }, transcriber: nil)
        defer { service.stopWatching() }
        await service.update()
        #expect(await service.status().files == 1)
        // As if going through the folders had taken hours: a change is not looked at by itself for now…
        service.restFromWalksOf = 0
        service.restPerWalk = 1e12
        try write("a note about the kettle", "docs/second.txt", in: folder)
        service.scheduleLook(after: 0)
        try await Task.sleep(for: .milliseconds(400))
        #expect(await service.status().files == 1)
        // …while a build someone asks for is made at once.
        #expect(await service.build(fresh: false) { _ in }.files == 2)
        // Where it takes no time, a look follows the change as before.
        service.stopWatching()
        service.restFromWalksOf = 1
        service.restPerWalk = 20
        try write("a note about the tulips", "docs/third.txt", in: folder)
        service.scheduleLook(after: 0)
        let patience = Date().addingTimeInterval(20)
        while await service.status().files < 3, Date() < patience { try await Task.sleep(for: .milliseconds(20)) }
        #expect(await service.status().files == 3)
        // What the last walk came to is kept in numbers: the files and folders looked at, and the documents.
        try write("nothing the index reads", "docs/other.bin", in: folder)
        let index = SemanticIndex(embedding: Quick(), folder: nil)
        _ = index.build(roots: [docs])
        #expect(index.lastWalk.looked == 4 && index.lastWalk.documents == 3 && index.lastWalk.seconds >= 0)
    }

    // MARK: Stamps

    @Test func aFilesStampIsItsSizeAndDateAsTheSystemTellsThem() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        try write("a note about the heron", "note.txt", in: folder, daysOld: 3.25)
        let file = folder.appendingPathComponent("note.txt")
        let stamp = SemanticIndex.Stamp.of(file)
        // The very numbers Foundation gives (which is what earlier versions kept).
        let values = try URL(fileURLWithPath: file.path).resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        #expect(stamp.size == Int64(try #require(values.fileSize)))
        #expect(stamp.modified == (try #require(values.contentModificationDate)).timeIntervalSinceReferenceDate)
        // The same file: the same size, and the same date to the millionth of a second.
        #expect(stamp == SemanticIndex.Stamp(size: stamp.size, modified: stamp.modified + 0.000_000_4))
        #expect(stamp != SemanticIndex.Stamp(size: stamp.size, modified: stamp.modified + 0.001))
        #expect(stamp != SemanticIndex.Stamp(size: stamp.size + 1, modified: stamp.modified))
        #expect(stamp != SemanticIndex.Stamp.unfinished)
        // A file that is not there, and a folder (which has no size of its own).
        #expect(SemanticIndex.Stamp.of(folder.appendingPathComponent("missing.txt")) == SemanticIndex.Stamp(size: -1, modified: 0))
        #expect(SemanticIndex.Stamp.of(folder).size == -1 && SemanticIndex.Stamp.of(folder).modified > 0)
        // A file written again has another stamp.
        try write("a longer note about the heron and the kettle", "note.txt", in: folder)
        #expect(SemanticIndex.Stamp.of(file) != stamp)
    }

    // MARK: The check of a fetched zip

    /// The SHA-256 of a file of several megabytes, read a megabyte at a time, is that of its bytes.
    @Test func aLargeFilesSumIsThatOfItsBytes() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        var bytes = Data(count: 3_500_000)
        bytes.withUnsafeMutableBytes { raw in
            for place in 0..<raw.count { raw[place] = UInt8(truncatingIfNeeded: place &* 31 &+ place / 4099) }
        }
        let file = folder.appendingPathComponent("large.bin")
        try bytes.write(to: file)
        let expected = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        #expect(try SemanticModelDownload.sha256(of: file) == expected)
        try Data().write(to: file)
        #expect(try SemanticModelDownload.sha256(of: file) == SHA256.hash(data: Data()).map { String(format: "%02x", $0) }.joined())
    }
}
