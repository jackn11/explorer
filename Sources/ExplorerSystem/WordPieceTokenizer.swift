import Foundation

/// Cuts text into the pieces a BERT-family model reads, as the models' own tokenizer does (WordPiece with
/// BERT's clean-up: control characters out, accents off, lower case, punctuation apart, then the longest
/// pieces of the vocabulary that spell each word). Explorer's own code: the search-by-meaning model is run
/// with Apple's Core ML and nothing else, so the model's tokenizer is written here.
///
/// It has to give exactly the numbers the model was trained with. Compared with the original (Hugging
/// Face's tokenizer for arctic-embed-m-v1.5) over a varied set of texts and a few lines of odd characters:
/// the same numbers for all of them.
public struct WordPieceTokenizer: Sendable {
    private let vocabulary: [String: Int32]
    private let lowercases: Bool
    public let unknown: Int32
    public let start: Int32
    public let end: Int32
    /// The model's own marks ("[CLS]", "[SEP]" and the like) with their numbers. Written out in a text,
    /// each is one piece, as the original takes it.
    private let marks: [(text: String, number: Int32)]
    /// A word longer than this is unknown as a whole, as in the original.
    static let longestWord = 100

    /// From the model's vocabulary: one piece per line, its number the line's.
    public init?(vocabularyFile: URL, lowercases: Bool) {
        guard let text = try? String(contentsOf: vocabularyFile, encoding: .utf8) else { return nil }
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        self.init(vocabulary: lines.map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }, lowercases: lowercases)
    }

    public init?(vocabulary pieces: [String], lowercases: Bool) {
        var numbers: [String: Int32] = [:]
        numbers.reserveCapacity(pieces.count)
        for (index, piece) in pieces.enumerated() where numbers[piece] == nil { numbers[piece] = Int32(index) }
        guard let unknown = numbers["[UNK]"], let start = numbers["[CLS]"], let end = numbers["[SEP]"] else { return nil }
        vocabulary = numbers
        self.lowercases = lowercases
        marks = ["[UNK]", "[SEP]", "[PAD]", "[CLS]", "[MASK]"].compactMap { mark in numbers[mark].map { (mark, $0) } }
        self.unknown = unknown
        self.start = start
        self.end = end
    }

    // MARK: Characters

    private static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        if scalar == "\t" || scalar == "\n" || scalar == "\r" { return false }
        switch scalar.properties.generalCategory {
        case .control, .format, .unassigned, .privateUse, .surrogate: return true
        default: return false
        }
    }

    private static func isPunctuation(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        if (33...47).contains(value) || (58...64).contains(value) || (91...96).contains(value) || (123...126).contains(value) { return true }
        switch scalar.properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation, .finalPunctuation,
             .otherPunctuation:
            return true
        default:
            return false
        }
    }

    /// Chinese characters are pieces of their own, each as if it stood between spaces.
    private static func isChinese(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x20000...0x2A6DF, 0x2A700...0x2B73F, 0x2B740...0x2B81F, 0x2B820...0x2CEAF,
             0xF900...0xFAFF, 0x2F800...0x2FA1F:
            return true
        default:
            return false
        }
    }

    /// The text as the model reads it before it is cut: control characters out, every kind of space a plain
    /// space, spaces round Chinese characters, accents off and lower case (for a model that lowercases).
    func normalized(_ text: String) -> String {
        // Fast path for ASCII text (the vast majority of English prose and source code): avoids
        // Foundation's NFD canonical decomposition and NSString bridging on every call.
        if text.utf8.allSatisfy({ $0 < 0x80 }) {
            var out: [UInt8] = []
            out.reserveCapacity(text.utf8.count)
            for byte in text.utf8 {
                if byte == 0 || byte == 0x7F { continue }
                if byte == 0x09 || byte == 0x0A || byte == 0x0B || byte == 0x0C || byte == 0x0D || byte == 0x20 {
                    out.append(0x20)
                } else if byte < 0x20 {
                    continue
                } else if lowercases, byte >= 0x41, byte <= 0x5A {
                    out.append(byte &+ 32)
                } else {
                    out.append(byte)
                }
            }
            return String(decoding: out, as: UTF8.self)
        }
        var cleaned = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if scalar.value == 0 || scalar.value == 0xFFFD || Self.isControl(scalar) { continue }
            if scalar.properties.isWhitespace {
                cleaned.append(" ")
            } else if Self.isChinese(scalar) {
                cleaned.append(" ")
                cleaned.append(scalar)
                cleaned.append(" ")
            } else {
                cleaned.append(scalar)
            }
        }
        guard lowercases else { return String(cleaned) }
        var stripped = String.UnicodeScalarView()
        for scalar in String(cleaned).decomposedStringWithCanonicalMapping.unicodeScalars where scalar.properties.generalCategory != .nonspacingMark {
            stripped.append(scalar)
        }
        return String(stripped).lowercased()
    }

    // MARK: Pieces

    /// The numbers of one stretch of letters or digits (no spaces, no punctuation), by the longest pieces
    /// that spell it; the unknown piece when it cannot be spelt.
    private func pieces(ofRun run: [Unicode.Scalar], into numbers: inout [Int32]) {
        guard run.count <= Self.longestWord else {
            numbers.append(unknown)
            return
        }
        let word = String(String.UnicodeScalarView(run))
        if let whole = vocabulary[word] {
            numbers.append(whole)
            return
        }
        let scalars = word.unicodeScalars
        var found: [Int32] = []
        var begin = scalars.startIndex
        while begin < scalars.endIndex {
            var finish = scalars.endIndex
            var match: Int32?
            let isFirst = begin == scalars.startIndex
            while finish > begin {
                let slice = String(scalars[begin..<finish])
                let key = isFirst ? slice : "##" + slice
                if let number = vocabulary[key] {
                    match = number
                    break
                }
                finish = scalars.index(before: finish)
            }
            guard let match else {
                numbers.append(unknown)
                return
            }
            found.append(match)
            begin = finish
        }
        numbers.append(contentsOf: found)
    }

    /// The numbers of a text that is already as the model reads it (`normalized`): cut at spaces, every
    /// punctuation mark a piece of its own.
    private func pieces(ofNormalized text: String, into numbers: inout [Int32]) {
        var run: [Unicode.Scalar] = []
        func flush() {
            if !run.isEmpty {
                pieces(ofRun: run, into: &numbers)
                run.removeAll(keepingCapacity: true)
            }
        }
        for scalar in text.unicodeScalars {
            if scalar == " " {
                flush()
            } else if Self.isPunctuation(scalar) {
                flush()
                pieces(ofRun: [scalar], into: &numbers)
            } else {
                run.append(scalar)
            }
        }
        flush()
    }

    /// The numbers of any text: the model's own marks, where one is written out, are pieces as they are;
    /// everything between them is cleaned and cut.
    private func pieces(of text: String, into numbers: inout [Int32]) {
        var rest = Substring(text)
        while !rest.isEmpty {
            var next: (range: Range<Substring.Index>, number: Int32)?
            if rest.contains("[") {
                for mark in marks {
                    if let found = rest.range(of: mark.text), next == nil || found.lowerBound < next!.range.lowerBound { next = (found, mark.number) }
                }
            }
            guard let next else {
                pieces(ofNormalized: normalized(String(rest)), into: &numbers)
                return
            }
            pieces(ofNormalized: normalized(String(rest[..<next.range.lowerBound])), into: &numbers)
            numbers.append(next.number)
            rest = rest[next.range.upperBound...]
        }
    }

    /// How many pieces a text comes to (without the two that open and close a passage).
    public func count(_ text: String) -> Int {
        var numbers: [Int32] = []
        pieces(of: text, into: &numbers)
        return numbers.count
    }

    /// A passage as the model takes it: the opening piece, the text's pieces, the closing piece, cut so
    /// that there are no more than `most` in all.
    public func encode(_ text: String, most: Int) -> [Int32] {
        var numbers: [Int32] = [start]
        pieces(of: text, into: &numbers)
        if numbers.count > most - 1 { numbers.removeSubrange((most - 1)...) }
        numbers.append(end)
        return numbers
    }
}
