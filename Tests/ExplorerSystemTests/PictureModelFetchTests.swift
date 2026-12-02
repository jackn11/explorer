import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import ExplorerSystem

/// The picture model in the search service: fetched by itself when the disk has room to spare, when asked
/// for otherwise, and taken off the disk again when pictures are chosen not to be read by what they show.
/// Stand-ins for the models, the fetch and the room on the disk, over a scratch folder.
@Suite struct PictureModelFetchTests {
    /// A text model that only has a name; every text gets the same vector.
    private struct Named: TextEmbedding {
        var name: String { "search model" }
        var dimension: Int { 2 }
        var needsCentring: Bool { false }
        var closeScore: Float? { nil }
        var passageBudget: Int { 40 }
        func cost(of text: String) -> Int { text.split(whereSeparator: { $0.isWhitespace }).count }
        func vector(for text: String, isQuery: Bool) -> [Float]? { [1, 1] }
    }

    /// A picture model that only has a name; every picture gets the same vector.
    private struct Shows: PictureEmbedding {
        var name: String { "picture model" }
        var dimension: Int { 2 }
        var close: Float? { nil }
        var scale: Float { 1 }
        func vector(forPictureAt url: URL) -> [Float]? { [1, 0] }
        func vector(forPicture image: CGImage) -> [Float]? { [1, 0] }
        func vector(forWords text: String) -> [Float]? { [1, 0] }
    }

    /// A picture model that counts how often it is made ready for a question.
    private final class Readied: PictureEmbedding, @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var readied: Int { lock.withLock { count } }
        var name: String { "picture model" }
        var dimension: Int { 2 }
        var close: Float? { nil }
        var scale: Float { 1 }
        func vector(forPictureAt url: URL) -> [Float]? { [1, 0] }
        func vector(forPicture image: CGImage) -> [Float]? { [1, 0] }
        func vector(forWords text: String) -> [Float]? { [1, 0] }
        func prepare() { lock.withLock { count += 1 } }
    }

    /// A fetch that puts a picture model's folder in place (its description alone), or fails, or waits
    /// until it is given up; it counts how often it is asked, and how often as the fetch nobody asked for.
    private final class Fetch: SemanticModelFetching, @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        private var spared = 0
        private var givenUp = 0
        private var fails: Bool
        private var waits: Bool
        /// What a fetch that fails throws; what the fetch nobody asked for throws whatever else is set
        /// (the connection costs), nil when it goes through.
        private var failure: SemanticModelDownload.Failure = .download("no connection")
        private var sparedFailure: SemanticModelDownload.Failure?
        /// True for a fetch that says it went through and leaves nothing that can be read as a model.
        private let putsNothing: Bool
        init(fails: Bool = false, waits: Bool = false, putsNothing: Bool = false) {
            self.fails = fails
            self.waits = waits
            self.putsNothing = putsNothing
        }
        func failsFromNowOn(with failure: SemanticModelDownload.Failure) {
            lock.withLock {
                fails = true
                self.failure = failure
            }
        }
        func theConnectionCosts(_ costs: Bool) { lock.withLock { sparedFailure = costs ? .costly : nil } }
        var fetches: Int { lock.withLock { count } }
        var sparingFetches: Int { lock.withLock { spared } }
        var fetchesGivenUp: Int { lock.withLock { givenUp } }
        func failsFromNowOn(_ fails: Bool) { lock.withLock { self.fails = fails } }
        func waitsFromNowOn(_ waits: Bool) { lock.withLock { self.waits = waits } }

        var sparing: any SemanticModelFetching { Sparing(fetch: self) }
        private struct Sparing: SemanticModelFetching {
            let fetch: Fetch
            func install(into models: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
                let refused = fetch.lock.withLock { () -> SemanticModelDownload.Failure? in
                    fetch.spared += 1
                    return fetch.sparedFailure
                }
                if let refused { throw refused }
                try await fetch.install(into: models, progress: progress)
            }
        }

        func install(into models: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
            let (fails, waits, failure) = lock.withLock { () -> (Bool, Bool, SemanticModelDownload.Failure) in
                count += 1
                return (self.fails, self.waits, self.failure)
            }
            progress(0.5)
            if waits {
                do {
                    try await Task.sleep(for: .seconds(60))
                } catch {
                    lock.withLock { givenUp += 1 }
                    throw error
                }
            }
            guard !fails else { throw failure }
            guard !putsNothing else { return }
            try PictureModelFetchTests.putPictureModel(in: models)
            progress(1)
        }
    }

    /// The room on the disk, as the test says it is.
    private final class Room: @unchecked Sendable {
        private let lock = NSLock()
        private var bytes: Int64
        init(_ bytes: Int64) { self.bytes = bytes }
        var free: Int64 {
            get { lock.withLock { bytes } }
            set { lock.withLock { bytes = newValue } }
        }
    }

    private static let plenty: Int64 = 50_000_000_000
    private static let little: Int64 = 5_000_000_000

    /// A picture model's folder as the stand-ins know it: its description alone.
    private static func putPictureModel(in models: URL) throws {
        let folder = models.appendingPathComponent("picture-model", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: folder.appendingPathComponent("picture.json"))
    }

    private static func hasPictureModel(_ models: URL) -> Bool {
        FileManager.default.fileExists(atPath: models.appendingPathComponent("picture-model/picture.json").path)
    }

    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A small picture of one colour (too small to hold words).
    private func picture(at url: URL) throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64, space: space,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }

    /// A service over a folder with one note and (unless `withPictures` is false) two pictures, with the
    /// stand-ins.
    private func search(over folder: URL, fetch: Fetch, room: Room, pictures: Bool? = nil, withPictures: Bool = true,
                        model: (any PictureEmbedding)? = nil,
                        connectionChanges: (@Sendable (@escaping @Sendable () -> Void) -> (@Sendable () -> Void))? = nil) throws -> LiveSemanticSearch {
        let docs = folder.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try "a note about the heron".write(to: docs.appendingPathComponent("heron.txt"), atomically: true, encoding: .utf8)
        if withPictures {
            try picture(at: docs.appendingPathComponent("IMG_1.png"))
            try picture(at: docs.appendingPathComponent("IMG_2.png"))
        }
        let models = folder.appendingPathComponent("models", isDirectory: true)
        try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
        return LiveSemanticSearch(
            folders: [docs], store: folder.appendingPathComponent("store", isDirectory: true), models: models, download: nil,
            modelIn: { _ in Named() }, fallback: { Named() }, transcriber: nil,
            picturesIn: { PictureModelFetchTests.hasPictureModel($0) ? (model ?? Shows()) : nil },
            pictures: pictures, pictureDownload: fetch, freeRoom: { _ in room.free }, connectionChanges: connectionChanges)
    }

    /// Builds, then asks for the status until it says what is wanted (at most 15 seconds).
    private func status(of service: LiveSemanticSearch, until wanted: (SemanticIndexStatus) -> Bool) async throws -> SemanticIndexStatus {
        var status = await service.build(fresh: false) { _ in }
        for _ in 0..<150 where !wanted(status) {
            try await Task.sleep(for: .milliseconds(100))
            status = await service.build(fresh: false) { _ in }
        }
        return status
    }

    @Test func withRoomToSpareThePictureModelIsFetchedByItselfAndThePicturesAreRead() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fetch = Fetch()
        let service = try search(over: folder, fetch: fetch, room: Room(Self.plenty))
        #expect(service.readsPictures)
        let done = try await status(of: service) { $0.files == 3 && $0.pictures == 2 && !$0.isBuilding }
        #expect(done.files == 3 && done.pictures == 2 && done.pictureModelDownload == nil && !done.pictureModelDownloadFailed)
        #expect(fetch.fetches == 1 && service.readsPictures)
        // Nobody asked for it: fetched as the kind that stays off connections that cost.
        #expect(fetch.sparingFetches == 1)
        #expect(Self.hasPictureModel(folder.appendingPathComponent("models")))
        // Started again with the model in place: nothing is fetched.
        let again = Fetch()
        let later = try search(over: folder, fetch: again, room: Room(Self.little))
        let taken = try await status(of: later) { $0.pictures == 2 && !$0.isBuilding }
        #expect(taken.pictures == 2 && again.fetches == 0 && later.readsPictures)
    }

    /// The first time ever, the system takes some ten seconds to make the part that reads a question ready:
    /// that is started as soon as the model has been fetched, and not anew each time the program starts.
    @Test func onceFetchedThePartThatReadsAQuestionIsMadeReady() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = Readied()
        let service = try search(over: folder, fetch: Fetch(), room: Room(Self.plenty), model: model)
        _ = try await status(of: service) { $0.pictures == 2 && !$0.isBuilding }
        for _ in 0..<100 where model.readied == 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.readied == 1)
        // Started again with the model in place: nothing is made ready until a search is on its way.
        let again = Readied()
        let later = try search(over: folder, fetch: Fetch(), room: Room(Self.plenty), model: again)
        _ = try await status(of: later) { $0.pictures == 2 && !$0.isBuilding }
        try await Task.sleep(for: .milliseconds(300))
        #expect(again.readied == 0)
    }

    /// A picture model that notes, in order, when it has been made ready for a question (which takes it a
    /// moment), each picture it reads and each question it is asked.
    private final class Ordered: PictureEmbedding, @unchecked Sendable {
        private let lock = NSLock()
        private var noted: [String] = []
        var events: [String] { lock.withLock { noted } }
        var name: String { "picture model" }
        var dimension: Int { 2 }
        var close: Float? { nil }
        var scale: Float { 1 }
        func vector(forPictureAt url: URL) -> [Float]? {
            lock.withLock { noted.append("picture") }
            return [1, 0]
        }
        func vector(forPicture image: CGImage) -> [Float]? { [1, 0] }
        func vector(forWords text: String) -> [Float]? {
            lock.withLock { noted.append("question") }
            return [1, 0]
        }
        func prepare() {
            Thread.sleep(forTimeInterval: 0.5)
            lock.withLock { noted.append("ready") }
        }
    }

    /// A model that has just been fetched is put to use only once its part that reads a question is ready:
    /// until then no picture is read with it and no search asks it, whatever looks at the folders and
    /// whoever searches in the meantime. (Beside the reading of pictures, getting that part ready took four
    /// times as long, and a search waited for it.)
    @Test func aFetchedModelIsPutToUseOnceItCanBeAsked() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = Ordered()
        let service = try search(over: folder, fetch: Fetch(), room: Room(Self.plenty), model: model)
        var status = await service.build(fresh: false) { _ in }
        for _ in 0..<150 where !(status.pictures == 2 && !status.isBuilding) {
            _ = await service.search("the heron", limit: 3)
            try await Task.sleep(for: .milliseconds(50))
            status = await service.build(fresh: false) { _ in }
        }
        _ = await service.search("the heron", limit: 3)
        #expect(status.pictures == 2)
        #expect(model.events.first == "ready" && model.events.filter { $0 == "ready" }.count == 1)
        #expect(model.events.filter { $0 == "picture" }.count == 2 && model.events.contains("question"))
    }

    @Test func withLittleRoomItIsNotFetchedUntilItIsAskedFor() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fetch = Fetch()
        let service = try search(over: folder, fetch: fetch, room: Room(Self.little))
        #expect(!service.readsPictures)
        let plain = try await status(of: service) { $0.files == 3 && !$0.isBuilding }
        #expect(plain.files == 3 && plain.pictures == 0 && fetch.fetches == 0)
        service.setPictures(true)
        #expect(service.readsPictures)
        let done = try await status(of: service) { $0.pictures == 2 && !$0.isBuilding }
        #expect(done.pictures == 2 && fetch.fetches == 1)
        // Asked for: over whatever connection there is.
        #expect(fetch.sparingFetches == 0)
    }

    @Test func withNoPictureInTheFoldersNothingIsFetchedUntilOneIsThere() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fetch = Fetch()
        let service = try search(over: folder, fetch: fetch, room: Room(Self.plenty), withPictures: false)
        let plain = try await status(of: service) { $0.files == 1 && !$0.isBuilding }
        _ = await service.build(fresh: false) { _ in }
        #expect(plain.files == 1 && fetch.fetches == 0)
        // It is wanted all the same (the box in Settings is ticked): the model comes with the first picture.
        #expect(service.readsPictures)
        try picture(at: folder.appendingPathComponent("docs/IMG_1.png"))
        let done = try await status(of: service) { $0.files == 2 && $0.pictures == 1 && !$0.isBuilding }
        #expect(done.pictures == 1 && fetch.fetches == 1 && fetch.sparingFetches == 1)
    }

    @Test func chosenOffWhileTheModelIsOnItsWayTheFetchIsGivenUpAndThatIsNoFailure() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let models = folder.appendingPathComponent("models", isDirectory: true)
        let fetch = Fetch(waits: true)
        let service = try search(over: folder, fetch: fetch, room: Room(Self.plenty))
        let fetching = try await status(of: service) { $0.pictureModelDownload == 0.5 }
        #expect(fetching.pictureModelDownload == 0.5 && fetching.files == 3)
        service.setPictures(false)
        let off = try await status(of: service) { $0.pictureModelDownload == nil && !$0.isBuilding }
        #expect(off.pictureModelDownload == nil && !off.pictureModelDownloadFailed && off.pictures == 0)
        #expect(fetch.fetchesGivenUp == 1 && fetch.fetches == 1 && !Self.hasPictureModel(models) && !service.readsPictures)
    }

    @Test func chosenOffTheModelIsTakenOffTheDiskAndThePicturesAreFoundByTheirWords() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let models = folder.appendingPathComponent("models", isDirectory: true)
        let fetch = Fetch()
        let service = try search(over: folder, fetch: fetch, room: Room(Self.plenty))
        _ = try await status(of: service) { $0.pictures == 2 && !$0.isBuilding }
        service.setPictures(false)
        #expect(!service.readsPictures)
        let off = try await status(of: service) { $0.pictures == 0 && !$0.isBuilding && !Self.hasPictureModel(models) }
        #expect(off.files == 3 && off.pictures == 0)
        #expect(!Self.hasPictureModel(models) && fetch.fetches == 1)
        // Started again with that choice: room or not, nothing is fetched.
        let again = Fetch()
        let later = try search(over: folder, fetch: again, room: Room(Self.plenty), pictures: false)
        let still = try await status(of: later) { $0.files == 3 && !$0.isBuilding }
        #expect(still.pictures == 0 && again.fetches == 0 && !later.readsPictures)
    }

    @Test func givenUpAndAskedForAgainAtOnceTheModelIsFetchedAnew() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fetch = Fetch(waits: true)
        let service = try search(over: folder, fetch: fetch, room: Room(Self.plenty))
        _ = try await status(of: service) { $0.pictureModelDownload == 0.5 }
        fetch.waitsFromNowOn(false)
        // Unticked and ticked again before the first fetch has stopped.
        service.setPictures(false)
        service.setPictures(true)
        let done = try await status(of: service) { $0.pictures == 2 && !$0.isBuilding }
        #expect(done.pictures == 2 && !done.pictureModelDownloadFailed)
        #expect(fetch.fetches == 2 && fetch.fetchesGivenUp == 1 && service.readsPictures)
    }

    /// On a phone's hotspot or in Low Data Mode the fetch nobody asked for is refused at once: that is told
    /// as waiting, not as a failure, and it is fetched by itself once the connection no longer costs.
    @Test func onAConnectionThatCostsTheModelWaitsAndIsFetchedOnceItNoLongerDoes() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fetch = Fetch()
        fetch.theConnectionCosts(true)
        let service = try search(over: folder, fetch: fetch, room: Room(Self.plenty))
        service.pictureRetryOnCostly = 0.3
        let waiting = try await status(of: service) { $0.pictureModelWaits && $0.files == 3 && !$0.isBuilding }
        #expect(waiting.pictureModelWaits && !waiting.pictureModelDownloadFailed && waiting.pictures == 0)
        // Nothing went over the connection: only the kind of fetch that is refused there was tried.
        #expect(fetch.fetches == 0 && fetch.sparingFetches >= 1 && service.readsPictures)
        fetch.theConnectionCosts(false)
        let done = try await status(of: service) { $0.pictures == 2 && !$0.isBuilding }
        #expect(done.pictures == 2 && !done.pictureModelWaits && !done.pictureModelDownloadFailed && fetch.fetches == 1)
    }

    /// The same without anyone looking at the folders meanwhile: the fetch is asked for again by itself
    /// once its wait is over.
    @Test func aWaitingFetchIsAskedForAgainByItself() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fetch = Fetch()
        fetch.theConnectionCosts(true)
        let service = try search(over: folder, fetch: fetch, room: Room(Self.plenty))
        service.pictureRetryOnCostly = 0.2
        _ = try await status(of: service) { $0.pictureModelWaits && $0.files == 3 && !$0.isBuilding }
        fetch.theConnectionCosts(false)
        // (Only asked what it holds from here on: nothing brings the index up to date but the service itself.)
        var seen = await service.status()
        for _ in 0..<150 where seen.pictures != 2 || seen.isBuilding {
            try await Task.sleep(for: .milliseconds(100))
            seen = await service.status()
        }
        #expect(seen.pictures == 2 && !seen.pictureModelWaits && fetch.fetches == 1)
    }

    /// Where the system tells when the connection changed, the waiting fetch is asked for again then, and
    /// not on a clock.
    @Test func aWaitingFetchIsAskedForAgainWhenTheConnectionChanges() async throws {
        final class Connection: @unchecked Sendable {
            private let lock = NSLock()
            private var told: [@Sendable () -> Void] = []
            private var ended = 0
            var watchers: Int { lock.withLock { told.count } }
            var endings: Int { lock.withLock { ended } }
            func watch(_ changed: @escaping @Sendable () -> Void) -> (@Sendable () -> Void) {
                lock.withLock { told.append(changed) }
                return { [self] in lock.withLock { ended += 1 } }
            }
            func change() { lock.withLock { told }.forEach { $0() } }
        }
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fetch = Fetch()
        fetch.theConnectionCosts(true)
        let connection = Connection()
        let service = try search(over: folder, fetch: fetch, room: Room(Self.plenty), connectionChanges: { connection.watch($0) })
        _ = try await status(of: service) { $0.pictureModelWaits && $0.files == 3 && !$0.isBuilding && connection.watchers == 1 }
        #expect(connection.watchers == 1)
        // The connection changes and still costs: refused again, still waiting, still one watcher.
        let before = fetch.sparingFetches
        connection.change()
        for _ in 0..<100 where fetch.sparingFetches == before { try await Task.sleep(for: .milliseconds(20)) }
        #expect(fetch.sparingFetches == before + 1 && fetch.fetches == 0)
        // It changes to one that does not: fetched, and the watching ends.
        fetch.theConnectionCosts(false)
        connection.change()
        var seen = await service.status()
        for _ in 0..<150 where seen.pictures != 2 || seen.isBuilding {
            try await Task.sleep(for: .milliseconds(100))
            seen = await service.status()
        }
        #expect(seen.pictures == 2 && !seen.pictureModelWaits && fetch.fetches == 1 && connection.watchers == 1)
        for _ in 0..<100 where connection.endings == 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(connection.endings == 1)
    }

    /// Ticked on an earlier day, with the model not here (the fetch was cut off): when the program starts
    /// on a connection that costs, it is not fetched over it. Only the tick itself goes over any connection.
    @Test func chosenOnAnEarlierDayTheModelIsNotFetchedOverAConnectionThatCosts() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fetch = Fetch()
        fetch.theConnectionCosts(true)
        let service = try search(over: folder, fetch: fetch, room: Room(Self.little), pictures: true)
        let waiting = try await status(of: service) { $0.pictureModelWaits && $0.files == 3 && !$0.isBuilding }
        #expect(waiting.pictureModelWaits && fetch.fetches == 0 && fetch.sparingFetches >= 1 && service.readsPictures)
        // Ticked again now: over it all the same.
        service.setPictures(true)
        let done = try await status(of: service) { $0.pictures == 2 && !$0.isBuilding }
        #expect(done.pictures == 2 && fetch.fetches == 1)
    }

    /// A fetch that says it went through and leaves nothing that can be read as a model counts as failed,
    /// and is not asked for again at every look.
    @Test func aFetchThatLeavesNoModelIsNotAskedForAgainAndAgain() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fetch = Fetch(putsNothing: true)
        let service = try search(over: folder, fetch: fetch, room: Room(Self.plenty))
        service.pictureRetryAfterFailure = 0.1
        let failed = try await status(of: service) { $0.pictureModelDownloadFailed && $0.files == 3 && !$0.isBuilding }
        #expect(failed.pictureModelDownloadFailed && failed.pictures == 0)
        try await Task.sleep(for: .milliseconds(400))
        _ = await service.build(fresh: false) { _ in }
        _ = await service.build(fresh: false) { _ in }
        #expect(fetch.fetches == 1)
    }

    /// Ticked by hand on such a connection, it is fetched over it all the same.
    @Test func askedForByHandTheModelIsFetchedOverAConnectionThatCosts() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fetch = Fetch()
        fetch.theConnectionCosts(true)
        let service = try search(over: folder, fetch: fetch, room: Room(Self.plenty))
        _ = try await status(of: service) { $0.pictureModelWaits && !$0.isBuilding }
        service.setPictures(true)
        let done = try await status(of: service) { $0.pictures == 2 && !$0.isBuilding }
        #expect(done.pictures == 2 && !done.pictureModelWaits && fetch.fetches == 1)
    }

    /// A fetch the connection failed is tried again by itself after a while; one that brought something
    /// other than the published file is not.
    @Test func aFetchTheConnectionFailedIsTriedAgainLaterAndAWrongFileIsNot() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fetch = Fetch(fails: true)
        let service = try search(over: folder, fetch: fetch, room: Room(Self.plenty))
        service.pictureRetryAfterFailure = 0.3
        _ = try await status(of: service) { $0.pictureModelDownloadFailed && fetch.fetches >= 2 }
        #expect(fetch.fetches >= 2)
        fetch.failsFromNowOn(false)
        let done = try await status(of: service) { $0.pictures == 2 && !$0.isBuilding }
        #expect(done.pictures == 2 && !done.pictureModelDownloadFailed)

        let other = try scratch()
        defer { try? FileManager.default.removeItem(at: other) }
        let wrong = Fetch()
        wrong.failsFromNowOn(with: .checksum)
        let second = try search(over: other, fetch: wrong, room: Room(Self.plenty))
        second.pictureRetryAfterFailure = 0.1
        let failed = try await status(of: second) { $0.pictureModelDownloadFailed && !$0.isBuilding }
        #expect(failed.pictureModelDownloadFailed)
        try await Task.sleep(for: .milliseconds(400))
        _ = await second.build(fresh: false) { _ in }
        _ = await second.build(fresh: false) { _ in }
        #expect(wrong.fetches == 1)
    }

    @Test func aFetchThatFailsIsToldAndIsNotTriedAgainAtOnce() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fetch = Fetch(fails: true)
        let service = try search(over: folder, fetch: fetch, room: Room(Self.plenty))
        let failed = try await status(of: service) { $0.pictureModelDownloadFailed && $0.files == 3 && !$0.isBuilding }
        #expect(failed.pictureModelDownloadFailed && failed.pictures == 0 && failed.files == 3)
        // The documents are searched all the same, and no look soon after fetches again.
        _ = await service.build(fresh: false) { _ in }
        _ = await service.build(fresh: false) { _ in }
        #expect(fetch.fetches == 1)
        // Asked for by hand, it is tried again.
        fetch.failsFromNowOn(false)
        service.setPictures(true)
        let done = try await status(of: service) { $0.pictures == 2 && !$0.isBuilding }
        #expect(done.pictures == 2 && !done.pictureModelDownloadFailed && fetch.fetches == 2)
    }

    /// The published picture model itself: checked against the SHA-256 the app holds, unpacked, loaded by
    /// Core ML and asked for a picture and for words. From a zip on this Mac when
    /// EXPLORER_TEST_PICTURE_MODEL_ZIP names one (nothing goes over the network), over the network when
    /// EXPLORER_TEST_PICTURE_MODEL_DOWNLOAD is set (it fetches 660 MB); otherwise it does not run.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["EXPLORER_TEST_PICTURE_MODEL_ZIP"] != nil
                   || ProcessInfo.processInfo.environment["EXPLORER_TEST_PICTURE_MODEL_DOWNLOAD"] != nil))
    func thePublishedPictureModelIsCheckedUnpackedAndLoads() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let models = folder.appendingPathComponent("models", isDirectory: true)
        let published = SemanticModelDownload.pictures
        var fetch = published
        if let zip = ProcessInfo.processInfo.environment["EXPLORER_TEST_PICTURE_MODEL_ZIP"] {
            fetch = SemanticModelDownload(name: published.name, url: URL(fileURLWithPath: zip), sha256: published.sha256, isModel: published.isModel)
        }
        let started = Date()
        try await fetch.install(into: models) { _ in }
        print("checked and unpacked in \(Int(Date().timeIntervalSince(started))) s")
        #expect((try FileManager.default.contentsOfDirectory(atPath: models.path)) == [published.name])
        #expect(LiveSemanticSearch.holdsPictureModel(models))
        let model = try #require(CoreMLPictureEmbedding.first(in: models))
        let words = try #require(model.vector(forWords: "a plain blue square"))
        #expect(words.count == model.dimension)
        // A picture big enough to be read (the model leaves out ones under 200 points).
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 320, height: 240, bitsPerComponent: 8, bytesPerRow: 1280, space: space,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 0.1, green: 0.3, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
        let square = try #require(context.makeImage())
        let shown = try #require(model.vector(forPicture: square))
        #expect(shown.count == model.dimension)
        let length = shown.reduce(0) { $0 + $1 * $1 }.squareRoot()
        #expect(abs(length - 1) < 0.01)
        // Taken off the disk again as the service does when pictures are chosen off.
        LiveSemanticSearch.removePictureModels(in: models)
        #expect((try FileManager.default.contentsOfDirectory(atPath: models.path)).isEmpty)
    }

    /// The part of the picture model that reads a question takes seconds to load: it is made ready when a
    /// search is on its way, where the index holds pictures read by the model, and not where it holds none.
    @Test func aSearchOnItsWayMakesThePictureModelReady() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let docs = folder.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try "a note about the heron".write(to: docs.appendingPathComponent("heron.txt"), atomically: true, encoding: .utf8)
        let model = Readied()
        let index = SemanticIndex(embedding: Named(), folder: nil, pictures: model)
        index.build(roots: [docs])
        let service = LiveSemanticSearch(folders: [docs], index: index)
        service.prepareToSearch()
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.readied == 0)
        try picture(at: docs.appendingPathComponent("IMG_1.png"))
        index.build(roots: [docs])
        #expect(index.status.pictures == 1)
        service.prepareToSearch()
        for _ in 0..<100 where model.readied == 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.readied == 1)
    }

    /// When the Mac stops saving power (or cools down), the pictures that waited for the picture model are
    /// read by it a moment later, without anything in the folders having changed.
    @Test func whenTheMacStopsSavingPowerThePicturesOwedAReadingGetIt() async throws {
        final class Allowed: @unchecked Sendable {
            private let lock = NSLock()
            private var on = false
            var isOn: Bool {
                get { lock.withLock { on } }
                set { lock.withLock { on = newValue } }
            }
        }
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let docs = folder.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try picture(at: docs.appendingPathComponent("IMG_1.png"))
        try picture(at: docs.appendingPathComponent("IMG_2.png"))
        let allowed = Allowed()
        let index = SemanticIndex(embedding: Named(), folder: nil, pictures: Shows())
        index.mayReadPictures = { allowed.isOn }
        let service = LiveSemanticSearch(folders: [docs], index: index)
        service.lookAfterPowerChange = 0.1
        let first = await service.build(fresh: false) { _ in }
        #expect(first.files == 2 && first.pictures == 0 && index.owedCount == 2)
        service.startWatching(firstLookAfter: 3600)
        defer { service.stopWatching() }
        allowed.isOn = true
        NotificationCenter.default.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        var seen = await service.status()
        for _ in 0..<100 where seen.pictures != 2 || seen.isBuilding {
            try await Task.sleep(for: .milliseconds(50))
            seen = await service.status()
        }
        #expect(seen.pictures == 2 && index.owedCount == 0)
    }

    @Test func theFetchNobodyAskedForIsTheSameFileKeptOffConnectionsThatCost() throws {
        let published = SemanticModelDownload.pictures
        let spared = try #require(published.sparing as? SemanticModelDownload)
        #expect(published.onAnyConnection && !spared.onAnyConnection)
        #expect(spared.name == published.name && spared.url == published.url && spared.sha256 == published.sha256)
        #expect(published.sha256.count == 64 && published.url.lastPathComponent == published.name + ".zip")
    }

    @Test func theRoomOnTheDiskIsToldForAFolderThatIsNotMadeYet() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let room = try #require(LiveSemanticSearch.freeRoom(at: folder.appendingPathComponent("not/made/yet", isDirectory: true)))
        #expect(room > 0)
    }

    @Test func foldersThatHoldAPictureModelAreTakenOffTheDiskAndOthersAreLeft() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Self.putPictureModel(in: folder)
        let other = folder.appendingPathComponent("text-model", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: other.appendingPathComponent("info.json"))
        LiveSemanticSearch.removePictureModels(in: folder)
        #expect((try FileManager.default.contentsOfDirectory(atPath: folder.path)) == ["text-model"])
    }
}
