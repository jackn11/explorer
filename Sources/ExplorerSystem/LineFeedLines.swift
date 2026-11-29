import Foundation

/// The lines of a stream of bytes, cut at line feeds only (a carriage return before one goes with it).
///
/// A server's answer as it is written comes as lines of JSON (`data: {…}`). Foundation's own `lines` also cuts
/// at the line and paragraph separators (U+2028, U+2029), at U+0085, and at form feeds and vertical tabs, all of
/// which JSON may carry as they are inside a string: a file name holding one cut its line in two, neither half
/// could be read, and the answer ended "before it was whole".
struct LineFeedLines<Base: AsyncSequence>: AsyncSequence where Base.Element == UInt8 {
    typealias Element = String
    let base: Base

    init(_ base: Base) { self.base = base }

    struct AsyncIterator: AsyncIteratorProtocol {
        var bytes: Base.AsyncIterator
        var ended = false

        mutating func next() async throws -> String? {
            guard !ended else { return nil }
            var line: [UInt8] = []
            while let byte = try await bytes.next() {
                if byte == 0x0A {
                    if line.last == 0x0D { line.removeLast() }
                    return String(decoding: line, as: UTF8.self)
                }
                line.append(byte)
            }
            ended = true
            return line.isEmpty ? nil : String(decoding: line, as: UTF8.self)
        }
    }

    func makeAsyncIterator() -> AsyncIterator { AsyncIterator(bytes: base.makeAsyncIterator()) }
}
