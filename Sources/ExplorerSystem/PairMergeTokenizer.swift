import Foundation

/// Cuts text into the pieces a Gemma-family model reads, as the model's own tokenizer does (byte-pair
/// merging over the whole text: every space becomes "▁", the text starts as single characters, and the two
/// neighbours whose merge the vocabulary ranks first are joined, again and again, until no neighbours can be
/// joined). Explorer's own code: the picture model is run with Apple's Core ML and nothing else, so the
/// model's tokenizer is written here.
///
/// It has to give exactly the numbers the model was trained with, so the order of merging follows the
/// original's: the best-ranked merge first, the leftmost of equals first, a merge noted before its
/// neighbours changed dropped unless it still gives the piece it was noted for.
public struct PairMergeTokenizer: Sendable {
    /// The pieces that are one character, by the character.
    private let characters: [UInt32: Int32]
    /// Fast direct-indexed lookup for ASCII scalars 0..<128 (`-1` when absent) and SentencePiece space (`▁`, U+2581).
    private let asciiCharacters: [Int32]
    private let spacePiece: Int32
    /// The pieces that stand for one byte each, for a character the vocabulary does not hold (256 of them;
    /// -1 where there is none).
    private let bytes: [Int32]
    /// For two neighbouring pieces: how early their merge ranks, and the piece they become.
    private let merges: [UInt64: (rank: Int32, piece: Int32)]
    private struct Mark: Sendable {
        let bytes: [UInt8]
        let number: Int32
    }
    /// The model's own marks ("<bos>" and the like) indexed for single-pass UTF-8 byte scanning, sorted
    /// longest-first within each bucket so the leftmost, longest match is found without Foundation
    /// Unicode substring scans on every `<` in code or HTML.
    private let hasMarks: Bool
    private let allMarksStartWithAngle: Bool
    private let angleMarksBySecondByte: [[Mark]]
    private let marksByFirstByte: [[Mark]]
    public let unknown: Int32
    public let start: Int32
    public let end: Int32

    /// From tables in memory: `merges` in the vocabulary's order, the first the best ranked.
    public init(characters: [Unicode.Scalar: Int32], bytes: [Int32] = [], merges: [(left: Int32, right: Int32, piece: Int32)],
                marks: [(text: String, number: Int32)] = [], unknown: Int32, start: Int32, end: Int32) {
        var byCharacter: [UInt32: Int32] = [:]
        byCharacter.reserveCapacity(characters.count)
        for (scalar, number) in characters { byCharacter[scalar.value] = number }
        self.characters = byCharacter
        self.asciiCharacters = Self.makeASCIITable(from: byCharacter)
        self.spacePiece = byCharacter[0x2581] ?? -1
        self.bytes = bytes.count == 256 ? bytes : [Int32](repeating: -1, count: 256)
        var ranked: [UInt64: (rank: Int32, piece: Int32)] = [:]
        ranked.reserveCapacity(merges.count)
        for (rank, merge) in merges.enumerated() {
            let key = Self.key(merge.left, merge.right)
            if ranked[key] == nil { ranked[key] = (Int32(rank), merge.piece) }
        }
        self.merges = ranked
        let builtMarks = Self.buildMarkIndex(from: marks)
        self.hasMarks = builtMarks.hasMarks
        self.allMarksStartWithAngle = builtMarks.allAngle
        self.angleMarksBySecondByte = builtMarks.bySecond
        self.marksByFirstByte = builtMarks.byFirst
        self.unknown = unknown
        self.start = start
        self.end = end
    }

    /// From the file `scripts/semantic/convert_pictures.py` writes beside the model: numbers of four bytes,
    /// lowest byte first. "EXPT", the format's number (1), the unknown, opening and closing pieces, then how
    /// many one-character pieces, merges and marks follow; the one-character pieces (character, piece); the
    /// 256 byte pieces; the merges (left, right, piece) best ranked first; the marks (piece, length, text).
    public init?(file: URL) {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe), data.count >= 32 else { return nil }
        var offset = 0
        func number() -> UInt32? {
            guard offset + 4 <= data.count else { return nil }
            let value = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
            offset += 4
            return UInt32(littleEndian: value)
        }
        guard number() == 0x5450_5845, number() == 1,
              let unknown = number(), let start = number(), let end = number(),
              let characterCount = number(), let mergeCount = number(), let markCount = number(),
              data.count >= offset + Int(characterCount) * 8 + 256 * 4 + Int(mergeCount) * 12 else { return nil }
        var characters: [UInt32: Int32] = [:]
        characters.reserveCapacity(Int(characterCount))
        for _ in 0..<characterCount {
            guard let scalar = number(), let piece = number() else { return nil }
            characters[scalar] = Int32(bitPattern: piece)
        }
        var bytes: [Int32] = []
        bytes.reserveCapacity(256)
        for _ in 0..<256 {
            guard let piece = number() else { return nil }
            bytes.append(Int32(bitPattern: piece))
        }
        var merges: [UInt64: (rank: Int32, piece: Int32)] = [:]
        merges.reserveCapacity(Int(mergeCount))
        for rank in 0..<mergeCount {
            guard let left = number(), let right = number(), let piece = number() else { return nil }
            let key = UInt64(left) << 32 | UInt64(right)
            if merges[key] == nil { merges[key] = (Int32(rank), Int32(bitPattern: piece)) }
        }
        var marks: [(text: String, number: Int32)] = []
        for _ in 0..<markCount {
            guard let piece = number(), let length = number(), offset + Int(length) <= data.count else { return nil }
            let text = String(decoding: data[(data.startIndex + offset)..<(data.startIndex + offset + Int(length))], as: UTF8.self)
            offset += Int(length)
            if !text.isEmpty { marks.append((text, Int32(bitPattern: piece))) }
        }
        self.characters = characters
        self.asciiCharacters = Self.makeASCIITable(from: characters)
        self.spacePiece = characters[0x2581] ?? -1
        self.bytes = bytes
        self.merges = merges
        let builtMarks = Self.buildMarkIndex(from: marks)
        self.hasMarks = builtMarks.hasMarks
        self.allMarksStartWithAngle = builtMarks.allAngle
        self.angleMarksBySecondByte = builtMarks.bySecond
        self.marksByFirstByte = builtMarks.byFirst
        self.unknown = Int32(bitPattern: unknown)
        self.start = Int32(bitPattern: start)
        self.end = Int32(bitPattern: end)
    }

    private static func buildMarkIndex(from marks: [(text: String, number: Int32)])
        -> (hasMarks: Bool, allAngle: Bool, bySecond: [[Mark]], byFirst: [[Mark]])
    {
        let encoded: [Mark] = marks.compactMap { entry in
            guard !entry.text.isEmpty else { return nil }
            return Mark(bytes: Array(entry.text.utf8), number: entry.number)
        }
        guard !encoded.isEmpty else { return (false, false, [], []) }
        let allAngle = encoded.allSatisfy { $0.bytes.count >= 2 && $0.bytes[0] == 0x3C }
        if allAngle {
            var bySecond = [[Mark]](repeating: [], count: 256)
            for mark in encoded { bySecond[Int(mark.bytes[1])].append(mark) }
            for i in 0..<256 where bySecond[i].count > 1 {
                bySecond[i].sort { $0.bytes.count > $1.bytes.count }
            }
            return (true, true, bySecond, [])
        } else {
            var byFirst = [[Mark]](repeating: [], count: 256)
            for mark in encoded { byFirst[Int(mark.bytes[0])].append(mark) }
            for i in 0..<256 where byFirst[i].count > 1 {
                byFirst[i].sort { $0.bytes.count > $1.bytes.count }
            }
            return (true, false, [], byFirst)
        }
    }

    private static func makeASCIITable(from characters: [UInt32: Int32]) -> [Int32] {
        var table = [Int32](repeating: -1, count: 128)
        for code in 0..<128 {
            if let piece = characters[UInt32(code)] { table[code] = piece }
        }
        return table
    }

    private static func key(_ left: Int32, _ right: Int32) -> UInt64 {
        UInt64(UInt32(bitPattern: left)) << 32 | UInt64(UInt32(bitPattern: right))
    }

    // MARK: Pieces

    /// A merge that can be made: where its left piece stands, how it ranks, and what the two become.
    private struct Candidate {
        var place: Int
        var rank: Int32
        var piece: Int32

        /// The better ranked first; of equals, the one further left.
        func comesBefore(_ other: Candidate) -> Bool {
            rank != other.rank ? rank < other.rank : place < other.place
        }
    }

    /// The candidates still to be tried, the next one on top (a binary heap).
    private struct Candidates {
        private var heap: [Candidate] = []
        var isEmpty: Bool { heap.isEmpty }

        mutating func push(_ candidate: Candidate) {
            heap.append(candidate)
            var child = heap.count - 1
            while child > 0 {
                let parent = (child - 1) / 2
                guard heap[child].comesBefore(heap[parent]) else { break }
                heap.swapAt(child, parent)
                child = parent
            }
        }

        mutating func pop() -> Candidate? {
            guard let top = heap.first else { return nil }
            let last = heap.removeLast()
            if !heap.isEmpty {
                heap[0] = last
                var parent = 0
                while true {
                    let left = parent * 2 + 1, right = left + 1
                    var first = parent
                    if left < heap.count, heap[left].comesBefore(heap[first]) { first = left }
                    if right < heap.count, heap[right].comesBefore(heap[first]) { first = right }
                    if first == parent { break }
                    heap.swapAt(parent, first)
                    parent = first
                }
            }
            return top
        }
    }

    /// The numbers of one stretch of text with none of the model's marks in it.
    private func pieces(ofStretch text: Substring, into numbers: inout [Int32]) {
        // Single characters to begin with; a character the vocabulary does not hold, as its bytes.
        var piece: [Int32] = []
        piece.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            let code = scalar.value
            if code == 0x20 {
                if spacePiece >= 0 {
                    piece.append(spacePiece)
                    continue
                }
            } else if code < 128 {
                let known = asciiCharacters[Int(code)]
                if known >= 0 {
                    piece.append(known)
                    continue
                }
            } else if let known = characters[code] {
                piece.append(known)
                continue
            }
            var spelt: [Int32] = []
            for byte in String(scalar).utf8 { spelt.append(bytes[Int(byte)]) }
            if spelt.contains(where: { $0 < 0 }) {
                // Unknown characters in a row are one unknown piece.
                if piece.last != unknown { piece.append(unknown) }
            } else {
                piece.append(contentsOf: spelt)
            }
        }
        let count = piece.count
        guard count > 1 else {
            numbers.append(contentsOf: piece)
            return
        }
        // Fast path for short stretches (99% of single-word token counts): in-place merge avoids allocating
        // `before`, `after`, `gone`, and the binary heap while picking the exact same (lowest rank, leftmost)
        // merge at every step.
        if count <= 20 {
            while piece.count > 1 {
                var bestPlace = -1
                var bestRank = Int32.max
                var bestPiece: Int32 = 0
                for place in 0..<(piece.count - 1) {
                    if let merge = merges[Self.key(piece[place], piece[place + 1])], merge.rank < bestRank {
                        bestRank = merge.rank
                        bestPlace = place
                        bestPiece = merge.piece
                    }
                }
                guard bestPlace >= 0 else { break }
                piece[bestPlace] = bestPiece
                piece.remove(at: bestPlace + 1)
            }
            numbers.append(contentsOf: piece)
            return
        }
        var candidates = Candidates()
        for place in 0..<(count - 1) {
            if let merge = merges[Self.key(piece[place], piece[place + 1])] { candidates.push(Candidate(place: place, rank: merge.rank, piece: merge.piece)) }
        }
        guard !candidates.isEmpty else {
            numbers.append(contentsOf: piece)
            return
        }
        // The pieces as a chain: a merge puts the new piece in the left one's place and takes the right one out.
        var before = Array(-1..<(count - 1))
        var after = Array(1...count)
        after[count - 1] = -1
        var gone = [Bool](repeating: false, count: count)
        while let top = candidates.pop() {
            let place = top.place
            guard !gone[place], after[place] >= 0 else { continue }
            let right = after[place]
            // Noted before a neighbour changed: good only if the two that stand here now still become that piece.
            guard let now = merges[Self.key(piece[place], piece[right])], now.piece == top.piece else { continue }
            piece[place] = top.piece
            gone[right] = true
            after[place] = after[right]
            if after[right] >= 0 { before[after[right]] = place }
            if before[place] >= 0, let merge = merges[Self.key(piece[before[place]], piece[place])] {
                candidates.push(Candidate(place: before[place], rank: merge.rank, piece: merge.piece))
            }
            if after[place] >= 0, let merge = merges[Self.key(piece[place], piece[after[place]])] {
                candidates.push(Candidate(place: place, rank: merge.rank, piece: merge.piece))
            }
        }
        for place in 0..<count where !gone[place] { numbers.append(piece[place]) }
    }

    /// Matches the longest mark in `candidates` starting at `pos` in `utf8`.
    private static func matchMark(_ candidates: [Mark], in utf8: String.UTF8View, at pos: String.UTF8View.Index) -> (end: String.UTF8View.Index, number: Int32)? {
        let end = utf8.endIndex
        for mark in candidates {
            var cursor = pos
            var matched = true
            for byte in mark.bytes {
                guard cursor < end, utf8[cursor] == byte else {
                    matched = false
                    break
                }
                cursor = utf8.index(after: cursor)
            }
            if matched { return (cursor, mark.number) }
        }
        return nil
    }

    /// The numbers of any text: the model's own marks, where one is written out, are pieces as they are
    /// (the leftmost first, the longest of those that start together); what stands between them is cut.
    private func pieces(of text: String, into numbers: inout [Int32]) {
        guard !text.isEmpty else { return }
        guard hasMarks else {
            pieces(ofStretch: Substring(text), into: &numbers)
            return
        }
        let utf8 = text.utf8
        let end = utf8.endIndex
        var stretchStart = utf8.startIndex
        var pos = stretchStart

        if allMarksStartWithAngle {
            while pos < end, let angle = utf8[pos..<end].firstIndex(of: 0x3C) {
                let nextIndex = utf8.index(after: angle)
                if nextIndex < end {
                    let candidates = angleMarksBySecondByte[Int(utf8[nextIndex])]
                    if !candidates.isEmpty, let match = Self.matchMark(candidates, in: utf8, at: angle) {
                        if stretchStart < angle {
                            pieces(ofStretch: text[stretchStart..<angle], into: &numbers)
                        }
                        numbers.append(match.number)
                        stretchStart = match.end
                        pos = match.end
                        continue
                    }
                }
                pos = nextIndex
            }
        } else {
            while pos < end {
                let candidates = marksByFirstByte[Int(utf8[pos])]
                if !candidates.isEmpty, let match = Self.matchMark(candidates, in: utf8, at: pos) {
                    if stretchStart < pos {
                        pieces(ofStretch: text[stretchStart..<pos], into: &numbers)
                    }
                    numbers.append(match.number)
                    stretchStart = match.end
                    pos = match.end
                    continue
                }
                pos = utf8.index(after: pos)
            }
        }

        if stretchStart < end {
            pieces(ofStretch: text[stretchStart..<end], into: &numbers)
        }
    }

    /// How many pieces a text comes to (without the two that open and close it).
    public func count(_ text: String) -> Int {
        var numbers: [Int32] = []
        pieces(of: text, into: &numbers)
        return numbers.count
    }

    /// A text as the model takes it: the opening piece, the text's pieces, the closing piece, cut so that
    /// there are no more than `most` in all.
    public func encode(_ text: String, most: Int) -> [Int32] {
        var numbers: [Int32] = [start]
        pieces(of: text, into: &numbers)
        if numbers.count > most - 1 { numbers.removeSubrange((most - 1)...) }
        numbers.append(end)
        return numbers
    }
}
