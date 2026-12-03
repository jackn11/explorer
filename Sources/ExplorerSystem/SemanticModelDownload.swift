import CryptoKit
import Foundation

/// Fetching the search model Semantic Search uses when none is in its models folder.
public protocol SemanticModelFetching: Sendable {
    /// Puts the model's folder in `models`, telling how far it is (0 to 1) as it goes. Throws when it could
    /// not be fetched or is not what was expected; nothing is left behind then.
    func install(into models: URL, progress: @escaping @Sendable (Double) -> Void) async throws
    /// The same fetch for when nobody asked for it: kept off connections that cost (a phone's hotspot) and
    /// off Low Data Mode, where it fails at once instead (`SemanticModelDownload.Failure.costly`).
    var sparing: any SemanticModelFetching { get }
    /// Takes away what a fetch that did not end kept in `models` to go on from: for when the model is no
    /// longer wanted.
    func forget(in models: URL)
    /// True when what this fetches should take the place of a model that is on the Mac: the same model in
    /// a make Explorer reads better (`install` then puts it where the other is).
    func betters(_ model: any TextEmbedding) -> Bool
}

public extension SemanticModelFetching {
    var sparing: any SemanticModelFetching { self }
    func forget(in models: URL) {}
    func betters(_ model: any TextEmbedding) -> Bool { false }
}

/// The search model, fetched once: Snowflake's arctic-embed-m v1.5 (Apache License 2.0), converted for
/// Core ML, published as one zip beside Explorer's releases (about 200 MB). The zip is checked against the
/// SHA-256 written here before anything in it is used, so only that exact file is ever unpacked.
///
/// The model was first published in a make that is read on the processor, and is now in one that is read
/// on the neural engine (`CoreMLTextEmbedding`). A Mac that holds the first gets the second once
/// (`betters`), in the same folder.
///
/// A fetch that the connection cuts off goes on where it stopped: what has come of the zip is kept in a
/// hidden file beside the models (`partFile`), and the next fetch asks the server for the rest alone. The
/// check of the whole file against its SHA-256 is what makes that safe: a part that does not belong is
/// found out there, and the zip is then fetched once more from its start.
public struct SemanticModelDownload: SemanticModelFetching {
    /// The model's folder in the zip, and in the models folder.
    public let name: String
    public let url: URL
    /// The zip's SHA-256, in hex.
    public let sha256: String
    /// Whether an unpacked folder holds a model that loads (by default: Core ML can load it). A folder
    /// in the models folder that holds none makes way for the one fetched.
    let isModel: @Sendable (URL) -> Bool
    /// Whether a model on the Mac should make way for what this fetches (by default: none).
    var bettersModel: @Sendable (any TextEmbedding) -> Bool = { _ in false }
    /// False to stay off connections that cost and off Low Data Mode (`sparing`).
    var onAnyConnection = true
    /// How often one fetch takes the zip up again by itself after the connection cut it off, as long as
    /// each try brought more of it.
    var mostResumes = 5
    /// How long it waits before taking it up again.
    var resumeAfter: TimeInterval = 2
    /// Changes the connection's settings before it is used (tests put a stand-in for the server here).
    var prepare: @Sendable (URLSessionConfiguration) -> Void = { _ in }

    public var sparing: any SemanticModelFetching {
        var spared = self
        spared.onAnyConnection = false
        return spared
    }

    public init(name: String, url: URL, sha256: String) {
        self.init(name: name, url: url, sha256: sha256, isModel: { CoreMLTextEmbedding(folder: $0) != nil })
    }

    init(name: String, url: URL, sha256: String, isModel: @escaping @Sendable (URL) -> Bool) {
        self.name = name
        self.url = url
        self.sha256 = sha256
        self.isModel = isModel
    }

    public func betters(_ model: any TextEmbedding) -> Bool { bettersModel(model) }

    /// The one Explorer uses: the make that is read on the neural engine. In the models folder it takes
    /// the place of the make of the same model that is read on the processor.
    public static let standard = searchModel(
        url: URL(string: "https://github.com/jackn11/explorer/releases/download/search-model-2/snowflake-arctic-embed-m-v1.5.zip")!,
        sha256: "4146703bc8e229ebc98fd01a7e64752dd6eb369c7059280ac8bd239958879da3")

    /// The search model's fetch, from an address (the tests fetch the same zip from a folder).
    static func searchModel(url: URL, sha256: String) -> SemanticModelDownload {
        let name = "snowflake-arctic-embed-m-v1.5"
        var download = SemanticModelDownload(name: name, url: url, sha256: sha256,
                                             isModel: { CoreMLTextEmbedding.saysEngineMake($0) && CoreMLTextEmbedding(folder: $0) != nil })
        download.bettersModel = { model in
            guard let known = model as? CoreMLTextEmbedding else { return false }
            return known.name == name && !known.runsOnEngine
        }
        return download
    }

    /// The picture model, fetched once where pictures are read by what they show: the text and picture
    /// parts of Google's EmbeddingGemma 2 (Apache License 2.0), converted for Core ML and laid out as
    /// `CoreMLPictureEmbedding` reads them (`scripts/semantic/convert_pictures.py`), published as one zip
    /// beside Explorer's releases (660 MB; about 870 MB unpacked).
    public static let pictures = SemanticModelDownload(
        name: "embeddinggemma-2-pictures",
        url: URL(string: "https://github.com/jackn11/explorer/releases/download/search-model-pictures-1/embeddinggemma-2-pictures.zip")!,
        sha256: "79685c598b38f430ad06e5dffaedd3e1067de0a58c8b8adf7d01b38801a28ecf",
        isModel: { CoreMLPictureEmbedding(folder: $0) != nil })

    public enum Failure: Error, Equatable {
        /// The zip could not be fetched (no connection, the server said no).
        case download(String)
        /// The connection costs (a phone's hotspot) or is in Low Data Mode, and this fetch stays off such
        /// connections (`sparing`): nothing was fetched.
        case costly
        /// What came is not the zip that was published.
        case checksum
        /// It could not be unpacked, or what was in it is not a model that loads.
        case unpack
    }

    public func install(into models: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let files = FileManager.default
        try files.createDirectory(at: models, withIntermediateDirectories: true)
        Self.removeLeftovers(in: models)
        // Everything but the zip happens in a hidden folder beside the models (the same disk, so the last
        // step is a rename); the folder goes whatever happens.
        let work = models.appendingPathComponent(Self.workPrefix + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: work) }
        // The zip comes into a file of its own beside the models, which stays when the connection fails,
        // for the next fetch to go on from. Only one fetch at a time writes to it: a second one (another
        // copy of the program) fetches the whole zip into its work folder, as before.
        let part = partFile(in: models)
        let hold = PartHold(part)
        let zip = hold == nil ? work.appendingPathComponent("model.zip") : part
        var keepsPart = false
        defer {
            if hold != nil, !keepsPart { try? files.removeItem(at: part) }
            hold?.release()
        }
        func size() -> Int64 { ((try? files.attributesOfItem(atPath: zip.path))?[.size] as? NSNumber)?.int64Value ?? 0 }
        /// Fetches the zip, taking it up again by itself when the connection cuts it off, as long as each
        /// try brought more of it. True when part of it was there before and the server sent the rest.
        func fetch(fromTheStart: Bool) async throws -> Bool {
            var resumed = false
            var tries = 0
            var from = fromTheStart ? 0 : size()
            // (Emptied, not taken away: the file is the one this fetch holds.)
            if fromTheStart { truncate(zip.path, 0) }
            while true {
                do {
                    if try await Fetch.file(from: url, to: zip, onAnyConnection: onAnyConnection, prepare: prepare, progress: progress) { resumed = true }
                    return resumed
                } catch let failure as Failure {
                    guard case .download = failure, !Task.isCancelled, tries < mostResumes, size() > from else { throw failure }
                    tries += 1
                    from = size()
                    try await Task.sleep(for: .seconds(resumeAfter))
                }
            }
        }
        do {
            var resumed = try await fetch(fromTheStart: hold == nil)
            var sum = try Self.sha256(of: zip)
            if sum != sha256.lowercased(), resumed {
                // What was kept from an earlier fetch was no part of this file: once more, from the start.
                resumed = try await fetch(fromTheStart: true)
                sum = try Self.sha256(of: zip)
            }
            guard sum == sha256.lowercased() else { throw Failure.checksum }
        } catch {
            // What has come stays for the next fetch when it was the connection that failed (or costs):
            // not when the model is no longer wanted, and not when what came is not the published file.
            if let failure = error as? Failure, failure != .checksum, failure != .unpack, !Task.isCancelled, size() > 0 { keepsPart = true }
            throw error
        }
        let unpacked = work.appendingPathComponent("unpacked", isDirectory: true)
        guard await Self.unzip(zip, into: unpacked) else { throw Failure.unpack }
        let model = unpacked.appendingPathComponent(name, isDirectory: true)
        guard isModel(model) else { throw Failure.unpack }
        let destination = models.appendingPathComponent(name, isDirectory: true)
        if files.fileExists(atPath: destination.path) {
            // One that came in meanwhile (another copy of Explorer) is kept as it is. A folder of that
            // name that is no model (half of one, left by something else) makes way for the one fetched:
            // kept, it would be fetched for again and again.
            if isModel(destination) {
                progress(1)
                return
            }
            try files.removeItem(at: destination)
        }
        try files.moveItem(at: model, to: destination)
        progress(1)
    }

    /// Where what has come of the zip is kept between fetches: a hidden file in the models folder, named
    /// after the model and the start of the zip's SHA-256 (another zip's part is never taken for this one's).
    func partFile(in models: URL) -> URL {
        models.appendingPathComponent(Self.partPrefix + name + "-" + sha256.lowercased().prefix(12) + ".zip")
    }

    public func forget(in models: URL) {
        try? FileManager.default.removeItem(at: partFile(in: models))
    }

    /// What the hidden files that hold part of a zip are named after.
    static let partPrefix = ".part-"
    /// A part no fetch has added to for this long is taken away (ten days).
    static let partAge: TimeInterval = 10 * 24 * 3600

    /// What the hidden folders a fetch works in are named after.
    static let workPrefix = ".incoming-"
    /// A work folder older than this was left by a fetch that did not end (the program was ended in the
    /// middle of it): no fetch takes so long.
    static let leftoverAge: TimeInterval = 6 * 3600

    /// Takes away the work folders earlier fetches left behind (each can hold the whole zip and what was
    /// unpacked of it). One that is new enough to belong to a fetch still running (in another copy of the
    /// program) stays. A part of a zip stays for the next fetch to go on from, unless none has added to it
    /// for a long time.
    static func removeLeftovers(in models: URL, olderThan age: TimeInterval = leftoverAge, partsOlderThan partAge: TimeInterval = partAge) {
        let files = FileManager.default
        for item in (try? files.contentsOfDirectory(at: models, includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey], options: [])) ?? [] {
            if item.lastPathComponent.hasPrefix(workPrefix) {
                let made = (try? item.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
                if Date().timeIntervalSince(made) > age { try? files.removeItem(at: item) }
            } else if item.lastPathComponent.hasPrefix(partPrefix) {
                let changed = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                if Date().timeIntervalSince(changed) > partAge { try? files.removeItem(at: item) }
            }
        }
    }

    /// The SHA-256 of a file, in hex, read a megabyte at a time.
    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        // (Each megabyte in a pool of its own: read in a row, they all stood in memory until the fetch was
        // done, the whole zip beside the program, 660 MB of it for the picture model.)
        while try autoreleasepool(invoking: { () throws -> Bool in
            guard let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty else { return false }
            hash.update(data: chunk)
            return true
        }) {}
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Unpacks a zip with the system's own `ditto`, as Compress makes one. False when it could not.
    static func unzip(_ zip: URL, into folder: URL) async -> Bool {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = ["-x", "-k", zip.path, folder.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { done in continuation.resume(returning: done.terminationStatus == 0) }
            do { try process.run() } catch { continuation.resume(returning: false) }
        }
    }
}

/// The one fetch that may write to a part of a zip: the file is opened (made when it is not there) and
/// locked for as long as this is held. Nil when another fetch holds it.
private final class PartHold: @unchecked Sendable {
    private let descriptor: Int32

    init?(_ file: URL) {
        let opened = open(file.path, O_RDWR | O_CREAT, 0o644)
        guard opened >= 0 else { return nil }
        guard flock(opened, LOCK_EX | LOCK_NB) == 0 else {
            close(opened)
            return nil
        }
        descriptor = opened
    }

    func release() {
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }
}

/// One file fetched to a place, telling how far it is. What the place already holds is taken for the start
/// of the file: the server is asked for the rest alone, and what comes is written after it (a server that
/// sends the whole file instead has it written from the start). The session's delegate, so called on the
/// session's own queue; `lock` guards what the calls share.
private final class Fetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let progress: @Sendable (Double) -> Void
    private let lock = NSLock()
    private let file: FileHandle
    /// How much of the file was there when the server was asked, and how much is there now.
    private let had: Int64
    private var have: Int64
    /// The size of the whole file, when the server said.
    private var whole: Int64?
    /// True once the server has answered that it sends the rest alone.
    private var resumed = false
    private var ended = false
    private var failure: SemanticModelDownload.Failure?
    private var continuation: CheckedContinuation<Bool, Error>?

    private init(file: FileHandle, had: Int64, progress: @escaping @Sendable (Double) -> Void) {
        self.file = file
        self.had = had
        have = had
        self.progress = progress
    }

    /// True when part of the file was there before and the server sent the rest of it.
    static func file(from url: URL, to destination: URL, onAnyConnection: Bool = true,
                     prepare: @Sendable (URLSessionConfiguration) -> Void = { _ in },
                     progress: @escaping @Sendable (Double) -> Void) async throws -> Bool {
        if !FileManager.default.fileExists(atPath: destination.path) { FileManager.default.createFile(atPath: destination.path, contents: nil) }
        guard let file = try? FileHandle(forUpdating: destination), let had = try? file.seekToEnd() else {
            throw SemanticModelDownload.Failure.download("the file could not be kept")
        }
        let fetch = Fetch(file: file, had: Int64(had), progress: progress)
        let configuration = URLSessionConfiguration.ephemeral
        if !onAnyConnection {
            configuration.allowsExpensiveNetworkAccess = false
            configuration.allowsConstrainedNetworkAccess = false
        }
        prepare(configuration)
        let session = URLSession(configuration: configuration, delegate: fetch, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        // (As it is on the server: a file packed again on its way could not be taken up in the middle.)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if had > 0 { request.setValue("bytes=\(had)-", forHTTPHeaderField: "Range") }
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Bool, Error>) in
                fetch.lock.withLock { fetch.continuation = continuation }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        let goesOn: Bool = lock.withLock {
            // (A file address, as tests use, answers with no status: the whole file comes.)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200
            switch status {
            case 206:
                // The rest alone, from where the file ends: anything else is not what was asked for.
                let range = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Range") ?? ""
                guard had > 0, let (start, total) = Self.range(range), start == had else {
                    failure = .download("the server sent another part than was asked for")
                    return false
                }
                resumed = true
                whole = total ?? (response.expectedContentLength > 0 ? had + response.expectedContentLength : nil)
                return true
            case 200..<300:
                // The whole file: what was there is written over.
                do {
                    try file.truncate(atOffset: 0)
                    try file.seek(toOffset: 0)
                } catch {
                    failure = .download("the file could not be kept")
                    return false
                }
                have = 0
                whole = response.expectedContentLength > 0 ? response.expectedContentLength : nil
                return true
            case 416 where had > 0:
                // Nothing after what is there: the whole file is here already (the check of it follows).
                resumed = true
                ended = true
                return false
            default:
                failure = .download("the server answered \(status)")
                return false
            }
        }
        completionHandler(goesOn ? .allow : .cancel)
    }

    /// "bytes 100-999/1000" as where the part starts and how long the whole is (nil when it is not said).
    static func range(_ header: String) -> (start: Int64, total: Int64?)? {
        let parts = header.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "/" })
        guard parts.count >= 3, parts[0].lowercased() == "bytes", let start = Int64(parts[1]) else { return nil }
        return (start, parts.count > 3 ? Int64(parts[3]) : nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let fraction: Double? = lock.withLock {
            guard failure == nil else { return nil }
            do {
                try file.write(contentsOf: data)
            } catch {
                // (The disk is full, say.)
                failure = .download("the file could not be kept")
                dataTask.cancel()
                return nil
            }
            have += Int64(data.count)
            guard let whole, whole > 0 else { return nil }
            // Short of the end: unpacking and checking come after.
            return min(0.99, Double(have) / Double(whole))
        }
        if let fraction { progress(fraction) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (outcome, waiting): (Result<Bool, Error>, CheckedContinuation<Bool, Error>?) = lock.withLock {
            try? file.close()
            defer { continuation = nil }
            if let failure { return (.failure(failure), continuation) }
            if ended { return (.success(resumed), continuation) }
            if let error {
                // (A fetch kept off costly connections is refused at once on one, with the reason.)
                if (error as? URLError)?.networkUnavailableReason != nil { return (.failure(SemanticModelDownload.Failure.costly), continuation) }
                return (.failure(SemanticModelDownload.Failure.download(error.localizedDescription)), continuation)
            }
            if let whole, have < whole { return (.failure(SemanticModelDownload.Failure.download("the connection closed early")), continuation) }
            return (.success(resumed), continuation)
        }
        waiting?.resume(with: outcome)
    }
}
