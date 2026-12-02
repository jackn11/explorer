import Foundation
import Testing
@testable import ExplorerSystem

/// Fetching the search model: from a zip in a scratch folder (a file address, so nothing goes over the
/// network), checked against its SHA-256 and unpacked; and the search service, which fetches it once when
/// its models folder has none and makes the index with it, or with the general model when it could not.
@Suite struct SemanticModelDownloadTests {
    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A zip of a folder named `name` holding `info.json`, made as Compress makes one.
    private func zip(named name: String, in folder: URL) throws -> URL {
        let model = folder.appendingPathComponent("source/\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: model, withIntermediateDirectories: true)
        try #"{"name": "stand-in"}"#.write(to: model.appendingPathComponent("info.json"), atomically: true, encoding: .utf8)
        let zip = folder.appendingPathComponent("\(name).zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--keepParent", model.path, zip.path]
        try process.run()
        process.waitUntilExit()
        return zip
    }

    private func download(_ zip: URL, sha256: String) -> SemanticModelDownload {
        SemanticModelDownload(name: "model-x", url: zip, sha256: sha256,
                              isModel: { FileManager.default.fileExists(atPath: $0.appendingPathComponent("info.json").path) })
    }

    /// What is in the models folder, hidden folders included.
    private func contents(of models: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: models.path)) ?? []).sorted()
    }

    @Test func theZipIsFetchedCheckedAndUnpackedIntoTheModelsFolder() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let zip = try zip(named: "model-x", in: folder)
        let models = folder.appendingPathComponent("models", isDirectory: true)
        let heard = Heard()
        try await download(zip, sha256: try SemanticModelDownload.sha256(of: zip)).install(into: models) { heard.add($0) }
        #expect(contents(of: models) == ["model-x"])
        #expect(FileManager.default.fileExists(atPath: models.appendingPathComponent("model-x/info.json").path))
        #expect(heard.all.last == 1)
    }

    @Test func aZipThatIsNotThePublishedOneIsRefusedAndNothingIsLeft() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let zip = try zip(named: "model-x", in: folder)
        let models = folder.appendingPathComponent("models", isDirectory: true)
        await #expect(throws: SemanticModelDownload.Failure.checksum) {
            try await download(zip, sha256: String(repeating: "0", count: 64)).install(into: models) { _ in }
        }
        #expect(contents(of: models).isEmpty)
        // A zip without the model's folder in it.
        let other = try self.zip(named: "something-else", in: folder)
        await #expect(throws: SemanticModelDownload.Failure.unpack) {
            try await download(other, sha256: try SemanticModelDownload.sha256(of: other)).install(into: models) { _ in }
        }
        #expect(contents(of: models).isEmpty)
        // Nothing to fetch.
        let missing = folder.appendingPathComponent("not-there.zip")
        await #expect(throws: (any Error).self) {
            try await download(missing, sha256: String(repeating: "0", count: 64)).install(into: models) { _ in }
        }
        #expect(contents(of: models).isEmpty)
    }

    /// A folder of the model's name that is no model (half of one, left by something else) makes way for
    /// the one fetched; kept, it would be fetched for again and again. One that is a model stays as it is.
    @Test func aFolderOfTheModelsNameThatIsNoModelMakesWayForTheOneFetched() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let zip = try zip(named: "model-x", in: folder)
        let sum = try SemanticModelDownload.sha256(of: zip)
        let models = folder.appendingPathComponent("models", isDirectory: true)
        let place = models.appendingPathComponent("model-x", isDirectory: true)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        try "half of something".write(to: place.appendingPathComponent("other.txt"), atomically: true, encoding: .utf8)
        try await download(zip, sha256: sum).install(into: models) { _ in }
        #expect(FileManager.default.fileExists(atPath: place.appendingPathComponent("info.json").path))
        #expect(!FileManager.default.fileExists(atPath: place.appendingPathComponent("other.txt").path))
        // Now a model is there: another fetch leaves it as it is.
        try "kept".write(to: place.appendingPathComponent("mark.txt"), atomically: true, encoding: .utf8)
        let heard = Heard()
        try await download(zip, sha256: sum).install(into: models) { heard.add($0) }
        #expect(FileManager.default.fileExists(atPath: place.appendingPathComponent("mark.txt").path) && heard.all.last == 1)
        #expect(contents(of: models) == ["model-x"])
    }

    /// The hidden folder a fetch works in holds the whole zip and what is unpacked of it; when the
    /// program is ended in the middle, it stays. The next fetch (and the next start) takes away the ones
    /// that are too old to belong to a fetch still running.
    @Test func workFoldersLeftByFetchesThatDidNotEndAreTakenAway() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let models = folder.appendingPathComponent("models", isDirectory: true)
        let old = models.appendingPathComponent(SemanticModelDownload.workPrefix + "old", isDirectory: true)
        let new = models.appendingPathComponent(SemanticModelDownload.workPrefix + "new", isDirectory: true)
        for place in [old, new, models.appendingPathComponent("model-y", isDirectory: true)] {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            try "something".write(to: place.appendingPathComponent("model.zip"), atomically: true, encoding: .utf8)
        }
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSinceNow: -7 * 3600)], ofItemAtPath: old.path)
        SemanticModelDownload.removeLeftovers(in: models)
        #expect(contents(of: models) == [SemanticModelDownload.workPrefix + "new", "model-y"])
        // A fetch does the same before it starts.
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSinceNow: -7 * 3600)], ofItemAtPath: new.path)
        let zip = try zip(named: "model-x", in: folder)
        try await download(zip, sha256: try SemanticModelDownload.sha256(of: zip)).install(into: models) { _ in }
        #expect(contents(of: models) == ["model-x", "model-y"])
    }

    /// The published model itself, fetched over the network into a scratch folder, checked, unpacked and
    /// loaded by Core ML. Runs only when EXPLORER_TEST_MODEL_DOWNLOAD is set: it fetches about 200 MB.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["EXPLORER_TEST_MODEL_DOWNLOAD"] != nil))
    func thePublishedModelIsFetchedAndLoads() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let models = folder.appendingPathComponent("models", isDirectory: true)
        let started = Date()
        try await SemanticModelDownload.standard.install(into: models) { _ in }
        print("fetched, checked and unpacked in \(Int(Date().timeIntervalSince(started))) s")
        #expect(contents(of: models) == [SemanticModelDownload.standard.name])
        let model = try #require(CoreMLTextEmbedding.first(in: models))
        #expect(model.vector(for: "where are we staying in Lisbon", isQuery: true)?.count == model.dimension)
    }

    // MARK: The service

    /// What a progress callback was told, from any thread.
    private final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var told: [Double] = []
        var all: [Double] { lock.withLock { told } }
        func add(_ value: Double) { lock.withLock { told.append(value) } }
    }

    /// A model that only has a name; every text gets the same vector.
    private final class Named: TextEmbedding, @unchecked Sendable {
        let name: String
        init(_ name: String) { self.name = name }
        var dimension: Int { 2 }
        var needsCentring: Bool { false }
        var closeScore: Float? { nil }
        var passageBudget: Int { 40 }
        func cost(of text: String) -> Int { text.split(whereSeparator: { $0.isWhitespace }).count }
        func vector(for text: String, isQuery: Bool) -> [Float]? { [1, 1] }
    }

    /// A fetch that tells it is half done, then waits to be told whether it puts a model in place or fails.
    private final class HeldFetch: SemanticModelFetching, @unchecked Sendable {
        private let condition = NSCondition()
        private var outcome: Bool?
        private var count = 0
        var fetches: Int { condition.withLock { count } }
        func finish(installing: Bool) {
            condition.withLock { outcome = installing }
            condition.broadcast()
        }
        func install(into models: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
            condition.withLock { count += 1 }
            progress(0.5)
            let installs: Bool = await withCheckedContinuation { continuation in
                DispatchQueue.global().async {
                    self.condition.lock()
                    while self.outcome == nil { self.condition.wait() }
                    let outcome = self.outcome ?? false
                    self.condition.unlock()
                    continuation.resume(returning: outcome)
                }
            }
            guard installs else { throw SemanticModelDownload.Failure.download("held back") }
            try FileManager.default.createDirectory(at: models.appendingPathComponent("stand-in", isDirectory: true),
                                                    withIntermediateDirectories: true)
        }
    }

    private func service(_ folder: URL, _ fetch: HeldFetch) throws -> LiveSemanticSearch {
        let docs = folder.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        for name in ["heron.txt", "marsh.txt"] {
            try "a note about the \(name)".write(to: docs.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        return LiveSemanticSearch(
            folders: [docs], store: folder.appendingPathComponent("store", isDirectory: true),
            models: folder.appendingPathComponent("models", isDirectory: true), download: fetch,
            modelIn: { FileManager.default.fileExists(atPath: $0.appendingPathComponent("stand-in").path) ? Named("search model") : nil },
            fallback: { Named("general model") }, transcriber: nil)
    }

    /// Asks for the status until it says what is wanted (at most 15 seconds).
    private func status(of service: LiveSemanticSearch, until wanted: (SemanticIndexStatus) -> Bool) async throws -> SemanticIndexStatus {
        var status = await service.status()
        for _ in 0..<150 where !wanted(status) {
            try await Task.sleep(for: .milliseconds(100))
            status = await service.status()
        }
        return status
    }

    @Test func theModelIsFetchedOnceAndTheIndexIsMadeWithIt() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fetch = HeldFetch()
        let service = try service(folder, fetch)
        // While it is fetched: how far it is, and nothing indexed.
        let fetching = try await status(of: service) { $0.modelDownload == 0.5 }
        #expect(fetching.modelDownload == 0.5 && fetching.modelAvailable && fetching.files == 0)
        fetch.finish(installing: true)
        let done = try await status(of: service) { $0.model == "search model" && $0.files == 2 && !$0.isBuilding }
        #expect(done.model == "search model" && done.files == 2 && done.modelDownload == nil && !done.modelDownloadFailed)
        #expect(fetch.fetches == 1)
    }

    @Test func whenTheModelCannotBeFetchedTheGeneralOneIsUsedAndItIsNotFetchedAgain() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fetch = HeldFetch()
        let service = try service(folder, fetch)
        _ = try await status(of: service) { $0.modelDownload == 0.5 }
        fetch.finish(installing: false)
        let done = try await status(of: service) { $0.model == "general model" && $0.files == 2 && !$0.isBuilding }
        #expect(done.model == "general model" && done.files == 2 && done.modelDownloadFailed)
        _ = await service.build(fresh: false) { _ in }
        #expect(fetch.fetches == 1)
    }
}
