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
    /// The pieces that stand for one byte each, for a character the vocabulary does not hold (256 of them;
    /// -1 where there is none).
    private let bytes: [Int32]
    /// For two neighbouring pieces: how early their merge ranks, and the piece they become.
    private let merges: [UInt64: (rank: Int32, piece: Int32)]
    /// The model's own marks ("<bos>" and the like) with their numbers. Written out in a text, each is one
    /// piece, as the original takes it.
    private let marks: [(text: String, number: Int32)]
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
        self.bytes = bytes.count == 256 ? bytes : [Int32](repeating: -1, count: 256)
        var ranked: [UInt64: (rank: Int32, piece: Int32)] = [:]
        ranked.reserveCapacity(merges.count)
        for (rank, merge) in merges.enumerated() {
            let key = Self.key(merge.left, merge.right)
            if ranked[key] == nil { ranked[key] = (Int32(rank), merge.piece) }
        }
        self.merges = ranked
        self.marks = marks.filter { !$0.text.isEmpty }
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
        self.bytes = bytes
        self.merges = merges
        self.marks = marks
        self.unknown = Int32(bitPattern: unknown)
        self.start = Int32(bitPattern: start)
        self.end = Int32(bitPattern: end)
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
            let value: UInt32 = scalar == " " ? 0x2581 : scalar.value
            if let known = characters[value] {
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
        // The pieces as a chain: a merge puts the new piece in the left one's place and takes the right one out.
        var before = Array(-1..<(count - 1))
        var after = Array(1...count)
        after[count - 1] = -1
        var gone = [Bool](repeating: false, count: count)
        var candidates = Candidates()
        for place in 0..<(count - 1) {
            if let merge = merges[Self.key(piece[place], piece[place + 1])] { candidates.push(Candidate(place: place, rank: merge.rank, piece: merge.piece)) }
        }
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

    /// The numbers of any text: the model's own marks, where one is written out, are pieces as they are
    /// (the leftmost first, the longest of those that start together); what stands between them is cut.
    private func pieces(of text: String, into numbers: inout [Int32]) {
        var rest = Substring(text)
        while !rest.isEmpty {
            var next: (range: Range<Substring.Index>, number: Int32)?
            if rest.contains("<") {
                for mark in marks {
                    guard let found = rest.range(of: mark.text) else { continue }
                    if let known = next {
                        if found.lowerBound < known.range.lowerBound || (found.lowerBound == known.range.lowerBound && found.upperBound > known.range.upperBound) {
                            next = (found, mark.number)
                        }
                    } else {
                        next = (found, mark.number)
                    }
                }
            }
            guard let next else {
                pieces(ofStretch: rest, into: &numbers)
                return
            }
            pieces(ofStretch: rest[..<next.range.lowerBound], into: &numbers)
            numbers.append(next.number)
            rest = rest[next.range.upperBound...]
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
