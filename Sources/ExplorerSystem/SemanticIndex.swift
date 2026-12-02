import Accelerate
import AppKit
import CoreML
import CoreServices
import CryptoKit
import Foundation
import NaturalLanguage
import Network
import PDFKit

// Search by meaning. The text of documents is cut into passages, each passage (with the folders and the name
// of its file in front) is turned into a list of numbers by a model on this Mac, nothing sent anywhere, and a
// search turns the words asked for into the same kind of list and takes the passages that lie closest.
// Spotlight finds the words; this finds what is meant.
//
// The model: an open one trained for search, run with Apple's Core ML (`CoreMLTextEmbedding`), when its files
// are on this Mac; Apple's own general model (`AppleTextEmbedding`) otherwise, which finds far less.
//
// Exact words: a model's vector does not hold a number, a code or an unusual name exactly, so the index also
// keeps, for each file, which such words it holds (`RareWords`), and a file that holds the ones asked for
// stands higher for it.
//
// Pictures: with a picture model on this Mac as well (`PictureEmbedding`), a picture is also turned into a
// list of numbers by what it shows (and so are a few pictures out of a film, and the pages of a PDF that are
// scans), and a search looks among the pictures with the same words; a file is then as close as the closer of
// the two, its words or its picture.

/// One file found by meaning.
public struct SemanticMatch: Sendable, Equatable {
    public var url: URL
    /// How close the file's best passage is to what was asked: 1 the same, 0 unrelated.
    public var score: Float
    /// The start of that passage.
    public var snippet: String
    /// True when what was typed is the file's name, or part of it: such a file is listed before the ones
    /// found by meaning alone, whatever its score.
    public var byName: Bool

    public init(url: URL, score: Float, snippet: String, byName: Bool = false) {
        self.url = url
        self.score = score
        self.snippet = snippet
        self.byName = byName
    }
}

/// What the index holds, and whether it is being built.
public struct SemanticIndexStatus: Sendable, Equatable {
    /// False when Apple's model is not on this Mac: nothing can be indexed or searched.
    public var modelAvailable = true
    public var files = 0
    public var passages = 0
    public var isBuilding = false
    /// How long the last build took (or has taken so far).
    public var seconds: Double = 0
    /// The model in use, by its name.
    public var model = ""
    /// A match that scores at least this is close to what was asked; under it, it is only the nearest
    /// there is. Nil when the model's scores do not tell a match from none.
    public var closeScore: Float?
    /// While building: the documents to read, and how many of them have been read.
    public var filesFound = 0
    public var filesRead = 0
    /// Goes up each time what the index holds changes: a build that found nothing new, changed or gone
    /// leaves it as it was, which tells whoever shows results that they still stand.
    public var revision = 0
    /// Films and sound recordings whose transcript is still to be made (the service makes them in the
    /// background, one at a time); until then they are found by their names and places alone.
    public var videosWaiting = 0
    public var recordingsWaiting = 0
    /// True while a build only reads what is new or has changed since the index was made (the rest is
    /// kept as it is): `filesFound` then counts those documents alone, and may be none.
    public var changedOnly = false
    /// Documents in the folders that are not read because there are more than the index takes
    /// (`SemanticIndex.maxDocuments`): the oldest, by when they were last opened or changed.
    public var filesLeftOut = 0
    /// While the search model is being fetched (once, the first time; `SemanticModelDownload`): how far,
    /// from 0 to 1. Nothing is indexed until it is in.
    public var modelDownload: Double?
    /// True when the search model could not be fetched: Apple's general model is used until the app
    /// starts again, when it is tried once more.
    public var modelDownloadFailed = false
    /// How many of the files are pictures and films read by what they show (none without a picture model).
    /// (PDFs whose scanned pages are read that way are not counted.)
    public var pictures = 0
    /// While the picture model is being fetched (once; `SemanticModelDownload.pictures`): how far, from 0 to
    /// 1. Documents are indexed and searched meanwhile; pictures are found by their words until it is in.
    public var pictureModelDownload: Double?
    /// True when the picture model could not be fetched: it is tried again later (not when what came was
    /// not the published file: then when the app next starts).
    public var pictureModelDownloadFailed = false
    /// True while the picture model is wanted and not fetched because the connection costs (a phone's
    /// hotspot, Low Data Mode) and nobody asked for it by hand: it is fetched once the Mac is on another.
    public var pictureModelWaits = false

    public init() {}
}

/// Turns text into a list of numbers such that texts of like meaning get lists that lie close together.
public protocol TextEmbedding: Sendable {
    /// The model's name: an index made with one model is not searched with another.
    var name: String { get }
    var dimension: Int { get }
    /// True for a model whose vectors have much in common whatever the text (Apple's general one): the
    /// common part is then taken off before vectors are compared. False for a model trained for search.
    var needsCentring: Bool { get }
    /// The score from which a match is close to what was asked, when the model's scores tell.
    var closeScore: Float? { get }
    /// The most a passage may cost, and what a text costs, in the model's own measure (its tokens; for
    /// Apple's model, words). A passage that costs more is cut off by the model.
    var passageBudget: Int { get }
    func cost(of text: String) -> Int
    /// Nil when the text gives nothing (it is empty, or the model cannot read it). `isQuery` says the text
    /// is what is being looked for, which some models are told.
    func vector(for text: String, isQuery: Bool) -> [Float]?
    /// True when inference executes primarily on dedicated hardware (Apple Neural Engine / GPU) rather than
    /// burning host CPU cores. Lets the indexer avoid CPU throttling when hardware offload is active.
    var runsOffCPU: Bool { get }
    /// Preferred worker concurrency for indexing with this model (1 saturates ANE at ~1–4% CPU; CPU-only
    /// models stay capped at 2 to avoid saturating all P-cores).
    var recommendedWorkers: Int { get }
}

public extension TextEmbedding {
    var runsOffCPU: Bool { false }
    var recommendedWorkers: Int { 2 }
}

/// Uses an installed static-ANE `CoreMLPictureEmbedding` (EmbeddingGemma 2) as a `TextEmbedding`.
/// Because `text.mlmodelc` is compiled as static per-length functions (`embed_32`..`embed_512`),
/// Core ML places 100% of operations on the Apple Neural Engine (~1–4% host CPU vs 300–370% on CPU).
public final class CoreMLGemmaTextEmbedding: TextEmbedding, @unchecked Sendable {
    public let backing: CoreMLPictureEmbedding
    public let name: String
    public let dimension: Int
    public let needsCentring = false
    /// Calibrated score threshold separating close text matches from unrelated passages for EmbeddingGemma 2.
    public let closeScore: Float?
    /// Reserve room for BOS/EOS and the `"title: none | text: "` retrieval prefix.
    public let passageBudget: Int
    public var runsOffCPU: Bool { CoreMLPictureEmbedding.computeUnits != .cpuOnly }
    public var recommendedWorkers: Int { runsOffCPU ? 1 : 2 }
    private let costLock = NSLock()
    private var wordCostCache: [String: Int] = [:]
    private static let maxCachedWords = 16_384

    public init(pictureModel: CoreMLPictureEmbedding, closeScore: Float? = 0.42, passageBudget: Int? = nil) {
        self.backing = pictureModel
        self.name = pictureModel.name + "-text"
        self.dimension = pictureModel.dimension
        self.closeScore = closeScore
        let maxBudget = max(40, pictureModel.maxTextTokens - 12)
        self.passageBudget = passageBudget.map { min(maxBudget, max(40, $0)) } ?? maxBudget
    }

    public func cost(of text: String) -> Int {
        // Cache single-word token counts shared across TextChunker and RareWords (>90% hit rate across a corpus).
        let utf8 = text.utf8
        guard utf8.count <= 32, !utf8.contains(0x20), !utf8.contains(0x0A), !utf8.contains(0x09) else {
            return backing.textTokenCount(text)
        }
        if let cached = costLock.withLock({ wordCostCache[text] }) { return cached }
        let measured = backing.textTokenCount(text)
        costLock.withLock {
            if wordCostCache.count >= Self.maxCachedWords { wordCostCache.removeAll(keepingCapacity: true) }
            wordCostCache[text] = measured
        }
        return measured
    }

    public func vector(for text: String, isQuery: Bool) -> [Float]? {
        backing.vector(forPassage: text, isQuery: isQuery)
    }
}

/// Apple's own model: `NLContextualEmbedding` for English, the mean of a passage's token vectors. It reads at
/// most 256 tokens at a time and drops the rest (measured 2026-11-26), which is why text is cut into
/// passages first. One model per thread at work: they are kept and handed out.
public final class AppleTextEmbedding: TextEmbedding, @unchecked Sendable {
    public let name = "apple-contextual-en"
    public let dimension: Int
    public let needsCentring = true
    /// Its scores do not separate a close match from an unrelated one.
    public let closeScore: Float? = nil
    /// 150 words stay under the model's 256 tokens for ordinary prose.
    public let passageBudget = 150
    public func cost(of text: String) -> Int { text.split(whereSeparator: { $0.isWhitespace }).count }
    private let lock = NSLock()
    private var idle: [NLContextualEmbedding] = []

    /// Nil when the model's data is not on this Mac. (It is never fetched here.)
    public init?() {
        guard let model = NLContextualEmbedding(language: .english), model.hasAvailableAssets, (try? model.load()) != nil else { return nil }
        dimension = model.dimension
        idle = [model]
    }

    private func borrow() -> NLContextualEmbedding? {
        lock.lock()
        if let model = idle.popLast() {
            lock.unlock()
            return model
        }
        lock.unlock()
        guard let model = NLContextualEmbedding(language: .english), (try? model.load()) != nil else { return nil }
        return model
    }

    private func giveBack(_ model: NLContextualEmbedding) {
        lock.lock()
        idle.append(model)
        lock.unlock()
    }

    public func vector(for text: String, isQuery: Bool) -> [Float]? {
        guard !text.isEmpty, let model = borrow() else { return nil }
        defer { giveBack(model) }
        guard let result = try? model.embeddingResult(for: text, language: .english) else { return nil }
        var sum = [Double](repeating: 0, count: dimension)
        var tokens = 0
        result.enumerateTokenVectors(in: text.startIndex..<text.endIndex) { vector, _ in
            for index in 0..<min(vector.count, sum.count) { sum[index] += vector[index] }
            tokens += 1
            return true
        }
        guard tokens > 0 else { return nil }
        return sum.map { Float($0 / Double(tokens)) }
    }
}

/// An open model trained for search, run with Apple's Core ML: a BERT-family model converted once
/// (`scripts/semantic/convert.py`) and kept in a folder with its vocabulary and a small description. The
/// vector is the model's own for the passage (its first position), at length 1. Words are cut into the
/// model's pieces by Explorer's own `WordPieceTokenizer`.
public final class CoreMLTextEmbedding: TextEmbedding, @unchecked Sendable {
    /// What `info.json` in the model's folder says.
    struct Info: Codable {
        var name: String
        var dimension: Int
        var maxTokens: Int
        /// What the model wants in front of what is being looked for.
        var queryPrefix: String
        var lowercases: Bool
        /// The lengths the converted model takes; a passage is padded up to the next one. (A model that
        /// takes any length is prepared anew for every new length: indexing then takes minutes.)
        var sizes: [Int]?
        /// Optional Core ML multifunction prefix (e.g. `"embed_"` for static per-length functions
        /// `embed_32`, `embed_64`, ..., `embed_512`). Static multifunction models eliminate dynamic
        /// `shape`/`tile`/`reshape` MIL ops so Core ML compiles them onto the Apple Neural Engine.
        var functionPrefix: String?
        /// The score from which a match is close to what was asked, measured for this model.
        var closeScore: Float?
    }

    public let name: String
    public let dimension: Int
    public let needsCentring = false
    public let closeScore: Float?
    public let passageBudget: Int
    /// True when this model uses static per-length Core ML functions compiled for the Neural Engine.
    public let usesStaticFunctions: Bool
    public var runsOffCPU: Bool { usesStaticFunctions && effectiveUnits != .cpuOnly }
    public var recommendedWorkers: Int { runsOffCPU ? 1 : Self.copies }
    private let info: Info
    private let compiledURL: URL
    private let effectiveUnits: MLComputeUnits
    private let tokenizer: WordPieceTokenizer
    /// A Core ML model is used from one thread at a time, so there are a few copies for legacy CPU models
    /// (held in `free` behind `gate`), or one lazily loaded static function per length for ANE models.
    private var free: [MLModel]
    private var staticModels: [Int: MLModel] = [:]
    private let gate: DispatchSemaphore
    private let lock = NSLock()
    /// Two copies balance throughput and CPU footprint for legacy CPU-only models (~1.7–2× cores instead of
    /// saturating 3.5–4 P-cores). Static ANE models use a single copy per length (~1–4% CPU).
    static let copies = 2
    /// A load longer than this compiled the function for the Neural Engine for the first time; reloading once
    /// picks up the cached ANE program (matches `CoreMLPictureEmbedding.longLoad`).
    private static let longLoad: TimeInterval = 5

    /// Nil when the folder does not hold a model that can be loaded: `info.json`, `vocab.txt` and the
    /// compiled model `model.mlmodelc`.
    public init?(folder: URL) {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("info.json")),
              let info = try? JSONDecoder().decode(Info.self, from: data),
              let tokenizer = WordPieceTokenizer(vocabularyFile: folder.appendingPathComponent("vocab.txt"), lowercases: info.lowercases) else { return nil }
        let compiled = folder.appendingPathComponent("model.mlmodelc", isDirectory: true)
        guard FileManager.default.fileExists(atPath: compiled.path) else { return nil }
        let staticFunctions = info.functionPrefix != nil
        let units = Self.computeUnits(forStaticFunctions: staticFunctions)
        self.info = info
        self.compiledURL = compiled
        self.effectiveUnits = units
        self.usesStaticFunctions = staticFunctions
        self.tokenizer = tokenizer
        self.name = info.name
        self.dimension = info.dimension
        self.closeScore = info.closeScore
        // The opening and the closing piece are the model's own.
        self.passageBudget = info.maxTokens - 2
        if staticFunctions {
            // Verify the shortest static function loads before accepting the model.
            let shortest = (info.sizes ?? [info.maxTokens]).sorted().first ?? info.maxTokens
            guard let first = Self.loadStaticFunction(compiled: compiled, prefix: info.functionPrefix ?? "embed_", length: shortest, units: units) else { return nil }
            self.free = []
            self.staticModels = [shortest: first]
            self.gate = DispatchSemaphore(value: 1)
        } else {
            let configuration = MLModelConfiguration()
            configuration.computeUnits = units
            let models = (0..<Self.copies).compactMap { _ in try? MLModel(contentsOf: compiled, configuration: configuration) }
            guard !models.isEmpty else { return nil }
            self.free = models
            self.gate = DispatchSemaphore(value: models.count)
        }
    }

    private static func loadStaticFunction(compiled: URL, prefix: String, length: Int, units: MLComputeUnits) -> MLModel? {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = units
        configuration.functionName = "\(prefix)\(length)"
        let onEngine = units == .cpuAndNeuralEngine || units == .all
        do {
            let started = ProcessInfo.processInfo.systemUptime
            let first = try MLModel(contentsOf: compiled, configuration: configuration)
            guard onEngine, ProcessInfo.processInfo.systemUptime - started > Self.longLoad else { return first }
        } catch {
            return nil
        }
        return try? MLModel(contentsOf: compiled, configuration: configuration)
    }

    /// Static multifunction models default to `.cpuAndNeuralEngine` (100% ANE, ~1–4% CPU). Legacy dynamic
    /// `EnumeratedShapes` models default to `.cpuOnly` because their dynamic `shape`/`tile`/`reshape` ops
    /// trigger CPU↔GPU ping-pong (45× slower) and 0% ANE placement. `EXPLORER_SEMANTIC_UNITS` overrides either.
    static var computeUnits: MLComputeUnits { computeUnits(forStaticFunctions: false) }

    static func computeUnits(forStaticFunctions: Bool) -> MLComputeUnits {
        switch ProcessInfo.processInfo.environment["EXPLORER_SEMANTIC_UNITS"] {
        case "all": return .all
        case "gpu": return .cpuAndGPU
        case "ane": return .cpuAndNeuralEngine
        case "cpu": return .cpuOnly
        default: return forStaticFunctions ? .cpuAndNeuralEngine : .cpuOnly
        }
    }

    /// Runs the model on one of its copies (or the static function for `length`), waiting when busy.
    private func predict(_ input: MLFeatureProvider, length: Int) -> MLFeatureProvider? {
        if usesStaticFunctions {
            gate.wait()
            defer { gate.signal() }
            let model: MLModel? = lock.withLock { staticModels[length] }
                ?? Self.loadStaticFunction(compiled: compiledURL, prefix: info.functionPrefix ?? "embed_", length: length, units: effectiveUnits).map { loaded in
                    lock.withLock { staticModels[length] = loaded }
                    return loaded
                }
            guard let model else { return nil }
            return try? model.prediction(from: input)
        }
        gate.wait()
        lock.lock()
        let model = free.removeLast()
        lock.unlock()
        let output = try? model.prediction(from: input)
        lock.lock()
        free.append(model)
        lock.unlock()
        gate.signal()
        return output
    }

    public func cost(of text: String) -> Int { tokenizer.count(text) }

    public func vector(for text: String, isQuery: Bool) -> [Float]? {
        let pieces = tokenizer.encode(isQuery ? info.queryPrefix + text : text, most: info.maxTokens)
        // Padded up to the next length the model takes; the mask says where the passage ends.
        let length = (info.sizes ?? [info.maxTokens]).sorted().first { $0 >= pieces.count } ?? pieces.count
        guard pieces.count > 2, let ids = try? MLMultiArray(shape: [1, NSNumber(value: length)], dataType: .int32),
              let mask = try? MLMultiArray(shape: [1, NSNumber(value: length)], dataType: .int32) else { return nil }
        ids.withUnsafeMutableBytes { bytes, _ in
            let numbers = bytes.bindMemory(to: Int32.self)
            for index in 0..<length { numbers[index] = index < pieces.count ? pieces[index] : 0 }
        }
        mask.withUnsafeMutableBytes { bytes, _ in
            let numbers = bytes.bindMemory(to: Int32.self)
            for index in 0..<length { numbers[index] = index < pieces.count ? 1 : 0 }
        }
        guard let input = try? MLDictionaryFeatureProvider(dictionary: ["input_ids": ids, "attention_mask": mask]) else { return nil }
        guard let made = predict(input, length: length)?.featureValue(for: "embedding")?.multiArrayValue, made.count >= dimension else { return nil }
        return Array(CoreMLPictureEmbedding.floats(made).prefix(dimension))
    }

    /// The models kept under a folder (one folder each), the first that loads. Nil when there is none.
    /// Prefers static-ANE models over legacy CPU-only models when both are present.
    public static func first(in folder: URL) -> CoreMLTextEmbedding? {
        let found = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var legacy: CoreMLTextEmbedding?
        for candidate in found.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard let model = CoreMLTextEmbedding(folder: candidate) else { continue }
            if model.usesStaticFunctions { return model }
            if legacy == nil { legacy = model }
        }
        return legacy
    }

    /// Best available Core ML text embedding in `folder`:
    /// 1. Static-multifunction ANE `CoreMLTextEmbedding` (0–4% CPU),
    /// 2. Already-installed ANE `CoreMLPictureEmbedding` (EmbeddingGemma 2, 100% ANE, 1–4% CPU) unless
    ///    `EXPLORER_SEMANTIC_MODEL=legacy` forces the legacy CPU model,
    /// 3. Legacy `CoreMLTextEmbedding` (CPU-only, throttled).
    public static func preferred(in folder: URL) -> (any TextEmbedding)? {
        let legacyOnly = ProcessInfo.processInfo.environment["EXPLORER_SEMANTIC_MODEL"] == "legacy"
        let textModel = first(in: folder)
        if let textModel, textModel.usesStaticFunctions { return textModel }
        if !legacyOnly, let pictureModel = CoreMLPictureEmbedding.first(in: folder) {
            return CoreMLGemmaTextEmbedding(pictureModel: pictureModel)
        }
        return textModel
    }
}

/// Cuts text into passages the model can read whole.
public enum TextChunker {
    /// Passages that each cost at most `budget` in the model's measure (`cost` says what a stretch of words
    /// costs), at most `limit` of them; each starts with the last `overlap` words of the one before, so
    /// that nothing said across a cut is lost. A tail of a few words is no passage of its own.
    public static func passages(of text: String, budget: Int, mostWords: Int? = nil, overlap: Int = 0, limit: Int = 60,
                                cost: (String) -> Int) -> [String] {
        let words = text.split(whereSeparator: { $0.isWhitespace })
        guard !words.isEmpty, limit > 0 else { return [] }
        let maxWords = max(8, min(budget, mostWords ?? budget))
        // Measure each word once, stopping once enough tokens are gathered for `limit` passages. This avoids
        // tokenizing a huge file past what `limit` passages can hold and eliminates repeated re-tokenization
        // of full passages on dense code, minified JS or non-Latin scripts.
        var wordCosts: [Int] = []
        wordCosts.reserveCapacity(min(words.count, limit * maxWords))
        var wordMemo: [Substring: Int] = [:]
        wordMemo.reserveCapacity(min(words.count, 512))
        var accumulated = 0
        let stopTokens = (limit + 2) * max(1, budget)
        for word in words {
            let wordCost: Int
            if let cached = wordMemo[word] {
                wordCost = cached
            } else {
                let measured = max(1, cost(String(word)))
                wordMemo[word] = measured
                wordCost = measured
            }
            wordCosts.append(wordCost)
            accumulated += wordCost
            if accumulated >= stopTokens { break }
        }
        var passages: [String] = []
        var start = 0
        while start < wordCosts.count, passages.count < limit {
            var end = start
            var tokens = 0
            while end < wordCosts.count, end - start < maxWords {
                let next = wordCosts[end]
                if end > start, tokens + next > budget { break }
                tokens += next
                end += 1
            }
            if end == start { end = start + 1 }
            var passage = words[start..<end].joined(separator: " ")
            // Safety guard for non-additive custom cost measures (zero shrink steps for additive tokenizers).
            if end - start > 1, cost(passage) > budget {
                while end - start > 1, cost(passage) > budget {
                    end = start + max(1, (end - start) * 9 / 10)
                    passage = words[start..<end].joined(separator: " ")
                }
            }
            if end - start >= 5 || passages.isEmpty || tokens >= budget / 2 { passages.append(passage) }
            if end >= wordCosts.count { break }
            // Overlap never exceeds a quarter of the chunk's words, so dense code or minified bundles always
            // advance by at least 75% instead of sliding by one word at a time.
            let maxOverlap = min(overlap, (end - start) / 4)
            start = max(start + 1, end - maxOverlap)
        }
        return passages
    }
}

/// Work that may not answer in time, asked on a thread of its own and waited for only so long. One that
/// ran out of time goes on by itself (stopping it would mean waiting for it), and until it has ended no
/// other is started: whoever asks meanwhile gets no answer at once, and no waiting thread is left behind
/// for each ask.
final class TimedQuestion<Answer: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    /// Whether one that ran out of time is still on its way.
    private var late = false
    private var count = 0
    /// How often the work was started.
    var asked: Int { lock.withLock { count } }

    /// The answer of `work`, or nil when it did not come within `limit` seconds, or when an earlier one that
    /// ran out of time has not ended yet (then `work` is not run).
    func ask(waitingAtMost limit: TimeInterval, _ work: @escaping @Sendable () -> Answer) -> Answer? {
        let goes = lock.withLock { () -> Bool in
            guard !late else { return false }
            count += 1
            return true
        }
        guard goes else { return nil }
        let answered = DispatchSemaphore(value: 0)
        let box = Box()
        Thread.detachNewThread { [self] in
            let answer = work()
            lock.withLock {
                box.answer = answer
                // (Nobody waits any more: the next ask may go.)
                if box.givenUp { late = false }
            }
            answered.signal()
        }
        if answered.wait(timeout: .now() + limit) == .success { return lock.withLock { box.answer } }
        return lock.withLock {
            // (It may have answered just now.)
            if let answer = box.answer { return answer }
            box.givenUp = true
            late = true
            return nil
        }
    }

    /// What one ask and its thread share. (Guarded by the lock.)
    private final class Box: @unchecked Sendable {
        var answer: Answer?
        var givenUp = false
    }
}

/// The text of a document, by the kind of file it is. Everything here reads the disk: call it off the main
/// thread.
public enum DocumentText {
    /// The kinds of file that are read, each with its own way of giving its text.
    public enum Kind: Sendable, Equatable {
        /// Plain writing: text, Markdown, source code.
        case plain
        /// Rows or records (CSV, JSON, logs): the beginning says what the file holds, so only that is read.
        case data
        /// Rich text and Word, through AppKit.
        case rich
        case pdf
        case webPage
        /// A drawing kept as text (SVG): the words written in it.
        case drawing
        /// A picture: the words in it and what it shows, through Vision.
        case picture
        /// Keynote, Pages, Numbers.
        case iWork
        /// PowerPoint and Excel since 2007.
        case office
        /// A message Outlook saved.
        case message
        /// A kind Explorer has no reader for but Quick Look can draw: its first page, read as a picture.
        case preview
        /// A film or a sound recording: what is said in it, transcribed on the Mac in the background
        /// (`TranscriptStore`, `MediaTranscribing`); until then it is found by its name and place.
        case media
    }

    private static let kinds: [Kind: Set<String>] = [
        .plain: ["txt", "text", "md", "markdown", "rst", "org", "tex", "swift", "py", "js", "jsx", "ts", "tsx", "c", "h", "m", "mm", "cpp", "cc", "hpp",
                 "java", "kt", "go", "rs", "rb", "php", "sh", "zsh", "bash", "sql", "r", "jl", "css", "scss", "lua", "pl"],
        .data: ["csv", "tsv", "json", "jsonl", "ndjson", "log", "xml", "plist", "yaml", "yml", "toml", "ini", "conf", "cfg"],
        .rich: ["rtf", "rtfd", "doc", "docx", "docm", "odt", "webarchive"],
        .pdf: ["pdf"],
        .webPage: ["html", "htm", "xhtml"],
        .drawing: ["svg"],
        .picture: ["png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "gif", "bmp", "webp"],
        .iWork: ["key", "pages", "numbers"],
        .office: ["pptx", "ppsx", "potx", "xlsx", "xlsm"],
        .message: ["msg"],
        .preview: ["ppt", "pps", "xls", "odp", "ods", "psd", "ai", "eps"],
        .media: movieEndings.union(soundEndings),
    ]
    /// Films and recordings AVFoundation reads.
    static let movieEndings: Set<String> = ["mov", "mp4", "m4v", "3gp"]
    static let soundEndings: Set<String> = ["m4a", "mp3", "wav", "aif", "aiff", "aifc", "aac", "caf", "flac"]
    private static let kindOfExtension: [String: Kind] = {
        var made: [String: Kind] = [:]
        for (kind, names) in kinds { for name in names { made[name] = kind } }
        return made
    }()

    /// The kind of a file, by the end of its name; nil for a kind that is not read.
    public static func kind(of url: URL) -> Kind? { kindOfExtension[url.pathExtension.lowercased()] }

    /// What a kind is called in front of a file's passages, so that "the slides about…" or "a screenshot
    /// of…" has something to meet. Nil where the name of the kind says nothing about what is in the file
    /// (a PDF or a Word file can be anything).
    static func word(for url: URL) -> String? {
        switch url.pathExtension.lowercased() {
        case "key": "Keynote presentation, slides"
        case "pptx", "ppsx", "potx", "ppt", "pps", "odp": "PowerPoint presentation, slides"
        case "numbers": "Numbers spreadsheet"
        case "xlsx", "xlsm", "xls", "ods": "Excel spreadsheet"
        case "png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "gif", "bmp", "webp": "picture, image"
        case "svg": "drawing"
        case "csv", "tsv": "table of data"
        case "msg": "email message"
        case let ending where movieEndings.contains(ending): "video, film, what is said in it"
        case let ending where soundEndings.contains(ending): "audio recording, what is said in it"
        default: nil
        }
    }

    /// No more than this much of one file is read.
    static let mostCharacters = 600_000
    /// No more than this many pages of a PDF are read, and of those no more than this many that are scans.
    static let mostPages = 80
    static let mostScannedPages = 30

    /// Source code and stylesheet extensions: capped lower than long prose documents so large codebases
    /// don't spend 60 embeddings on a single generated/long source file.
    private static let codeEndings: Set<String> = [
        "swift", "py", "js", "jsx", "ts", "tsx", "c", "h", "m", "mm", "cpp", "cc", "hpp",
        "java", "kt", "go", "rs", "rb", "php", "sh", "zsh", "bash", "sql", "r", "jl", "css", "scss", "lua", "pl",
    ]

    /// How many passages a file of a kind may give: a file of rows or records gives its beginning, source
    /// code and HTML give enough to capture purpose and exports, spreadsheets somewhat more, prose as much
    /// as there is (up to sixty).
    static func mostPassages(for kind: Kind, url: URL) -> Int {
        let ending = url.pathExtension.lowercased()
        switch kind {
        case .data: return 3
        // An hour of speech is about 9,000 words.
        case .media: return 200
        case .picture, .preview, .drawing: return 6
        case .webPage: return 8
        case .plain where codeEndings.contains(ending): return 8
        case .office where ["xlsx", "xlsm"].contains(ending): return 12
        case .iWork where ending == "numbers": return 12
        default: return 60
        }
    }

    /// True when text looks like a minified bundle or encoded single-line blob rather than human-written
    /// prose or code (very long lines and sparse whitespace). Such files get at most one passage so they
    /// don't waste dozens of embeddings.
    static func isMinifiedBlob(_ text: String) -> Bool {
        let sample = text.prefix(4096)
        guard sample.utf8.count >= 1024 else { return false }
        var maxLine = 0
        var currentLine = 0
        var whitespace = 0
        var total = 0
        for byte in sample.utf8 {
            total += 1
            if byte == 0x0A || byte == 0x0D {
                if currentLine > maxLine { maxLine = currentLine }
                currentLine = 0
                whitespace += 1
            } else {
                currentLine += 1
                if byte == 0x20 || byte == 0x09 { whitespace += 1 }
            }
        }
        if currentLine > maxLine { maxLine = currentLine }
        return maxLine >= 1200 && Double(whitespace) / Double(max(1, total)) < 0.04
    }

    /// True for a file whose contents are not on this Mac (kept in iCloud or by another service until it is
    /// opened): reading it would fetch it, so it is left alone.
    static func isElsewhere(_ url: URL) -> Bool {
        var info = stat()
        // SF_DATALESS: the file is a stand-in for contents kept elsewhere.
        return lstat(url.path, &info) == 0 && info.st_flags & 0x4000_0000 != 0
    }

    /// The words of a PDF, page after page. A page without words that can be taken out is a scan: it is
    /// drawn as a picture, the words in that picture are read (unless `recognising` is false: then only
    /// the pages' own words come back), and the picture is handed to `scannedPage`, for whoever reads
    /// pictures by what they show. Nil for a file that is no PDF.
    static func text(ofPDF url: URL, recognising: Bool = true, scannedPage: (CGImage) -> Void = { _ in }) -> String? {
        guard let document = PDFDocument(url: url) else { return nil }
        var text = ""
        var scanned = 0
        for index in 0..<min(document.pageCount, mostPages) {
            // (A page at a time in a pool of its own: the picture a scanned page is drawn as goes before
            // the next one is drawn.)
            let words: String? = autoreleasepool {
                guard let page = document.page(at: index) else { return nil }
                var words = page.string ?? ""
                if words.filter({ !$0.isWhitespace }).count < 20, scanned < mostScannedPages, let picture = ImageText.picture(of: page) {
                    scanned += 1
                    if recognising {
                        let seen = ImageText.text(in: picture, describing: false)
                        if seen.count > words.count { words = seen }
                    }
                    scannedPage(picture)
                }
                return words
            }
            guard let words else { continue }
            text += words + "\n"
            if text.utf8.count > mostCharacters { break }
        }
        return text
    }

    /// `namingWhatPicturesShow`: whether a picture's text also says, in a few words, what it is a picture of
    /// (not needed where a picture model reads that off the picture itself).
    public static func text(of url: URL, namingWhatPicturesShow: Bool = true) -> String? {
        guard let kind = kind(of: url), !isElsewhere(url) else { return nil }
        switch kind {
        case .plain, .data:
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
            return String(decoding: data.prefix(mostCharacters), as: UTF8.self)
        case .rich:
            // AppKit reads Word and rich text; a Word file it makes nothing of is read as the archive it is.
            let read = (try? NSAttributedString(url: url, options: [:], documentAttributes: nil))?.string
            if let read, read.contains(where: { !$0.isWhitespace }) { return read }
            return OfficeText.text(of: url) ?? read
        case .pdf:
            return text(ofPDF: url)
        case .webPage:
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
            return plainText(fromHTML: String(decoding: data.prefix(3_000_000), as: UTF8.self))
        case .drawing:
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
            return words(inDrawing: String(decoding: data.prefix(3_000_000), as: UTF8.self))
        case .picture:
            return ImageText.text(of: url, describing: namingWhatPicturesShow)
        case .iWork:
            // What the document says; when that cannot be read (an older or a newer format), its first page.
            if let text = IWorkText.text(of: url), text.contains(where: { !$0.isWhitespace }) { return text }
            return ImageText.textOfPreview(of: url)
        case .office:
            return OfficeText.text(of: url) ?? ImageText.textOfPreview(of: url)
        case .message:
            return OutlookMessageText.text(of: url)
        case .preview:
            return ImageText.textOfPreview(of: url)
        case .media:
            // What is said in it comes from its transcript, which the index asks for (`TranscriptStore`).
            return nil
        }
    }

    /// The words written in a drawing kept as text (SVG): what its text, title and description elements
    /// hold. Styles, scripts and the pictures packed into it are left out.
    static func words(inDrawing svg: String) -> String {
        var text = svg
        for pattern in ["<(style|script|metadata)\\b[\\s\\S]*?</\\1>", "<!--[\\s\\S]*?-->", "<!\\[CDATA\\[[\\s\\S]*?\\]\\]>", "<[^>]+>"] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        return OfficeText.unescaped(text).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// A page with fewer words of its own than this is taken to be built by its scripts, and what the
    /// scripts say in plain language is read too.
    static let fewWords = 40

    /// A web page's words: its title, then the page with scripts, styles and drawings taken out, then the
    /// tags, then the commonest character names put back as characters. A page that shows next to nothing
    /// until its scripts have run (some hundred thousand characters of script and a few words of page)
    /// gives what its scripts say in plain language
    /// instead: see `sentences(inScript:)`.
    public static func plainText(fromHTML html: String) -> String {
        var title = ""
        if let found = html.range(of: "<title\\b[^>]*>[\\s\\S]*?</title>", options: [.regularExpression, .caseInsensitive]) {
            title = String(html[found]).replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        }
        var text = html
        for pattern in ["<(script|style|svg|head|noscript)\\b[\\s\\S]*?</\\1>", "<!--[\\s\\S]*?-->", "<[^>]+>"] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        text = title + "\n" + text
        if text.split(whereSeparator: { $0.isWhitespace }).count < fewWords,
           let scripts = try? NSRegularExpression(pattern: "<script\\b[^>]*>([\\s\\S]*?)</script>", options: .caseInsensitive) {
            var said: [String] = []
            var seen = Set<String>()
            let whole = html as NSString
            for match in scripts.matches(in: html, range: NSRange(location: 0, length: whole.length)) where match.range(at: 1).length > 0 {
                for sentence in sentences(inScript: whole.substring(with: match.range(at: 1))) where seen.insert(sentence.lowercased()).inserted {
                    said.append(sentence)
                }
            }
            text += "\n" + said.joined(separator: "\n")
        }
        for (name, character) in [("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'")] {
            text = text.replacingOccurrences(of: name, with: character)
        }
        return String(text.prefix(mostCharacters))
    }

    /// What a script says in plain language: its comments and the strings in it that read like sentences
    /// (a heading, a question, an answer, a row of data with words in it), in the order they stand, each
    /// once. Code, names, addresses and licence notices are left out. This reads the script's text only;
    /// nothing is run.
    static func sentences(inScript script: String) -> [String] {
        // A script that opens with a licence notice is somebody's library: what its strings say is for
        // programmers ("icon name was not found in the provided icons object"), the same in every page.
        if script.prefix(600).range(of: "licen[sc]e|copyright", options: [.regularExpression, .caseInsensitive]) != nil { return [] }
        let scalars = Array(script.unicodeScalars)
        var found: [String] = []
        var seen = Set<String>()
        func keep(_ raw: [Unicode.Scalar], isComment: Bool) {
            guard raw.count >= 12 else { return }
            var view = String.UnicodeScalarView()
            view.append(contentsOf: raw)
            var text = String(view).replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            text = text.split(whereSeparator: { $0.isWhitespace || $0 == "*" }).joined(separator: " ")
            if isComment, text.range(of: "licen[sc]e|copyright", options: [.regularExpression, .caseInsensitive]) != nil { return }
            guard readsLikeASentence(text), seen.insert(text).inserted else { return }
            found.append(text)
        }
        var index = 0
        let count = scalars.count
        while index < count {
            let scalar = scalars[index]
            if scalar == "/", index + 1 < count, scalars[index + 1] == "*" {
                var end = index + 2
                while end + 1 < count, !(scalars[end] == "*" && scalars[end + 1] == "/") { end += 1 }
                keep(Array(scalars[(index + 2)..<min(end, count)]), isComment: true)
                index = end + 2
            } else if scalar == "/", index + 1 < count, scalars[index + 1] == "/", index == 0 || scalars[index - 1] != ":" {
                var end = index + 2
                while end < count, scalars[end] != "\n" { end += 1 }
                keep(Array(scalars[(index + 2)..<end]), isComment: true)
                index = end + 1
            } else if scalar == "\"" || scalar == "'" || scalar == "`" {
                // A string: up to the same mark again; a backslash keeps the next character as it is, and
                // what a template fills in (`${…}`) is a gap.
                var content: [Unicode.Scalar] = []
                var end = index + 1
                var closed = false
                while end < count {
                    let inside = scalars[end]
                    if inside == "\\", end + 1 < count {
                        let escaped = scalars[end + 1]
                        if escaped == "u", end + 5 < count,
                           let value = UInt32(String(String.UnicodeScalarView(scalars[(end + 2)...(end + 5)])), radix: 16), let made = Unicode.Scalar(value) {
                            content.append(made)
                            end += 6
                        } else {
                            content.append(escaped == "n" || escaped == "t" || escaped == "r" ? " " : escaped)
                            end += 2
                        }
                    } else if inside == scalar {
                        closed = true
                        break
                    } else if inside == "\n", scalar != "`" {
                        break
                    } else if scalar == "`", inside == "$", end + 1 < count, scalars[end + 1] == "{" {
                        var depth = 1
                        end += 2
                        while end < count, depth > 0 {
                            if scalars[end] == "{" { depth += 1 } else if scalars[end] == "}" { depth -= 1 }
                            end += 1
                        }
                        content.append(" ")
                    } else {
                        content.append(inside)
                        end += 1
                    }
                }
                if closed { keep(content, isComment: false) }
                // A mark that is never closed on its line is an apostrophe or part of an expression: on
                // from the next character.
                index = closed ? end + 1 : index + 1
            } else {
                index += 1
            }
        }
        return found
    }

    /// Whether a piece of text taken from a script is for people: at least four plain words, most of what
    /// is in it words, and next to nothing that only code has.
    static func readsLikeASentence(_ text: String) -> Bool {
        let tokens = text.split(separator: " ")
        guard tokens.count >= 4 else { return false }
        var words = 0
        for token in tokens {
            let core = token.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?()\"'’“”"))
            if core.unicodeScalars.count >= 2, core.unicodeScalars.allSatisfy({ $0.properties.isAlphabetic || $0 == "'" || $0 == "’" || $0 == "-" }) { words += 1 }
        }
        guard words >= 4, Double(words) >= Double(tokens.count) * 0.6 else { return false }
        var plain = 0, all = 0
        for scalar in text.unicodeScalars {
            all += 1
            if scalar.properties.isAlphabetic || scalar.properties.isWhitespace || plainMarks.contains(scalar) { plain += 1 }
        }
        return Double(plain) >= Double(all) * 0.92
    }

    /// The digits and the marks ordinary writing has.
    private static let plainMarks = Set("0123456789.,;:!?()\"'’“”-–—%/&".unicodeScalars)

    /// Folders never read, wherever they are: what tools fetch and make, not what people write (dependencies,
    /// build output, caches, environments). Hidden folders (.git, .next) and packages are passed over already.
    static let passedOverFolders: Set<String> = [
        "node_modules", "bower_components", "Pods", "Carthage", "DerivedData", "build", "dist", "target", "vendor",
        "venv", "__pycache__", "site-packages", "Caches", "coverage", "out", "storybook-static",
        "playwright-report", "test-results", "_generated", "__snapshots__", "elm-stuff", "zig-out",
        "cmake-build-debug", "cmake-build-release", "xcuserdata",
    ]

    /// Lockfiles and generated build manifests that hold zero personal semantic value.
    private static let skippedFileNames: Set<String> = [
        "package-lock.json", "pnpm-lock.yaml", "yarn.lock", "bun.lock", "cargo.lock",
        "package.resolved", "podfile.lock", "composer.lock", "gemfile.lock", "poetry.lock",
        "uv.lock", "flake.lock", "shrinkwrap.yaml",
    ]

    /// True for generated, minified, or content-hashed build artifacts (e.g. `app.min.js`,
    /// `LiveBriefCard-CaGOG_1J.js` in `assets/`, `foo.generated.ts`, `types.d.ts`, lockfiles).
    static func shouldSkipFile(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        let lower = name.lowercased()
        if skippedFileNames.contains(lower) { return true }
        if lower.hasSuffix(".min.js") || lower.hasSuffix(".min.css")
            || lower.hasSuffix(".bundle.js") || lower.hasSuffix(".chunk.js")
            || lower.hasSuffix(".d.ts") || lower.contains(".generated.") {
            return true
        }
        // Content-hashed JS/CSS bundles emitted by Vite/Webpack/esbuild (e.g. `index-HaoA5w9C.js`, `ar-DlH9B3D6.js`).
        if lower.hasSuffix(".js") || lower.hasSuffix(".css") {
            let parent = url.deletingLastPathComponent().lastPathComponent.lowercased()
            if parent == "assets" || parent == "chunks" || parent == "static" {
                let stem = url.deletingPathExtension().lastPathComponent
                if let dash = stem.lastIndex(of: "-") {
                    let suffix = stem[stem.index(after: dash)...]
                    if suffix.count == 8,
                       suffix.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }),
                       suffix.contains(where: { $0.isUppercase || $0.isNumber }) {
                        return true
                    }
                }
            }
        }
        return false
    }

    /// Documents with their stamps, the one opened or changed most recently first: by when it was last opened
    /// (`opened`, by path, as Spotlight keeps it), or else last changed. Ties go by path.
    static func newestFirst(_ documents: [(url: URL, stamp: SemanticIndex.Stamp)], opened: [String: TimeInterval]) -> [(url: URL, stamp: SemanticIndex.Stamp)] {
        let keyed = documents.map { document in (document: document, recent: max(opened[document.url.path] ?? 0, document.stamp.modified)) }
        return keyed.sorted { $0.recent != $1.recent ? $0.recent > $1.recent : $0.document.url.path < $1.document.url.path }.map(\.document)
    }

    /// When the files under some folders were last opened, by path, as Spotlight keeps it: one query for the
    /// files that have the date at all (those ever opened), so that it costs the same for a million files as
    /// for a hundred. Empty where Spotlight keeps nothing (a folder it does not index).
    ///
    /// Spotlight is waited for no longer than `limit` seconds: while it is busy (thousands of files have just
    /// arrived, say) it can take minutes to answer, and the dates only order what is read. Without them the
    /// documents go by when they were last changed. A question that was not answered in its time goes on by
    /// itself, and until it has ended no other is asked (`TimedQuestion`).
    static func lastOpenedDates(under roots: [URL], waitingAtMost limit: TimeInterval = 5) -> [String: TimeInterval] {
        lastOpenedDatesIfAnswered(under: roots, waitingAtMost: limit) ?? [:]
    }

    /// The same, with nil when Spotlight did not answer in time (or an earlier question is still on its
    /// way), so that whoever asks can tell "nothing is known" from "not answered".
    static func lastOpenedDatesIfAnswered(under roots: [URL], waitingAtMost limit: TimeInterval = 5) -> [String: TimeInterval]? {
        guard !roots.isEmpty else { return [:] }
        let paths = roots.map(\.path)
        return spotlight.ask(waitingAtMost: limit) {
            guard let query = MDQueryCreate(kCFAllocatorDefault, "kMDItemLastUsedDate == *" as CFString, [kMDItemPath, kMDItemLastUsedDate] as CFArray, nil)
            else { return [:] }
            MDQuerySetSearchScope(query, paths as CFArray, 0)
            guard MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [:] }
            var dates: [String: TimeInterval] = [:]
            for row in 0..<MDQueryGetResultCount(query) {
                guard let raw = MDQueryGetResultAtIndex(query, row) else { continue }
                let item = unsafeBitCast(raw, to: MDItem.self)
                guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String,
                      let date = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date else { continue }
                dates[path] = date.timeIntervalSinceReferenceDate
            }
            return dates
        }
    }

    /// The questions asked of Spotlight: one unanswered at a time.
    private static let spotlight = TimedQuestion<[String: TimeInterval]>()

    /// The documents under some folders, in the order of their paths. Hidden files and what is inside
    /// packages are left out; a package that is itself a document (a Keynote file kept as a folder) is one.
    public static func documents(under roots: [URL]) -> [URL] {
        var found: [URL] = []
        for root in roots {
            guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isPackageKey, .isDirectoryKey],
                                                               options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in walker {
                if passedOverFolders.contains(url.lastPathComponent), (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                    walker.skipDescendants()
                    continue
                }
                guard let kind = kind(of: url), !shouldSkipFile(url), let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isPackageKey]) else { continue }
                if values.isRegularFile == true || (values.isPackage == true && (kind == .iWork || kind == .rich)) { found.append(url) }
            }
        }
        return found.sorted { $0.path < $1.path }
    }
}

/// The words a search by meaning is weak at, which are kept for each file as they are written: numbers and
/// codes (anything with a digit in it), and words the model has no piece of its own for (names, terms of a
/// trade, unusual forms), which it reads only as a row of fragments.
public enum RareWords {
    /// No more than this many are kept for one file, and fewer for a file of rows or records (a table of
    /// numbers has a great many, and is seldom looked for by one of them): eight bytes each, in memory and on
    /// disk, for every file in the index.
    static let mostPerFile = 1000
    static let mostPerDataFile = 200

    /// The runs of letters and digits in a text, in lower case, each at least two characters long.
    static func words(in text: String) -> [String] {
        var found: [String] = []
        var current = String.UnicodeScalarView()
        func close() {
            if current.count >= 2 { found.append(String(current).lowercased()) }
            current = String.UnicodeScalarView()
        }
        for scalar in text.unicodeScalars {
            if scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
                current.append(scalar)
            } else {
                close()
            }
        }
        close()
        return found
    }

    /// Whether a word (as `words(in:)` gives it) is one to keep: it has a digit in it, or the model cuts it
    /// into more than one piece.
    static func isRare(_ word: String, cost: (String) -> Int) -> Bool {
        if word.unicodeScalars.contains(where: { $0.properties.numericType != nil }) { return true }
        return word.unicodeScalars.count >= 3 && cost(word) > 1
    }

    /// A word as it is kept: 64 bits made of its bytes (FNV-1a), so that a file's words are a row of numbers.
    static func mark(_ word: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in word.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }

    /// The rare words of a text as they are kept: each once, in rising order, the first `most` of them.
    static func marks(in text: String, most: Int = mostPerFile, cost: (String) -> Int) -> [UInt64] {
        var seen = Set<String>()
        var marks: [UInt64] = []
        for word in words(in: text) where seen.insert(word).inserted && isRare(word, cost: cost) {
            marks.append(mark(word))
            if marks.count >= most { break }
        }
        return Array(Set(marks)).sorted()
    }
}

/// The passages of some documents as vectors, and the search over them. Building and searching block: both
/// are called off the main thread (`LiveSemanticSearch` does).
public final class SemanticIndex: @unchecked Sendable {
    /// The most documents the index takes: in folders with more, the ones opened or changed most recently.
    /// Twenty thousand documents of a few passages each is some hundreds of megabytes of vectors in memory.
    public static let maxDocuments = 20_000
    /// When the files under some folders were last opened, as Spotlight keeps it. Asked only by a build that
    /// has something to read or more documents than it takes (tests count the asking).
    var lastOpened: @Sendable ([URL]) -> [String: TimeInterval]? = { DocumentText.lastOpenedDatesIfAnswered(under: $0) }
    private let embedding: any TextEmbedding
    /// Where the index is kept between launches; nil keeps it in memory only.
    private let folder: URL?
    private let lock = NSLock()
    private var files: [String] = []
    /// For each file, what it was when it was read: a file that still is that is not read again.
    private var stamps: [Stamp] = []
    /// For each file, the words of its name and its ending, for telling when what is typed names it.
    private var names: [(words: [String], ending: String)] = []
    /// For each passage: which file it is from, and how it starts.
    private var passageFile: [Int] = []
    private var snippets: [String] = []
    /// The passages' vectors as the model gave them, one after another: kept only for a model whose vectors
    /// have the mean taken off (the mean changes with every build, so it is taken off afresh). For any other
    /// model `unit` is all there is, which halves what the index holds in memory.
    private var vectors: [Float] = []
    /// The passages' vectors as a build keeps them for a file that has not changed, and as they are saved.
    /// (Called with the lock held.)
    private var keptVectors: [Float] { embedding.needsCentring ? vectors : unit }
    /// The mean of all of them. Every vector has much in common with every other (the model's vectors for
    /// any English text point roughly the same way); with the mean taken off, what differs is what counts.
    private var centre: [Float] = []
    /// The vectors with the mean taken off and brought to length 1, ready to be compared.
    private var unit: [Float] = []
    private var state = SemanticIndexStatus()
    /// What is said in films and recordings; nil when they are found by their names alone.
    private let transcripts: TranscriptStore?
    /// The model that reads pictures by what they show; nil when pictures are found by their words alone.
    /// (Guarded by the lock; changed with `use(pictures:)`.)
    private var pictures: (any PictureEmbedding)?
    /// A few pictures out of a film, which the picture model reads as it reads a picture (tests put a
    /// stand-in in its place).
    var filmFrames: @Sendable (URL) -> [CGImage] = { FilmFrames.frames(of: $0) }
    /// Only so many films are read by their pictures: the ones opened or changed most recently. (A thousand
    /// short films took under three minutes on an M4; a library of tens of thousands would still keep the
    /// Mac busy for hours.) The others are found by their names and by what is said in them.
    var mostFilmsShown = 2000
    /// Whether the picture model may be run now. Reading pictures is the heaviest work the index does, so
    /// it waits while the Mac saves power or runs hot: pictures and films are then read by their words
    /// alone and are owed their reading by the model (`picturesOwed`), which a later look gives them.
    var mayReadPictures: @Sendable () -> Bool = {
        !ProcessInfo.processInfo.isLowPowerModeEnabled && ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
    }
    /// Whether text indexing may continue right now. Off-CPU (ANE) models only pause under critical thermal
    /// pressure; CPU-bound models also pause in Low Power Mode or under serious thermal pressure.
    var mayIndexText: (@Sendable () -> Bool)?
    /// How often a long build checkpoints its progress to disk so quitting or restarting mid-build does not
    /// discard minutes of embedding work. Nil disables mid-build checkpoints.
    var checkpointInterval: TimeInterval? = 30

    private func canIndexTextNow() -> Bool {
        if let override = mayIndexText { return override() }
        let thermal = ProcessInfo.processInfo.thermalState
        if embedding.runsOffCPU {
            return thermal.rawValue < ProcessInfo.ThermalState.critical.rawValue
        }
        return !ProcessInfo.processInfo.isLowPowerModeEnabled && thermal.rawValue < ProcessInfo.ThermalState.serious.rawValue
    }
    /// What the picture model made of each film read so far, by its path, with the file's size and date:
    /// a film waiting for its transcript is read again and again, its pictures only once.
    private var filmsShown: [String: (stamp: Stamp, vectors: [[Float]])] = [:]
    /// For each picture read by that model (a picture, a picture out of a film, a scanned page of a PDF):
    /// which file it is, and its vector at length 1, one after another.
    private var pictureFile: [Int] = []
    private var pictureUnit: [Float] = []
    /// For each of them, whether it is a scanned page of a PDF (`pageOffset`).
    private var pictureIsPage: [Bool] = []
    /// The pictures, films and PDFs in the index that the picture model has yet to read, by path: read
    /// while it had to wait (the Mac saving power or running hot), when it could not be run on them, or,
    /// for a PDF, before there was a model that reads its scanned pages. They are found by their words
    /// meanwhile, and the first build that may run the model gives them their reading: a picture or a film
    /// is read again, a PDF keeps what was read of its words and has only its scanned pages looked at.
    private var picturesOwed: Set<String> = []
    /// Those of them the model failed on since the program started: not tried again until it starts anew,
    /// so that a model that does not run is not asked for every picture at every look.
    private var picturesFailed: Set<String> = []
    /// When the files were last opened, as Spotlight last said: used again when it does not answer in time,
    /// so that the choice and the order of what is read do not jump about with Spotlight's mood.
    private var lastOpenedKnown: [String: TimeInterval]?
    /// The rare words of each file (`RareWords.marks`), one file's after another's, and where each file's begin
    /// (one more entry than there are files).
    private var rareMarks: [UInt64] = []
    private var rareStarts: [Int] = [0]
    /// The `set` ID of the 4-file base snapshot currently on disk (`vectors-<set>.bin`, etc.), when known.
    private var diskSet: String?
    /// Number of files stored in the base snapshot on disk (`index.json`), and how many incremental records
    /// have been appended to `delta-<diskSet>.bin` since the last compaction.
    private var baseFileCountOnDisk = 0
    private var deltaRecordsOnDisk = 0
    /// Minimum base index size before incremental edits append to `delta-<set>.bin` instead of rewriting the
    /// full 4-file snapshot (keeps tiny indexes as an exact 4-file set).
    var deltaBaseThreshold = 64

    public init(embedding: any TextEmbedding, folder: URL?, transcripts: TranscriptStore? = nil, pictures: (any PictureEmbedding)? = nil) {
        self.embedding = embedding
        self.folder = folder
        self.transcripts = transcripts
        self.pictures = pictures
    }

    public var status: SemanticIndexStatus {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    /// The picture model in use; nil when pictures are found by their words alone.
    public var pictureModel: (any PictureEmbedding)? { lock.withLock { pictures } }

    /// When the files under some folders were last opened, by path: as Spotlight says now, or, when it
    /// does not answer in time, as it last said (nothing, the first time: the files then go by when they
    /// were last changed). The most recent documents are chosen and ordered by this, and a choice that
    /// jumped about with Spotlight would have thousands of documents read again.
    func openedDates(under roots: [URL]) -> [String: TimeInterval] { openedDatesIfKnown(under: roots) ?? [:] }

    /// The same; nil when Spotlight has given no answer since the program started.
    func openedDatesIfKnown(under roots: [URL]) -> [String: TimeInterval]? {
        if let answered = lastOpened(roots) {
            lock.withLock { lastOpenedKnown = answered }
            return answered
        }
        return lock.withLock { lastOpenedKnown }
    }

    /// How many pictures and films in the index the picture model has yet to read (for tests).
    var owedCount: Int { lock.withLock { picturesOwed.count } }

    /// Whether any file in the index is a picture or a film: what a picture model would have to read.
    public var holdsPicturesOrFilms: Bool {
        let paths = lock.withLock { files }
        return paths.contains {
            let url = URL(fileURLWithPath: $0)
            return DocumentText.kind(of: url) == .picture || Self.isFilm(url)
        }
    }

    /// Reads pictures with this model from now on, or with none. With another model than before, what the
    /// earlier one made of the pictures is dropped, and the pictures in the index are read again by the
    /// next build (with a model, the films too): by what they show, or, without a model, with the few words
    /// for what they show among their text again. With a model, the PDFs are owed its reading of their
    /// scanned pages (`picturesOwed`). The other documents stay as they are. Not to be called while a build
    /// runs (the service calls both from one queue).
    public func use(pictures model: (any PictureEmbedding)?) {
        lock.lock()
        defer { lock.unlock() }
        // The same model again: the one in use stays, with what it has loaded.
        guard model?.name != pictures?.name || model?.dimension != pictures?.dimension else { return }
        pictures = model
        pictureFile = []
        pictureUnit = []
        filmsShown = [:]
        picturesOwed = []
        picturesFailed = []
        diskSet = nil
        baseFileCountOnDisk = 0
        deltaRecordsOnDisk = 0
        state.pictures = 0
        for (place, path) in files.enumerated() {
            let url = URL(fileURLWithPath: path)
            let kind = DocumentText.kind(of: url)
            if kind == .picture || (model != nil && Self.isFilm(url)) { stamps[place] = .unfinished }
            if kind == .pdf, model != nil { picturesOwed.insert(path) }
        }
        state.revision += 1
    }

    // MARK: Building

    /// A file's size and when it was last changed: what tells that it has to be read again.
    struct Stamp: Codable, Equatable, Sendable {
        var size: Int64
        var modified: Double

        static func of(_ url: URL) -> Stamp {
            // Asked of a URL made afresh: a URL keeps the values it was once asked for, so a file written
            // again under the same URL would keep its old size and date.
            let values = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return Stamp(size: Int64(values?.fileSize ?? -1), modified: values?.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0)
        }

        /// The stamp of a file that was not read to its end (the build's time ran out): no file has it, so
        /// the next build reads the file again. (Found in review, 2026-11-26: such a
        /// file was kept under its real size and date, counted as unchanged ever after, and the rest of
        /// it was never read.)
        static let unfinished = Stamp(size: -2, modified: -1)
    }

    private struct Read: Sendable {
        var path: String
        var stamp: Stamp
        var passages: [(snippet: String, vector: [Float])]
        /// What the picture model made of the file, each at length 1: one vector for a picture, a few for
        /// a film (of pictures out of it), one for each scanned page of a PDF; none for other files, and
        /// when there is no picture model.
        var pictures: [[Float]] = []
        /// The file's rare words, as they are kept.
        var words: [UInt64] = []
        /// Whether the picture model has yet to read it (`picturesOwed`).
        var owed = false
    }

    /// What stands in front of every passage of a file before it is turned into a vector: the folders that
    /// lead to the file, from the indexed folder down, and the file's name without its extension. A search
    /// then also finds a file by what it is called and where it is kept, which in testing found the right
    /// file first far more often than the text alone.
    static func header(for file: URL, under roots: [URL], namingKind: Bool = false) -> String {
        let path = file.standardizedFileURL.path
        var folders = file.deletingLastPathComponent().lastPathComponent
        for root in roots {
            let base = root.standardizedFileURL.deletingLastPathComponent().path
            if path.hasPrefix(base + "/") {
                folders = String(path.dropFirst(base.count + 1)).split(separator: "/").dropLast().joined(separator: " / ")
                break
            }
        }
        let name = file.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
        let kind = namingKind ? DocumentText.word(for: file).map { " (" + $0 + ")" } ?? "" : ""
        return (folders.isEmpty ? name : folders + " / " + name) + kind
    }

    /// How a file's text is cut up and what is made of its name.
    public struct Passaging: Sendable {
        /// The most words in a passage (on top of what the model can read whole); nil for as many as fit.
        public var mostWords: Int?
        /// How many words of a passage are repeated at the start of the next.
        public var overlap: Int
        /// Whether every file also gets a passage that is its folders and its name alone (a file without
        /// text always does).
        public var nameAlone: Bool
        /// Whether the kind of the file ("Keynote presentation", "picture") stands after its name.
        public var namesKind: Bool
        /// How many of a document's first words stand in front of each of its later passages, to say what
        /// the passage is part of; 0 for none, which is what is built in (more did not help in testing).
        public var leadWords: Int
        /// The most words in a passage of what is said in a film or a recording, and how many are repeated:
        /// speech wanders from one thing to the next, so its passages are shorter than a document's (120
        /// words did best in testing).
        public var spokenWords: Int
        public var spokenOverlap: Int
        /// Whether a picture's text names, in a few words, what the picture shows, beside the words written
        /// on it. Nil for: only when no picture model reads the pictures.
        public var picturesNamed: Bool?

        /// 350 words with 60 repeated did best of the ways tried; a passage for the name alone changed
        /// nothing.
        public init(mostWords: Int? = 350, overlap: Int = 60, nameAlone: Bool = false, namesKind: Bool = true, leadWords: Int = 0,
                    spokenWords: Int = 120, spokenOverlap: Int = 30) {
            self.mostWords = mostWords
            self.overlap = overlap
            self.spokenWords = spokenWords
            self.spokenOverlap = spokenOverlap
            self.nameAlone = nameAlone
            self.namesKind = namesKind
            self.leadWords = leadWords
        }
    }

    /// Brings the index up to date with the documents under `roots`: a document that is as it was when it
    /// was last read keeps its passages, one that is new or has changed is read, one that is gone is taken
    /// out. With `fresh`, or the first time, every document is read. It reads for at most `budget` seconds
    /// (what has not been read by then is left out, and the count says so). `onProgress` is called a few
    /// times a second, from whichever thread is reading.
    ///
    /// Reading everything in a few large folders takes a minute or two; with nothing changed this takes
    /// a fraction of a second, which is what lets the page bring the index up to date each time it is shown.
    /// When multiple roots exceed `maxDocuments` (e.g. `~/Documents/GitHub` has 150k files while `Desktop`
    /// and `Downloads` have a few hundred), reserves fair representation for each root before filling the
    /// remaining quota globally newest-first.
    static func balancedSelection(from ordered: [(url: URL, stamp: Stamp)], roots: [URL], maxDocuments: Int) -> [(url: URL, stamp: Stamp)] {
        guard roots.count > 1, ordered.count > maxDocuments, maxDocuments > 0 else {
            return Array(ordered.prefix(maxDocuments))
        }
        let normalizedRoots = roots.map { root -> String in
            let path = root.standardizedFileURL.path
            return path.hasSuffix("/") ? path : path + "/"
        }
        let reservePerRoot = max(1, maxDocuments / (normalizedRoots.count * 2))
        var countsByRoot = [Int](repeating: 0, count: normalizedRoots.count)
        var reservedIndices = Set<Int>()
        reservedIndices.reserveCapacity(maxDocuments)
        for (index, item) in ordered.enumerated() {
            let path = item.url.standardizedFileURL.path
            for (rootIndex, prefix) in normalizedRoots.enumerated() where path.hasPrefix(prefix) {
                if countsByRoot[rootIndex] < reservePerRoot {
                    countsByRoot[rootIndex] += 1
                    reservedIndices.insert(index)
                }
                break
            }
        }
        var selected: [(url: URL, stamp: Stamp)] = []
        selected.reserveCapacity(maxDocuments)
        var picked = Set<Int>()
        picked.reserveCapacity(maxDocuments)
        for (index, item) in ordered.enumerated() {
            guard selected.count < maxDocuments else { break }
            if reservedIndices.contains(index) {
                selected.append(item)
                picked.insert(index)
            }
        }
        if selected.count < maxDocuments {
            for (index, item) in ordered.enumerated() where !picked.contains(index) {
                selected.append(item)
                if selected.count >= maxDocuments { break }
            }
        }
        return selected
    }

    /// Reads the documents of `roots` into the index: those opened or changed most recently first, and what
    /// is read is searched within `searchableAfter` seconds, before the build is done (then at longer and
    /// longer intervals, so that a large first build does not spend its time copying what it has).
    @discardableResult
    public func build(roots: [URL], budget: TimeInterval = 600, workers: Int? = nil, passaging: Passaging = Passaging(), fresh: Bool = false,
                      searchableAfter: TimeInterval = 3, maxDocuments: Int = SemanticIndex.maxDocuments,
                      onProgress: (@Sendable (SemanticIndexStatus) -> Void)? = nil) -> SemanticIndexStatus {
        // Time by a clock that stands still while the Mac sleeps: otherwise a Mac that sleeps in the middle
        // of a build spends the whole budget asleep.
        @Sendable func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
        let started = now()
        lock.lock()
        state.isBuilding = true
        state.filesFound = 0
        state.filesRead = 0
        let (oldFiles, oldStamps, oldPassageFile, oldSnippets, oldVectors) = (files, stamps, passageFile, snippets, keptVectors)
        let (oldPictureFile, oldPictureUnit) = (pictureFile, pictureUnit)
        let (oldWords, oldWordStarts) = (rareMarks, rareStarts)
        let pictures = self.pictures
        let (owedBefore, failedBefore) = (picturesOwed, picturesFailed)
        let keeping = !fresh && !oldFiles.isEmpty && oldStamps.count == oldFiles.count
        state.changedOnly = keeping
        // How long reading everything took is kept while only what changed is read.
        let lastFullRead = state.seconds
        if !keeping { state.seconds = 0 }
        lock.unlock()
        onProgress?(status)

        // What is kept: the passages of each file that is as it was.
        let dimension = self.embedding.dimension
        var places: [String: (stamp: Stamp, passages: Range<Int>)] = [:]
        if keeping {
            var first = 0
            for passage in 0...oldPassageFile.count where passage == oldPassageFile.count || oldPassageFile[passage] != oldPassageFile[first] {
                if passage > first { places[oldFiles[oldPassageFile[first]]] = (oldStamps[oldPassageFile[first]], first..<passage) }
                first = passage
            }
        }
        // What the picture model made of each picture and film, by the file's path.
        var shownBefore: [String: [[Float]]] = [:]
        if keeping, let size = pictures?.dimension, size > 0 {
            for (place, file) in oldPictureFile.enumerated() where file < oldFiles.count && (place + 1) * size <= oldPictureUnit.count {
                shownBefore[oldFiles[file], default: []].append(Array(oldPictureUnit[(place * size)..<((place + 1) * size)]))
            }
        }
        // Each file's rare words, by its path.
        var wordsBefore: [String: [UInt64]] = [:]
        if keeping, oldWordStarts.count == oldFiles.count + 1 {
            for (place, path) in oldFiles.enumerated() where oldWordStarts[place + 1] <= oldWords.count {
                wordsBefore[path] = Array(oldWords[oldWordStarts[place]..<oldWordStarts[place + 1]])
            }
        }
        var kept: [Read] = []
        var toRead: [(url: URL, stamp: Stamp)] = []
        // The files read again for the picture model alone: as they were, and owed its reading.
        var owedAsTheyWere: [String: Stamp] = [:]
        // The documents opened or changed most recently first, and no more than `maxDocuments` of them: in
        // folders with an enormous number of files the oldest are left out, rather than the index (which is
        // kept in memory) and its builds growing without end.
        let walked = DocumentText.documents(under: roots).map { ($0, Stamp.of($0)) }
        // Nothing new, nothing changed, nothing gone, and no more documents than the index takes: the index
        // stays as it is, and the walk alone has told. The look ends here, before Spotlight is asked when
        // each file was last opened (that only orders what is read, and chooses the documents when there are
        // too many) and before anything that is kept is copied. Most looks are this one: the index looks
        // after every change in its folders and every quarter of an hour.
        // While the picture model may not be run, the pictures and films wait for it (see `mayReadPictures`).
        let picturesWait = pictures != nil && !mayReadPictures()
        // The ones owed a reading that can have it now.
        let due = pictures == nil || picturesWait || !keeping ? Set<String>() : owedBefore.subtracting(failedBefore)
        if keeping, due.isEmpty, walked.count <= maxDocuments, walked.count == oldFiles.count, walked.allSatisfy({ places[$0.0.path]?.stamp == $0.1 }) {
            lock.lock()
            state.filesFound = 0
            state.filesLeftOut = 0
            state.isBuilding = false
            state.changedOnly = false
            let same = state
            lock.unlock()
            onProgress?(same)
            return same
        }
        let opened = openedDatesIfKnown(under: roots)
        var found = DocumentText.newestFirst(walked, opened: opened ?? [:])
        if opened == nil, keeping, found.count > maxDocuments {
            // More documents than the index takes, and Spotlight has not said when any was opened: the ones
            // the index holds stay chosen, rather than others being read in their place by change date.
            found = found.filter { places[$0.url.path] != nil } + found.filter { places[$0.url.path] == nil }
        }
        let leftOut = max(0, found.count - maxDocuments)
        let chosen = Self.balancedSelection(from: found, roots: roots, maxDocuments: maxDocuments)
        // The films read by their pictures: the most recent ones.
        let filmsToShow = pictures == nil ? Set<String>() : Set(chosen.lazy.filter { Self.isFilm($0.url) }.prefix(mostFilmsShown).map(\.url.path))
        for (url, stamp) in chosen {
            // A file that is as it was keeps what was read of it, unless the picture model owes it a
            // reading that it can have now.
            if let known = places[url.path], known.stamp == stamp, !due.contains(url.path) {
                kept.append(Read(path: url.path, stamp: stamp, passages: known.passages.map { passage in
                    (oldSnippets[passage], Array(oldVectors[(passage * dimension)..<((passage + 1) * dimension)]))
                }, pictures: shownBefore[url.path] ?? [], words: wordsBefore[url.path] ?? [], owed: pictures != nil && owedBefore.contains(url.path)))
            } else {
                toRead.append((url, stamp))
                if places[url.path]?.stamp == stamp { owedAsTheyWere[url.path] = stamp }
            }
        }
        let asItWas = owedAsTheyWere
        // The documents opened or changed most recently are read first (`chosen` is in that order): they are
        // the likeliest to be looked for, and with what is read searched as the build goes, they are found
        // within seconds.
        let documents = toRead
        // A changed document keeps its old passages until it is read again, so that it is not missing from a
        // search made in the meantime.
        var stillFound: [String: Read] = [:]
        for (url, _) in documents {
            guard let known = places[url.path] else { continue }
            stillFound[url.path] = Read(path: url.path, stamp: .unfinished, passages: known.passages.map { passage in
                (oldSnippets[passage], Array(oldVectors[(passage * dimension)..<((passage + 1) * dimension)]))
            }, pictures: shownBefore[url.path] ?? [], words: wordsBefore[url.path] ?? [], owed: pictures != nil && owedBefore.contains(url.path))
        }
        let earlier = stillFound
        let unchanged = keeping && documents.isEmpty && kept.count == oldFiles.count
        let chosenPaths = Set(chosen.map(\.url.path))
        let hasDeletions = !keeping || oldFiles.contains { !chosenPaths.contains($0) }
        lock.lock()
        state.filesFound = documents.count
        state.filesLeftOut = leftOut
        lock.unlock()
        if !documents.isEmpty { onProgress?(status) }

        let embedding = self.embedding
        // Choose concurrency suited to the compute backend: ANE saturates cleanly with 1 worker (~1–4% CPU),
        // while CPU models stay bounded to avoid hogging all performance cores.
        let effectiveWorkers = max(1, workers ?? embedding.recommendedWorkers)
        let progress = NSLock()
        let dedupLock = NSLock()
        struct DedupKey: Hashable, Sendable {
            let hash: Data
            let fileName: String
        }
        nonisolated(unsafe) var dedupCache: [DedupKey: (header: String, passages: [(snippet: String, vector: [Float])], words: [UInt64])] = [:]
        nonisolated(unsafe) var next = 0
        nonisolated(unsafe) var read: [Read] = kept
        nonisolated(unsafe) var lastReport = Date.distantPast
        nonisolated(unsafe) var nextSearchable = now() + searchableAfter
        nonisolated(unsafe) var searchableEvery = max(searchableAfter, 0)
        nonisolated(unsafe) var nextCheckpoint = checkpointInterval.map { now() + $0 } ?? .infinity
        nonisolated(unsafe) var lastCheckpointCount = kept.count
        nonisolated(unsafe) var didCompactInBuild = false
        nonisolated(unsafe) var makingSearchable = false
        DispatchQueue.concurrentPerform(iterations: documents.isEmpty ? 1 : effectiveWorkers) { _ in
            while true {
                // Each document in a pool of its own: what AppKit, PDFKit, Vision and Core ML hand out while one is
                // read (a scanned page drawn as a picture alone is some fifteen megabytes) is given back when it
                // is done, and not when the whole build is.
                let goesOn: Bool = autoreleasepool {
                    guard self.canIndexTextNow() else { return false }
                    progress.lock()
                    let index = next
                    next += 1
                    progress.unlock()
                    guard index < documents.count, now() - started < budget else { return false }
                    let (url, stamp) = documents[index]
                    var passages: [(snippet: String, vector: [Float])] = []
                    let header = Self.header(for: url, under: roots, namingKind: passaging.namesKind)
                    let kind = DocumentText.kind(of: url)
                    var cutShort = false
                    // A picture is read by what it shows, and a film by a few pictures out of it: by the picture
                    // model, when there is one and it may be run. One it cannot read now (it has to wait, or
                    // could not be run) is found by its words and is owed the reading.
                    var shown: [[Float]] = []
                    var owed = false
                    let isFilm = filmsToShow.contains(url.path)
                    if let pictures, kind == .picture || isFilm, !DocumentText.isElsewhere(url) {
                        if picturesWait {
                            owed = true
                        } else if now() - started >= budget {
                            cutShort = true
                        } else if isFilm {
                            (shown, owed) = self.shown(ofFilm: url, stamp: stamp, by: pictures)
                        } else {
                            switch pictures.reading(ofPictureAt: url) {
                            case .shown(let vector): shown = [Self.unitVector(vector, centre: [])]
                            case .nothing: break
                            case .failed: owed = true
                            }
                        }
                        if owed, !picturesWait { self.lock.withLock { _ = self.picturesFailed.insert(url.path) } }
                    } else if pictures != nil, Self.isFilm(url) {
                        // A film no longer among the most recent keeps the pictures it was read by.
                        shown = earlier[url.path]?.pictures ?? []
                    }
                    // A PDF that is as it was and only owed the picture model's reading of its scanned pages
                    // keeps what was read of its words: its pages are looked at, nothing is read again.
                    let wordsKept = kind == .pdf && asItWas[url.path] != nil ? earlier[url.path] : nil
                    // A film or a recording not yet transcribed is found by its name and place until it is, and
                    // is kept under a stamp no file has, so that the build after the transcript reads it again.
                    var waiting = false
                    let text: String
                    if kind == .media, let transcripts, !DocumentText.isElsewhere(url) {
                        let said = transcripts.text(for: url, stamp: stamp)
                        waiting = said == nil
                        text = said ?? ""
                    } else if kind == .pdf, let pictures, !DocumentText.isElsewhere(url) {
                        // A page that is a scan is also read by what it shows, as a picture is: the picture
                        // the page is drawn as for its words is the one the picture model reads.
                        var scans = 0
                        var failed = false
                        var ranOut = false
                        text = DocumentText.text(ofPDF: url, recognising: wordsKept == nil) { page in
                            scans += 1
                            guard !picturesWait, !ranOut else { return }
                            guard now() - started < budget else {
                                ranOut = true
                                return
                            }
                            switch pictures.reading(ofPicture: page) {
                            case .shown(let vector): shown.append(Self.unitVector(vector, centre: []))
                            case .nothing: break
                            case .failed: failed = true
                            }
                        } ?? ""
                        if ranOut {
                            // (Not half its pages: the next build looks at them all.)
                            shown = []
                            owed = true
                        } else if scans > 0, picturesWait || (failed && shown.isEmpty) {
                            owed = true
                            if !picturesWait { self.lock.withLock { _ = self.picturesFailed.insert(url.path) } }
                        }
                    } else {
                        // (A picture the model has read is not also named in a few words: that found photographs
                        // a little less well. One it has not read is.)
                        text = DocumentText.text(of: url, namingWhatPicturesShow: passaging.picturesNamed ?? shown.isEmpty) ?? ""
                    }
                    let words: [UInt64]
                    if let wordsKept {
                        passages = wordsKept.passages
                        words = wordsKept.words
                    } else {
                        // Content-addressed deduplication: identical multi-passage files with the same file
                        // name across sibling git worktrees or duplicated folders reuse the embedded body
                        // passages and rare words instead of running the transformer again. Only a single
                        // short header vector is added when the folder path differs, preserving folder-name
                        // searchability while leaving distinct single-passage files untouched.
                        let dedupKey: DedupKey? = text.isEmpty ? nil : DedupKey(hash: Data(SHA256.hash(data: Data(text.utf8))), fileName: url.lastPathComponent)
                        let cached = dedupKey.flatMap { key in dedupLock.withLock { dedupCache[key] } }
                        if let cached {
                            passages = cached.passages
                            if cached.header != header, let headerVector = embedding.vector(for: header, isQuery: false) {
                                let readyVector = embedding.needsCentring ? headerVector : Self.unitVector(headerVector, centre: [])
                                passages.append((cached.passages.first?.snippet ?? "", readyVector))
                            }
                            if cached.header == header {
                                words = cached.words
                            } else {
                                let headerWords = RareWords.marks(in: header, most: 64, cost: embedding.cost)
                                words = headerWords.isEmpty ? cached.words : Array(Set(cached.words + headerWords)).sorted()
                            }
                        } else {
                            let lead = passaging.leadWords > 0 ? text.split(whereSeparator: { $0.isWhitespace }).prefix(passaging.leadWords).joined(separator: " ") : ""
                            let room = max(40, embedding.passageBudget - embedding.cost(of: header) - 1 - (lead.isEmpty ? 0 : embedding.cost(of: lead) + 2))
                            let baseLimit = kind.map { DocumentText.mostPassages(for: $0, url: url) } ?? 60
                            let most = (kind == .plain || kind == .webPage) && DocumentText.isMinifiedBlob(text) ? 1 : baseLimit
                            let spoken = kind == .media
                            for passage in TextChunker.passages(of: text, budget: room, mostWords: spoken ? passaging.spokenWords : passaging.mostWords,
                                                                overlap: spoken ? passaging.spokenOverlap : passaging.overlap, limit: most,
                                                                cost: embedding.cost) {
                                guard now() - started < budget, self.canIndexTextNow() else {
                                    cutShort = true
                                    break
                                }
                                let opening = passages.isEmpty || lead.isEmpty ? header : header + "\n" + lead + " …"
                                if let vector = embedding.vector(for: opening + "\n" + passage, isQuery: false) {
                                    let readyVector = embedding.needsCentring ? vector : Self.unitVector(vector, centre: [])
                                    passages.append((String(passage.prefix(220)), readyVector))
                                }
                            }
                            // A file that gives no text (a scan, a page built by a script) is still found by its name
                            // and its place.
                            if passages.isEmpty || passaging.nameAlone, let vector = embedding.vector(for: header, isQuery: false) {
                                let readyVector = embedding.needsCentring ? vector : Self.unitVector(vector, centre: [])
                                passages.append((passages.first?.snippet ?? "", readyVector))
                            }
                            // (Worked out before the others are held up at the lock: a long document's words take a while.)
                            words = passages.isEmpty ? [] : RareWords.marks(in: header + "\n" + text, most: kind == .data ? RareWords.mostPerDataFile : RareWords.mostPerFile,
                                                                             cost: embedding.cost)
                            if !cutShort, let dedupKey, passages.count >= 2 {
                                dedupLock.withLock {
                                    if dedupCache.count < 8192 {
                                        dedupCache[dedupKey] = (header, passages, words)
                                    }
                                }
                            }
                        }
                    }
                    progress.lock()
                    // A file the time ran out on is found by what was read of it, and is read again by the next
                    // build: it is kept under a stamp no file has, so that it never counts as unchanged.
                    if !passages.isEmpty {
                        read.append(Read(path: url.path, stamp: cutShort || waiting ? .unfinished : stamp, passages: passages, pictures: shown,
                                         words: words, owed: owed))
                    }
                    let report = Date().timeIntervalSince(lastReport) > 0.25
                    if report { lastReport = Date() }
                    // Time to make what is read so far searchable (one worker does it; the others read on).
                    var snapshot: [Read]?
                    var checkpointBatch: [Read]?
                    var checkpointNeedsCompact = false
                    let currentTime = now()
                    if !makingSearchable, (currentTime >= nextSearchable || currentTime >= nextCheckpoint), index + 1 < documents.count {
                        makingSearchable = true
                        snapshot = read
                        if currentTime >= nextCheckpoint, read.count > lastCheckpointCount {
                            checkpointBatch = Array(read[lastCheckpointCount..<read.count])
                            checkpointNeedsCompact = hasDeletions && !didCompactInBuild
                            lastCheckpointCount = read.count
                        }
                    }
                    progress.unlock()
                    if let snapshot {
                        self.makeSearchable(snapshot, keepingEarlier: earlier)
                        if let batch = checkpointBatch {
                            let compacted = self.persistIncremental(batch: batch, forceCompact: checkpointNeedsCompact,
                                                                    seconds: keeping ? lastFullRead : now() - started)
                            if compacted {
                                progress.lock()
                                didCompactInBuild = true
                                progress.unlock()
                            }
                        }
                        progress.lock()
                        makingSearchable = false
                        let finishedSnapshot = now()
                        if finishedSnapshot >= nextSearchable {
                            searchableEvery = min(max(searchableEvery * 2, 1), 60)
                            nextSearchable = finishedSnapshot + searchableEvery
                        }
                        if checkpointBatch != nil, let interval = self.checkpointInterval {
                            nextCheckpoint = finishedSnapshot + interval
                        }
                        progress.unlock()
                    }
                    self.lock.lock()
                    self.state.filesRead += 1
                    if !keeping { self.state.seconds = now() - started }
                    let now = self.state
                    self.lock.unlock()
                    if report { onProgress?(now) }
                    return true
                }
                if !goesOn { return }
            }
        }

        // Nothing new, nothing changed, nothing gone: the index stays as it is.
        if unchanged {
            lock.lock()
            state.isBuilding = false
            state.changedOnly = false
            let same = state
            lock.unlock()
            onProgress?(same)
            return same
        }
        // What the time ran out on before it was reached: a file that is as it was, and only owed the
        // picture model's reading, stays in the index as it is, still owed.
        if !asItWas.isEmpty {
            let reached = Set(read.map(\.path))
            for (path, stamp) in asItWas where !reached.contains(path) {
                guard let before = earlier[path] else { continue }
                read.append(Read(path: path, stamp: stamp, passages: before.passages, pictures: before.pictures, words: before.words, owed: true))
            }
        }
        let laid = Self.laidOut(read)
        let remaining = read.count > lastCheckpointCount ? Array(read[lastCheckpointCount..<read.count]) : []
        lock.lock()
        adopt(laid, alreadyUnit: !embedding.needsCentring)
        state.isBuilding = false
        state.changedOnly = false
        state.seconds = keeping ? lastFullRead : now() - started
        let done = state
        lock.unlock()
        _ = persistIncremental(batch: remaining, forceCompact: !keeping || hasDeletions, seconds: done.seconds)
        onProgress?(done)
        return done
    }

    /// What the index keeps of the documents read.
    private struct Laid {
        var files: [String] = []
        var stamps: [Stamp] = []
        var passageFile: [Int] = []
        var snippets: [String] = []
        var vectors: [Float] = []
        var pictureFile: [Int] = []
        var pictureUnit: [Float] = []
        var rareMarks: [UInt64] = []
        var rareStarts: [Int] = [0]
        /// The files the picture model has yet to read.
        var owed: [Int] = []
    }

    /// The documents read, in the order of their paths, as the index keeps them.
    private static func laidOut(_ read: [Read]) -> Laid {
        var laid = Laid()
        let sorted = read.sorted(by: { $0.path < $1.path })
        var totalPassages = 0, totalVectorFloats = 0, totalPictures = 0, totalPictureFloats = 0, totalWords = 0
        for file in sorted {
            totalPassages += file.passages.count
            for passage in file.passages { totalVectorFloats += passage.vector.count }
            totalPictures += file.pictures.count
            for picture in file.pictures { totalPictureFloats += picture.count }
            totalWords += file.words.count
        }
        laid.files.reserveCapacity(sorted.count)
        laid.stamps.reserveCapacity(sorted.count)
        laid.passageFile.reserveCapacity(totalPassages)
        laid.snippets.reserveCapacity(totalPassages)
        laid.vectors.reserveCapacity(totalVectorFloats)
        laid.pictureFile.reserveCapacity(totalPictures)
        laid.pictureUnit.reserveCapacity(totalPictureFloats)
        laid.rareMarks.reserveCapacity(totalWords)
        laid.rareStarts.reserveCapacity(sorted.count + 1)
        for (index, file) in sorted.enumerated() {
            laid.files.append(file.path)
            laid.stamps.append(file.stamp)
            for passage in file.passages {
                laid.passageFile.append(index)
                laid.snippets.append(passage.snippet)
                laid.vectors.append(contentsOf: passage.vector)
            }
            for picture in file.pictures {
                laid.pictureFile.append(index)
                laid.pictureUnit.append(contentsOf: picture)
            }
            laid.rareMarks.append(contentsOf: file.words)
            laid.rareStarts.append(laid.rareMarks.count)
            if file.owed { laid.owed.append(index) }
        }
        return laid
    }

    /// Whether a file is a film (not a sound recording).
    static func isFilm(_ url: URL) -> Bool {
        DocumentText.kind(of: url) == .media && DocumentText.movieEndings.contains(url.pathExtension.lowercased())
    }

    /// What the picture model makes of a few pictures out of a film, each at length 1. A film that is as it
    /// was the last time (the same size and date) is not read again.
    /// `owed`: the model could not be run on any of its pictures this time, so the film is owed its reading.
    private func shown(ofFilm url: URL, stamp: Stamp, by pictures: any PictureEmbedding) -> (vectors: [[Float]], owed: Bool) {
        if let known = lock.withLock({ filmsShown[url.path] }), known.stamp == stamp { return (known.vectors, false) }
        var vectors: [[Float]] = []
        var failed = false
        for frame in filmFrames(url) {
            switch pictures.reading(ofPicture: frame) {
            case .shown(let vector): vectors.append(Self.unitVector(vector, centre: []))
            case .nothing: break
            case .failed: failed = true
            }
        }
        // (What a failed model gave is not kept as the film's reading.)
        if vectors.isEmpty, failed { return ([], true) }
        lock.withLock { filmsShown[url.path] = (stamp, vectors) }
        return (vectors, false)
    }

    /// While a build runs: what it has read so far is searched, with the changed documents not read again yet
    /// still found by their earlier passages. Nothing is saved: the build saves when it is done.
    private func makeSearchable(_ read: [Read], keepingEarlier earlier: [String: Read]) {
        let done = Set(read.map(\.path))
        let waiting = earlier.filter { !done.contains($0.key) }.map(\.value)
        let laid = Self.laidOut(read + waiting)
        lock.lock()
        adopt(laid, alreadyUnit: !embedding.needsCentring)
        lock.unlock()
    }

    /// Takes the passages as the index's own and makes them ready to be compared. (Called with the lock held.)
    /// When `alreadyUnit` is true and the embedding does not require mean-centring, `laid.vectors` are
    /// adopted directly without re-running per-passage `vDSP` normalization across the entire index.
    private func adopt(_ laid: Laid, alreadyUnit: Bool = false) {
        let (files, stamps, passageFile, snippets, vectors) = (laid.files, laid.stamps, laid.passageFile, laid.snippets, laid.vectors)
        let dimension = embedding.dimension
        let count = dimension > 0 ? vectors.count / dimension : 0
        pictureFile = laid.pictureFile
        pictureUnit = laid.pictureUnit
        picturesOwed = Set(laid.owed.lazy.filter { $0 >= 0 && $0 < laid.files.count }.map { laid.files[$0] })
        // (Which of the files the picture model read are PDFs, whose pictures are scanned pages.)
        let read = Set(laid.pictureFile)
        let pdfs = read.filter { $0 >= 0 && $0 < laid.files.count && DocumentText.kind(of: URL(fileURLWithPath: laid.files[$0])) == .pdf }
        pictureIsPage = laid.pictureFile.map { pdfs.contains($0) }
        state.pictures = read.count - pdfs.count
        // (Films no longer in the index are forgotten.)
        let held = Set(laid.files)
        filmsShown = filmsShown.filter { held.contains($0.key) }
        if laid.rareStarts.count == laid.files.count + 1, laid.rareStarts.last == laid.rareMarks.count {
            rareMarks = laid.rareMarks
            rareStarts = laid.rareStarts
        } else {
            rareMarks = []
            rareStarts = [Int](repeating: 0, count: laid.files.count + 1)
        }
        self.files = files
        self.stamps = stamps
        names = files.map { path in
            let url = URL(fileURLWithPath: path)
            return (Self.words(ofName: url.deletingPathExtension().lastPathComponent), url.pathExtension.lowercased())
        }
        self.passageFile = passageFile
        self.snippets = snippets
        self.vectors = embedding.needsCentring ? vectors : []
        var centre = [Float](repeating: 0, count: dimension)
        if embedding.needsCentring {
            for row in 0..<count {
                for column in 0..<dimension { centre[column] += vectors[row * dimension + column] }
            }
            if count > 0 { for column in 0..<dimension { centre[column] /= Float(count) } }
        }
        self.centre = centre
        let needsCentring = embedding.needsCentring
        if !needsCentring, alreadyUnit {
            self.unit = vectors
        } else {
            var unit = vectors
            unit.withUnsafeMutableBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                for row in 0..<count {
                    let slice = base + row * dimension
                    if needsCentring {
                        centre.withUnsafeBufferPointer { c in
                            guard let cBase = c.baseAddress else { return }
                            for col in 0..<dimension { slice[col] -= cBase[col] }
                        }
                    }
                    var length: Float = 0
                    vDSP_svesq(slice, 1, &length, vDSP_Length(dimension))
                    length = length.squareRoot()
                    if length > 0 {
                        var scale = 1 / length
                        vDSP_vsmul(slice, 1, &scale, slice, 1, vDSP_Length(dimension))
                    }
                }
            }
            self.unit = unit
        }
        state.files = files.count
        state.passages = count
        state.model = embedding.name
        state.closeScore = embedding.closeScore
        state.revision += 1
    }

    /// A vector with the mean taken off, at length 1 (all zeros when nothing is left).
    static func unitVector(_ vector: [Float], centre: [Float]) -> [Float] {
        var made = vector
        if centre.count == made.count { for index in made.indices { made[index] -= centre[index] } }
        var length: Float = 0
        vDSP_svesq(made, 1, &length, vDSP_Length(made.count))
        length = length.squareRoot()
        guard length > 0 else { return made }
        var scale = 1 / length
        vDSP_vsmul(made, 1, &scale, &made, 1, vDSP_Length(made.count))
        return made
    }

    // MARK: Searching

    /// From this closeness on, two files' best passages say the same (two copies of a file, versions of one
    /// page): later ones are held back to the end of the list, so that look-alikes do not crowd out the rest.
    public static let alike: Float = 0.92

    /// The words of a file's name, or of what was typed, for telling whether one names the other: lower case,
    /// cut wherever something is neither a letter nor a digit, where a small letter is followed by a capital
    /// and between letters and digits.
    static func words(ofName text: String) -> [String] {
        var words: [String] = []
        var current = ""
        var last: Character?
        for character in text {
            guard character.isLetter || character.isNumber else {
                if !current.isEmpty { words.append(current.lowercased()) }
                current = ""
                last = nil
                continue
            }
            if let last, (last.isLowercase && character.isUppercase) || last.isLetter != character.isLetter, !current.isEmpty {
                words.append(current.lowercased())
                current = ""
            }
            current.append(character)
            last = character
        }
        if !current.isEmpty { words.append(current.lowercased()) }
        return words
    }

    /// How much of a file's name what was typed makes up, from just above 0 to 1 (all of it); nil when
    /// what was typed does not name the file. It names it when every word typed is a word of the name or
    /// the start of one (three letters at least), the name's ending aside ("report.pdf" names "Report.pdf",
    /// and "pdf" alone names nothing).
    static func share(ofName name: [String], ending: String, typed: [String]) -> Float? {
        guard !name.isEmpty, !typed.isEmpty else { return nil }
        var named = [Bool](repeating: false, count: name.count)
        for word in typed {
            var found = false
            for (index, part) in name.enumerated() where part == word || (word.count >= 3 && part.hasPrefix(word)) {
                named[index] = true
                found = true
            }
            if !found, word != ending { return nil }
        }
        let count = named.filter { $0 }.count
        return count > 0 ? Float(count) / Float(name.count) : nil
    }

    /// The files whose passages lie closest to what is asked, best first: each file once, with its best
    /// passage.
    ///
    /// A file whose name is what was typed, or has every word typed in it, comes before the ones found by
    /// meaning alone, the one whose name is most fully typed first. `namesFirst: false` lists by closeness
    /// alone.
    ///
    /// A file whose best passage says nearly the same as that of a file already listed is held back to the
    /// end of the list, so that one set of look-alikes does not fill its top; pass nil for `holdingBackAlike`
    /// to leave them where they are.
    ///
    /// With a picture model, the pictures are asked too: a picture's score is how close it lies to the
    /// words, read on the scale of the text model's scores (`PictureEmbedding.close`), and a picture counts
    /// by the better of its two scores, what is written on it or what it shows.
    ///
    /// A file that holds the rare words asked for (`RareWords`: numbers, codes, words the model has no piece
    /// of its own for) scores `wordsWeight` higher when it holds them all, and by the square of the share it
    /// holds otherwise; 0 leaves the words out of it.
    public func search(_ query: String, limit: Int = 30, holdingBackAlike alike: Float? = SemanticIndex.alike,
                       namesFirst: Bool = true, wordsWeight: Float = SemanticIndex.wordsWeight) -> [SemanticMatch] {
        let asked = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !asked.isEmpty, let raw = embedding.vector(for: asked, isQuery: true) else { return [] }
        lock.lock()
        let dimension = embedding.dimension
        let count = dimension > 0 ? unit.count / dimension : 0
        let unit = self.unit, centre = self.centre, files = self.files, passageFile = self.passageFile, snippets = self.snippets
        let names = self.names
        let pictureFile = self.pictureFile, pictureUnit = self.pictureUnit, pictureIsPage = self.pictureIsPage
        let rareMarks = self.rareMarks, rareStarts = self.rareStarts
        let pictures = self.pictures
        lock.unlock()
        guard count > 0, raw.count == dimension else { return [] }
        let wanted = Self.unitVector(raw, centre: centre)
        var scores = [Float](repeating: 0, count: count)
        vDSP_mmul(unit, 1, wanted, 1, &scores, 1, vDSP_Length(count), 1, vDSP_Length(dimension))
        // For each file: its best score, the passage that gave its best score among passages (whose start is
        // shown), and the picture, when what the picture shows is what scored best.
        var best: [Int: (score: Float, passage: Int, picture: Int?)] = [:]
        for passage in 0..<count {
            let file = passageFile[passage]
            if let known = best[file], known.score >= scores[passage] { continue }
            best[file] = (scores[passage], passage, nil)
        }
        let pictureSize = pictures?.dimension ?? 0
        if let pictures, pictureSize > 0, !pictureFile.isEmpty, pictureUnit.count == pictureFile.count * pictureSize,
           let words = pictures.vector(forWords: asked), words.count == pictureSize {
            let sought = Self.unitVector(words, centre: [])
            var closeness = [Float](repeating: 0, count: pictureFile.count)
            vDSP_mmul(pictureUnit, 1, sought, 1, &closeness, 1, vDSP_Length(pictureFile.count), 1, vDSP_Length(pictureSize))
            for (picture, file) in pictureFile.enumerated() {
                // Where the text model has no mark for a close match (the general model), the two models'
                // scores cannot be laid side by side: a picture then counts only when the picture model
                // itself calls it close, and not for every question it lies somewhere near.
                if embedding.closeScore == nil, let mark = pictures.close, closeness[picture] < mark { continue }
                var score = Self.score(ofPictureAt: closeness[picture], by: pictures, besideTextCloseAt: embedding.closeScore)
                if picture < pictureIsPage.count, pictureIsPage[picture] { score -= Self.pageOffset }
                guard let known = best[file] else { continue }
                if score > known.score { best[file] = (score, known.passage, picture) }
            }
        }
        // Exact words: the rare words asked for, and which files hold them.
        let sought = Array(Set(RareWords.words(in: asked).filter { RareWords.isRare($0, cost: embedding.cost) }.map(RareWords.mark)))
        if wordsWeight > 0, !sought.isEmpty, rareStarts.count == files.count + 1 {
            var raised: [(file: Int, by: Float)] = []
            rareMarks.withUnsafeBufferPointer { all in
                for file in best.keys {
                    let held = sought.filter { Self.holds(all, from: rareStarts[file], to: rareStarts[file + 1], $0) }.count
                    if held > 0 {
                        let share = Float(held) / Float(sought.count)
                        raised.append((file, wordsWeight * share * share))
                    }
                }
            }
            for (file, by) in raised {
                if let known = best[file] { best[file] = (known.score + by, known.passage, known.picture) }
            }
        }
        // The files named by what was typed, the most fully named first, the closer one first among equals.
        var named: [(file: Int, share: Float, score: Float)] = []
        let typed = namesFirst ? Self.words(ofName: asked) : []
        if !typed.isEmpty {
            for (file, name) in names.enumerated() {
                if let share = Self.share(ofName: name.words, ending: name.ending, typed: typed), let found = best[file] {
                    named.append((file, share, found.score))
                }
            }
            named.sort { ($0.share, $0.score) > ($1.share, $1.score) }
            named = Array(named.prefix(limit))
        }
        let byName = Set(named.map(\.file))
        // (Ties go by the file's place, so that the same search lists the same way every time.)
        var listed = Array(best.filter { !byName.contains($0.key) }
            .sorted { $0.value.score != $1.value.score ? $0.value.score > $1.value.score : $0.key < $1.key }.prefix(limit - named.count))
        if let alike {
            var front: [(key: Int, value: (score: Float, passage: Int, picture: Int?))] = []
            var held: [(key: Int, value: (score: Float, passage: Int, picture: Int?))] = []
            unit.withUnsafeBufferPointer { all in
                pictureUnit.withUnsafeBufferPointer { shown in
                    guard let base = all.baseAddress else { return }
                    for candidate in listed {
                        // Two files found by their words are alike when the passages are; two found by
                        // what they show, when the pictures are; one of each is not compared, nor a film
                        // with a picture (a film that holds a picture is no copy of it).
                        let isAlike = front.contains { other in
                            var closeness: Float = 0
                            if let first = candidate.value.picture, let second = other.value.picture, let pictures = shown.baseAddress,
                               Self.isFilm(URL(fileURLWithPath: files[candidate.key])) == Self.isFilm(URL(fileURLWithPath: files[other.key])) {
                                vDSP_dotpr(pictures + first * pictureSize, 1, pictures + second * pictureSize, 1, &closeness, vDSP_Length(pictureSize))
                            } else if candidate.value.picture == nil, other.value.picture == nil {
                                vDSP_dotpr(base + candidate.value.passage * dimension, 1, base + other.value.passage * dimension, 1, &closeness, vDSP_Length(dimension))
                            }
                            return closeness >= alike
                        }
                        if isAlike { held.append(candidate) } else { front.append(candidate) }
                    }
                }
            }
            listed = front + held
        }
        let first = named.compactMap { entry in
            best[entry.file].map { SemanticMatch(url: URL(fileURLWithPath: files[entry.file]), score: $0.score, snippet: snippets[$0.passage], byName: true) }
        }
        return first + listed.map { file, found in
            SemanticMatch(url: URL(fileURLWithPath: files[file]), score: found.score, snippet: snippets[found.passage])
        }
    }

    /// Gets the picture model ready to be asked for words (it loads when first used, which takes a moment):
    /// called when a search is likely to follow.
    public func prepareToSearch() {
        let model = lock.withLock { pictureFile.isEmpty ? nil : pictures }
        model?.prepare()
    }

    /// What is taken off the score the picture model gives a scanned page of a PDF. A page full of writing
    /// lies closer to any words on its subject than a photograph lies to words that say what it shows, so
    /// that, read on the photographs' scale, scanned pages stood before the documents on the same subject.
    /// Measured among 47,000 files of every kind: with nothing taken off, the right paper fell out of the
    /// first ten for 6 questions in 100 of one set of papers; with this taken off the papers stand as they
    /// did before pages were read this way, and a scanned figure is still found first for 51 questions in
    /// 100, where it was 31 by its words alone (and 57 with nothing taken off).
    public static let pageOffset: Float = 0.06

    /// How much higher a file scores that holds every rare word asked for.
    public static let wordsWeight: Float = 0.1

    /// Whether a rising row of marks holds one, between two places.
    private static func holds(_ marks: UnsafeBufferPointer<UInt64>, from: Int, to: Int, _ mark: UInt64) -> Bool {
        var low = from, high = to
        while low < high {
            let middle = (low + high) / 2
            if marks[middle] < mark { low = middle + 1 } else { high = middle }
        }
        return low < to && marks[low] == mark
    }

    /// How a picture's closeness to the words reads beside the text model's scores: the picture model's
    /// mark for a picture that shows what was asked stands at the text model's mark for a close match
    /// (`textClose`), and closeness above or below it counts as the picture model says. Where either mark
    /// is unknown the closeness is taken as it is.
    static func score(ofPictureAt closeness: Float, by pictures: any PictureEmbedding, besideTextCloseAt textClose: Float?) -> Float {
        guard let mark = pictures.close, let textClose else { return closeness }
        return textClose + (closeness - mark) * pictures.scale
    }

    // MARK: Keeping

    private struct Saved: Codable {
        /// Raised when what is embedded changes (2: the folders and the name in front of each passage,
        /// passages by the model's own measure with an overlap, a passage for a file without text; 3: many
        /// more kinds of file, and the kind named after the file's name; 4: each file's size and date, so
        /// that a file that has not changed is not read again; 5: what is said in films and recordings in
        /// passages of 120 words; 6: each file's rare words, the pictures as the picture model reads them, and
        /// the vectors in 16 bits a number: an earlier index is taken up with everything read again, and one
        /// made with another picture model or with none with its pictures read again).
        static let current = 6
        var version = Saved.current
        var model: String
        var dimension: Int
        var files: [String]
        var stamps: [Stamp]
        var passageFile: [Int]
        var snippets: [String]
        var seconds: Double
        /// The picture model the pictures were read with (nil for none), and which file each is.
        var pictureModel: String?
        var pictureDimension: Int?
        var pictureFile: [Int]?
        /// Where each file's rare words begin in the row of them (one more entry than there are files).
        var wordStarts: [Int]?
        /// The files the picture model has yet to read (`picturesOwed`).
        var owed: [Int]?
        /// True when the picture model also read the scanned pages of the PDFs (or owes them that); nil for
        /// an index kept before it did, and for one kept without a picture model.
        var pages: Bool?
        /// What this save's three files of numbers are named after ("vectors-<set>.bin" and so on); nil
        /// for an index kept before they were (then "vectors.bin", "pictures.bin", "words.bin").
        var set: String?
    }

    /// The three files of numbers kept beside index.json, by what they hold.
    private static let numberFiles = ["vectors", "pictures", "words"]
    /// All binary sidecar prefixes cleaned up when a fresh base snapshot compacts old saves.
    private static let cleanupFiles = ["vectors", "pictures", "words", "delta"]
    /// Magic marker for binary delta journal records (`"DLT1"` little-endian).
    private static let deltaMagic: UInt32 = 0x444C_5431

    private static func numberFile(_ kind: String, set: String?, in folder: URL) -> URL {
        folder.appendingPathComponent(set.map { "\(kind)-\($0).bin" } ?? "\(kind).bin")
    }

    private static func fnv1a64(_ data: Data) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        data.withUnsafeBytes { raw in
            for byte in raw {
                hash ^= UInt64(byte)
                hash = hash &* 0x0000_0100_0000_01b3
            }
        }
        return hash
    }

    private static func appendLE<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    /// Encodes one `Read` record with a 20-byte magic + length + FNV-1a-64 checksum frame so any torn tail
    /// write on crash/kill is detected and cleanly ignored on `load()`.
    private static func encodeDeltaRecord(_ record: Read, dimension: Int, pictureDimension: Int?) -> Data {
        var payload = Data()
        let pathUTF8 = Data(record.path.utf8)
        appendLE(UInt32(pathUTF8.count), to: &payload)
        payload.append(pathUTF8)
        appendLE(record.stamp.size, to: &payload)
        appendLE(record.stamp.modified.bitPattern, to: &payload)
        appendLE(UInt32(record.passages.count), to: &payload)
        var flatVectors: [Float] = []
        flatVectors.reserveCapacity(record.passages.count * dimension)
        for passage in record.passages {
            let snippetUTF8 = Data(passage.snippet.utf8)
            appendLE(UInt32(snippetUTF8.count), to: &payload)
            payload.append(snippetUTF8)
            flatVectors.append(contentsOf: passage.vector)
        }
        let vectorData = HalfFloats.data(flatVectors)
        appendLE(UInt32(vectorData.count), to: &payload)
        payload.append(vectorData)
        let picDim = pictureDimension ?? (record.pictures.first?.count ?? 0)
        let validPictures = picDim > 0 ? record.pictures.filter { $0.count == picDim } : []
        var flatPictures: [Float] = []
        flatPictures.reserveCapacity(validPictures.count * picDim)
        for pic in validPictures { flatPictures.append(contentsOf: pic) }
        let pictureData = HalfFloats.data(flatPictures)
        appendLE(UInt32(validPictures.count), to: &payload)
        appendLE(UInt32(picDim), to: &payload)
        appendLE(UInt32(pictureData.count), to: &payload)
        payload.append(pictureData)
        appendLE(UInt32(record.words.count), to: &payload)
        for word in record.words { appendLE(word, to: &payload) }

        var frame = Data(capacity: 20 + payload.count)
        appendLE(deltaMagic, to: &frame)
        appendLE(UInt32(payload.count), to: &frame)
        appendLE(fnv1a64(payload), to: &frame)
        appendLE(UInt32(record.owed ? 1 : 0), to: &frame)
        frame.append(payload)
        return frame
    }

    /// Replays valid framed+checksummed delta records from `url`, stopping safely at EOF or any corrupt/truncated tail.
    private static func readDelta(from url: URL, dimension: Int, expectedPictureDimension: Int?) -> (records: [Read], validCount: Int) {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return ([], 0) }
        var records: [Read] = []
        var offset = 0
        let total = data.count

        func readU32(_ pos: inout Int, limit: Int) -> UInt32? {
            guard pos + 4 <= limit else { return nil }
            let val = data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: pos, as: UInt32.self)) }
            pos += 4
            return val
        }
        func readU64(_ pos: inout Int, limit: Int) -> UInt64? {
            guard pos + 8 <= limit else { return nil }
            let val = data.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: pos, as: UInt64.self)) }
            pos += 8
            return val
        }
        func readI64(_ pos: inout Int, limit: Int) -> Int64? {
            guard pos + 8 <= limit else { return nil }
            let val = data.withUnsafeBytes { Int64(littleEndian: $0.loadUnaligned(fromByteOffset: pos, as: Int64.self)) }
            pos += 8
            return val
        }

        while offset + 20 <= total {
            var headerPos = offset
            guard let magic = readU32(&headerPos, limit: total), magic == deltaMagic,
                  let payloadLenU32 = readU32(&headerPos, limit: total),
                  let checksum = readU64(&headerPos, limit: total),
                  let flags = readU32(&headerPos, limit: total) else { break }
            let payloadLen = Int(payloadLenU32)
            let payloadStart = offset + 20
            let payloadEnd = payloadStart + payloadLen
            guard payloadLen >= 0, payloadEnd <= total else { break }
            let payloadSlice = data.subdata(in: payloadStart..<payloadEnd)
            guard fnv1a64(payloadSlice) == checksum else { break }

            var pos = payloadStart
            guard let pathLen = readU32(&pos, limit: payloadEnd).map(Int.init), pos + pathLen <= payloadEnd,
                  let path = String(data: data.subdata(in: pos..<(pos + pathLen)), encoding: .utf8) else { break }
            pos += pathLen
            guard let stampSize = readI64(&pos, limit: payloadEnd),
                  let stampModBits = readU64(&pos, limit: payloadEnd),
                  let passageCount = readU32(&pos, limit: payloadEnd).map(Int.init),
                  passageCount <= 10_000 else { break }
            var snippets: [String] = []
            snippets.reserveCapacity(passageCount)
            var snippetOK = true
            for _ in 0..<passageCount {
                guard let len = readU32(&pos, limit: payloadEnd).map(Int.init), pos + len <= payloadEnd,
                      let snippet = String(data: data.subdata(in: pos..<(pos + len)), encoding: .utf8) else {
                    snippetOK = false
                    break
                }
                pos += len
                snippets.append(snippet)
            }
            guard snippetOK,
                  let vecBytes = readU32(&pos, limit: payloadEnd).map(Int.init),
                  vecBytes == passageCount * dimension * 2, pos + vecBytes <= payloadEnd else { break }
            let vecFloats = HalfFloats.floats(data.subdata(in: pos..<(pos + vecBytes)))
            pos += vecBytes
            var passages: [(snippet: String, vector: [Float])] = []
            passages.reserveCapacity(passageCount)
            for i in 0..<passageCount {
                passages.append((snippets[i], Array(vecFloats[(i * dimension)..<((i + 1) * dimension)])))
            }
            guard let picCount = readU32(&pos, limit: payloadEnd).map(Int.init),
                  let picDim = readU32(&pos, limit: payloadEnd).map(Int.init),
                  let picBytes = readU32(&pos, limit: payloadEnd).map(Int.init),
                  picCount <= 10_000, picDim <= 16_384,
                  picBytes == picCount * picDim * 2, pos + picBytes <= payloadEnd else { break }
            var pics: [[Float]] = []
            if picCount > 0, let expected = expectedPictureDimension, picDim == expected {
                let picFloats = HalfFloats.floats(data.subdata(in: pos..<(pos + picBytes)))
                pics.reserveCapacity(picCount)
                for i in 0..<picCount {
                    pics.append(Self.unitVector(Array(picFloats[(i * picDim)..<((i + 1) * picDim)]), centre: []))
                }
            }
            pos += picBytes
            guard let wordCount = readU32(&pos, limit: payloadEnd).map(Int.init),
                  wordCount <= 100_000, pos + wordCount * 8 == payloadEnd else { break }
            var words: [UInt64] = []
            words.reserveCapacity(wordCount)
            for _ in 0..<wordCount {
                guard let w = readU64(&pos, limit: payloadEnd) else { break }
                words.append(w)
            }
            guard words.count == wordCount else { break }
            records.append(Read(path: path, stamp: Stamp(size: stampSize, modified: Double(bitPattern: stampModBits)),
                                passages: passages, pictures: pics, words: words, owed: (flags & 1) != 0))
            offset = payloadEnd
        }
        return (records, records.count)
    }

    /// Appends newly read records to `delta-<diskSet>.bin` when an existing base snapshot can absorb the update
    /// cheaply; otherwise compacts into a fresh atomic 4-file base snapshot (`save(seconds:)`).
    /// Returns true if a full compaction was performed.
    private func persistIncremental(batch: [Read], forceCompact: Bool, seconds: Double) -> Bool {
        guard let folder else { return false }
        let (set, baseCount, currentDelta, picDim) = lock.withLock {
            (diskSet, baseFileCountOnDisk, deltaRecordsOnDisk, pictures?.dimension)
        }
        let compactionLimit = min(500, max(64, baseCount / 4))
        if !forceCompact, let set, baseCount >= deltaBaseThreshold, currentDelta + batch.count <= compactionLimit {
            if batch.isEmpty { return false }
            let deltaURL = Self.numberFile("delta", set: set, in: folder)
            var payload = Data()
            for record in batch {
                payload.append(Self.encodeDeltaRecord(record, dimension: embedding.dimension, pictureDimension: picDim))
            }
            if Self.appendBytes(payload, to: deltaURL) {
                lock.withLock { deltaRecordsOnDisk += batch.count }
                return false
            }
        }
        save(seconds: seconds)
        return true
    }

    private static func appendBytes(_ data: Data, to url: URL) -> Bool {
        guard !data.isEmpty else { return true }
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n > 0 {
                    written += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }

    /// Keeps the index on disk. The three files of numbers are written first, under names of this save's
    /// own, and index.json, which names them, last and in one step: so the four always belong together,
    /// whatever happens in between (the disk fills, the program is ended). An earlier save's files (and any
    /// old delta journal) go once the new index.json is in place.
    private func save(seconds: Double) {
        guard let folder else { return }
        lock.lock()
        let set = String(UUID().uuidString.prefix(8)).lowercased()
        let owed = files.indices.filter { picturesOwed.contains(files[$0]) }
        let saved = Saved(model: embedding.name, dimension: embedding.dimension, files: files, stamps: stamps, passageFile: passageFile,
                          snippets: snippets, seconds: seconds, pictureModel: pictures?.name, pictureDimension: pictures?.dimension,
                          pictureFile: pictures == nil ? nil : pictureFile, wordStarts: rareStarts, owed: owed.isEmpty ? nil : owed,
                          pages: pictures == nil ? nil : true, set: set)
        let numbers = keptVectors
        let shown = pictures == nil ? [] : pictureUnit
        let marks = rareMarks
        lock.unlock()
        let disk = FileManager.default
        try? disk.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let json = try? JSONEncoder().encode(saved) else { return }
        // The vectors are kept in 16 bits a number (`HalfFloats`).
        let parts: [(String, Data)] = [("vectors", HalfFloats.data(numbers)), ("pictures", HalfFloats.data(shown)),
                                       ("words", marks.withUnsafeBufferPointer { Data(buffer: $0) })]
        do {
            for (kind, data) in parts { try data.write(to: Self.numberFile(kind, set: set, in: folder), options: .atomic) }
            try json.write(to: folder.appendingPathComponent("index.json"), options: .atomic)
        } catch {
            // What was not kept whole is not kept at all: the earlier save stays as it is.
            for (kind, _) in parts { try? disk.removeItem(at: Self.numberFile(kind, set: set, in: folder)) }
            return
        }
        lock.withLock {
            diskSet = set
            baseFileCountOnDisk = saved.files.count
            deltaRecordsOnDisk = 0
        }
        let mine = Set(Self.numberFiles.map { Self.numberFile($0, set: set, in: folder).lastPathComponent })
        for name in (try? disk.contentsOfDirectory(atPath: folder.path)) ?? []
        where name.hasSuffix(".bin") && !mine.contains(name) && Self.cleanupFiles.contains(where: { name == "\($0).bin" || name.hasPrefix("\($0)-") }) {
            try? disk.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// Takes up the index kept on disk. False when there is none that fits this model.
    @discardableResult
    public func load() -> Bool {
        let pictures = lock.withLock { self.pictures }
        guard let folder, let json = try? Data(contentsOf: folder.appendingPathComponent("index.json")),
              let saved = try? JSONDecoder().decode(Saved.self, from: json), (4...Saved.current).contains(saved.version),
              saved.model == embedding.name, saved.dimension == embedding.dimension,
              let data = try? Data(contentsOf: Self.numberFile("vectors", set: saved.set, in: folder)),
              // (An index kept before version 6 has its vectors in 32 bits a number.)
              data.count == saved.passageFile.count * saved.dimension * (saved.version == Saved.current ? 2 : MemoryLayout<Float>.size),
              saved.snippets.count == saved.passageFile.count, saved.stamps.count == saved.files.count,
              saved.passageFile.allSatisfy({ $0 >= 0 && $0 < saved.files.count }) else { return false }
        let numbers = saved.version == Saved.current ? HalfFloats.floats(data) : data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        var laid = Laid(files: saved.files, stamps: saved.stamps, passageFile: saved.passageFile, snippets: saved.snippets, vectors: numbers)
        // Each file's rare words. An index kept before they were (or whose words do not add up) is taken
        // up as it is, found as before, and everything in it is read again by the next build.
        if saved.version == Saved.current, let starts = saved.wordStarts, starts.count == saved.files.count + 1, starts.first == 0,
           zip(starts, starts.dropFirst()).allSatisfy({ $0 <= $1 }),
           let kept = try? Data(contentsOf: Self.numberFile("words", set: saved.set, in: folder)), kept.count == (starts.last ?? 0) * MemoryLayout<UInt64>.size {
            laid.rareMarks = kept.withUnsafeBytes { Array($0.bindMemory(to: UInt64.self)) }
            laid.rareStarts = starts
        } else {
            laid.rareStarts = [Int](repeating: 0, count: laid.files.count + 1)
            for place in laid.stamps.indices { laid.stamps[place] = .unfinished }
        }
        // The pictures as the picture model read them, when they were read with the one in use now.
        var picturesKept = false
        if let pictures, saved.pictureModel == pictures.name, saved.pictureDimension == pictures.dimension, let which = saved.pictureFile,
           which.allSatisfy({ $0 >= 0 && $0 < saved.files.count }),
           let shown = try? Data(contentsOf: Self.numberFile("pictures", set: saved.set, in: folder)),
           shown.count == which.count * pictures.dimension * 2 {
            laid.pictureFile = which
            // (Back from 16 bits a number, each is brought to length 1 again.)
            let size = pictures.dimension
            let halves = HalfFloats.floats(shown)
            laid.pictureUnit.reserveCapacity(halves.count)
            for picture in 0..<which.count { laid.pictureUnit.append(contentsOf: Self.unitVector(Array(halves[(picture * size)..<((picture + 1) * size)]), centre: [])) }
            picturesKept = true
            laid.owed = (saved.owed ?? []).filter { $0 >= 0 && $0 < laid.files.count }
        }
        // Replay any crash-safe incremental delta journal (`delta-<set>.bin`) on top of the base snapshot.
        var loadedDeltaCount = 0
        if let set = saved.set {
            let deltaURL = Self.numberFile("delta", set: set, in: folder)
            let delta = Self.readDelta(from: deltaURL, dimension: embedding.dimension,
                                       expectedPictureDimension: picturesKept ? pictures?.dimension : nil)
            if !delta.records.isEmpty {
                let dim = embedding.dimension
                let picDim = picturesKept ? (pictures?.dimension ?? 0) : 0
                let owedSet = Set(laid.owed)
                var byPath: [String: Read] = [:]
                byPath.reserveCapacity(laid.files.count + delta.records.count)
                var passagesByFile = [[(snippet: String, vector: [Float])]](repeating: [], count: laid.files.count)
                for (pIndex, fileIndex) in laid.passageFile.enumerated() where fileIndex >= 0 && fileIndex < laid.files.count {
                    passagesByFile[fileIndex].append((laid.snippets[pIndex], Array(laid.vectors[(pIndex * dim)..<((pIndex + 1) * dim)])))
                }
                var picturesByFile = [[[Float]]](repeating: [], count: laid.files.count)
                if picDim > 0 {
                    for (picIndex, fileIndex) in laid.pictureFile.enumerated() where fileIndex >= 0 && fileIndex < laid.files.count {
                        picturesByFile[fileIndex].append(Array(laid.pictureUnit[(picIndex * picDim)..<((picIndex + 1) * picDim)]))
                    }
                }
                for (index, path) in laid.files.enumerated() {
                    let words: [UInt64] = laid.rareStarts.count == laid.files.count + 1
                        ? Array(laid.rareMarks[laid.rareStarts[index]..<laid.rareStarts[index + 1]]) : []
                    byPath[path] = Read(path: path, stamp: laid.stamps[index], passages: passagesByFile[index],
                                        pictures: picturesByFile[index], words: words, owed: owedSet.contains(index))
                }
                for var record in delta.records {
                    if !picturesKept { record.pictures = [] }
                    byPath[record.path] = record
                }
                laid = Self.laidOut(Array(byPath.values))
                loadedDeltaCount = delta.validCount
            }
        }
        if pictures != nil, !picturesKept {
            // Read without the picture model, or with another: the next build reads the pictures again
            // (only them), and looks at the PDFs' pages for scans to read.
            for (place, path) in laid.files.enumerated() {
                let url = URL(fileURLWithPath: path)
                let kind = DocumentText.kind(of: url)
                if kind == .picture || Self.isFilm(url) { laid.stamps[place] = .unfinished }
                if kind == .pdf { laid.owed.append(place) }
            }
        } else if pictures == nil, saved.pictureModel != nil {
            // Read with a picture model, and none is in use now: the pictures were read without the few
            // words for what they show, so the next build reads them again with those.
            for (place, path) in laid.files.enumerated() where DocumentText.kind(of: URL(fileURLWithPath: path)) == .picture {
                laid.stamps[place] = .unfinished
            }
        } else if picturesKept {
            // Kept before the picture model read the scanned pages of PDFs: the PDFs are owed that.
            if saved.pages != true {
                let owed = Set(laid.owed)
                for (place, path) in laid.files.enumerated() where !owed.contains(place) && DocumentText.kind(of: URL(fileURLWithPath: path)) == .pdf {
                    laid.owed.append(place)
                }
            }
        }
        lock.lock()
        adopt(laid)
        state.seconds = saved.seconds
        diskSet = saved.set
        baseFileCountOnDisk = saved.files.count
        deltaRecordsOnDisk = loadedDeltaCount
        lock.unlock()
        return true
    }
}

/// Search by meaning, as the app uses it. The real one reads the user's folders; tests put a stand-in in its
/// place.
public protocol SemanticSearching: AnyObject, Sendable {
    /// The folders whose documents are indexed.
    var folders: [URL] { get }
    /// What the index holds now (the one kept on disk is taken up the first time).
    func status() async -> SemanticIndexStatus
    /// Brings the index up to date with the folders: only what is new or has changed is read, unless
    /// `fresh` asks for everything to be read anew (the first time everything is read in any case).
    func build(fresh: Bool, onProgress: @escaping @Sendable (SemanticIndexStatus) -> Void) async -> SemanticIndexStatus
    func search(_ query: String, limit: Int) async -> [SemanticMatch]
    /// What the index holds each time it changes or is being changed, also by itself (a background
    /// update, a transcript made): a page that shows results listens, to show them anew.
    func changes() -> AsyncStream<SemanticIndexStatus>
    /// Keeps the index up to date by itself from now on.
    func startWatching()
    /// Reads these folders from now on: what is in them is indexed, what is only in the folders read before
    /// is taken out of the index.
    func setFolders(_ folders: [URL])
    /// Whether pictures and films are read by what they show: as chosen with `setPictures`, or, when
    /// nothing was chosen, when the picture model is here or the disk has room to spare for it (it is then
    /// fetched once the folders hold a picture or a film).
    var readsPictures: Bool { get }
    /// Reads pictures and films by what they show from now on (the picture model is fetched when it is not
    /// here), or no longer (the model is taken off the disk again).
    func setPictures(_ wanted: Bool)
    /// A search is about to be asked for (someone is typing one): what answers it is made ready meanwhile,
    /// and kept ready. Returns at once.
    func prepareToSearch()
}

extension SemanticIndexStatus {
    /// Files still to be transcribed, of either kind.
    public var transcriptsWaiting: Int { videosWaiting + recordingsWaiting }
}

public extension SemanticSearching {
    /// A stand-in that never changes by itself.
    func changes() -> AsyncStream<SemanticIndexStatus> { AsyncStream { $0.finish() } }
    func startWatching() {}
    func setFolders(_ folders: [URL]) {}
    var readsPictures: Bool { false }
    func setPictures(_ wanted: Bool) {}
    func prepareToSearch() {}
}

/// The app's own: Apple's model, an index kept in `store`, everything on a queue of its own. Once
/// `startWatching` is called it keeps itself up to date: a few seconds after anything changes in its folders
/// it reads what is new or changed, and it transcribes films and sound recordings one at a time, so that
/// what is said in them is searched as well.
public final class LiveSemanticSearch: SemanticSearching, @unchecked Sendable {
    /// The folders read now (changed with `setFolders`).
    public var folders: [URL] { lock.withLock { chosenFolders } }
    private var chosenFolders: [URL]
    private let store: URL
    /// Where open models converted for Core ML are kept, one folder each; nil to use Apple's model only.
    private let models: URL?
    /// Fetches the search model into `models` when none is there (once per launch); nil never to fetch.
    private let download: (any SemanticModelFetching)?
    /// The model kept in a models folder, if one loads; and the model used when there is none.
    private let modelIn: @Sendable (URL) -> (any TextEmbedding)?
    private let fallback: @Sendable () -> (any TextEmbedding)?
    /// The picture model kept in a models folder, if there is one: pictures are then read by what they show.
    private let picturesIn: @Sendable (URL) -> (any PictureEmbedding)?
    /// Fetches the picture model into `models` when it is wanted and not there (once per launch); nil never
    /// to fetch.
    private let pictureDownload: (any SemanticModelFetching)?
    /// How much room is free on the disk that holds a folder, in bytes; nil when it cannot be told.
    private let freeRoom: @Sendable (URL) -> Int64?
    /// Whether pictures are read by what they show: yes or no as chosen, nil while nothing was chosen (then
    /// it goes by the room on the disk, `roomForPictures`). Guarded by `lock`, as the four below.
    private var picturesChosen: Bool?
    private var pictureFetch: Double?
    private var pictureFetchFailed = false
    /// When the last fetch ended without the model (the system's uptime), nil when none did; whether it
    /// may be tried again by itself (the connection failed or costs, not: what came was not the published
    /// file); whether it is only waiting for a connection that does not cost; how often the connection
    /// failed.
    private var pictureFetchEnded: TimeInterval?
    private var pictureFetchMayRepeat = false
    private var pictureFetchWaits = false
    private var pictureFetchFailures = 0
    /// How long after a fetch that failed the next is tried by itself: on a connection that costs (nothing
    /// was fetched, so asking again is free), and after the connection failed. After so many failures of
    /// the connection it is left until the app next starts.
    var pictureRetryOnCostly: TimeInterval = 60
    var pictureRetryAfterFailure: TimeInterval = 30 * 60
    static let mostPictureFetchFailures = 6
    /// The fetch of the picture model that is running, to give it up when pictures are chosen off.
    private var pictureFetching: Task<Void, Never>?
    /// True from the moment the box was ticked by hand until the fetch that answers it has started: that
    /// one fetch goes over any connection. Every other (when the program starts, when a fetch is tried
    /// again) stays off connections that cost, whatever was chosen on an earlier day.
    private var pictureAskedNow = false
    /// Tells when the connection changed (the Mac left a hotspot, Low Data Mode went off), while the
    /// picture model waits for one that does not cost; what it gives back ends the telling. Nil where
    /// nothing tells (tests): the fetch is then asked for again after `pictureRetryOnCostly`.
    private let connectionChanges: (@Sendable (@escaping @Sendable () -> Void) -> (@Sendable () -> Void))?
    private var connectionWatch: (@Sendable () -> Void)?
    /// Told when the Mac stops saving power or cools down: the pictures the model owes a reading get it.
    private var powerWatch: [NSObjectProtocol] = []
    /// How long after such a change the folders are looked at.
    var lookAfterPowerChange: TimeInterval = 5
    /// With at least this much room free on the disk (10 GB) the picture model is fetched without being
    /// asked for: it takes less than a tenth of that.
    public static let roomForPictures: Int64 = 10_000_000_000
    /// How far a fetch of the model is (nil when none runs), whether one was tried this launch, and
    /// whether it failed. Guarded by `lock`.
    private var downloadProgress: Double?
    private var downloadTried = false
    private var downloadFailed = false
    /// What is said in films and recordings, and who writes it out; nil for neither.
    private let transcripts: TranscriptStore?
    private let transcriber: (any MediaTranscribing)?
    /// Indexing runs at `.utility` QoS so background work never preempts interactive apps on P-cores.
    private let queue = DispatchQueue(label: "com.jacknaimer.explorer.semantic", qos: .utility)
    /// Searches run here at `.userInitiated`, beside a build rather than behind it.
    private let asking = DispatchQueue(label: "com.jacknaimer.explorer.semantic.search", qos: .userInitiated)
    /// Where the next update by itself waits for the folders to be quiet.
    private let timing = DispatchQueue(label: "com.jacknaimer.explorer.semantic.timing", qos: .utility)
    /// Guards what is below, which is read from any thread.
    private let lock = NSLock()
    /// Made on the queue, the first time anything is asked.
    private var index: SemanticIndex?
    private var triedModel = false
    /// Who is told how far a build is, by the ask that brought them.
    private var listeners: [UUID: @Sendable (SemanticIndexStatus) -> Void] = [:]
    /// Who hears every change (`changes()`).
    private var observers: [UUID: AsyncStream<SemanticIndexStatus>.Continuation] = [:]
    /// When the last build ended, by the clock that stands still while the Mac sleeps, and whether it read
    /// everything anew.
    private var lastBuildEnded: TimeInterval = 0
    private var lastBuildWasFresh = false
    private var watcher: TreeWatcher?
    /// Whether the watcher's stream is running (it cannot start while none of the folders is there).
    private var watching = false
    /// The look taken every `checkInterval` whatever the stream said.
    private var check: DispatchSourceTimer?
    private var nextUpdate: DispatchWorkItem?
    private var updating = false
    private var updateAgain = false
    private var waiting = (videos: 0, recordings: 0)
    /// How long the folders must be quiet before an update by itself (the system gathers events for two
    /// seconds before that).
    var quietTime: TimeInterval = 4
    /// The most films and recordings transcribed: those opened or changed most recently.
    var mostTranscribed = 200
    /// How often the folders are looked at whatever the system said about them: a change the stream did not
    /// report (events dropped, a folder that came back) is picked up within this, at the cost of a fraction
    /// of a second when nothing changed.
    var checkInterval: TimeInterval = 15 * 60

    /// `pictures`: whether pictures are read by what they show, as it was chosen (nil: nothing chosen, so it
    /// goes by the room on the disk); `pictureDownload` fetches the picture model when it is wanted and not
    /// in `models`.
    public convenience init(folders: [URL], store: URL, models: URL? = nil, download: (any SemanticModelFetching)? = nil,
                            transcriber: (any MediaTranscribing)? = AppleMediaTranscriber(),
                            pictures: Bool? = nil, pictureDownload: (any SemanticModelFetching)? = nil) {
        let allowPictureText = pictures != false
        self.init(folders: folders, store: store, models: models, download: download,
                  modelIn: { allowPictureText ? CoreMLTextEmbedding.preferred(in: $0) : CoreMLTextEmbedding.first(in: $0) },
                  fallback: { AppleTextEmbedding() }, transcriber: transcriber,
                  picturesIn: { CoreMLPictureEmbedding.first(in: $0) }, pictures: pictures, pictureDownload: pictureDownload,
                  connectionChanges: { LiveSemanticSearch.watchConnection($0) })
    }

    /// Calls `changed` each time the system says the Mac's connection changed, until what it returns is
    /// called.
    static func watchConnection(_ changed: @escaping @Sendable () -> Void) -> (@Sendable () -> Void) {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { _ in changed() }
        monitor.start(queue: DispatchQueue.global(qos: .utility))
        return { monitor.cancel() }
    }

    /// The room free on the disk that holds a folder: what the system counts as free for things the user
    /// asked for (what it can clear away included), or, where it does not tell that (it answers 0 to a
    /// process outside a login session, and for some disks), what is plainly free.
    static func freeRoom(at folder: URL) -> Int64? {
        var place = folder
        // (The folder may not be made yet: the nearest one above it that is there.)
        while !FileManager.default.fileExists(atPath: place.path), place.path != "/" { place = place.deletingLastPathComponent() }
        let values = try? place.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let room = values?.volumeAvailableCapacityForImportantUsage, room > 0 { return room }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }

    /// For tests: stand-ins for the models a folder holds and for Apple's model.
    init(folders: [URL], store: URL, models: URL?, download: (any SemanticModelFetching)?,
         modelIn: @escaping @Sendable (URL) -> (any TextEmbedding)?, fallback: @escaping @Sendable () -> (any TextEmbedding)?,
         transcriber: (any MediaTranscribing)?, picturesIn: @escaping @Sendable (URL) -> (any PictureEmbedding)? = { _ in nil },
         pictures: Bool? = nil, pictureDownload: (any SemanticModelFetching)? = nil,
         freeRoom: @escaping @Sendable (URL) -> Int64? = { LiveSemanticSearch.freeRoom(at: $0) },
         connectionChanges: (@Sendable (@escaping @Sendable () -> Void) -> (@Sendable () -> Void))? = nil) {
        chosenFolders = folders
        self.store = store
        self.models = models
        self.download = download
        self.modelIn = modelIn
        self.fallback = fallback
        self.picturesIn = picturesIn
        self.pictureDownload = pictureDownload
        self.freeRoom = freeRoom
        self.connectionChanges = connectionChanges
        picturesChosen = pictures
        self.transcriber = transcriber
        transcripts = transcriber == nil ? nil : TranscriptStore(file: store.appendingPathComponent("transcripts.json"))
    }

    /// For tests: how many asks are waiting on a build or running one.
    var listenerCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return listeners.count
    }

    /// For tests: the same service over an index that is given (with a stand-in for the model), and with
    /// the transcripts that index reads and a stand-in for the transcriber.
    init(folders: [URL], index: SemanticIndex, transcripts: TranscriptStore? = nil, transcriber: (any MediaTranscribing)? = nil) {
        chosenFolders = folders
        store = folders.first ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        models = nil
        download = nil
        modelIn = { _ in nil }
        fallback = { nil }
        picturesIn = { _ in nil }
        pictureDownload = nil
        freeRoom = { _ in nil }
        connectionChanges = nil
        self.transcripts = transcripts
        self.transcriber = transcriber
        self.index = index
        triedModel = true
    }

    /// The index, with what is kept on disk taken up. Nil while the search model is being fetched, and when
    /// Apple's model is not on this Mac either. (On the queue.)
    private func ready() -> SemanticIndex? {
        lock.lock()
        let known = index
        let tried = triedModel
        let fetching = downloadProgress != nil
        let fetchedOnce = downloadTried
        lock.unlock()
        if let known { return known }
        guard !tried, !fetching else { return nil }
        // The model trained for search when its files are here; fetched (once a launch) when they are not;
        // Apple's general one when it could not be.
        if let models, let model = modelIn(models) { return adopt(model) }
        if let models, let download, !fetchedOnce {
            fetch(download, into: models)
            return nil
        }
        guard let general = fallback() else {
            lock.withLock { triedModel = true }
            return nil
        }
        return adopt(general)
    }

    private func adopt(_ embedding: any TextEmbedding) -> SemanticIndex {
        // (What a fetch that was cut off left behind in the models folder goes.)
        if let models { SemanticModelDownload.removeLeftovers(in: models) }
        // The picture model that is here is used unless pictures were chosen not to be read that way.
        // When text search already loaded EmbeddingGemma 2 (`CoreMLGemmaTextEmbedding`), reuse that exact
        // instance so `text.mlmodelc` is never loaded twice.
        let here: (any PictureEmbedding)?
        if lock.withLock({ picturesChosen }) == false {
            here = nil
        } else if let gemma = embedding as? CoreMLGemmaTextEmbedding {
            here = gemma.backing
        } else {
            here = models.flatMap(picturesIn)
        }
        let made = SemanticIndex(embedding: embedding, folder: store, transcripts: transcripts, pictures: here)
        made.load()
        lock.withLock {
            index = made
            triedModel = true
        }
        settlePictures(for: made, here: here)
        return made
    }

    // MARK: Pictures by what they show

    public var readsPictures: Bool {
        lock.lock()
        let chosen = picturesChosen
        let inUse = index?.pictureModel != nil || pictureFetch != nil
        lock.unlock()
        if let chosen { return chosen }
        if inUse { return true }
        guard let models else { return false }
        if Self.holdsPictureModel(models) { return true }
        return pictureDownload != nil && (freeRoom(models) ?? 0) >= Self.roomForPictures
    }

    public func setPictures(_ wanted: Bool) {
        let (running, watch) = lock.withLock { () -> (Task<Void, Never>?, (@Sendable () -> Void)?) in
            picturesChosen = wanted
            // Asked for by hand: a fetch that failed earlier is tried again, now and over any connection.
            pictureAskedNow = wanted
            pictureFetchEnded = nil
            pictureFetchMayRepeat = false
            pictureFetchWaits = false
            pictureFetchFailures = 0
            pictureFetchFailed = false
            defer { connectionWatch = nil }
            return (wanted ? nil : pictureFetching, connectionWatch)
        }
        // No longer wanted: a fetch on its way is given up.
        running?.cancel()
        watch?()
        queue.async { [self] in
            guard let index = lock.withLock({ index }) else { return }
            settlePictures(for: index)
            tell(told(index.status))
            scheduleUpdate(after: 1)
        }
    }

    /// Brings the picture model in line with what is wanted (on the queue, between builds). Chosen off:
    /// none is used, and the one on the disk is taken off it. Otherwise the one on the disk is used. When
    /// there is none it is fetched: when it was chosen, or, with nothing chosen, when the disk has room to
    /// spare and the index holds a picture or a film to read with it. A model that has just been fetched
    /// is put to use once its part that reads a question is ready (`prepare`). Only the fetch that answers the box
    /// being ticked goes over any connection; every other stays off connections that cost
    /// (`SemanticModelFetching.sparing`). A fetch that the connection failed is tried again by itself after
    /// a while, and one refused on a costly connection when the connection changes.
    /// `here`: the model already found in the models folder, when the caller looked.
    private func settlePictures(for index: SemanticIndex, here: (any PictureEmbedding)? = nil) {
        guard let models else { return }
        lock.lock()
        let chosen = picturesChosen
        let fetching = pictureFetch != nil
        // (The tick is answered here and now, by a fetch or by the model being found: it does not stand
        // for a fetch that starts on some later day.)
        let askedNow = pictureAskedNow
        pictureAskedNow = false
        // A fetch that ended without the model is tried again by itself after a while, when it was the
        // connection that failed or cost.
        var tried = false
        if let ended = pictureFetchEnded {
            let wait = pictureFetchWaits ? pictureRetryOnCostly : pictureRetryAfterFailure
            tried = !pictureFetchMayRepeat || pictureFetchFailures >= Self.mostPictureFetchFailures
                || ProcessInfo.processInfo.systemUptime - ended < wait
        }
        lock.unlock()
        if chosen == false {
            index.use(pictures: nil)
            Self.removePictureModels(in: models)
            // (And what a fetch that did not end kept of it.)
            pictureDownload?.forget(in: models)
            return
        }
        guard index.pictureModel == nil else { return }
        // (While a fetch is on its way, the model it has put in place is taken up by that fetch, once the
        // part that reads a question is ready: not by a look that happens by in the meantime.)
        if here == nil, fetching { return }
        if let model = here ?? picturesIn(models) {
            index.use(pictures: model)
            endWatchingTheConnection()
            // (One that came in by another way than this fetch, another copy of the program's say: the
            // pictures are read with it now, not at the next look.)
            if here == nil { scheduleUpdate(after: 1) }
            return
        }
        guard let pictureDownload, !fetching, !tried else { return }
        guard chosen == true || ((freeRoom(models) ?? 0) >= Self.roomForPictures && index.holdsPicturesOrFilms) else { return }
        lock.withLock { pictureFetch = 0 }
        let fetch = askedNow ? pictureDownload : pictureDownload.sparing
        let picturesIn = self.picturesIn
        let task = Task.detached(priority: .utility) { [self] in
            var failure: (any Error)?
            var arrived: (any PictureEmbedding)?
            do {
                try await fetch.install(into: models) { [weak self] fraction in self?.fetchedPictures(fraction) }
                // (What is in place must be a model that can be read: a folder that is not would be fetched
                // for again and again.)
                arrived = picturesIn(models)
                if arrived == nil { failure = SemanticModelDownload.Failure.unpack }
            } catch {
                failure = error
            }
            // The part that reads a question is made ready before the model is put to use. The first time
            // ever the system takes some ten seconds over that, and several times as long while the parts
            // that read pictures are made ready beside it (measured: 40 s): a search made in that time
            // waited for it. Until it is ready the searches go on without the model, as before it came.
            if let model = arrived, !Task.isCancelled {
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                    DispatchQueue.global(qos: .utility).async {
                        model.prepare()
                        done.resume()
                    }
                }
            }
            let ready = arrived
            let fetched = failure == nil
            // Given up because it was chosen off meanwhile: that is no failure, and no try either.
            let givenUp = !fetched && Task.isCancelled
            let why = failure as? SemanticModelDownload.Failure
            let again: TimeInterval? = lock.withLock {
                pictureFetch = nil
                pictureFetching = nil
                pictureFetchEnded = fetched || givenUp ? nil : ProcessInfo.processInfo.systemUptime
                // On a connection that costs nothing was fetched: that is waiting, not failing.
                pictureFetchWaits = !fetched && !givenUp && why == .costly
                pictureFetchFailed = !fetched && !givenUp && why != .costly
                if case .download = why {
                    pictureFetchMayRepeat = true
                    pictureFetchFailures += 1
                } else {
                    pictureFetchMayRepeat = why == .costly
                }
                guard pictureFetchMayRepeat, pictureFetchFailures < Self.mostPictureFetchFailures else { return nil }
                return pictureFetchWaits ? pictureRetryOnCostly : pictureRetryAfterFailure
            }
            await onQueue { [self] in
                // (Chosen off while the model was on its way: it goes again. Given up and asked for again
                // before the fetch had stopped: it is fetched anew.)
                if fetched || givenUp { settlePictures(for: index, here: ready) }
                tell(told(index.status))
            }
            if let again { settlePicturesAgain(after: again, waitingForTheConnection: why == .costly) }
            guard fetched else { return }
            scheduleUpdate(after: 1)
        }
        lock.withLock { if pictureFetch != nil { pictureFetching = task } }
    }

    /// Asks for the picture model again by itself: after the wait that follows a fetch the connection
    /// failed; and, for one refused on a costly connection, as soon as the system says the connection
    /// changed (where nothing tells that, after its own wait).
    private func settlePicturesAgain(after wait: TimeInterval, waitingForTheConnection: Bool) {
        let settle: @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            self.queue.async { [weak self] in
                guard let self, let index = self.lock.withLock({ self.index }) else { return }
                self.settlePictures(for: index)
                self.tell(self.told(index.status))
            }
        }
        guard waitingForTheConnection, let connectionChanges else {
            timing.asyncAfter(deadline: .now() + wait + 0.05) { settle() }
            return
        }
        let watching = lock.withLock { connectionWatch != nil }
        guard !watching else { return }
        let end = connectionChanges { [weak self] in
            guard let self else { return }
            // (A change is reason to ask at once, whatever the wait since the last refusal.)
            let waits = self.lock.withLock { () -> Bool in
                if self.pictureFetchWaits { self.pictureFetchEnded = 0 }
                return self.pictureFetchWaits
            }
            if waits { settle() }
        }
        let late = lock.withLock { () -> Bool in
            guard connectionWatch == nil else { return true }
            connectionWatch = end
            return false
        }
        if late { end() }
    }

    /// The connection no longer needs watching: the model is here, or no longer wanted.
    private func endWatchingTheConnection() {
        let watch = lock.withLock { () -> (@Sendable () -> Void)? in
            defer { connectionWatch = nil }
            return connectionWatch
        }
        watch?()
    }

    /// Notes how far the picture model's fetch is, telling listeners at each whole percent.
    private func fetchedPictures(_ fraction: Double) {
        let changed: Bool = lock.withLock {
            guard let before = pictureFetch else { return false }
            pictureFetch = fraction
            return Int(fraction * 100) != Int(before * 100)
        }
        if changed, let index = lock.withLock({ index }) { tell(told(index.status)) }
    }

    /// The folders in a models folder that hold a picture model: the ones with its description
    /// (`picture.json`).
    private static func pictureModelFolders(in models: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: models, includingPropertiesForKeys: nil)) ?? [])
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("picture.json").path) }
    }

    /// Whether a models folder holds a picture model (told without loading it).
    static func holdsPictureModel(_ models: URL) -> Bool { !pictureModelFolders(in: models).isEmpty }

    /// Takes the picture models off the disk.
    static func removePictureModels(in models: URL) {
        for folder in pictureModelFolders(in: models) { try? FileManager.default.removeItem(at: folder) }
    }

    /// What is said while there is no index: how far the model's fetch is, or that there is no model.
    private func notReady() -> SemanticIndexStatus {
        var none = SemanticIndexStatus()
        if let fraction = lock.withLock({ downloadProgress }) {
            none.modelDownload = fraction
        } else {
            none.modelAvailable = false
        }
        return told(none)
    }

    /// Fetches the search model, telling everyone who listens how far it is, then makes the index with it
    /// (or with Apple's model when it could not be fetched).
    private func fetch(_ download: any SemanticModelFetching, into models: URL) {
        lock.withLock {
            downloadProgress = 0
            downloadTried = true
        }
        tell(notReady())
        Task.detached { [self] in
            var failed = false
            do {
                try await download.install(into: models) { [weak self] fraction in self?.fetched(fraction) }
            } catch {
                failed = true
            }
            lock.withLock {
                downloadProgress = nil
                downloadFailed = failed
            }
            _ = await build(fresh: false) { _ in }
        }
    }

    /// Notes how far the fetch is, telling listeners at each whole percent.
    private func fetched(_ fraction: Double) {
        let changed: Bool = lock.withLock {
            guard let before = downloadProgress else { return false }
            downloadProgress = fraction
            return Int(fraction * 100) != Int(before * 100)
        }
        if changed { tell(notReady()) }
    }

    private func onQueue<Result: Sendable>(_ work: @escaping @Sendable () -> Result) async -> Result {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    /// The index's own state with what the service adds: the films and recordings still to be transcribed.
    private func told(_ status: SemanticIndexStatus) -> SemanticIndexStatus {
        var told = status
        lock.lock()
        (told.videosWaiting, told.recordingsWaiting) = waiting
        told.modelDownloadFailed = downloadFailed
        told.pictureModelDownload = pictureFetch
        told.pictureModelDownloadFailed = pictureFetchFailed
        told.pictureModelWaits = pictureFetchWaits
        lock.unlock()
        return told
    }

    /// Tells everyone who listens (`changes()`).
    private func tell(_ status: SemanticIndexStatus) {
        lock.lock()
        let hearing = Array(observers.values)
        lock.unlock()
        for observer in hearing { observer.yield(status) }
    }

    /// What the index holds, at once: while a build runs this says so and how far it is.
    /// (The part of the picture model that reads a question is let go when no one has asked for a while, and
    /// takes a few seconds to load again: it loads while the question is typed.)
    public func prepareToSearch() {
        guard let known = lock.withLock({ index }) else { return }
        asking.async { known.prepareToSearch() }
    }

    public func status() async -> SemanticIndexStatus {
        let known = lock.withLock { index }
        // Whoever asks what the index holds is about to search it (the page asks when it is shown).
        if let known { asking.async { known.prepareToSearch() } }
        if let known { return told(known.status) }
        return await onQueue { [self] in
            guard let index = ready() else { return notReady() }
            return told(index.status)
        }
    }

    /// Makes the index anew, or joins the build that is running: whoever asks while one runs hears how far
    /// it is and gets its result, and no second build follows it. (Two copies of the page each started one,
    /// one after the other.) Reading everything anew (`fresh`) also tries again the films and
    /// recordings whose transcript could not be made. (The app reads anew only when the kept index does not
    /// fit; there is no button for it.)
    public func build(fresh: Bool, onProgress: @escaping @Sendable (SemanticIndexStatus) -> Void) async -> SemanticIndexStatus {
        if fresh, let transcripts {
            transcripts.forgetFailures()
        }
        let done = await read(fresh: fresh, onProgress: onProgress)
        if fresh, transcriber != nil { scheduleUpdate(after: 1) }
        return done
    }

    private func read(fresh: Bool, onProgress: @escaping @Sendable (SemanticIndexStatus) -> Void) async -> SemanticIndexStatus {
        let folders = self.folders
        let asked = ProcessInfo.processInfo.systemUptime
        let key = UUID()
        lock.withLock { listeners[key] = onProgress }
        let done = await onQueue { [self] in
            defer {
                lock.lock()
                listeners[key] = nil
                lock.unlock()
            }
            guard let index = ready() else { return notReady() }
            // A build that ended after this was asked for is the one that was waited for, unless this asks
            // for everything to be read anew and that one only read what had changed (found in review,
            // 2026-11-27).
            lock.lock()
            let ended = lastBuildEnded
            let endedFresh = lastBuildWasFresh
            lock.unlock()
            if ended > asked, endedFresh || !fresh { return told(index.status) }
            let done = index.build(roots: folders, fresh: fresh) { [self] progress in
                let progress = told(progress)
                lock.lock()
                let hearing = Array(listeners.values)
                lock.unlock()
                for listener in hearing { listener(progress) }
                tell(progress)
            }
            lock.lock()
            lastBuildEnded = ProcessInfo.processInfo.systemUptime
            lastBuildWasFresh = fresh
            lock.unlock()
            // (The folders may hold pictures now that nothing was fetched for before.)
            settlePictures(for: index)
            return told(done)
        }
        tell(done)
        return done
    }

    /// Searches what the index holds now. It does not wait for a build that is running: until the build
    /// is done the index it replaces answers.
    public func search(_ query: String, limit: Int) async -> [SemanticMatch] {
        let known = lock.withLock { index }
        guard let known else { return await onQueue { [self] in ready()?.search(query, limit: limit) ?? [] } }
        return await withCheckedContinuation { continuation in
            asking.async { continuation.resume(returning: known.search(query, limit: limit)) }
        }
    }

    // MARK: Keeping itself up to date

    public func changes() -> AsyncStream<SemanticIndexStatus> {
        let (stream, continuation) = AsyncStream.makeStream(of: SemanticIndexStatus.self, bufferingPolicy: .bufferingNewest(1))
        let key = UUID()
        lock.withLock { observers[key] = continuation }
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            self.lock.withLock { self.observers[key] = nil }
        }
        return stream
    }

    /// Watches the folders from now on, looks at them `firstLookAfter` seconds from now (what changed while
    /// Explorer was not running) and every `checkInterval` after that, and tries again the films and
    /// recordings whose transcript could not be made the last time Explorer ran.
    public func startWatching() {
        startWatching(firstLookAfter: 15)
    }

    func startWatching(firstLookAfter delay: TimeInterval) {
        let folders = self.folders
        lock.lock()
        guard watcher == nil else {
            lock.unlock()
            return
        }
        let made = TreeWatcher(folders: folders) { [weak self] paths in
            guard let self, paths.contains(where: { TreeWatcher.matters($0, under: folders) }) else { return }
            self.scheduleUpdate(after: self.quietTime)
        }
        watcher = made
        let timer = DispatchSource.makeTimerSource(queue: timing)
        // (Leeway lets the system fold the look in with other work; a tenth of the interval, at most 30 s.)
        timer.schedule(deadline: .now() + checkInterval, repeating: checkInterval,
                       leeway: .milliseconds(Int(min(30, checkInterval / 10) * 1000)))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.keepWatching()
            // At once, not after a quiet time: this is no change being written. (One update at a time; one
            // asked for while another runs follows it.)
            Task.detached(priority: .utility) { await self.update() }
        }
        check = timer
        // When the Mac stops saving power or cools down, the pictures and films that waited for the picture
        // model are read by it (the look finds them owed).
        let look: @Sendable (Notification) -> Void = { [weak self] _ in
            guard let self else { return }
            self.scheduleUpdate(after: self.lookAfterPowerChange)
        }
        powerWatch = [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification].map {
            NotificationCenter.default.addObserver(forName: $0, object: nil, queue: nil, using: look)
        }
        lock.unlock()
        transcripts?.forgetFailures()
        keepWatching()
        timer.resume()
        scheduleUpdate(after: delay)
    }

    /// Starts the watcher's stream when it is not running (it could not start while none of the folders was
    /// there, at login say).
    private func keepWatching() {
        let (running, started) = lock.withLock { (watcher, watching) }
        guard let running, !started, running.start() else { return }
        lock.withLock { watching = true }
    }

    /// Reads these folders from now on. While it keeps itself up to date it watches them instead of the
    /// others; either way the index is brought up to date with them a moment later.
    public func setFolders(_ folders: [URL]) {
        let watched = lock.withLock { () -> Bool? in
            guard chosenFolders != folders else { return nil }
            chosenFolders = folders
            return watcher != nil
        }
        guard let watched else { return }
        if watched {
            stopWatching()
            startWatching(firstLookAfter: 1)
        } else {
            scheduleUpdate(after: 1)
        }
    }

    /// Stops watching (tests; the app watches for as long as it runs).
    func stopWatching() {
        lock.lock()
        let running = watcher
        watcher = nil
        watching = false
        nextUpdate?.cancel()
        nextUpdate = nil
        check?.cancel()
        check = nil
        let watches = powerWatch
        powerWatch = []
        lock.unlock()
        watches.forEach { NotificationCenter.default.removeObserver($0) }
        running?.stop()
    }

    /// An update by itself `seconds` from now, unless another change comes first (then from that one).
    func scheduleUpdate(after seconds: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            Task.detached(priority: .utility) { await self.update() }
        }
        lock.lock()
        nextUpdate?.cancel()
        nextUpdate = work
        lock.unlock()
        timing.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Cooldown before another automatic update runs after a build hit its time or thermal budget,
    /// preventing back-to-back 10-minute indexing marathons during active coding or file churn.
    var budgetCooldown: TimeInterval = 60

    /// Brings everything up to date by itself: what is new or changed is read (films and recordings by
    /// their names until they are transcribed), then the films and recordings not yet transcribed are,
    /// one at a time, and read again with what is said in them. One update at a time: one asked for while
    /// another runs follows it.
    func update() async {
        let joined = lock.withLock { () -> Bool in
            if updating {
                updateAgain = true
                return true
            }
            updating = true
            return false
        }
        if joined { return }
        while true {
            let done = await read(fresh: false) { _ in }
            let hitBudget = done.filesFound > 0 && done.filesRead < done.filesFound
            if !hitBudget, await transcribeWaiting() > 0 {
                _ = await read(fresh: false) { _ in }
            }
            let again = lock.withLock { () -> Bool in
                let again = updateAgain
                updateAgain = false
                if !again || hitBudget { updating = false }
                return again
            }
            if !again { return }
            if hitBudget {
                scheduleUpdate(after: budgetCooldown)
                return
            }
        }
    }

    /// Transcribes the films and recordings in the folders that have no transcript yet (or have changed
    /// since), saying how many are left as it goes. Returns how many it made.
    private func transcribeWaiting() async -> Int {
        guard let transcriber, let transcripts else { return 0 }
        let folders = self.folders
        let limit = mostTranscribed
        let index = lock.withLock { self.index }
        let waitingFiles = await Task.detached(priority: .utility) { () -> [URL] in
            transcripts.forgetMissing()
            // (As the index orders them: by Spotlight's last answer when it gives none in time.)
            let opened = index?.openedDates(under: folders) ?? DocumentText.lastOpenedDates(under: folders)
            // Only the films and recordings opened or changed most recently are transcribed, newest first: a
            // library of thousands would keep the Mac busy for days. The others are found by their names.
            let media = DocumentText.documents(under: folders).filter { DocumentText.kind(of: $0) == .media && !DocumentText.isElsewhere($0) }
            let recent = DocumentText.newestFirst(media.map { ($0, SemanticIndex.Stamp.of($0)) }, opened: opened)
            return recent.prefix(limit).map(\.url).filter { transcripts.text(for: $0) == nil }
        }.value
        guard !waitingFiles.isEmpty else { return 0 }
        func count(_ files: [URL]) -> (videos: Int, recordings: Int) {
            let videos = files.filter { DocumentText.movieEndings.contains($0.pathExtension.lowercased()) }.count
            return (videos, files.count - videos)
        }
        var left = waitingFiles
        var made = 0
        while !left.isEmpty {
            let counted = count(left)
            lock.withLock { waiting = (counted.videos, counted.recordings) }
            if let index = lock.withLock({ index }) { tell(told(index.status)) }
            let url = left.removeFirst()
            let said = await transcriber.transcript(of: url)
            transcripts.save(said ?? "", for: url, failed: said == nil)
            made += 1
        }
        lock.withLock { waiting = (0, 0) }
        return made
    }
}
