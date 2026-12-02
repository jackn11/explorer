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
}

public extension SemanticModelFetching {
    var sparing: any SemanticModelFetching { self }
}

/// The search model, fetched once: Snowflake's arctic-embed-m v1.5 (Apache License 2.0), converted for
/// Core ML, published as one zip beside Explorer's releases (about 200 MB). The zip is checked against the
/// SHA-256 written here before anything in it is used, so only that exact file is ever unpacked.
public struct SemanticModelDownload: SemanticModelFetching {
    /// The model's folder in the zip, and in the models folder.
    public let name: String
    public let url: URL
    /// The zip's SHA-256, in hex.
    public let sha256: String
    /// Whether an unpacked folder holds a model that loads (by default: Core ML can load it).
    let isModel: @Sendable (URL) -> Bool
    /// False to stay off connections that cost and off Low Data Mode (`sparing`).
    var onAnyConnection = true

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

    /// The one Explorer uses.
    public static let standard = SemanticModelDownload(
        name: "snowflake-arctic-embed-m-v1.5",
        url: URL(string: "https://github.com/jackn11/explorer/releases/download/search-model-1/snowflake-arctic-embed-m-v1.5.zip")!,
        sha256: "17acc8e389ce1d4797379ea28a2378d5076b7e00eefc111e1573c6705befad11")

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
        // Everything happens in a hidden folder beside the models (the same disk, so the last step is a
        // rename); the folder goes whatever happens.
        let work = models.appendingPathComponent(Self.workPrefix + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: work) }
        let zip = work.appendingPathComponent("model.zip")
        try await Fetch.file(from: url, to: zip, onAnyConnection: onAnyConnection, progress: progress)
        guard try Self.sha256(of: zip) == sha256.lowercased() else { throw Failure.checksum }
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

    /// What the hidden folders a fetch works in are named after.
    static let workPrefix = ".incoming-"
    /// A work folder older than this was left by a fetch that did not end (the program was ended in the
    /// middle of it): no fetch takes so long.
    static let leftoverAge: TimeInterval = 6 * 3600

    /// Takes away the work folders earlier fetches left behind (each can hold the whole zip and what was
    /// unpacked of it). One that is new enough to belong to a fetch still running (in another copy of the
    /// program) stays.
    static func removeLeftovers(in models: URL, olderThan age: TimeInterval = leftoverAge) {
        let files = FileManager.default
        for folder in (try? files.contentsOfDirectory(at: models, includingPropertiesForKeys: [.creationDateKey], options: [])) ?? []
        where folder.lastPathComponent.hasPrefix(workPrefix) {
            let made = (try? folder.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            if Date().timeIntervalSince(made) > age { try? files.removeItem(at: folder) }
        }
    }

    /// The SHA-256 of a file, in hex, read a megabyte at a time.
    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hash.update(data: chunk)
        }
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

/// One file downloaded to a place, telling how far it is. The session's delegate, so called on the
/// session's own queue; `lock` guards `result` and `continuation`, which the calls share.
private final class Fetch: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let progress: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var result: Result<Void, Error>?
    private var continuation: CheckedContinuation<Void, Error>?

    private init(destination: URL, progress: @escaping @Sendable (Double) -> Void) {
        self.destination = destination
        self.progress = progress
    }

    static func file(from url: URL, to destination: URL, onAnyConnection: Bool = true,
                     progress: @escaping @Sendable (Double) -> Void) async throws {
        let fetch = Fetch(destination: destination, progress: progress)
        let configuration = URLSessionConfiguration.ephemeral
        if !onAnyConnection {
            configuration.allowsExpensiveNetworkAccess = false
            configuration.allowsConstrainedNetworkAccess = false
        }
        let session = URLSession(configuration: configuration, delegate: fetch, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: url)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                fetch.lock.withLock { fetch.continuation = continuation }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        // Short of the end: unpacking and checking come after.
        progress(min(0.99, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The file is gone when this returns: it is moved now.
        let outcome: Result<Void, Error>
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            outcome = .failure(SemanticModelDownload.Failure.download("the server answered \(http.statusCode)"))
        } else {
            do {
                try FileManager.default.moveItem(at: location, to: destination)
                outcome = .success(())
            } catch {
                outcome = .failure(SemanticModelDownload.Failure.download("the file could not be kept"))
            }
        }
        lock.withLock { result = outcome }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let outcome: Result<Void, Error> = lock.withLock {
            if let error {
                // (A fetch kept off costly connections is refused at once on one, with the reason.)
                if (error as? URLError)?.networkUnavailableReason != nil { return .failure(SemanticModelDownload.Failure.costly) }
                return .failure(SemanticModelDownload.Failure.download(error.localizedDescription))
            }
            return result ?? .failure(SemanticModelDownload.Failure.download("nothing came"))
        }
        let waiting = lock.withLock { () -> CheckedContinuation<Void, Error>? in
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(with: outcome)
    }
}
