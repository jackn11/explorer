import Foundation
import Testing
@testable import ExplorerSystem

/// Fetching the search model: from a zip in a scratch folder (a file address, so nothing goes over the
/// network), checked against its SHA-256 and unpacked; a fetch the connection cuts off going on where it
/// stopped (against a stand-in for the server); and the search service, which fetches the model once when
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

    /// The published model with its first twenty megabytes already here, as a fetch that was cut off leaves
    /// them: the real server is asked for the rest alone and sends it, and the whole checks out and loads.
    /// Runs only when EXPLORER_TEST_MODEL_DOWNLOAD is set: it fetches about 200 MB.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["EXPLORER_TEST_MODEL_DOWNLOAD"] != nil))
    func thePublishedModelIsTakenUpWhereAFetchStopped() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let models = folder.appendingPathComponent("models", isDirectory: true)
        try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
        let download = SemanticModelDownload.standard
        let here = 20_000_000
        var first = URLRequest(url: download.url)
        first.setValue("bytes=0-\(here - 1)", forHTTPHeaderField: "Range")
        let (start, answer) = try await URLSession(configuration: .ephemeral).data(for: first)
        #expect((answer as? HTTPURLResponse)?.statusCode == 206 && start.count == here)
        try start.write(to: download.partFile(in: models))
        let heard = Heard()
        let started = Date()
        try await download.install(into: models) { heard.add($0) }
        print("the rest fetched, the whole checked and unpacked in \(Int(Date().timeIntervalSince(started))) s; first heard \(heard.all.first ?? -1)")
        // (How far it is starts from what was here: the server sent the rest, not the whole again.)
        #expect((heard.all.first ?? 0) > 0.08)
        #expect(contents(of: models) == [download.name])
        #expect(CoreMLTextEmbedding.first(in: models) != nil)
    }

    // MARK: Going on where a fetch stopped

    /// A stand-in for the server, in the place of the network: it answers each request for a test's own
    /// address out of what the test set up (the file, where each connection is cut, whether it sends parts)
    /// and notes which part each request asked for.
    private final class Server: URLProtocol {
        struct Plan {
            var file: Data
            /// For each request in turn: after how many bytes the connection is cut (nil: not at all).
            var cuts: [Int?] = []
            /// False for a server that sends the whole file whatever part is asked for.
            var sendsParts = true
        }

        private static let lock = NSLock()
        nonisolated(unsafe) private static var plans: [String: Plan] = [:]
        nonisolated(unsafe) private static var asked: [String: [String?]] = [:]

        /// An address of its own for one test, answered as `plan` says.
        static func address(_ plan: Plan) -> URL {
            let host = UUID().uuidString.lowercased() + ".server.invalid"
            lock.withLock { plans[host] = plan }
            return URL(string: "https://\(host)/model-x.zip")!
        }

        static func change(_ url: URL, _ change: (inout Plan) -> Void) {
            lock.withLock { if let host = url.host, var plan = plans[host] { change(&plan); plans[host] = plan } }
        }

        /// The part each request for an address asked for ("bytes=100-"), nil for the whole file.
        static func parts(askedOf url: URL) -> [String?] { lock.withLock { asked[url.host ?? ""] ?? [] } }

        override class func canInit(with request: URLRequest) -> Bool { request.url?.host?.hasSuffix(".server.invalid") == true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            guard let url = request.url, let host = url.host else { return }
            let part = request.value(forHTTPHeaderField: "Range")
            let (known, number): (Plan?, Int) = Self.lock.withLock {
                let number = Self.asked[host]?.count ?? 0
                Self.asked[host, default: []].append(part)
                return (Self.plans[host], number)
            }
            guard let plan = known else {
                client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
                return
            }
            var status = 200
            var start = 0
            var fields = ["Content-Type": "application/zip"]
            if plan.sendsParts, let part, part.hasPrefix("bytes="), part.hasSuffix("-"), let from = Int(part.dropFirst(6).dropLast()) {
                guard from < plan.file.count else {
                    let none = HTTPURLResponse(url: url, statusCode: 416, httpVersion: "HTTP/1.1", headerFields: ["Content-Range": "bytes */\(plan.file.count)"])!
                    client?.urlProtocol(self, didReceive: none, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }
                status = 206
                start = from
                fields["Content-Range"] = "bytes \(from)-\(plan.file.count - 1)/\(plan.file.count)"
            }
            let rest = Data(plan.file.dropFirst(start))
            fields["Content-Length"] = String(rest.count)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields)!,
                                cacheStoragePolicy: .notAllowed)
            if number < plan.cuts.count, let cut = plan.cuts[number] {
                if cut > 0 { client?.urlProtocol(self, didLoad: Data(rest.prefix(cut))) }
                // (A moment later, as a connection fails: what has come has been handed on by then. The
                // system hands a loading over to one thread at a time, so it is safe to take along.)
                nonisolated(unsafe) let loading = self
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
                    loading.client?.urlProtocol(loading, didFailWithError: URLError(.networkConnectionLost))
                }
            } else {
                client?.urlProtocol(self, didLoad: rest)
                client?.urlProtocolDidFinishLoading(self)
            }
        }
    }

    /// The fetch of `zip` from the stand-in server at `url`.
    private func download(from url: URL, zip: URL, resumes: Int = 5) throws -> SemanticModelDownload {
        var download = SemanticModelDownload(name: "model-x", url: url, sha256: try SemanticModelDownload.sha256(of: zip),
                                             isModel: { FileManager.default.fileExists(atPath: $0.appendingPathComponent("info.json").path) })
        download.prepare = { $0.protocolClasses = [Server.self] }
        download.mostResumes = resumes
        download.resumeAfter = 0.01
        return download
    }

    private func size(of file: URL) -> Int { ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.intValue ?? -1 }

    /// A fetch the connection cuts off takes the file up again by itself, asking for the rest alone.
    @Test func aFetchTheConnectionCutsOffGoesOnWhereItStopped() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let zip = try zip(named: "model-x", in: folder)
        let file = try Data(contentsOf: zip)
        let url = Server.address(.init(file: file, cuts: [100, 50]))
        let models = folder.appendingPathComponent("models", isDirectory: true)
        let heard = Heard()
        try await download(from: url, zip: zip).install(into: models) { heard.add($0) }
        #expect(Server.parts(askedOf: url) == [nil, "bytes=100-", "bytes=150-"])
        #expect(contents(of: models) == ["model-x"] && heard.all.last == 1)
        // (How far it is counts what was there before.)
        #expect(heard.all.dropLast().allSatisfy { $0 >= 100 / Double(file.count) - 0.001 && $0 <= 0.99 })
    }

    /// What has come of the file stays when the fetch gives up, and the next fetch goes on from it; a
    /// connection that brings nothing more is not tried again and again.
    @Test func whatHasComeIsKeptForTheNextFetch() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let zip = try zip(named: "model-x", in: folder)
        let url = Server.address(.init(file: try Data(contentsOf: zip), cuts: [100, 0, 0, 0]))
        let models = folder.appendingPathComponent("models", isDirectory: true)
        let first = try download(from: url, zip: zip)
        await #expect(throws: (any Error).self) { try await first.install(into: models) { _ in } }
        // (Once more by itself after the hundred bytes, and not again when that brought nothing.)
        #expect(Server.parts(askedOf: url) == [nil, "bytes=100-"])
        let part = first.partFile(in: models)
        #expect(contents(of: models) == [part.lastPathComponent] && size(of: part) == 100)
        // The connection is back: the rest alone is asked for.
        Server.change(url) { $0.cuts = [] }
        try await download(from: url, zip: zip).install(into: models) { _ in }
        #expect(Server.parts(askedOf: url).last == "bytes=100-" && contents(of: models) == ["model-x"])
    }

    /// A server that sends the whole file whatever part is asked for has it written from the start; and a
    /// part that is already the whole file needs nothing more.
    @Test func aServerThatSendsTheWholeFileAndAPartThatIsTheWholeFile() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let zip = try zip(named: "model-x", in: folder)
        let file = try Data(contentsOf: zip)
        let whole = Server.address(.init(file: file, sendsParts: false))
        let models = folder.appendingPathComponent("models", isDirectory: true)
        try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
        let first = try download(from: whole, zip: zip)
        try file.prefix(100).write(to: first.partFile(in: models))
        try await first.install(into: models) { _ in }
        #expect(Server.parts(askedOf: whole) == ["bytes=100-"] && contents(of: models) == ["model-x"])
        // All of it is there already (the fetch ended just before the check, say).
        let other = folder.appendingPathComponent("others", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let parts = Server.address(.init(file: file))
        let second = try download(from: parts, zip: zip)
        try file.write(to: second.partFile(in: other))
        try await second.install(into: other) { _ in }
        #expect(Server.parts(askedOf: parts) == ["bytes=\(file.count)-"] && contents(of: other) == ["model-x"])
    }

    /// A part that is no part of the published file (a file changed on the disk, another file's part) is
    /// found out by the check of the whole, and the file is fetched once more from its start.
    @Test func aPartThatIsNotOfTheFileIsFetchedAnew() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let zip = try zip(named: "model-x", in: folder)
        let url = Server.address(.init(file: try Data(contentsOf: zip)))
        let models = folder.appendingPathComponent("models", isDirectory: true)
        try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
        let fetch = try download(from: url, zip: zip)
        try Data(repeating: 7, count: 100).write(to: fetch.partFile(in: models))
        try await fetch.install(into: models) { _ in }
        #expect(Server.parts(askedOf: url) == ["bytes=100-", nil] && contents(of: models) == ["model-x"])
        // A file that is not the published one, whole: refused, and nothing of it is kept.
        let wrong = Server.address(.init(file: Data(repeating: 9, count: 400)))
        await #expect(throws: SemanticModelDownload.Failure.checksum) {
            try await download(from: wrong, zip: zip).install(into: folder.appendingPathComponent("wrong", isDirectory: true)) { _ in }
        }
        #expect(contents(of: folder.appendingPathComponent("wrong", isDirectory: true)).isEmpty)
    }

    /// While one fetch writes to the part, a second (another copy of the program) leaves it alone and
    /// fetches the whole file by itself; a part is taken away when the model is no longer wanted, and when
    /// no fetch has added to it for a long time.
    @Test func thePartBelongsToOneFetchAtATimeAndGoesWhenItIsNoLongerWanted() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let zip = try zip(named: "model-x", in: folder)
        let url = Server.address(.init(file: try Data(contentsOf: zip)))
        let models = folder.appendingPathComponent("models", isDirectory: true)
        try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
        let fetch = try download(from: url, zip: zip)
        let part = fetch.partFile(in: models)
        try Data(repeating: 7, count: 100).write(to: part)
        // Held, as a fetch that is writing to it holds it.
        let held = open(part.path, O_RDWR)
        #expect(held >= 0 && flock(held, LOCK_EX | LOCK_NB) == 0)
        try await fetch.install(into: models) { _ in }
        #expect(Server.parts(askedOf: url) == [nil])
        #expect(contents(of: models) == [part.lastPathComponent, "model-x"] && size(of: part) == 100)
        flock(held, LOCK_UN)
        close(held)
        // New, it stays for the next fetch; untouched for a long time, it goes; and so when it is not wanted.
        SemanticModelDownload.removeLeftovers(in: models)
        #expect(contents(of: models) == [part.lastPathComponent, "model-x"])
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -11 * 24 * 3600)], ofItemAtPath: part.path)
        SemanticModelDownload.removeLeftovers(in: models)
        #expect(contents(of: models) == ["model-x"])
        try Data(repeating: 7, count: 100).write(to: part)
        fetch.forget(in: models)
        #expect(contents(of: models) == ["model-x"])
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
