import Foundation
import Testing
@testable import ExplorerCore

/// The requests Explorer builds against the filing lab's own, byte for byte, on one of the lab's made-up homes.
/// Runs only when EXPLORER_FILING_PARITY names a folder holding the home (`home/<person>`) and the lab's requests
/// for it, written by the lab's `parity.py` on this Mac (its method with ties broken by path): `prompts.json` for
/// a home of single loose files, `prompts-folders.json` for one with loose folders (asked with everything in them,
/// a folder answered for as a whole). Each says how many items a request holds (`size`: 40, or 200 as for the
/// model asked with large requests).
@Suite struct FilingLabParityTests {
    static var folder: URL? {
        ProcessInfo.processInfo.environment["EXPLORER_FILING_PARITY"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    static func has(_ name: String) -> Bool {
        folder.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent(name).path) } ?? false
    }

    struct Dump: Decodable {
        var prompts: [String]
        var batches: [[String]]
        var identical: [String: String]?
        /// Items a request, and a piece of a loose folder, hold at most; 40 where the lab did not say.
        var size: Int?
    }

    static func home(in folder: URL) throws -> URL {
        let people = try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("home").path).filter { !$0.hasPrefix(".") }.sorted()
        return folder.appendingPathComponent("home/" + people[0], isDirectory: true)
    }

    /// Compares each request with the lab's; writes both to the folder where they differ, and says the line.
    static func compare(_ mine: [String], with lab: [String], in folder: URL, named name: String) throws -> Int {
        var same = 0
        for (index, text) in mine.enumerated() where index < lab.count {
            if text == lab[index] {
                same += 1
                continue
            }
            try text.write(to: folder.appendingPathComponent("\(name)-swift-\(index).txt"), atomically: true, encoding: .utf8)
            try lab[index].write(to: folder.appendingPathComponent("\(name)-lab-\(index).txt"), atomically: true, encoding: .utf8)
            let a = text.components(separatedBy: "\n"), b = lab[index].components(separatedBy: "\n")
            let line = zip(a, b).enumerated().first { $0.element.0 != $0.element.1 }
            Issue.record("Request \(index) differs at line \(line?.offset ?? min(a.count, b.count)): \(line.map { "\($0.element.0) | lab: \($0.element.1)" } ?? "lengths \(a.count) and \(b.count)")")
        }
        return same
    }

    @Test(.enabled(if: FilingLabParityTests.has("prompts.json"))) func theRequestsAreTheLabsRequests() throws {
        let folder = try #require(Self.folder)
        let dump = try JSONDecoder().decode(Dump.self, from: Data(contentsOf: folder.appendingPathComponent("prompts.json")))
        let survey = HomeSurvey.make(home: try Self.home(in: folder), reading: .bytes)
        let shortlist = FolderShortlist(survey)
        let size = dump.size ?? FilingAssistant.batchSize
        let batches = stride(from: 0, to: survey.loose.count, by: size).map { Array(survey.loose[$0..<min(survey.loose.count, $0 + size)]) }
        #expect(batches.map { $0.map(\.path) } == dump.batches)
        let mine = batches.map { FilingPrompt.text(for: $0, survey: survey, shortlist: shortlist, proposed: []) }
        let same = try Self.compare(mine, with: dump.prompts, in: folder, named: "files")
        #expect(mine.count == dump.prompts.count)
        print("FILING PARITY: \(same) of \(dump.prompts.count) requests of \(size) the same, \(survey.loose.count) loose files, \(survey.order.count) folders")
    }

    @Test(.enabled(if: FilingLabParityTests.has("prompts-folders.json"))) func theRequestsWithLooseFoldersAreTheLabsRequests() throws {
        let folder = try #require(Self.folder)
        let dump = try JSONDecoder().decode(Dump.self, from: Data(contentsOf: folder.appendingPathComponent("prompts-folders.json")))
        let survey = HomeSurvey.make(home: try Self.home(in: folder), reading: .bytes)
        let shortlist = FolderShortlist(survey)
        let size = dump.size ?? FilingAssistant.batchSize
        let batches = FilingAssistant.batches(of: FilingAssistant.units(of: survey, only: nil, pieceSize: size), batchSize: size)
        #expect(batches.map { $0.flatMap { $0.asked.map(\.path) } } == dump.batches)
        // The loose folders that are exact copies of kept ones.
        let copies = Dictionary(uniqueKeysWithValues: survey.looseFolders.compactMap { each in each.top.identicalTo.map { (each.top.path, $0) } })
        #expect(copies == dump.identical ?? [:])
        let mine = batches.map { batch in
            FilingPrompt.text(lines: (["LOOSE FILES"] + batch.flatMap(\.lines)).joined(separator: "\n"), search: batch.flatMap(\.search),
                              survey: survey, shortlist: shortlist, proposed: [], folderAnswers: true)
        }
        #expect(mine.count == dump.prompts.count)
        let same = try Self.compare(mine, with: dump.prompts, in: folder, named: "folders")
        let inside = survey.looseFolders.reduce(0) { $0 + $1.items.count }
        print("FILING PARITY WITH FOLDERS: \(same) of \(dump.prompts.count) requests of \(size) the same, \(survey.loose.count) loose files, "
              + "\(survey.looseFolders.count) loose folders holding \(inside) items, \(survey.order.count) folders")
    }
}
