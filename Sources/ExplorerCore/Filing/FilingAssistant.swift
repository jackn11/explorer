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
    /// How many loose files and loose folders were asked about (what is inside the folders not counted).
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
    /// How many files and folders inside loose folders were shown.
    public var insideItems: Int? = nil
    /// Requests made for a second look: at what a reply left out, and at places that look like a kept folder
    /// written differently.
    public var secondLook: Int? = nil
    /// Loose files and folders the model gave no answer for, though asked twice.
    public var unanswered: [String]? = nil
    /// True for a run Explorer started by itself for new loose files.
    public var automatic: Bool? = nil
    /// The loose folders this run asked about (whole paths): what was proposed before for things inside them is
    /// replaced by what this run says.
    public var askedFolders: [String]? = nil
    /// When the text of the requests was dropped from this record to save room (30 days after the run); what was
    /// asked about, the answers and the proposals stay.
    public var requestsDropped: Date? = nil
    public var inputTokens: Int { calls.compactMap(\.reply).reduce(0) { $0 + $1.inputTokens } }
    public var outputTokens: Int { calls.compactMap(\.reply).reduce(0) { $0 + $1.outputTokens } }
    public var failedCalls: Int { calls.filter { $0.error != nil }.count }
}

/// Asks a model where the loose files and loose folders of a home belong and makes its answers into proposals
/// for the user to review. Nothing is moved here: `FileOperations.file` moves what the user ticks.
///
/// As in the lab (`explorer-filing-lab`, EXPERIMENTS.md sections 5, 10 and 11): 40 items a request; a loose folder
/// goes with everything in it, each file and folder inside an item of its own, in pieces of 40 when it holds
/// more; a new folder proposed in one request is listed for the next, so that what belongs together ends up
/// together; every file of a request is given to the word search that picks the kept folders shown.
///
/// The program's own checks, whatever the model says:
/// - **Every reply must be whole.** A loose file or folder a reply gave no answer for is asked about once more
///   (a model now and then answers 16 of 40 and calls the reply complete).
/// - **A place that looks like a kept folder written differently** ("shop signage" beside "shop_signage") is
///   asked about once more with that folder shown; if it is still new it is flagged for the user.
/// - **The Trash unasked only for exact copies** of kept files and folders; any other answer of Trash is shown
///   to the user unticked.
/// - **Moves only into the home**, not into a loose folder, a hidden one or the system's, and a folder never into
///   itself.
public enum FilingAssistant {
    public static let batchSize = 40
    /// Items of one loose folder in one request at most.
    public static let pieceSize = 40

    /// What is asked about together: a single file, or a loose folder with (a piece of) what is in it.
    struct Unit {
        var lines: [String]
        /// Everything in it an answer may name, the folder first.
        var asked: [HomeSurvey.File]
        /// What the word search is given: the single file, or the folder and every file of this piece.
        var search: [HomeSurvey.File]
        /// The loose folder's path, for a folder's unit.
        var folder: String?
        /// How many items it adds to the count of what was looked at (a folder is counted with its first piece).
        var counted: Int
    }

    /// The units of a survey: the single files in their order, then each loose folder. `only`: the loose files
    /// and loose folders to ask about (paths from the home); all of them when nil.
    static func units(of survey: HomeSurvey, only: Set<String>?, pieceSize: Int) -> [Unit] {
        var units: [Unit] = []
        for file in survey.loose where only?.contains(file.path) ?? true {
            units.append(Unit(lines: FilingPrompt.lines(for: file), asked: [file], search: [file], folder: nil, counted: 1))
        }
        for folder in survey.looseFolders where only?.contains(folder.top.path) ?? true {
            if folder.summarized {
                units.append(Unit(lines: FilingPrompt.lines(forFolder: folder.top, summary: true), asked: [folder.top], search: [folder.top],
                                  folder: folder.top.path, counted: 1))
                continue
            }
            let rest = folder.items
            for start in stride(from: 0, to: max(1, rest.count), by: max(1, pieceSize)) {
                let piece = Array(rest[min(start, rest.count)..<min(rest.count, start + pieceSize)])
                var lines = FilingPrompt.lines(forFolder: folder.top, below: rest.count > pieceSize ? (piece.count, rest.count) : nil)
                lines += piece.flatMap { FilingPrompt.lines(for: $0) }
                units.append(Unit(lines: lines, asked: [folder.top] + piece, search: [folder.top] + piece.filter { !$0.isFolder },
                                  folder: folder.top.path, counted: piece.count + (start == 0 ? 1 : 0)))
            }
        }
        return units
    }

    /// Units gathered into requests of `batchSize` items; a folder's piece is never split.
    static func batches(of units: [Unit], batchSize: Int) -> [[Unit]] {
        var batches: [[Unit]] = [], pending: [Unit] = [], size = 0
        for unit in units {
            if !pending.isEmpty, size + unit.asked.count > batchSize {
                batches.append(pending)
                pending = []
                size = 0
            }
            pending.append(unit)
            size += unit.asked.count
        }
        if !pending.isEmpty { batches.append(pending) }
        return batches
    }

    /// How many requests a survey would take (before any second look), for telling what a run may cost.
    public static func requests(for survey: HomeSurvey, only: Set<String>? = nil) -> Int {
        batches(of: units(of: survey, only: only, pieceSize: pieceSize), batchSize: batchSize).count
    }

    /// `only`: the loose files and loose folders to ask about (paths from the home); all of them when nil.
    public static func run(survey: HomeSurvey, model: FilingModel, only: Set<String>? = nil, batchSize: Int = batchSize,
                           pieceSize: Int = pieceSize, id: String = UUID().uuidString.lowercased(),
                           progress: @Sendable (FilingProgress) -> Void = { _ in }) async -> FilingRun {
        let started = Date()
        let shortlist = FolderShortlist(survey)
        let existing = Set(survey.order.map { $0.lowercased() })
        let kept = Dictionary(survey.order.map { ($0.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        let units = units(of: survey, only: only, pieceSize: pieceSize)
        let folderAnswers = units.contains { $0.folder != nil }
        var proposed: [String] = []
        var calls: [FilingCall] = []
        var answers: [String: Answer] = [:]
        var setAside: [FilingRun.SetAside] = []
        var stopped = false
        var total = units.reduce(0) { $0 + $1.counted }
        var done = 0
        progress(FilingProgress(done: 0, total: total))

        // One request for a batch of units; the answers it gave, by the path of what each is for.
        func ask(_ batch: [Unit], also: Set<String>) async -> [String: Answer] {
            let asked = batch.flatMap(\.asked)
            let request = FilingPrompt.text(lines: (["LOOSE FILES"] + batch.flatMap(\.lines)).joined(separator: "\n"), search: batch.flatMap(\.search),
                                            survey: survey, shortlist: shortlist, proposed: proposed, also: also, folderAnswers: folderAnswers)
            let clock = Date()
            var call = FilingCall(files: asked.map(\.path), request: request, reply: nil, error: nil, seconds: 0)
            var found: [String: Answer] = [:]
            do {
                let reply = try await model.answer(request, schema: FilingPrompt.schema)
                call.reply = reply
                let matcher = Matcher(asked)
                for item in Answer.read(reply.text) {
                    guard let entry = matcher.entry(for: item.file) else {
                        setAside.append(.init(file: item.file, answer: item.said, why: "Nothing asked about has that name"))
                        continue
                    }
                    if found[entry.path] != nil {
                        setAside.append(.init(file: entry.path, answer: item.said, why: "Answered twice; the first answer is kept"))
                        continue
                    }
                    found[entry.path] = item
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
            return found
        }

        for batch in batches(of: units, batchSize: batchSize) {
            if Task.isCancelled { stopped = true; break }
            for (path, answer) in await ask(batch, also: []) where answers[path] == nil { answers[path] = answer }
            done += batch.reduce(0) { $0 + $1.counted }
            progress(FilingProgress(done: done, total: total))
            if stopped { break }
        }

        // The second look. Left out: a single file with no answer; a loose folder with no answer for it or for
        // anything in it. Look-alike: an answer whose place is new but for how a kept folder's name is written.
        var unanswered: [String] = []
        var secondLook = 0
        if !stopped {
            let failed = Set(calls.filter { $0.error != nil }.flatMap(\.files))
            func isLeftOut(_ unit: Unit) -> Bool {
                guard !unit.asked.contains(where: { failed.contains($0.path) }) else { return false }
                if let folder = unit.folder {
                    return !units.contains { $0.folder == folder && $0.asked.contains { answers[$0.path] != nil } }
                }
                return answers[unit.asked[0].path] == nil
            }
            func lookAlike(_ entry: HomeSurvey.File) -> String? {
                guard let answer = answers[entry.path], answer.action == "move", let place = place(answer.to, survey: survey, kept: kept) else { return nil }
                return Self.lookAlike(of: place, kept: kept, children: shortlist.children)
            }
            let again = units.filter { unit in isLeftOut(unit) || unit.asked.contains { lookAlike($0) != nil } }
            if !again.isEmpty {
                let wanted = Set(again.flatMap { unit in
                    isLeftOut(unit) ? unit.asked.map(\.path) : unit.asked.filter { lookAlike($0) != nil }.map(\.path)
                })
                let also = Set(again.flatMap { $0.asked.compactMap(lookAlike) })
                total += again.reduce(0) { $0 + $1.counted }
                progress(FilingProgress(done: done, total: total))
                for batch in batches(of: again, batchSize: batchSize) {
                    if Task.isCancelled { stopped = true; break }
                    for (path, answer) in await ask(batch, also: also) where wanted.contains(path) { answers[path] = answer }
                    secondLook += 1
                    done += batch.reduce(0) { $0 + $1.counted }
                    progress(FilingProgress(done: done, total: total))
                    if stopped { break }
                }
            }
            if !stopped {
                unanswered = units.filter { $0.folder == nil && answers[$0.asked[0].path] == nil && !failed.contains($0.asked[0].path) }.map { $0.asked[0].path }
                for path in unanswered { setAside.append(.init(file: path, answer: "", why: "No answer from the model, though asked twice")) }
            }
        }

        let made = proposals(from: answers, units: units, survey: survey, kept: kept, children: shortlist.children, by: model.name, batch: id)
        var run = FilingRun(id: id, started: started, seconds: Date().timeIntervalSince(started), model: model.name, home: survey.home.path,
                            folders: survey.order.count, looseFiles: units.filter { $0.folder == nil }.count + Set(units.compactMap(\.folder)).count,
                            cutShort: survey.cutShort, calls: calls, proposals: made.proposals, setAside: setAside + made.setAside, stopped: stopped)
        run.insideItems = units.filter { $0.folder != nil }.reduce(0) { $0 + $1.asked.count - 1 }
        // Only the folders a request was answered for: a failed or stopped request replaces nothing.
        let replied = Set(calls.filter { $0.reply != nil }.flatMap(\.files))
        run.askedFolders = Set(units.compactMap(\.folder)).filter(replied.contains).sorted().map { HomeSurvey.url(of: $0, home: survey.home).standardized.path }
        run.secondLook = secondLook
        run.unanswered = unanswered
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

    /// Which of the items a request asked about an answer is for: by its path as written, without regard to
    /// case, or by its name when only one of them has it (a model now and then writes the right name under the
    /// wrong folder, or the name alone).
    struct Matcher {
        let byPath: [String: HomeSurvey.File]
        let byLowerPath: [String: HomeSurvey.File]
        let byName: [String: [HomeSurvey.File]]

        init(_ asked: [HomeSurvey.File]) {
            byPath = Dictionary(asked.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
            byLowerPath = Dictionary(asked.map { ($0.path.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
            // The same folder heads every piece of it in a request: one item, not several of one name.
            byName = Dictionary(grouping: byPath.values, by: { $0.name })
        }

        func entry(for said: String) -> HomeSurvey.File? {
            let written = said.trimmingCharacters(in: .whitespaces)
            let cleaned = written.count > 1 && written.hasSuffix("/") ? String(written.dropLast()) : written
            let name = (cleaned as NSString).lastPathComponent
            return byPath[written] ?? byPath[cleaned] ?? byLowerPath[cleaned.lowercased()] ?? byName[name].flatMap { $0.count == 1 ? $0[0] : nil }
        }
    }

    /// A folder's name with only its letters and digits, in lower case: "shop_signage", "Shop-Signage" and
    /// "ShopSignage" are alike.
    static func alikeKey(_ name: String) -> String {
        String(String.UnicodeScalarView(name.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
    }

    /// For a place (a path from the home, kept folders written as they are): the kept folder beside its first new
    /// part whose name is that part's but for how it is written, when there is exactly one. Nil when the place is
    /// all kept folders, or its first new part is like nothing beside it.
    static func lookAlike(of place: String, kept: [String: String], children: [String: [String]]) -> String? {
        var made = ""
        for part in place.split(separator: "/").map(String.init) {
            let next = made.isEmpty ? part : made + "/" + part
            guard kept[next.lowercased()] == nil else {
                made = kept[next.lowercased()]!
                continue
            }
            let key = alikeKey(part)
            guard !key.isEmpty else { return nil }
            let alike = children[made, default: []].filter { alikeKey(FolderShortlist.name($0)) == key }
            return alike.count == 1 ? alike[0] : nil
        }
        return nil
    }

    static let notACopy = "Not a copy of anything you keep"

    /// The answers made proposals, after the program's own checks. In order: the single files, then each loose
    /// folder followed by what in it was answered for on its own.
    static func proposals(from answers: [String: Answer], units: [Unit], survey: HomeSurvey, kept: [String: String], children: [String: [String]],
                          by: String, batch: String) -> (proposals: [Proposal], setAside: [FilingRun.SetAside]) {
        var proposals: [Proposal] = []
        var setAside: [FilingRun.SetAside] = []
        // Where each folder asked about goes, once its answer is known to be one that can be carried out: for
        // telling that an answer for something inside it says nothing new.
        var goesTo: [String: String] = [:]
        var trashed: Set<String> = []

        func parent(_ path: String) -> String { (path as NSString).deletingLastPathComponent }
        func make(_ entry: HomeSurvey.File, _ action: Proposal.Action, to: String? = nil, name: String? = nil, reason: String,
                  contents: Bool = false, flag: String? = nil) {
            var proposal = Proposal(by: by, batch: batch, item: survey.url(of: entry), action: action,
                                    to: to.map { $0.isEmpty ? survey.home : survey.home.appendingPathComponent($0, isDirectory: true) }, name: name, reason: reason)
            if contents { proposal.contents = true }
            proposal.flag = flag
            if let inside = entry.inside { proposal.inside = HomeSurvey.url(of: inside, home: survey.home).standardized.path }
            proposals.append(proposal)
        }
        /// Where an item inside a loose folder ends up if nothing is said for it: with the nearest folder it is
        /// in that moves (nil when none does), and whether a folder it is in goes to the Trash.
        func carried(_ entry: HomeSurvey.File) -> (dir: String?, trashed: Bool) {
            var at = parent(entry.path)
            while let top = entry.inside, at.count >= top.count {
                if trashed.contains(at) { return (nil, true) }
                if let place = goesTo[at] {
                    let rest = String(parent(entry.path).dropFirst(at.count))
                    return (place + rest, false)
                }
                at = parent(at)
            }
            return (nil, false)
        }

        var seen = Set<String>()
        for entry in units.flatMap(\.asked) where seen.insert(entry.path).inserted {
            guard let item = answers[entry.path] else { continue }
            let reason = item.reason.trimmingCharacters(in: .whitespacesAndNewlines)
            let isInside = entry.inside != nil
            let under = isInside ? carried(entry) : (dir: nil, trashed: false)
            switch item.action {
            case "trash":
                if under.trashed { continue }
                if entry.identicalTo != nil {
                    make(entry, .trash, reason: reason)
                } else {
                    make(entry, .trash, reason: reason, flag: notACopy)
                }
                if entry.isFolder { trashed.insert(entry.path) }
            case "move":
                guard let place = place(item.to, survey: survey, kept: kept) else {
                    setAside.append(.init(file: entry.path, answer: item.said, why: "Not a folder files can be filed in"))
                    continue
                }
                let alike = Self.lookAlike(of: place, kept: kept, children: children).map { "Looks like the folder “\(FolderShortlist.name($0))” that is already there" }
                if entry.isFolder {
                    // For a folder, the place is the path the folder itself should have.
                    if place.lowercased() == entry.path.lowercased() {
                        if !isInside { make(entry, .leave, reason: reason) }
                        continue
                    }
                    if place.lowercased().hasPrefix(entry.path.lowercased() + "/") {
                        setAside.append(.init(file: entry.path, answer: item.said, why: "A folder cannot go inside itself"))
                        continue
                    }
                    // Said already by the folder it is in.
                    if let dir = under.dir, (dir + "/" + entry.name).lowercased() == place.lowercased() { continue }
                    goesTo[entry.path] = place
                    if kept[place.lowercased()] != nil {
                        make(entry, .move, to: place, reason: reason, contents: true)
                    } else {
                        let name = FolderShortlist.name(place)
                        make(entry, .move, to: parent(place), name: name == entry.name ? nil : name, reason: reason, flag: alike)
                    }
                } else {
                    // For a file, the place is the folder it goes into.
                    if place.lowercased() == parent(entry.path).lowercased() {
                        if !isInside { make(entry, .leave, reason: reason) }
                        continue
                    }
                    if let dir = under.dir, dir.lowercased() == place.lowercased() { continue }
                    make(entry, .move, to: place, reason: reason, flag: alike)
                }
            case "leave":
                // Something inside a loose folder that stays in it needs no line of its own.
                if !isInside { make(entry, .leave, reason: reason) }
            default:
                setAside.append(.init(file: entry.path, answer: item.said, why: "Not move, trash or leave"))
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

/// Every run of the filing assistant: what was sent, what came back, what became proposals and what was set
/// aside. One JSON file a run in a folder beside the record of changes ("Filing Runs"), so anyone can read exactly
/// what a model was shown and said. Kept in memory only for tests.
///
/// The text of the requests is by far the largest part of a record (about 140 KB a request: each carries the
/// outline of the home). So a record is kept whole for 30 days and then slimmed: the requests' text is dropped,
/// and what was asked about, every answer, every proposal and the cost stay for good. The newest records are also
/// slimmed, oldest first, while all of them together take more than 200 MB.
public actor FilingRunStore {
    public nonisolated let folder: URL?
    private var kept: [FilingRun] = []

    /// How long a record keeps the text of its requests.
    public static let wholeFor: TimeInterval = 30 * 24 * 3600
    /// The most all records together may take before the oldest whole ones are slimmed early.
    public static let mostBytes = 200_000_000

    public init(folder: URL?) {
        self.folder = folder
    }

    public init() {
        folder = nil
    }

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    /// Keeps a run; returns the file it was written to. Older records are slimmed as they come due.
    @discardableResult
    public func keep(_ run: FilingRun) -> URL? {
        kept.append(run)
        guard let folder else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = run.started.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day().time(includingFractionalSeconds: false)
            .timeSeparator(.omitted))
        let file = folder.appendingPathComponent("\(stamp) \(run.id.prefix(8)).json")
        guard let data = try? Self.encoder.encode(run), (try? data.write(to: file, options: .withoutOverwriting)) != nil else { return nil }
        tidy()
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

    /// Slims the records that are due: those older than `wholeFor`, and the oldest whole ones while all records
    /// together take more than `mostBytes`. Returns how many were slimmed.
    @discardableResult
    public func tidy(now: Date = Date(), mostBytes: Int = mostBytes) -> Int {
        guard let folder else { return 0 }
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? [])
            .filter { $0.pathExtension == "json" }
            .compactMap { url -> (url: URL, changed: Date, size: Int)? in
                guard let values = try? url.resourceValues(forKeys: Set(keys)), let changed = values.contentModificationDate else { return nil }
                return (url, changed, values.fileSize ?? 0)
            }
            // By name: the names begin with when the run started.
            .sorted { $0.url.lastPathComponent < $1.url.lastPathComponent }
        var total = files.reduce(0) { $0 + $1.size }
        var slimmed = 0
        for file in files {
            let old = now.timeIntervalSince(file.changed) >= Self.wholeFor
            guard old || total > mostBytes else { continue }
            guard let smaller = Self.slim(file.url, now: now) else { continue }
            total -= file.size - smaller
            slimmed += 1
        }
        return slimmed
    }

    /// Drops the text of a record's requests, keeping the file's date. Returns the record's new size; nil when it
    /// was slimmed before or cannot be read.
    static func slim(_ file: URL, now: Date) -> Int? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: file), var run = try? decoder.decode(FilingRun.self, from: data), run.requestsDropped == nil else { return nil }
        for index in run.calls.indices { run.calls[index].request = "" }
        run.requestsDropped = now
        guard let smaller = try? encoder.encode(run) else { return nil }
        let changed = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        guard (try? smaller.write(to: file, options: .atomic)) != nil else { return nil }
        if let changed { try? FileManager.default.setAttributes([.modificationDate: changed], ofItemAtPath: file.path) }
        return smaller.count
    }
}
