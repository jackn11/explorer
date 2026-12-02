import AVFoundation
import Accelerate
import CoreGraphics
import CoreML
import Foundation
import ImageIO

/// Turns pictures, and the words someone asks for, into lists of numbers of one kind, such that a picture
/// lies close to words that say what it shows. Search by meaning uses it beside the text model: a photo is
/// then found by what is in it, not only by the words written on it.
public protocol PictureEmbedding: Sendable {
    /// The model's name: pictures indexed with one model are not searched with another.
    var name: String { get }
    var dimension: Int { get }
    /// How this model's closeness reads beside the text model's scores: a picture at `close` shows about as
    /// well what was asked as a passage at the text model's own mark for a close match, and each step of
    /// closeness above or below it counts `scale` times as much on that scale. Nil when not measured: the
    /// closeness is then taken as it is.
    var close: Float? { get }
    var scale: Float { get }
    /// Nil when the picture cannot be read or is too small to show anything.
    func vector(forPictureAt url: URL) -> [Float]?
    /// The same for a picture that is in memory already (a frame of a film).
    func vector(forPicture image: CGImage) -> [Float]?
    /// The same, telling a picture there is nothing to read of from one the model could not be run on
    /// this time (which is then tried again later).
    func reading(ofPictureAt url: URL) -> PictureReading
    func reading(ofPicture image: CGImage) -> PictureReading
    /// The words asked for, as a point among the pictures. Nil when the text gives nothing.
    func vector(forWords text: String) -> [Float]?
    /// Gets ready to be asked for words, so that the first search does not wait for the model to load.
    func prepare()
}

public extension PictureEmbedding {
    func prepare() {}
    func reading(ofPictureAt url: URL) -> PictureReading { vector(forPictureAt: url).map { .shown($0) } ?? .nothing }
    func reading(ofPicture image: CGImage) -> PictureReading { vector(forPicture: image).map { .shown($0) } ?? .nothing }
}

/// What reading a picture with the picture model gave.
public enum PictureReading: Sendable, Equatable {
    /// The picture as a point among the pictures.
    case shown([Float])
    /// The picture cannot be read, or is too small to show anything: there is nothing to try again.
    case nothing
    /// The model could not be run on it this time (a part of it did not load, the system refused): the
    /// picture is owed a reading.
    case failed
}

/// The size a picture is brought to before the model sees it.
public enum PictureSizing {
    /// A side of a patch, and how many patches along each side make one of the model's pieces.
    public static let patch = 16
    public static let pooling = 3

    /// The model's own rule: the picture fills as many of `budget` pieces as its shape lets it (each piece
    /// is 3 by 3 patches of 16 points), its shape kept, each side rounded down to a whole number of pieces.
    /// A picture shorter than this on its longer side is an icon, a button or a rule: it is not read by what
    /// it shows (a folder of a program's artwork holds thousands of them).
    public static let smallestWorthReading = 200

    /// Nil for a picture with no area, or one so long and thin that no piece fits.
    public static func target(height: Int, width: Int, budget: Int) -> (height: Int, width: Int)? {
        guard height > 0, width > 0, budget > 0 else { return nil }
        let side = patch * pooling
        let mostPatches = budget * pooling * pooling
        let factor = (Double(mostPatches * patch * patch) / (Double(height) * Double(width))).squareRoot()
        var high = Int((factor * Double(height) / Double(side)).rounded(.down)) * side
        var wide = Int((factor * Double(width) / Double(side)).rounded(.down)) * side
        if high == 0, wide == 0 { return nil }
        let longest = (mostPatches / (pooling * pooling)) * side
        if high == 0 {
            high = side
            wide = min((width / height) * side, longest)
        } else if wide == 0 {
            wide = side
            high = min((height / width) * side, longest)
        }
        return high > 0 && wide > 0 ? (high, wide) : nil
    }
}

/// An open picture-and-text model run with Apple's Core ML: EmbeddingGemma 2's text and picture parts,
/// converted once (`scripts/semantic/convert_pictures.py`) and kept in a folder with the model's vocabulary
/// and a small description. A picture is cut into patches, the picture part turns them into pieces of the
/// kind the text part reads, and the text part makes one vector of them; words go through the text part
/// alone. Words are cut into the model's pieces by Explorer's own `PairMergeTokenizer`.
public final class CoreMLPictureEmbedding: PictureEmbedding, @unchecked Sendable {
    /// What `picture.json` in the model's folder says.
    struct Info: Codable {
        var name: String
        var dimension: Int
        /// How many numbers one of the text part's pieces is.
        var width: Int
        /// What a row of the piece table is multiplied by.
        var scale: Float
        /// How many rows the piece table has.
        var pieces: Int
        /// The lengths the converted text part takes; a text is padded up to the next one.
        var sizes: [Int]
        /// What the model wants in front of what is being looked for.
        var queryPrefix: String
        /// The pieces that stand before and after a picture's own.
        var pictureOpens: Int32
        var pictureCloses: Int32
        /// For each number of pieces a picture may take: how many patches the converted picture part reads.
        var budgets: [String: Int]
        /// The number of pieces used for a picture, and for a picture out of a film (fewer: a film gives
        /// several, and one of them seldom has small things to make out).
        var budget: Int
        var frameBudget: Int?
        /// See `PictureEmbedding.close` and `scale`, measured for this model.
        var close: Float?
        var closeScale: Float?
    }

    public let name: String
    public let dimension: Int
    public let close: Float?
    public let scale: Float
    private let info: Info
    private let folder: URL
    private let tokenizer: PairMergeTokenizer
    /// The piece table: `pieces` rows of `width` numbers, each kept as the upper half of a 32-bit float.
    private let table: Data
    /// Where a patch stands, as the picture part wants it told: a row for each place along, then for each
    /// place down (1,024 of either), each as long as a patch has numbers.
    private let positions: [Float]
    /// The models are loaded when first needed (the text part once for each length), and each is used
    /// from one thread at a time. A part not used for a while is let go again, so that an app that runs all
    /// day does not hold a model it used once: the picture part soon after the last picture was read, the
    /// text part later (a search should not wait for it to load again a minute after the last one).
    private let loading = NSLock()
    private var textParts: [Int: MLModel] = [:]
    /// The picture part, by how many pieces it gives a picture.
    private var pictureParts: [Int: MLModel] = [:]
    private let textGate = NSLock()
    private let pictureGate = NSLock()
    /// Reusable per-length Core ML input buffers for `text.mlmodelc`, guarded by `textGate`.
    /// Eliminates multi-megabyte `[Float]` + `MLMultiArray` allocations on every passage embedding.
    private final class TextBuffers {
        let inputsEmbeds: MLMultiArray
        let embedsType: MLMultiArrayDataType
        let attentionMask: MLMultiArray
        let maskType: MLMultiArrayDataType
        let provider: MLDictionaryFeatureProvider
        var scratchRow: [Float]

        init?(length: Int, width: Int, for model: MLModel) {
            let embedsType = model.modelDescription.inputDescriptionsByName["inputs_embeds"]?.multiArrayConstraint?.dataType ?? .float32
            let maskType = model.modelDescription.inputDescriptionsByName["attention_mask"]?.multiArrayConstraint?.dataType ?? .float32
            guard embedsType == .float16 || embedsType == .float32,
                  maskType == .float16 || maskType == .float32 || maskType == .int32,
                  let inputsEmbeds = try? MLMultiArray(shape: [1, NSNumber(value: length), NSNumber(value: width)], dataType: embedsType),
                  let attentionMask = try? MLMultiArray(shape: [1, NSNumber(value: length)], dataType: maskType),
                  inputsEmbeds.strides.count == 3,
                  inputsEmbeds.strides[2].intValue == 1,
                  inputsEmbeds.strides[1].intValue == width,
                  attentionMask.strides.count == 2,
                  attentionMask.strides[1].intValue == 1,
                  let provider = try? MLDictionaryFeatureProvider(dictionary: ["inputs_embeds": inputsEmbeds, "attention_mask": attentionMask])
            else { return nil }
            self.inputsEmbeds = inputsEmbeds
            self.embedsType = embedsType
            self.attentionMask = attentionMask
            self.maskType = maskType
            self.provider = provider
            self.scratchRow = [Float](repeating: 0, count: width)
        }
    }
    private var textBuffers: [Int: TextBuffers] = [:]
    /// A gate for each part while it is loaded, by the part's name. (Guarded by `loading`.)
    private var gates: [String: NSLock] = [:]
    /// When each length of the text part was last used, and whether for a picture.
    private var textLastUsed: [Int: (at: TimeInterval, forPicture: Bool)] = [:]
    private var pictureLastUsed: TimeInterval = 0
    private var lettingGo: DispatchSourceTimer?
    /// How long a part stays loaded after its last use: what words are read with, and what pictures are.
    var wordsIdleTime: TimeInterval = 600
    var pictureIdleTime: TimeInterval = 60
    /// Words are read at no shorter a length than this: one length of the text part then serves nearly
    /// every search, where each length loaded is the model in memory once more.
    static let shortestForWords = 64

    static let positionsAlong = 1024

    /// Nil when the folder does not hold a model that can be read: `picture.json`, `tokenizer.bin`,
    /// `tokens.bf16`, `positions.f16` and the compiled models `text.mlmodelc` and `vision.mlmodelc`.
    public init?(folder: URL) {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("picture.json")),
              let said = try? JSONDecoder().decode(Info.self, from: data),
              said.width > 0, said.dimension > 0, said.budgets[String(said.budget)] != nil, !said.sizes.isEmpty,
              let tokenizer = PairMergeTokenizer(file: folder.appendingPathComponent("tokenizer.bin")),
              let table = try? Data(contentsOf: folder.appendingPathComponent("tokens.bf16"), options: .alwaysMapped),
              table.count >= said.pieces * said.width * 2,
              let placed = try? Data(contentsOf: folder.appendingPathComponent("positions.f16")),
              placed.count >= 2 * Self.positionsAlong * PictureSizing.patch * PictureSizing.patch * 3 * 2,
              FileManager.default.fileExists(atPath: folder.appendingPathComponent("text.mlmodelc").path),
              FileManager.default.fileExists(atPath: folder.appendingPathComponent("vision.mlmodelc").path) else { return nil }
        var info = said
        // (A benchmark can ask for another number of pieces with EXPLORER_PICTURE_PIECES.)
        if let asked = ProcessInfo.processInfo.environment["EXPLORER_PICTURE_PIECES"].flatMap({ Int($0) }), info.budgets[String(asked)] != nil { info.budget = asked }
        if let asked = ProcessInfo.processInfo.environment["EXPLORER_FRAME_PIECES"].flatMap({ Int($0) }), info.budgets[String(asked)] != nil { info.frameBudget = asked }
        self.info = info
        self.folder = folder
        self.tokenizer = tokenizer
        self.table = table
        positions = Self.floats(fromHalves: placed)
        name = info.name
        dimension = info.dimension
        close = info.close
        scale = info.closeScale ?? 1
    }

    deinit {
        lettingGo?.cancel()
    }

    /// The models kept under a folder (one folder each), the first that is a picture model. Nil when there
    /// is none.
    public static func first(in folder: URL) -> CoreMLPictureEmbedding? {
        let found = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for candidate in found.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            if let model = CoreMLPictureEmbedding(folder: candidate) { return model }
        }
        return nil
    }

    /// What the models run on: the neural engine. Measured on an M4 with 24 GB, a picture takes 0.16 s there
    /// and a question 5 ms, a part loads in under a second, 0.19 GB is held at most while pictures are read,
    /// and the processor stays nearly idle. On the processor alone a picture takes 0.4 s and a question
    /// 20 ms, with a part loading in four to six seconds; on the graphics processor a picture takes 0.29 s,
    /// but 1.4 GB is held while pictures are read and some 0.65 GB of it stays for as long as the program
    /// runs. A Mac without a neural engine runs them on the processor. A benchmark can ask for another with
    /// EXPLORER_PICTURE_UNITS (gpu, all, cpu, ane).
    static var computeUnits: MLComputeUnits {
        switch ProcessInfo.processInfo.environment["EXPLORER_PICTURE_UNITS"] {
        case "gpu": return .cpuAndGPU
        case "all": return .all
        case "cpu": return .cpuOnly
        default: return .cpuAndNeuralEngine
        }
    }

    /// A load that took longer than this was the system making the part ready for the neural engine.
    static let longLoad: TimeInterval = 5

    /// Loads one part. The first time ever (after the download, or after the system was updated) the
    /// system makes it ready for the neural engine, which takes from ten seconds to half a minute, and what
    /// that first load gives runs slower than what every later load gives (a picture in 0.19 s to 0.6 s
    /// instead of 0.15 s, a question in 15 to 35 ms instead of 5): so a load that took long is let go and
    /// done once more, which then takes under a second.
    private func part(_ file: String, function: String) -> MLModel? {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = Self.computeUnits
        configuration.functionName = function
        let url = folder.appendingPathComponent(file, isDirectory: true)
        let onEngine = configuration.computeUnits == .cpuAndNeuralEngine || configuration.computeUnits == .all
        do {
            let started = ProcessInfo.processInfo.systemUptime
            let first = try MLModel(contentsOf: url, configuration: configuration)
            guard onEngine, ProcessInfo.processInfo.systemUptime - started > Self.longLoad else { return first }
        } catch {
            return nil
        }
        return try? MLModel(contentsOf: url, configuration: configuration)
    }

    /// The part by that name, loaded when it is not. One part is loaded at a time under a gate of its own,
    /// so that a part that takes long (the first time ever) holds up nobody who wants another.
    private func loaded(_ name: String, known: () -> MLModel?, keep: (MLModel) -> Void, make: () -> MLModel?) -> MLModel? {
        loading.lock()
        if let known = known() {
            loading.unlock()
            return known
        }
        let gate = gates[name] ?? NSLock()
        gates[name] = gate
        loading.unlock()
        gate.lock()
        defer { gate.unlock() }
        // (Someone else may have loaded it while this waited at the gate.)
        if let known = loading.withLock(known) { return known }
        guard let made = make() else { return nil }
        loading.withLock {
            keep(made)
            // (The watch may have ended while a long load ran, with nothing loaded to watch.)
            watchForIdleParts()
        }
        return made
    }

    private func textPart(length: Int, forPicture: Bool) -> MLModel? {
        loading.lock()
        // A length that words use stays for as long as words do, whoever used it last.
        let wordsUseIt = textLastUsed[length].map { !$0.forPicture } ?? false
        textLastUsed[length] = (ProcessInfo.processInfo.systemUptime, forPicture && !wordsUseIt)
        watchForIdleParts()
        loading.unlock()
        return loaded("embed_\(length)", known: { textParts[length] }, keep: { textParts[length] = $0 },
                      make: { part("text.mlmodelc", function: "embed_\(length)") })
    }

    private func picturePart(pieces: Int) -> MLModel? {
        loading.lock()
        pictureLastUsed = ProcessInfo.processInfo.systemUptime
        watchForIdleParts()
        loading.unlock()
        return loaded("vision_\(pieces)", known: { pictureParts[pieces] }, keep: { pictureParts[pieces] = $0 },
                      make: { part("vision.mlmodelc", function: "vision_\(pieces)") })
    }

    /// Looks every so often whether a part has gone unused for its time, and lets it go. (Called with
    /// `loading` held. A part in use at that moment is kept by whoever is using it until it is done.)
    private func watchForIdleParts() {
        guard lettingGo == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 15, repeating: 15, leeway: .seconds(5))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.loading.lock()
            let now = ProcessInfo.processInfo.systemUptime
            if !self.pictureParts.isEmpty, now - self.pictureLastUsed > self.pictureIdleTime { self.pictureParts.removeAll() }
            var expiredLengths: [Int] = []
            for (length, used) in self.textLastUsed where now - used.at > (used.forPicture ? self.pictureIdleTime : self.wordsIdleTime) {
                self.textParts[length] = nil
                self.textLastUsed[length] = nil
                expiredLengths.append(length)
            }
            if self.pictureParts.isEmpty, self.textParts.isEmpty {
                self.lettingGo?.cancel()
                self.lettingGo = nil
            }
            self.loading.unlock()
            if !expiredLengths.isEmpty {
                self.textGate.lock()
                for length in expiredLengths { self.textBuffers[length] = nil }
                self.textGate.unlock()
            }
        }
        lettingGo = timer
        timer.resume()
    }

    /// Loads the text part for a short question, so that the first search finds it ready.
    public func prepare() {
        guard let length = lengthForWords(count: 1) else { return }
        _ = textPart(length: length, forPicture: false)
    }

    /// The length of the text part that takes so many pieces: the shortest that does, and for words no
    /// shorter than `shortestForWords`.
    private func lengthForWords(count: Int) -> Int? {
        info.sizes.sorted().first { $0 >= max(count, Self.shortestForWords) } ?? info.sizes.sorted().first { $0 >= count }
    }

    // MARK: Numbers in and out

    /// 16-bit floats as 32-bit ones.
    static func floats(fromHalves data: Data) -> [Float] { HalfFloats.floats(data) }

    /// An array for a model, of the kind of number the model asks for under `name`.
    static func array(_ values: [Float], shape: [Int], for name: String, of model: MLModel) -> MLMultiArray? {
        let kind = model.modelDescription.inputDescriptionsByName[name]?.multiArrayConstraint?.dataType ?? .float32
        guard values.count == shape.reduce(1, *), let made = try? MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: kind) else { return nil }
        var filled = true
        made.withUnsafeMutableBytes { bytes, _ in
            switch kind {
            case .float32:
                bytes.bindMemory(to: Float.self).baseAddress?.update(from: values, count: values.count)
            case .float16:
                values.withUnsafeBytes { raw in
                    var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: raw.baseAddress), height: 1, width: vImagePixelCount(values.count), rowBytes: values.count * 4)
                    var target = vImage_Buffer(data: bytes.baseAddress, height: 1, width: vImagePixelCount(values.count), rowBytes: values.count * 2)
                    vImageConvert_PlanarFtoPlanar16F(&source, &target, 0)
                }
            case .double:
                let numbers = bytes.bindMemory(to: Double.self)
                for index in values.indices { numbers[index] = Double(values[index]) }
            case .int32:
                let numbers = bytes.bindMemory(to: Int32.self)
                for index in values.indices { numbers[index] = Int32(values[index]) }
            default:
                filled = false
            }
        }
        return filled ? made : nil
    }

    /// What a model gave, as 32-bit floats.
    static func floats(_ array: MLMultiArray) -> [Float] {
        let count = array.count
        var made = [Float](repeating: 0, count: count)
        array.withUnsafeBytes { bytes in
            switch array.dataType {
            case .float32:
                let numbers = bytes.bindMemory(to: Float.self)
                for index in 0..<min(count, numbers.count) { made[index] = numbers[index] }
            case .float16:
                made.withUnsafeMutableBytes { out in
                    var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: bytes.baseAddress), height: 1, width: vImagePixelCount(count), rowBytes: count * 2)
                    var target = vImage_Buffer(data: out.baseAddress, height: 1, width: vImagePixelCount(count), rowBytes: count * 4)
                    vImageConvert_Planar16FtoPlanarF(&source, &target, 0)
                }
            case .double:
                let numbers = bytes.bindMemory(to: Double.self)
                for index in 0..<min(count, numbers.count) { made[index] = Float(numbers[index]) }
            default:
                for index in 0..<count { made[index] = array[index].floatValue }
            }
        }
        return made
    }

    /// Converts one `bf16` row from `raw` at `byteOffset` into `width` scaled 32-bit floats at `destination`,
    /// using 8-wide SIMD instructions on Apple Silicon.
    private static func unpackBF16Row(from raw: UnsafeRawBufferPointer, byteOffset: Int, width: Int, scale: Float, into destination: UnsafeMutablePointer<Float>) {
        let scaleVec = SIMD8<Float>(repeating: scale)
        var column = 0
        let aligned = width & ~7
        while column < aligned {
            let halves = raw.loadUnaligned(fromByteOffset: byteOffset + column * 2, as: SIMD8<UInt16>.self)
            let bits = SIMD8<UInt32>(truncatingIfNeeded: halves) &<< 16
            let scaled = unsafeBitCast(bits, to: SIMD8<Float>.self) * scaleVec
            UnsafeMutableRawPointer(destination.advanced(by: column)).storeBytes(of: scaled, as: SIMD8<Float>.self)
            column += 8
        }
        while column < width {
            let half = UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: byteOffset + column * 2, as: UInt16.self))
            destination[column] = Float(bitPattern: UInt32(half) << 16) * scale
            column += 1
        }
    }

    /// The rows of the piece table for some pieces, one after another, as the text part takes them.
    private func rows(_ pieces: [Int32]) -> [Float] {
        let width = info.width
        var made = [Float](repeating: 0, count: pieces.count * width)
        table.withUnsafeBytes { raw in
            made.withUnsafeMutableBufferPointer { out in
                guard let base = out.baseAddress else { return }
                for (place, piece) in pieces.enumerated() where piece >= 0 && Int(piece) < info.pieces {
                    Self.unpackBF16Row(from: raw, byteOffset: Int(piece) * width * 2, width: width, scale: info.scale, into: base + place * width)
                }
            }
        }
        return made
    }

    /// One vector for a run of token IDs, filling the reused Core ML `inputs_embeds` and `attention_mask`
    /// buffers directly from the memory-mapped `bf16` token table without allocating intermediate `[Float]`
    /// arrays or `MLMultiArray`s. Falls back to `vector(ofPieces:forPicture:)` if a model uses an exotic layout.
    private func vector(ofTokenIDs pieces: [Int32], forPicture: Bool) -> [Float]? {
        let width = info.width
        let longest = info.sizes.max() ?? 0
        let count = min(pieces.count, longest)
        guard count > 0, let length = forPicture ? info.sizes.sorted().first(where: { $0 >= count }) : lengthForWords(count: count),
              let model = textPart(length: length, forPicture: forPicture) else { return nil }
        textGate.lock()
        let buffers: TextBuffers
        if let existing = textBuffers[length] {
            buffers = existing
        } else if let created = TextBuffers(length: length, width: width, for: model) {
            textBuffers[length] = created
            buffers = created
        } else {
            textGate.unlock()
            return vector(ofPieces: rows(pieces), forPicture: forPicture)
        }
        let pieceLimit = info.pieces
        let scale = info.scale
        table.withUnsafeBytes { raw in
            buffers.inputsEmbeds.withUnsafeMutableBytes { outBytes, _ in
                guard let destBase = outBytes.baseAddress else { return }
                switch buffers.embedsType {
                case .float16:
                    let rowBytes16 = width * 2
                    let rowBytes32 = width * 4
                    buffers.scratchRow.withUnsafeMutableBufferPointer { scratch in
                        guard let scratchBase = scratch.baseAddress else { return }
                        for place in 0..<count {
                            let destRow = destBase.advanced(by: place * rowBytes16)
                            let piece = pieces[place]
                            if piece >= 0 && Int(piece) < pieceLimit {
                                Self.unpackBF16Row(from: raw, byteOffset: Int(piece) * rowBytes16, width: width, scale: scale, into: scratchBase)
                                var source = vImage_Buffer(data: scratchBase, height: 1, width: vImagePixelCount(width), rowBytes: rowBytes32)
                                var target = vImage_Buffer(data: destRow, height: 1, width: vImagePixelCount(width), rowBytes: rowBytes16)
                                vImageConvert_PlanarFtoPlanar16F(&source, &target, 0)
                            } else {
                                memset(destRow, 0, rowBytes16)
                            }
                        }
                    }
                    if count < length {
                        memset(destBase.advanced(by: count * rowBytes16), 0, (length - count) * rowBytes16)
                    }
                case .float32:
                    let destFloats = destBase.assumingMemoryBound(to: Float.self)
                    for place in 0..<count {
                        let destRow = destFloats.advanced(by: place * width)
                        let piece = pieces[place]
                        if piece >= 0 && Int(piece) < pieceLimit {
                            Self.unpackBF16Row(from: raw, byteOffset: Int(piece) * width * 2, width: width, scale: scale, into: destRow)
                        } else {
                            memset(destRow, 0, width * 4)
                        }
                    }
                    if count < length {
                        memset(destFloats.advanced(by: count * width), 0, (length - count) * width * 4)
                    }
                default:
                    break
                }
            }
        }
        buffers.attentionMask.withUnsafeMutableBytes { maskBytes, _ in
            guard let maskBase = maskBytes.baseAddress else { return }
            switch buffers.maskType {
            case .float16:
                let halves = maskBase.assumingMemoryBound(to: UInt16.self)
                // IEEE 754 binary16 representation of 1.0 is 0x3C00.
                for index in 0..<count { halves[index] = 0x3C00 }
                if count < length { memset(halves.advanced(by: count), 0, (length - count) * 2) }
            case .float32:
                let floats = maskBase.assumingMemoryBound(to: Float.self)
                for index in 0..<count { floats[index] = 1 }
                if count < length { memset(floats.advanced(by: count), 0, (length - count) * 4) }
            case .int32:
                let ints = maskBase.assumingMemoryBound(to: Int32.self)
                for index in 0..<count { ints[index] = 1 }
                if count < length { memset(ints.advanced(by: count), 0, (length - count) * 4) }
            default:
                break
            }
        }
        let output = try? model.prediction(from: buffers.provider)
        textGate.unlock()
        guard let made = output?.featureValue(for: "embedding")?.multiArrayValue, made.count >= dimension else { return nil }
        return Array(Self.floats(made).prefix(dimension))
    }

    /// Reference path for tests: embeds a passage through the uncached `[Float]` allocation path.
    func referenceVector(forPassage text: String, isQuery: Bool) -> [Float]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let prompt = isQuery ? info.queryPrefix + trimmed : "title: none | text: " + trimmed
        let pieces = tokenizer.encode(prompt, most: maxTextTokens)
        guard pieces.count > 2 else { return nil }
        return vector(ofPieces: rows(pieces), forPicture: false)
    }

    /// One vector for a run of pieces (each `width` numbers), through the text part of the shortest length
    /// that takes them; what does not fit the longest is cut off.
    private func vector(ofPieces numbers: [Float], forPicture: Bool) -> [Float]? {
        let width = info.width
        let longest = info.sizes.max() ?? 0
        let count = min(numbers.count / width, longest)
        guard count > 0, let length = forPicture ? info.sizes.sorted().first(where: { $0 >= count }) : lengthForWords(count: count),
              let model = textPart(length: length, forPicture: forPicture) else { return nil }
        var padded = [Float](repeating: 0, count: length * width)
        padded.replaceSubrange(0..<(count * width), with: numbers[0..<(count * width)])
        var mask = [Float](repeating: 0, count: length)
        for index in 0..<count { mask[index] = 1 }
        guard let pieces = Self.array(padded, shape: [1, length, width], for: "inputs_embeds", of: model),
              let shown = Self.array(mask, shape: [1, length], for: "attention_mask", of: model),
              let input = try? MLDictionaryFeatureProvider(dictionary: ["inputs_embeds": pieces, "attention_mask": shown]) else { return nil }
        textGate.lock()
        let output = try? model.prediction(from: input)
        textGate.unlock()
        guard let made = output?.featureValue(for: "embedding")?.multiArrayValue, made.count >= dimension else { return nil }
        return Array(Self.floats(made).prefix(dimension))
    }

    public func vector(forWords text: String) -> [Float]? {
        let asked = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !asked.isEmpty else { return nil }
        let pieces = tokenizer.encode(info.queryPrefix + asked, most: info.sizes.max() ?? 512)
        return vector(ofTokenIDs: pieces, forPicture: false)
    }

    /// The longest text passage this model's text encoder accepts, in tokens.
    public var maxTextTokens: Int { info.sizes.max() ?? 512 }

    /// How many tokens `text` takes in this model's vocabulary.
    public func textTokenCount(_ text: String) -> Int { tokenizer.count(text) }

    /// Embeds a document passage or search query using the static ANE text encoder (`text.mlmodelc`).
    /// Uses EmbeddingGemma's retrieval prompt format for passages (`title: none | text: `) and `queryPrefix`
    /// for queries. Runs 100% on the Apple Neural Engine (~1–4% host CPU).
    public func vector(forPassage text: String, isQuery: Bool) -> [Float]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let prompt = isQuery ? info.queryPrefix + trimmed : "title: none | text: " + trimmed
        let pieces = tokenizer.encode(prompt, most: maxTextTokens)
        guard pieces.count > 2 else { return nil }
        return vector(ofTokenIDs: pieces, forPicture: false)
    }

    // MARK: Pictures

    /// A picture's points as the model sees them: red, green and blue for each, row after row from the top,
    /// at the size the model's rule gives for its shape. A camera's note of which way up the picture is, is
    /// followed; see-through parts come out white.
    static func points(of url: URL, budget: Int) -> (rgb: [UInt8], width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              var wide = properties[kCGImagePropertyPixelWidth] as? Int, var high = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        // Turned on its side by the camera's note: the sides swap.
        if let turned = properties[kCGImagePropertyOrientation] as? Int, (5...8).contains(turned) { swap(&wide, &high) }
        guard max(wide, high) >= PictureSizing.smallestWorthReading, let target = PictureSizing.target(height: high, width: wide, budget: budget) else { return nil }
        // Read at no more than twice the size needed: a photograph of tens of millions of points is never
        // unpacked whole.
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: max(target.width, target.height) * 2]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return points(of: image, width: target.width, height: target.height)
    }

    /// A picture drawn at a size, as red, green and blue for each point, row after row from the top.
    static func points(of image: CGImage, width: Int, height: Int) -> (rgb: [UInt8], width: Int, height: Int)? {
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let drawn = context.data else { return nil }
        let bytes = drawn.bindMemory(to: UInt8.self, capacity: width * height * 4)
        var rgb = [UInt8](repeating: 0, count: width * height * 3)
        for point in 0..<(width * height) {
            rgb[point * 3] = bytes[point * 4]
            rgb[point * 3 + 1] = bytes[point * 4 + 1]
            rgb[point * 3 + 2] = bytes[point * 4 + 2]
        }
        return (rgb, width, height)
    }

    public func vector(forPictureAt url: URL) -> [Float]? {
        if case .shown(let vector) = reading(ofPictureAt: url) { return vector }
        return nil
    }

    public func vector(forPicture image: CGImage) -> [Float]? {
        if case .shown(let vector) = reading(ofPicture: image) { return vector }
        return nil
    }

    public func reading(ofPictureAt url: URL) -> PictureReading {
        guard let picture = Self.points(of: url, budget: info.budget) else { return .nothing }
        return vector(forPoints: picture.rgb, width: picture.width, height: picture.height, pieces: info.budget).map { .shown($0) } ?? .failed
    }

    public func reading(ofPicture image: CGImage) -> PictureReading {
        let pieces = info.frameBudget.flatMap { info.budgets[String($0)] != nil ? $0 : nil } ?? info.budget
        guard let target = PictureSizing.target(height: image.height, width: image.width, budget: pieces),
              let picture = Self.points(of: image, width: target.width, height: target.height) else { return .nothing }
        return vector(forPoints: picture.rgb, width: picture.width, height: picture.height, pieces: pieces).map { .shown($0) } ?? .failed
    }

    /// The vector of a picture given as its points (red, green, blue; rows from the top), its sides whole
    /// numbers of pieces as `PictureSizing.target` gives them for `pieces` pieces.
    func vector(forPoints rgb: [UInt8], width: Int, height: Int, pieces budget: Int) -> [Float]? {
        let patch = PictureSizing.patch, pooling = PictureSizing.pooling
        let across = width / patch, down = height / patch
        let count = across * down
        let numbers = patch * patch * 3
        guard let room = info.budgets[String(budget)], count > 0, count <= room, width % (patch * pooling) == 0, height % (patch * pooling) == 0,
              rgb.count >= width * height * 3, across <= Self.positionsAlong, down <= Self.positionsAlong, let model = picturePart(pieces: budget) else { return nil }
        var patches = [Float](repeating: 0, count: room * numbers)
        var places = [Float](repeating: -1, count: room * 2)
        var placed = [Float](repeating: 0, count: room * numbers)
        var valid = [Float](repeating: 0, count: room)
        // Each of the model's pieces is the mean of the 3 by 3 patches of its place.
        let piecesAcross = across / pooling
        let pieces = piecesAcross * (down / pooling)
        var pool = [Float](repeating: 0, count: budget * room)
        for y in 0..<down {
            for x in 0..<across {
                let index = y * across + x
                // A patch: its rows from the top, each point's red, green and blue, from 0 to 1.
                for row in 0..<patch {
                    let from = ((y * patch + row) * width + x * patch) * 3
                    let to = index * numbers + row * patch * 3
                    for value in 0..<(patch * 3) { patches[to + value] = Float(rgb[from + value]) / 255 }
                }
                places[index * 2] = Float(x)
                places[index * 2 + 1] = Float(y)
                let alongRow = x * numbers, downRow = (Self.positionsAlong + y) * numbers
                for value in 0..<numbers { placed[index * numbers + value] = positions[alongRow + value] + positions[downRow + value] }
                valid[index] = 1
                pool[((y / pooling) * piecesAcross + x / pooling) * room + index] = 1 / Float(pooling * pooling)
            }
        }
        guard pieces > 0, pieces <= budget,
              let first = Self.array(patches, shape: [1, room, numbers], for: "patches", of: model),
              let second = Self.array(places, shape: [1, room, 2], for: "positions", of: model),
              let third = Self.array(placed, shape: [1, room, numbers], for: "position_embeddings", of: model),
              let fourth = Self.array(valid, shape: [1, room], for: "valid", of: model),
              let fifth = Self.array(pool, shape: [budget, room], for: "pool", of: model),
              let input = try? MLDictionaryFeatureProvider(dictionary: ["patches": first, "positions": second, "position_embeddings": third, "valid": fourth,
                                                                        "pool": fifth]) else { return nil }
        pictureGate.lock()
        let output = try? model.prediction(from: input)
        pictureGate.unlock()
        guard let made = output?.featureValue(for: "image_tokens")?.multiArrayValue, made.count >= pieces * info.width else { return nil }
        let seen = Self.floats(made)
        // As the text part reads a picture: the opening piece, the mark before a picture, the picture's own
        // pieces, the mark after it, the closing piece.
        var run = rows([tokenizer.start, info.pictureOpens])
        run.append(contentsOf: seen[0..<(pieces * info.width)])
        run.append(contentsOf: rows([info.pictureCloses, tokenizer.end]))
        return vector(ofPieces: run, forPicture: true)
    }
}

/// A few pictures out of a film, for finding it by what it shows.
public enum FilmFrames {
    /// One picture for about every `every` seconds of the film, spread evenly over its length, `most` at
    /// most, each no larger than `longestSide` points; none for a file that is no film or cannot be read.
    /// Blocks until they are read: call it off the main thread.
    public static func frames(of url: URL, most: Int = 8, every: Double = 5, longestSide: CGFloat = 1024) -> [CGImage] {
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var found: [CGImage] = []
        Task.detached(priority: .utility) {
            found = await read(url, most: most, every: every, longestSide: longestSide)
            done.signal()
        }
        done.wait()
        return found
    }

    /// The moments the pictures are taken at, in seconds: the middles of as many equal stretches as there
    /// are pictures.
    static func moments(inSeconds length: Double, most: Int, every: Double) -> [Double] {
        guard length.isFinite, length > 0, most > 0, every > 0 else { return [] }
        let count = min(most, max(1, Int(length / every)))
        return (0..<count).map { (Double($0) + 0.5) * length / Double(count) }
    }

    static func read(_ url: URL, most: Int, every: Double, longestSide: CGFloat) async -> [CGImage] {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .video), !tracks.isEmpty,
              let length = try? await asset.load(.duration), length.isNumeric else { return [] }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: longestSide, height: longestSide)
        // A picture from near the moment is as good, and far quicker to get than the exact one.
        generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
        var frames: [CGImage] = []
        for moment in moments(inSeconds: length.seconds, most: most, every: every) {
            if let frame = try? await generator.image(at: CMTime(seconds: moment, preferredTimescale: 600)).image { frames.append(frame) }
        }
        return frames
    }
}
