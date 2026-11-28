import Foundation
import Testing
@testable import ExplorerCore

/// The requests Explorer builds against the filing lab's own, byte for byte, on one of the lab's made-up homes.
/// Runs only when EXPLORER_FILING_PARITY names a folder holding the home (`home/<person>`) and the lab's requests
/// for it (`prompts.json`, written by the lab's method with ties broken by path).
@Suite struct FilingLabParityTests {
    static var folder: URL? {
        ProcessInfo.processInfo.environment["EXPLORER_FILING_PARITY"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    @Test(.enabled(if: FilingLabParityTests.folder != nil)) func theRequestsAreTheLabsRequests() throws {
        let folder = try #require(Self.folder)
        struct Dump: Decodable { var prompts: [String]; var batches: [[String]] }
        let dump = try JSONDecoder().decode(Dump.self, from: Data(contentsOf: folder.appendingPathComponent("prompts.json")))
        let people = try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("home").path).filter { !$0.hasPrefix(".") }.sorted()
        let home = folder.appendingPathComponent("home/" + people[0], isDirectory: true)
        let survey = HomeSurvey.make(home: home, reading: .bytes)
        let shortlist = FolderShortlist(survey)
        let batches = stride(from: 0, to: survey.loose.count, by: 40).map { Array(survey.loose[$0..<min(survey.loose.count, $0 + 40)]) }
        #expect(batches.map { $0.map(\.path) } == dump.batches)
        var same = 0
        for (index, batch) in batches.enumerated() where index < dump.prompts.count {
            let mine = FilingPrompt.text(for: batch, survey: survey, shortlist: shortlist, proposed: [])
            if mine == dump.prompts[index] {
                same += 1
                continue
            }
            try mine.write(to: folder.appendingPathComponent("swift-\(index).txt"), atomically: true, encoding: .utf8)
            try dump.prompts[index].write(to: folder.appendingPathComponent("lab-\(index).txt"), atomically: true, encoding: .utf8)
            let a = mine.components(separatedBy: "\n"), b = dump.prompts[index].components(separatedBy: "\n")
            let line = zip(a, b).enumerated().first { $0.element.0 != $0.element.1 }
            Issue.record("Request \(index) differs at line \(line?.offset ?? min(a.count, b.count)): \(line.map { "\($0.element.0) | lab: \($0.element.1)" } ?? "lengths \(a.count) and \(b.count)")")
        }
        print("FILING PARITY: \(same) of \(dump.prompts.count) requests the same, \(survey.loose.count) loose files, \(survey.order.count) folders")
    }
}
