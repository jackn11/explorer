import Foundation
@testable import ExplorerSystem

/// An index as Explorer kept it before the ledger (version 6): index.json beside three files of numbers
/// under one name. For tests of taking such an index up: the index a test has just built in a folder is
/// written the earlier way in its place, and the test changes index.json from there as it needs.
enum EarlierIndex {
    struct NoLedger: Error {}

    /// Rewrites the index kept in a folder the earlier way, and takes away what the ledger's way left there.
    /// Returns the name the three files of numbers go by ("vectors-<set>.bin" and so on).
    @discardableResult
    static func keep(in store: URL) throws -> String {
        guard let ledger = IndexLedger.read(in: store) else { throw NoLedger() }
        let rows = try ledger.names.map { try Data(contentsOf: store.appendingPathComponent($0)) }
        let width = ledger.dimension * 2
        let pictureWidth = ledger.pictureDimension * 2
        var files: [String] = []
        var stamps: [[String: Any]] = []
        var passageFile: [Int] = []
        var snippets: [String] = []
        var vectors = Data()
        var pictureFile: [Int] = []
        var pictures = Data()
        var wordStarts = [0]
        var words = Data()
        var owed: [Int] = []
        for (index, entry) in ledger.entries.sorted(by: { $0.path < $1.path }).enumerated() {
            files.append(entry.path)
            stamps.append(["size": entry.size, "modified": entry.modified])
            vectors.append(rows[0].subdata(in: (entry.passages.lowerBound * width)..<(entry.passages.upperBound * width)))
            passageFile.append(contentsOf: [Int](repeating: index, count: entry.passages.count))
            // (Each start lies behind its length, two bytes.)
            let starts = [UInt8](rows[1].subdata(in: entry.starts))
            var at = 0
            while at + 2 <= starts.count {
                let length = Int(starts[at]) | Int(starts[at + 1]) << 8
                snippets.append(String(decoding: starts[(at + 2)..<(at + 2 + length)], as: UTF8.self))
                at += 2 + length
            }
            pictures.append(rows[2].subdata(in: (entry.pictures.lowerBound * pictureWidth)..<(entry.pictures.upperBound * pictureWidth)))
            pictureFile.append(contentsOf: [Int](repeating: index, count: entry.pictures.count))
            words.append(rows[3].subdata(in: (entry.words.lowerBound * 8)..<(entry.words.upperBound * 8)))
            wordStarts.append(words.count / 8)
            if entry.owed { owed.append(index) }
        }
        let set = "earlier1"
        var saved: [String: Any] = ["version": 6, "model": ledger.model, "dimension": ledger.dimension, "files": files, "stamps": stamps,
                                    "passageFile": passageFile, "snippets": snippets, "seconds": ledger.seconds, "wordStarts": wordStarts, "set": set]
        if let model = ledger.pictureModel {
            saved["pictureModel"] = model
            saved["pictureDimension"] = ledger.pictureDimension
            saved["pictureFile"] = pictureFile
            saved["pages"] = true
        }
        if !owed.isEmpty { saved["owed"] = owed }
        for name in try FileManager.default.contentsOfDirectory(atPath: store.path) { try FileManager.default.removeItem(at: store.appendingPathComponent(name)) }
        try vectors.write(to: store.appendingPathComponent("vectors-\(set).bin"))
        try pictures.write(to: store.appendingPathComponent("pictures-\(set).bin"))
        try words.write(to: store.appendingPathComponent("words-\(set).bin"))
        try JSONSerialization.data(withJSONObject: saved).write(to: store.appendingPathComponent("index.json"))
        return set
    }
}
