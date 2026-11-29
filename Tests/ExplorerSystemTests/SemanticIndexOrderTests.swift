import Foundation
import Testing
@testable import ExplorerSystem

/// In what order the index reads documents, the most it takes, what is searched while it reads, the folders
/// nobody searches, and other folders chosen. Everything happens in scratch folders, with stand-ins for the
/// model; nothing of the user's is read. (A scratch folder is not indexed by Spotlight, so documents there
/// go by when they were last changed.)
@Suite struct SemanticIndexOrderTests {
    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func write(_ text: String, to url: URL, daysAgo: Double) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-daysAgo * 86_400)], ofItemAtPath: url.path)
    }

    /// Notes which of the test's documents each passage it is asked for comes from (each passage names its
    /// document).
    private final class Recorder: TextEmbedding, @unchecked Sendable {
        static let names = ["newest", "middle", "oldest"]
        private let lock = NSLock()
        private var asked: [String] = []
        /// The documents in the order they were first read.
        var documents: [String] {
            lock.withLock { asked }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        }
        var name: String { "recorder" }
        var dimension: Int { 2 }
        var needsCentring: Bool { false }
        var closeScore: Float? { nil }
        var passageBudget: Int { 40 }
        func cost(of text: String) -> Int { text.split(whereSeparator: { $0.isWhitespace }).count }
        func vector(for text: String, isQuery: Bool) -> [Float]? {
            if !isQuery, let name = Self.names.first(where: { text.contains($0) }) {
                lock.withLock { asked.append(name) }
            }
            return [1, Float(text.count % 7)]
        }
    }

    /// Counts a few known words, and holds every passage that has "held" in it until let go.
    private final class Gate: TextEmbedding, @unchecked Sendable {
        static let words = ["heron", "marsh", "held"]
        private let condition = NSCondition()
        private var open = false
        func letGo() {
            condition.withLock { open = true }
            condition.broadcast()
        }
        var name: String { "gate" }
        var dimension: Int { Self.words.count }
        var needsCentring: Bool { false }
        var closeScore: Float? { nil }
        var passageBudget: Int { 40 }
        func cost(of text: String) -> Int { text.split(whereSeparator: { $0.isWhitespace }).count }
        func vector(for text: String, isQuery: Bool) -> [Float]? {
            let found = text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
            if !isQuery, found.contains("held") {
                condition.lock()
                while !open { condition.wait() }
                condition.unlock()
            }
            return Self.words.map { word in 1 + Float(found.filter { $0 == word }.count) }
        }
    }

    /// A value a background thread sets and a test reads.
    private final class Box<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Value?
        var value: Value? { lock.withLock { stored } }
        func set(_ value: Value) { lock.withLock { stored = value } }
    }

    @Test func theMostRecentDocumentsAreReadFirstAndTheOldestLeftOutAboveTheMost() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        try write("a note from a month ago", to: folder.appendingPathComponent("oldest.txt"), daysAgo: 30)
        try write("a note from yesterday", to: folder.appendingPathComponent("newest.txt"), daysAgo: 1)
        try write("a note from last week", to: folder.appendingPathComponent("middle.txt"), daysAgo: 10)
        let model = Recorder()
        let index = SemanticIndex(embedding: model, folder: nil)
        let done = await index.built(roots: [folder], workers: 1, maxDocuments: 2)
        #expect(model.documents == ["newest", "middle"])
        #expect(done.files == 2 && done.filesLeftOut == 1)
        // With room for all of them, all are read, newest first.
        let all = Recorder()
        let roomy = await SemanticIndex(embedding: all, folder: nil).built(roots: [folder], workers: 1)
        #expect(all.documents == ["newest", "middle", "oldest"])
        #expect(roomy.files == 3 && roomy.filesLeftOut == 0)
    }

    @Test func whatIsReadIsSearchedBeforeTheBuildIsDone() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        try write("a heron stood by the marsh", to: folder.appendingPathComponent("heron.txt"), daysAgo: 1)
        try write("held back for now", to: folder.appendingPathComponent("waiting.txt"), daysAgo: 5)
        let model = Gate()
        let index = SemanticIndex(embedding: model, folder: nil)
        let result = Box<SemanticIndexStatus>()
        DispatchQueue.global().async { result.set(index.build(roots: [folder], workers: 1, searchableAfter: 0)) }
        // The newer note is found while the build is still held on the older one.
        #expect(await waitUntil {
            index.status.isBuilding && index.search("heron marsh", limit: 5).contains { $0.url.lastPathComponent == "heron.txt" }
        })
        model.letGo()
        #expect(await waitUntil { result.value != nil })
        #expect(result.value?.files == 2 && result.value?.isBuilding == false)
    }

    @Test func theFoldersOfToolsAreNotRead() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        try write("notes", to: folder.appendingPathComponent("notes.txt"), daysAgo: 1)
        try write("the outline", to: folder.appendingPathComponent("app/outline.md"), daysAgo: 1)
        for path in ["app/node_modules/kit/readme.md", "app/build/out.txt", "app/venv/lib/notes.txt", "app/DerivedData/log.txt"] {
            try write("made by a tool", to: folder.appendingPathComponent(path), daysAgo: 1)
        }
        #expect(Set(DocumentText.documents(under: [folder]).map(\.lastPathComponent)) == ["notes.txt", "outline.md"])
    }

    @Test func otherFoldersChosenAreReadAndTheOldOnesTakenOut() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let one = folder.appendingPathComponent("one", isDirectory: true)
        let two = folder.appendingPathComponent("two", isDirectory: true)
        try write("a heron", to: one.appendingPathComponent("heron.txt"), daysAgo: 1)
        try write("the marsh", to: two.appendingPathComponent("marsh.txt"), daysAgo: 1)
        let model = Gate()
        model.letGo()
        let service = LiveSemanticSearch(folders: [one], index: SemanticIndex(embedding: model, folder: nil))
        _ = await service.build(fresh: false) { _ in }
        #expect(await service.search("heron", limit: 5).map(\.url.lastPathComponent) == ["heron.txt"])
        service.setFolders([two])
        #expect(service.folders == [two])
        // A moment later the index holds the other folder's documents and none of the first's.
        var names: [String] = []
        for _ in 0..<150 {
            names = await service.search("marsh", limit: 5).map(\.url.lastPathComponent)
            if names == ["marsh.txt"] { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(names == ["marsh.txt"])
    }
}
