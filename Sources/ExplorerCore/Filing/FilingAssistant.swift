import Foundation

/// One answer from a language model to one request.
public struct FilingReply: Sendable, Equatable, Codable {
    public var text: String
    /// The model that answered, as it named itself.
    public var model: String
    public var inputTokens: Int
    public var cachedTokens: Int
    public var outputTokens: Int

    public init(text: String, model: String, inputTokens: Int = 0, cachedTokens: Int = 0, outputTokens: Int = 0) {
        self.text = text
        self.model = model
        self.inputTokens = inputTokens
        self.cachedTokens = cachedTokens
        self.outputTokens = outputTokens
    }
}

/// What asks a language model where files go: OpenAI's Responses API in the app (`OpenAIFiling`), a stand-in in
/// tests. It gets the whole request and the schema of the answer, and returns the answer as it came.
public protocol FilingModel: Sendable {
    /// The model's name, as proposals are signed with it ("gpt-6.2-sol").
    var name: String { get }
    /// Dollars per million tokens: fresh input, cached input, output. Nil when not known.
    var price: (input: Double, cached: Double, output: Double)? { get }
    func answer(_ request: String, schema: Data) async throws -> FilingReply
}

/// One request of a run, kept whole so that anyone can read what was sent and what came back.
public struct FilingCall: Codable, Sendable, Equatable {
    public var files: [String]
    public var request: String
    public var reply: FilingReply?
    public var error: String?
    public var seconds: Double
}

/// How a run is going, for the page: files looked at so far of all.
public struct FilingProgress: Sendable, Equatable {
    public var done: Int
    public var total: Int
}

/// A whole run: what was asked, what came back, what became proposals, and what was set aside and why.
public struct FilingRun: Codable, Sendable {
    public var id: String
    public var started: Date
    public var seconds: Double
    public var model: String
    public var home: String
    public var folders: Int
    public var looseFiles: Int
    /// True when the home was larger than a survey reads; the folders past that were not shown.
    public var cutShort: Bool
    public var calls: [FilingCall]
    public var proposals: [Proposal]
    /// Answers that were not made proposals, each with what was wrong with it.
    public var setAside: [SetAside]
    public var stopped: Bool

    public struct SetAside: Codable, Sendable, Equatable {
        public var file: String
        public var answer: String
        public var why: String
    }

    /// What the run cost at the model's listed price, in dollars; nil when the price is not known.
    public var cost: Double? = nil
    public var inputTokens: Int { calls.compactMap(\.reply).reduce(0) { $0 + $1.inputTokens } }
    public var outputTokens: Int { calls.compactMap(\.reply).reduce(0) { $0 + $1.outputTokens } }
    public var failedCalls: Int { calls.filter { $0.error != nil }.count }
}

/// Asks a model where the loose files of a home belong and makes its answers into proposals for the user to
/// review. Nothing is moved here: `FileOperations.file` moves what the user ticks.
///
/// The loose files go 40 at a time, as in the lab; a new folder proposed for one batch is listed for the next,
/// so that files that belong together end up together. Two checks are the program's own, whatever the model
/// says: a file goes to the Trash only when it is an exact copy of a kept file, and a move goes only into a
/// folder inside the home that is not a loose folder, a hidden one or the system's.
public enum FilingAssistant {
    public static let batchSize = 40

    /// `only`: the loose files to ask about (paths from the home); all of them when nil.
    public static func run(survey: HomeSurvey, model: FilingModel, only: Set<String>? = nil, batchSize: Int = batchSize,
                           id: String = UUID().uuidString.lowercased(), progress: @Sendable (FilingProgress) -> Void = { _ in }) async -> FilingRun {
        let loose = only.map { chosen in survey.loose.filter { chosen.contains($0.path) } } ?? survey.loose
        let started = Date()
        let shortlist = FolderShortlist(survey)
        let existing = Set(survey.order.map { $0.lowercased() })
        var proposed: [String] = []
        var calls: [FilingCall] = []
        var answers: [(file: String, item: Answer)] = []
        var stopped = false
        let total = loose.count
        progress(FilingProgress(done: 0, total: total))
        for start in stride(from: 0, to: total, by: max(1, batchSize)) {
            if Task.isCancelled { stopped = true; break }
            let batch = Array(loose[start..<min(total, start + batchSize)])
            let request = FilingPrompt.text(for: batch, survey: survey, shortlist: shortlist, proposed: proposed)
            let clock = Date()
            var call = FilingCall(files: batch.map(\.path), request: request, reply: nil, error: nil, seconds: 0)
            do {
                let reply = try await model.answer(request, schema: FilingPrompt.schema)
                call.reply = reply
                for item in Answer.read(reply.text) {
                    answers.append((item.file, item))
                    let to = item.to.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    if item.action == "move", !to.isEmpty, !existing.contains(to.lowercased()) { proposed.append(to) }
                }
            } catch {
                // Stopping shows as the request's own error (a cancelled task, or a cancelled connection).
                if Task.isCancelled || error is CancellationError {
                    call.error = "stopped"
                    stopped = true
                } else {
                    call.error = String(describing: error)
                }
            }
            call.seconds = Date().timeIntervalSince(clock)
            calls.append(call)
            progress(FilingProgress(done: min(total, start + batch.count), total: total))
            if stopped { break }
        }
        let (proposals, setAside) = proposals(from: answers, survey: survey, by: model.name, batch: id)
        var run = FilingRun(id: id, started: started, seconds: Date().timeIntervalSince(started), model: model.name, home: survey.home.path,
                            folders: survey.order.count, looseFiles: total, cutShort: survey.cutShort, calls: calls,
                            proposals: proposals, setAside: setAside, stopped: stopped)
        if let price = model.price {
            run.cost = calls.compactMap(\.reply).reduce(0) { sum, reply in
                let fresh = Double(reply.inputTokens - reply.cachedTokens)
                return sum + (fresh * price.input + Double(reply.cachedTokens) * price.cached + Double(reply.outputTokens) * price.output) / 1_000_000
            }
        }
        return run
    }

    /// One item of a model's answer.
    struct Answer: Decodable, Equatable {
        var file: String
        var action: String
        var to: String
        var reason: String

        static func read(_ text: String) -> [Answer] {
            struct Whole: Decodable { var files: [Answer] }
            return (try? JSONDecoder().decode(Whole.self, from: Data(text.utf8)))?.files ?? []
        }

        var said: String { action + (to.isEmpty ? "" : " to " + to) + (reason.isEmpty ? "" : " (\(reason))") }
    }

    /// The answers made proposals, after the program's own checks.
    static func proposals(from answers: [(file: String, item: Answer)], survey: HomeSurvey, by: String, batch: String) -> ([Proposal], [FilingRun.SetAside]) {
        let byPath = Dictionary(survey.loose.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let byLowerPath = Dictionary(survey.loose.map { ($0.path.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        let byName = Dictionary(grouping: survey.loose, by: { $0.name })
        let kept = Dictionary(survey.order.map { ($0.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        var proposals: [Proposal] = []
        var setAside: [FilingRun.SetAside] = []
        var answered = Set<String>()
        for (said, item) in answers {
            let cleaned = said.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            // The file it answers for: by its path, or by its name when that is the only loose file with it (a model
            // now and then writes the right name in the wrong loose folder).
            let named = byName[(cleaned as NSString).lastPathComponent].flatMap { $0.count == 1 ? $0[0] : nil }
            let written = said.trimmingCharacters(in: .whitespaces)
            guard let file = byPath[written] ?? byPath[cleaned] ?? byLowerPath[cleaned.lowercased()] ?? named else {
                setAside.append(.init(file: said, answer: item.said, why: "No loose file has that name"))
                continue
            }
            guard answered.insert(file.path).inserted else {
                setAside.append(.init(file: file.path, answer: item.said, why: "Answered twice; the first answer is kept"))
                continue
            }
            let url = survey.url(of: file)
            let reason = item.reason.trimmingCharacters(in: .whitespacesAndNewlines)
            switch item.action {
            case "trash" where file.isFolder:
                setAside.append(.init(file: file.path, answer: item.said, why: "A folder never goes to the Trash"))
                proposals.append(Proposal(by: by, batch: batch, item: url, action: .leave, reason: reason))
            case "trash":
                if file.identicalTo != nil {
                    proposals.append(Proposal(by: by, batch: batch, item: url, action: .trash, reason: reason))
                } else {
                    setAside.append(.init(file: file.path, answer: item.said, why: "The Trash is only for exact copies of kept files"))
                    proposals.append(Proposal(by: by, batch: batch, item: url, action: .leave, reason: reason))
                }
            case "move":
                guard let folder = place(item.to, survey: survey, kept: kept) else {
                    setAside.append(.init(file: file.path, answer: item.said, why: "Not a folder files can be filed in"))
                    continue
                }
                if file.isFolder, folder == file.path || folder.hasPrefix(file.path + "/") {
                    setAside.append(.init(file: file.path, answer: item.said, why: "A folder cannot go inside itself"))
                    continue
                }
                if folder == (file.path as NSString).deletingLastPathComponent {
                    proposals.append(Proposal(by: by, batch: batch, item: url, action: .leave, reason: reason))
                } else {
                    proposals.append(Proposal(by: by, batch: batch, item: url, action: .move,
                                              to: survey.home.appendingPathComponent(folder, isDirectory: true), reason: reason))
                }
            case "leave":
                proposals.append(Proposal(by: by, batch: batch, item: url, action: .leave, reason: reason))
            default:
                setAside.append(.init(file: file.path, answer: item.said, why: "Not move, trash or leave"))
            }
        }
        return (proposals, setAside)
    }

    /// The folder an answer names, from the home folder, written as the kept folder is when it is one (whatever
    /// the case the model wrote). Nil for a place files are not filed in: outside the home, a loose folder, a
    /// hidden folder or one of the system's.
    static func place(_ written: String, survey: HomeSurvey, kept: [String: String]) -> String? {
        var text = written.trimmingCharacters(in: .whitespaces)
        let home = survey.home.standardized.path
        if text.hasPrefix(home + "/") { text = String(text.dropFirst(home.count + 1)) }
        if text.hasPrefix("~/") { text = String(text.dropFirst(2)) }
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let parts = text.split(separator: "/", omittingEmptySubsequences: true).map { $0.trimmingCharacters(in: .whitespaces) }
        guard !text.hasPrefix("/"), !parts.isEmpty, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0.hasPrefix(".") }),
              !HomeSurvey.looseFolders.contains(where: { $0.caseInsensitiveCompare(parts[0]) == .orderedSame }),
              !HomeSurvey.notFiling.contains(where: { $0.caseInsensitiveCompare(parts[0]) == .orderedSame }) else { return nil }
        // Each part that names a kept folder is written as that folder is.
        var made = ""
        for part in parts {
            let next = made.isEmpty ? part : made + "/" + part
            made = kept[next.lowercased()] ?? next
        }
        return made
    }
}

/// Every run of the filing assistant, kept whole: what was sent, what came back, what became proposals and what
/// was set aside. One JSON file a run in a folder beside the record of changes ("Filing Runs"), never changed
/// afterwards, so anyone can read exactly what a model was shown and said. Kept in memory only for tests.
public actor FilingRunStore {
    public let folder: URL?
    private var kept: [FilingRun] = []

    public init(folder: URL?) {
        self.folder = folder
    }

    public init() {
        folder = nil
    }

    /// Keeps a run; returns the file it was written to.
    @discardableResult
    public func keep(_ run: FilingRun) -> URL? {
        kept.append(run)
        guard let folder else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = run.started.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day().time(includingFractionalSeconds: false)
            .timeSeparator(.omitted))
        let file = folder.appendingPathComponent("\(stamp) \(run.id.prefix(8)).json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(run), (try? data.write(to: file, options: .withoutOverwriting)) != nil else { return nil }
        return file
    }

    /// The runs kept since this store was made (the files hold the older ones).
    public func runs() -> [FilingRun] { kept }

    /// The file of a run, when it was written to one.
    public nonisolated func file(of run: FilingRun) -> URL? {
        guard let folder else { return nil }
        let prefix = String(run.id.prefix(8)) + ".json"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.first { $0.hasSuffix(prefix) }.map { folder.appendingPathComponent($0) }
    }
}
