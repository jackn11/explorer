import ExplorerCore
import Foundation
import Testing
@testable import ExplorerSystem

/// The whole filing assistant against a real server on one of the filing lab's made-up homes, to be scored by the
/// lab's own scorer. It costs money, so it runs only when EXPLORER_FILING_LIVE names a folder holding the home
/// (`home/<person>`) and EXPLORER_FILING_KEY holds a key; EXPLORER_FILING_MODEL picks the model (gpt-6.2-sol
/// unless set) and EXPLORER_FILING_SERVER the server (OpenAI's unless set: "https://openrouter.ai/api/v1" with
/// the model "openai/gpt-6.2-sol", say). It writes `run1.json` in the lab's format (for `score_big.py`) and
/// `explorer-run.json`, the run as Explorer keeps it.
@Suite struct FilingLiveTests {
    static var folder: URL? {
        ProcessInfo.processInfo.environment["EXPLORER_FILING_LIVE"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    @Test(.enabled(if: FilingLiveTests.folder != nil && ProcessInfo.processInfo.environment["EXPLORER_FILING_KEY"] != nil),
          .timeLimit(.minutes(30)))
    func aLabHomeFiledThroughOpenAI() async throws {
        let folder = try #require(Self.folder)
        let environment = ProcessInfo.processInfo.environment
        let key = try #require(environment["EXPLORER_FILING_KEY"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let name = environment["EXPLORER_FILING_MODEL"] ?? OpenAIFiling.Choice.best.rawValue
        let server = try #require(FilingService.address(environment["EXPLORER_FILING_SERVER"] ?? FilingService.openAI.absoluteString))
        let model = FilingService(server: server, key: key, model: name, price: FilingPrice.listed(for: name)).asker()
        let people = try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("home").path).filter { !$0.hasPrefix(".") }.sorted()
        let home = folder.appendingPathComponent("home/" + people[0], isDirectory: true)
        let survey = HomeSurvey.make(home: home, reading: .bytes)
        let run = await FilingAssistant.run(survey: survey, model: model)
        #expect(run.failedCalls == 0)

        // The lab's format: each call's reply text, the files it asked about, and what it used.
        let calls: [[String: Any]] = run.calls.map { call in
            ["text": call.reply?.text ?? "", "files_asked": call.files, "error": call.error ?? NSNull(), "seconds": call.seconds,
             "input_tokens": call.reply?.inputTokens ?? 0, "cached_tokens": call.reply?.cachedTokens ?? 0,
             "output_tokens": call.reply?.outputTokens ?? 0, "model": call.reply?.model ?? ""]
        }
        let lab: [String: Any] = ["calls": calls, "wall_seconds": run.seconds, "model_asked": name, "method": "explorer",
                                  "loose_files": survey.loose.count, "folders": survey.order.count, "prompt": run.calls.first?.request ?? ""]
        try JSONSerialization.data(withJSONObject: lab, options: [.prettyPrinted]).write(to: folder.appendingPathComponent("run1.json"))
        await FilingRunStore(folder: folder.appendingPathComponent("Filing Runs")).keep(run)
        print("FILING LIVE: \(run.proposals.count) proposals, \(run.setAside.count) set aside, \(run.calls.count) requests, "
              + "\(Int(run.seconds)) s, $\(String(format: "%.3f", run.cost ?? 0))")
        for item in run.setAside { print("FILING SET ASIDE: \(item.file): \(item.answer) — \(item.why)") }
    }
}
