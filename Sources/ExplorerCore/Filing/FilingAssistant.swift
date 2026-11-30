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

/// A piece of a model's answer as it is written.
public enum FilingPiece: Sendable, Equatable {
    /// More of the answer's text: what follows what came before.
    case text(String)
    /// The answer whole, with what it used. The last piece.
    case reply(FilingReply)
}

/// What asks a language model where files go: OpenAI's Responses API in the app (`OpenAIFiling`), a stand-in in
/// tests. It gets the whole request and the schema of the answer, and returns the answer as it came.
public protocol FilingModel: Sendable {
    /// The model's name, as proposals are signed with it ("gpt-6.2-sol").
    var name: String { get }
    /// Dollars per million tokens: fresh input, cached input, output. Nil when not known.
    var price: (input: Double, cached: Double, output: Double)? { get }
    func answer(_ request: String, schema: Data) async throws -> FilingReply
    /// The answer as it is written: its text piece by piece, then the reply whole. Ending without a reply means
    /// the asking was given up. What cannot tell its answer before it is whole gives the reply alone (as below).
    func answering(_ request: String, schema: Data) -> AsyncThrowingStream<FilingPiece, Error>
}

extension FilingModel {
    public func answering(_ request: String, schema: Data) -> AsyncThrowingStream<FilingPiece, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    continuation.yield(.reply(try await answer(request, schema: schema)))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// An error of a request that asking for less cannot cure: the key is refused, or there is nothing left to spend.
/// A run does not go on to smaller requests after one (`FilingAssistant.run`).
public protocol FilingFailureForGood: Error {
    var isForGood: Bool { get }
}

/// An error from asking after which the request was paid for all the same: the server answered, and what it
/// answered could not be used (cut off at the model's own limit, no list of files in it). `used`: what the server
/// said the request used.
public protocol FilingFailurePaid: Error {
    var used: FilingUsed? { get }
}

/// What a request used, as the server counted it.
public struct FilingUsed: Codable, Sendable, Equatable {
    public var inputTokens: Int
    public var cachedTokens: Int
    public var outputTokens: Int

    public init(inputTokens: Int, cachedTokens: Int, outputTokens: Int) {
        self.inputTokens = inputTokens
        self.cachedTokens = cachedTokens
        self.outputTokens = outputTokens
    }
}

/// One request of a run, kept whole so that anyone can read what was sent and what came back.
public struct FilingCall: Codable, Sendable, Equatable {
    public var files: [String]
    public var request: String
    public var reply: FilingReply?
    public var error: String?
    public var seconds: Double
    /// For a request that ended without a reply while its answer was being written (stopped, or the connection
    /// lost): the text that had come, whose whole answers were kept.
    public var partial: String? = nil
    /// For such a request: the files that part answered for. A single file by its own answer; a loose folder,
    /// or a piece of one, by an answer for it or for something in it (one answer for a folder goes for everything
    /// in it), except the last one anything was answered for, where the answer broke off.
    public var answeredOfPartial: [String]? = nil

    /// For a request the server answered with something that could not be used: what it used, which was paid for.
    public var used: FilingUsed? = nil

    /// The files this request answered for: all of them when it was replied to, and what the part that came
    /// answered for when it was not.
    public var answered: [String] { reply != nil ? files : (answeredOfPartial ?? []) }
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
    /// The part of `cost` that is told from lengths, not from what a reply said it used: the requests that ended
    /// with no reply after part of their answer had come. Nil when there is none.
    public var estimatedPart: Double? = nil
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
    /// Set when a request larger than the usual size ended in an error and the run asked about its items again,
    /// and about everything after, in requests of the usual size: how many items that request had asked about.
    /// Nil for a run that kept to its size.
    public var fellBackFrom: Int? = nil
    public var inputTokens: Int { calls.compactMap(\.reply).reduce(0) { $0 + $1.inputTokens } }
    public var outputTokens: Int { calls.compactMap(\.reply).reduce(0) { $0 + $1.outputTokens } }
    public var failedCalls: Int { calls.filter { $0.error != nil }.count }
    /// What a request that failed asked about and no request was answered for (a request stopped by the user is
    /// not a failure): what the run did not get to ask.
    public var filesNotAsked: [String] {
        let answered = Set(calls.flatMap(\.answered))
        var seen = Set<String>()
        return calls.filter { $0.error != nil && $0.error != "stopped" }.flatMap(\.files).filter { !answered.contains($0) && seen.insert($0).inserted }
    }
}

/// What a run has for the user while it is still under way: given as it comes, so that the first suggestions
/// can be looked at while the rest are asked about. Taken by `ProposalStore.take`.
public struct FilingDelivery: Sendable, Equatable {
    /// Proposals that are new, and proposals that take the place of one given before for the same item (a second
    /// look answered differently).
    public var proposals: [Proposal]
    /// Proposals given before that no longer hold, by their ids.
    public var withdrawn: [String]
    /// The loose folders (whole paths) every request about which is now answered: what was waiting for things
    /// inside them from an earlier run is out of date.
    public var askedFolders: [String]
    /// The run these come from (its proposals' `batch`). What the run itself gave earlier for things inside one
    /// of `askedFolders` stays: it is part of the new answer.
    public var run: String? = nil
}

/// Asks a model where the loose files and loose folders of a home belong and makes its answers into proposals
/// for the user to review. Nothing is moved here: `FileOperations.file` moves what the user ticks.
///
/// As in the lab (`explorer-filing-lab`, EXPERIMENTS.md sections 5, 10, 11 and 15): 40 items a request, 200 with
/// the model measured with requests that large; a loose folder goes with everything in it, each file and folder
/// inside an item of its own, in pieces when it holds more than a request takes; a new folder proposed in one
/// request is listed for the next, so that what belongs together ends up together; every file of a request is
/// given to the word search that picks the kept folders shown. What was never suggested before is asked about
/// first, so the suggestions the user has not seen come first.
///
/// **Fewer, larger requests cost less**: the folders two files have in common are shown once, not once a request.
/// With gpt-6.2-sol one request for 199 loose files gave the answers of five requests of 40 for 60 to 75% of the
/// input, and one for 1,001 files was right on every file. The cheaper models are not asked that way: one stops
/// at its limit of output before the answer is whole, another answers a tenth of the list and calls it done.
///
/// **A large request that fails does not cost the run.** A key may allow fewer tokens a minute than one large
/// request holds, or a server may front the model with a smaller window: such a request is refused however often
/// it is sent, where requests of 40 items go through. So when a request for more than 40 items ends in an error,
/// the run asks about the same items again in requests of 40, and stays with that size to its end.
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
/// - **Never into a git repository**, nor into a folder inside one, there already or yet to be made. A repository
///   can be anywhere, also where a survey does not look, so besides the ones the survey met the disk is asked on
///   the way up from the place. Such an answer is set aside and the item stays where it is.
public enum FilingAssistant {
    /// Items a request asks about at most, and items of one loose folder in one request at most.
    public static let batchSize = 40
    /// About how many tokens a text is, where no reply says: a token is about four characters of such text.
    static func tokens(in text: String) -> Int { max(1, text.utf8.count / 4) }
    /// The same for a model measured with larger requests.
    public static let largeBatchSize = 200

    /// True for the model the lab measured with large requests, under whatever a server calls it
    /// ("openai/gpt-6.2-sol"). Two things were seen of it: its answers are as good for 200 files in one request as
    /// for 40, and it writes its answer from the first second, so what it has answered can be shown while it writes.
    public static func takesLargeRequests(_ model: String) -> Bool {
        (model.split(separator: "/").last.map(String.init) ?? model).lowercased() == "gpt-6.2-sol"
    }

    /// Items one request to `model` asks about at most.
    public static func requestSize(for model: String) -> Int {
        takesLargeRequests(model) ? largeBatchSize : batchSize
    }

    /// How many requests `items` loose items take with `model`, before any second look: for telling what a run
    /// may cost from the counts alone.
    public static func requests(forItems items: Int, model: String) -> Int {
        let size = requestSize(for: model)
        return (max(0, items) + size - 1) / size
    }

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
    /// and loose folders to ask about (paths from the home); all of them when nil. `elsewhere`: the loose files and
    /// loose folders the user wants moved, each with the folders turned down for it (`FilingPrompt.wanted`).
    static func units(of survey: HomeSurvey, only: Set<String>?, pieceSize: Int, elsewhere: [String: [String]] = [:]) -> [Unit] {
        var units: [Unit] = []
        for file in survey.loose where only?.contains(file.path) ?? true {
            units.append(Unit(lines: FilingPrompt.lines(for: file) + FilingPrompt.wanted(elsewhere[file.path]), asked: [file], search: [file],
                              folder: nil, counted: 1))
        }
        for folder in survey.looseFolders where only?.contains(folder.top.path) ?? true {
            let wanted = FilingPrompt.wanted(elsewhere[folder.top.path])
            if folder.summarized {
                units.append(Unit(lines: FilingPrompt.lines(forFolder: folder.top, summary: true) + wanted, asked: [folder.top], search: [folder.top],
                                  folder: folder.top.path, counted: 1))
                continue
            }
            let rest = folder.items
            for start in stride(from: 0, to: max(1, rest.count), by: max(1, pieceSize)) {
                let piece = Array(rest[min(start, rest.count)..<min(rest.count, start + pieceSize)])
                var lines = FilingPrompt.lines(forFolder: folder.top, below: rest.count > pieceSize ? (piece.count, rest.count) : nil) + wanted
                lines += piece.flatMap { FilingPrompt.lines(for: $0) }
                units.append(Unit(lines: lines, asked: [folder.top] + piece, search: [folder.top] + piece.filter { !$0.isFolder },
                                  folder: folder.top.path, counted: piece.count + (start == 0 ? 1 : 0)))
            }
        }
        return units
    }

    /// The units with the most recently changed first, so that what the user has had in hand last is asked about
    /// first and shows first: a single file by when it was last changed, a loose folder by the newest of the
    /// folder itself and what is in it (a folder unpacked today from an old archive is new; so is an old folder
    /// with a file changed today). A folder's pieces stay together and in their order; of the same moment, the
    /// order is kept (by name).
    static func newestFirst(_ units: [Unit]) -> [Unit] {
        var order: [String] = []
        var parts: [String: [Unit]] = [:]
        var newest: [String: Date] = [:]
        for unit in units {
            let key = unit.folder.map { "folder " + $0 } ?? "file " + unit.asked[0].path
            if parts[key] == nil { order.append(key) }
            parts[key, default: []].append(unit)
            newest[key] = max(newest[key] ?? .distantPast, unit.asked.map(\.modified).max() ?? .distantPast)
        }
        let ranked = order.enumerated().sorted { a, b in
            let (x, y) = (newest[a.element] ?? .distantPast, newest[b.element] ?? .distantPast)
            return x != y ? x > y : a.offset < b.offset
        }
        return ranked.flatMap { parts[$0.element] ?? [] }
    }

    /// The units with what was never suggested before first, so that the first request asks about the items the
    /// user has not seen yet, and asks about them first. `suggestedBefore`: whole paths of the loose files and
    /// loose folders that had a proposal before this run. A loose folder goes by the folder itself, and its pieces
    /// stay together; otherwise the order is kept.
    static func newFirst(_ units: [Unit], suggestedBefore: Set<String>, home: URL) -> [Unit] {
        guard !suggestedBefore.isEmpty else { return units }
        func seen(_ unit: Unit) -> Bool {
            let path = unit.folder ?? unit.asked[0].path
            return suggestedBefore.contains(HomeSurvey.url(of: path, home: home).standardized.path)
        }
        return units.filter { !seen($0) } + units.filter(seen)
    }

    /// A unit as units of at most `pieceSize` items: a single file as it is, a loose folder's piece as smaller
    /// pieces, each headed by the folder and saying how much of the folder follows. What a run does with the
    /// units it built for large requests when it has to go on with small ones.
    static func recut(_ unit: Unit, pieceSize: Int, survey: HomeSurvey) -> [Unit] {
        guard let folder = unit.folder, unit.asked.count - 1 > pieceSize, pieceSize > 0 else { return [unit] }
        let top = unit.asked[0]
        let items = Array(unit.asked.dropFirst())
        let whole = survey.looseFolders.first { $0.top.path == folder }?.items.count ?? items.count
        // The folder itself was counted with its first piece.
        let extra = unit.counted - items.count
        // The line saying the user wants the folder moved, when it was asked about that way.
        let wanted = unit.lines.filter { $0.hasPrefix(FilingPrompt.wantedMoved) }.prefix(1)
        return stride(from: 0, to: items.count, by: pieceSize).map { start in
            let piece = Array(items[start..<min(items.count, start + pieceSize)])
            return Unit(lines: FilingPrompt.lines(forFolder: top, below: (piece.count, whole)) + wanted + piece.flatMap { FilingPrompt.lines(for: $0) },
                        asked: [top] + piece, search: [top] + piece.filter { !$0.isFolder }, folder: folder,
                        counted: piece.count + (start == 0 ? extra : 0))
        }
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

    /// `only`: the loose files and loose folders to ask about (paths from the home); all of them when nil.
    /// `batchSize`, `pieceSize`: items a request asks about at most, and items of one loose folder in a request at
    /// most; what suits the model when nil.
    ///
    /// `elsewhere`: the loose files and loose folders (paths from the home) the user asked another place for, each with
    /// the folders turned down for it (paths from the home): each is asked about saying so (`FilingPrompt.wanted`).
    ///
    /// `suggestedBefore`: whole paths of the loose files and loose folders that had a proposal before this run;
    /// everything else is asked about first (`newFirst`). Within that, the most recently changed is asked about
    /// first (`newestFirst`): the page fills in the order the suggestions come.
    ///
    /// `deliver` is given what the run has for the user as it comes: after every request, and while a request is
    /// being answered where the model writes its answer from the start (no oftener than every `deliverEvery`
    /// seconds). Whoever passes it adds nothing afterwards: everything in the run's `proposals` was given. What is
    /// suggested for things inside a loose folder is given as it comes too. Only the folder's own proposal waits
    /// until every request about that folder is answered: an answer for something inside it that goes elsewhere
    /// may still come, and the folder moved before that would take it along.
    public static func run(survey: HomeSurvey, model: FilingModel, only: Set<String>? = nil, batchSize: Int? = nil,
                           pieceSize: Int? = nil, id: String = UUID().uuidString.lowercased(),
                           suggestedBefore: Set<String> = [], elsewhere: [String: [String]] = [:],
                           progress: @Sendable (FilingProgress) -> Void = { _ in },
                           deliverEvery: TimeInterval = 1,
                           deliver: (@Sendable (FilingDelivery) async -> Void)? = nil) async -> FilingRun {
        let started = Date()
        let shortlist = FolderShortlist(survey)
        let existing = Set(survey.order.map { $0.lowercased() })
        let kept = Dictionary(survey.order.map { ($0.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        // How many items a request holds: the model's size, until a large request fails.
        var size = batchSize ?? requestSize(for: model.name)
        var fellBackFrom: Int?
        // What was never suggested before first, and of those (and of the rest) the most recently changed first.
        let units = newFirst(newestFirst(units(of: survey, only: only, pieceSize: pieceSize ?? size, elsewhere: elsewhere)), suggestedBefore: suggestedBefore, home: survey.home)
        let folderAnswers = units.contains { $0.folder != nil }
        // Read while it is written only where that shows anything, and where someone is shown it.
        let asItComes = deliver != nil && takesLargeRequests(model.name)
        var proposed: [String] = []
        var calls: [FilingCall] = []
        var answers: [String: Answer] = [:]
        /// Whether the last request ended in an error asking for less cannot cure.
        var lastFailureIsForGood = false
        var setAside: [FilingRun.SetAside] = []
        var stopped = false
        var total = units.reduce(0) { $0 + $1.counted }
        var done = 0
        progress(FilingProgress(done: 0, total: total))

        // What was given so far. A proposal is made once and is the same one every time after (`made`), so one
        // that was given is known by its id.
        var made: [String: Proposal] = [:]
        var given: [String: Proposal] = [:]
        var announced: Set<String> = []
        var lastGiven = Date.distantPast
        // The requests still to come that ask about each loose folder, and each folder's whole path.
        var piecesLeft: [String: Int] = [:]
        // A repository lying loose is asked about as one item. Once that is answered it counts as a loose folder
        // answered whole: a look made before repositories were one item listed it like any loose folder, and what
        // that suggested for things inside it must not wait on (filed, it took tracked files out of the repository).
        let looseRepositories = Set(units.filter { $0.folder == nil }.map { $0.asked[0].path }
            .filter { HomeSurvey.isRepository(HomeSurvey.url(of: $0, home: survey.home)) })
        let wholePath = Dictionary(Set(units.compactMap(\.folder)).union(looseRepositories).map { ($0, HomeSurvey.url(of: $0, home: survey.home).standardized.path) },
                                   uniquingKeysWith: { first, _ in first })

        /// The loose folders every request about which was answered. Only for such a folder does the new answer
        /// stand for all of it, so only for such a one is what was waiting for things inside it out of date. (A
        /// folder cut into several requests was announced as soon as one of them was answered: when the run was
        /// stopped, or a later one failed, the suggestions waiting for the pieces not asked about were thrown
        /// out with nothing in their place.)
        func answeredWhole() -> Set<String> {
            let replied = Set(calls.flatMap(\.answered))
            return Set(units.compactMap(\.folder)).filter { folder in
                units.filter { $0.folder == folder }.allSatisfy { unit in unit.asked.allSatisfy { replied.contains($0.path) } }
            }.union(looseRepositories.filter(replied.contains))
        }

        /// Gives what there is that was not given yet. `everything`: also the proposal held back for a loose folder
        /// that later requests still ask about.
        func give(everything: Bool = false) async {
            guard let deliver else { return }
            lastGiven = Date()
            let now = proposals(from: answers, units: units, survey: survey, kept: kept, children: shortlist.children, by: model.name, batch: id,
                                reusing: &made).proposals
            // Held back: the own proposal of a loose folder that is still being asked about. What is suggested
            // for things inside it is given as it comes. (All of it was held until the folder's last request was
            // answered: for a folder of a thousand files, asked about in six requests, nothing showed for the
            // whole run.)
            let open = everything ? [] : Set(piecesLeft.filter { $0.value > 0 }.keys.compactMap { wholePath[$0] })
            var new: [Proposal] = []
            for proposal in now where !(proposal.inside == nil && open.contains(proposal.item)) && given[proposal.item]?.id != proposal.id {
                new.append(proposal)
                given[proposal.item] = proposal
            }
            let holding = Set(now.map(\.item))
            let gone = given.filter { !holding.contains($0.key) }
            for item in gone.keys { given[item] = nil }
            // Only the folders every request about which was answered: a failed or stopped request replaces nothing.
            let folders = answeredWhole().filter { !announced.contains($0) && !open.contains(wholePath[$0] ?? "") }
            announced.formUnion(folders)
            guard !new.isEmpty || !gone.isEmpty || !folders.isEmpty else { return }
            await deliver(FilingDelivery(proposals: new, withdrawn: gone.values.map(\.id).sorted(), askedFolders: folders.compactMap { wholePath[$0] }.sorted(),
                                         run: id))
        }

        // One request for a batch of units. Its answers are kept as they are read: the first answer for each
        // item, or, for a second look, the answers for what is `wanted` (in place of what was answered before).
        func ask(_ batch: [Unit], also: Set<String>, wanted: Set<String>? = nil) async {
            let asked = batch.flatMap(\.asked)
            let request = FilingPrompt.text(lines: (["LOOSE FILES"] + batch.flatMap(\.lines)).joined(separator: "\n"), search: batch.flatMap(\.search),
                                            survey: survey, shortlist: shortlist, proposed: proposed, also: also, folderAnswers: folderAnswers)
            let clock = Date()
            var call = FilingCall(files: asked.map(\.path), request: request, reply: nil, error: nil, seconds: 0)
            var found: Set<String> = []
            let matcher = Matcher(asked)
            func take(_ item: Answer) {
                guard let entry = matcher.entry(for: item.file) else {
                    setAside.append(.init(file: item.file, answer: item.said, why: "Nothing asked about has that name"))
                    return
                }
                guard found.insert(entry.path).inserted else {
                    setAside.append(.init(file: entry.path, answer: item.said, why: "Answered twice; the first answer is kept"))
                    return
                }
                if let wanted {
                    if wanted.contains(entry.path) { answers[entry.path] = item }
                } else if answers[entry.path] == nil {
                    answers[entry.path] = item
                }
                let to = item.to.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if item.action == "move", !to.isEmpty, !existing.contains(to.lowercased()) { proposed.append(to) }
            }
            var reader = AnswerReader()
            lastFailureIsForGood = false
            do {
                var whole: FilingReply?
                if asItComes {
                    let counted = batch.reduce(0) { $0 + $1.counted }
                    for try await piece in model.answering(request, schema: FilingPrompt.schema) {
                        switch piece {
                        case .text(let more):
                            let items = reader.read(more)
                            guard !items.isEmpty else { continue }
                            items.forEach(take)
                            progress(FilingProgress(done: done + min(found.count, counted), total: total))
                            if Date().timeIntervalSince(lastGiven) >= deliverEvery { await give() }
                        case .reply(let reply):
                            whole = reply
                        }
                    }
                } else {
                    whole = try await model.answer(request, schema: FilingPrompt.schema)
                }
                // No reply at the end: the asking was given up (Stop). What was read until then is kept.
                guard let whole else { throw CancellationError() }
                call.reply = whole
                // What the reply holds beyond what was read as it came: all of it, for a reply that came whole.
                AnswerReader.answers(in: whole.text).dropFirst(reader.count).forEach(take)
            } catch {
                // Stopping shows as the request's own error (a cancelled task, or a cancelled connection).
                if Task.isCancelled || error is CancellationError {
                    call.error = "stopped"
                    stopped = true
                } else {
                    call.error = String(describing: error)
                    lastFailureIsForGood = (error as? any FilingFailureForGood)?.isForGood == true
                }
                // What had come of an answer that never became a reply is kept with the record: its whole
                // answers count.
                if reader.count > 0 { call.partial = reader.text }
                // An answer that came and could not be used was paid for: what it used is kept.
                call.used = (error as? any FilingFailurePaid)?.used
            }
            call.seconds = Date().timeIntervalSince(clock)
            calls.append(call)
        }

        /// Asks about `list`, a request at a time; how many requests it made that were answered or failed for
        /// good. A request for more than the usual number of items that is refused before any of its answer came
        /// is not the end of its items: they are asked about again in requests of the usual size, which the run
        /// then keeps to (whoever refused one large request will refuse the next). Not after an error asking for
        /// less cannot cure (the key refused, nothing left to spend): the same items were sent five more times.
        ///
        /// A request that failed after part of its answer had come (the connection was lost, the answer was cut
        /// off) is another matter: its size was not refused. What it did answer is kept, and only the items it
        /// left unanswered are asked about once more, in one request. (They were all asked again in small
        /// requests, the answered ones paid for a second time, and the rest of the run kept to the dearer size.)
        func askAll(_ list: [Unit], also: Set<String> = [], wanted: Set<String>? = nil) async -> Int {
            func smaller(_ units: [Unit]) -> [Unit] { units.flatMap { Self.recut($0, pieceSize: Self.batchSize, survey: survey) } }
            var queue = batches(of: fellBackFrom == nil ? list : smaller(list), batchSize: size)
            /// The requests in the queue that ask again about what a request left unanswered: such a one is not
            /// followed by another.
            var remainders: Set<Int> = []
            /// A loose folder's answers are held back while a request about it is still to come.
            func hold(from index: Int) {
                for folder in piecesLeft.keys { piecesLeft[folder] = 0 }
                for unit in queue[index...].joined() { if let folder = unit.folder { piecesLeft[folder, default: 0] += 1 } }
            }
            hold(from: 0)
            var index = 0, requests = 0
            while index < queue.count {
                if Task.isCancelled { stopped = true; break }
                let batch = queue[index]
                await ask(batch, also: also, wanted: wanted)
                let call = calls[calls.count - 1]
                if !stopped, fellBackFrom == nil, size > Self.batchSize, call.files.count > Self.batchSize, call.reply == nil, call.error != nil,
                   call.partial == nil, !lastFailureIsForGood {
                    fellBackFrom = call.files.count
                    size = Self.batchSize
                    queue = Array(queue[..<index]) + batches(of: smaller(Array(queue[index...].joined())), batchSize: size)
                    hold(from: index)
                    progress(FilingProgress(done: done, total: total))
                    continue
                }
                // Ended without a reply after part of its answer had come: which of its items that part left
                // unanswered. A single file, when it has no answer. A loose folder (or a piece of one) has answers
                // only for itself and for what goes somewhere else, so it is unanswered when nothing of it was
                // answered for, and so is the last one anything was answered for: the answer broke off there, and
                // more for it may have been to come. (Every loose folder counted as unanswered while anything in it
                // had no answer of its own, which is how a whole answer leaves it: all were asked about again.)
                var left: Set<Int> = []
                if wanted == nil, call.reply == nil, call.partial != nil {
                    let touched = batch.indices.filter { place in batch[place].asked.contains { answers[$0.path] != nil } }
                    left = Set(batch.indices.filter { place in
                        if batch[place].folder == nil { return answers[batch[place].asked[0].path] == nil }
                        return !touched.contains(place) || place == touched.last
                    })
                    calls[calls.count - 1].answeredOfPartial = batch.indices.filter { !left.contains($0) }.flatMap { batch[$0].asked.map(\.path) }
                }
                // What it left unanswered is asked about once more.
                var counted = batch
                var askedAgain = false
                if !stopped, wanted == nil, call.reply == nil, call.partial != nil, !lastFailureIsForGood, !remainders.contains(index) {
                    if !left.isEmpty {
                        counted = batch.indices.filter { !left.contains($0) }.map { batch[$0] }
                        queue.insert(left.sorted().map { batch[$0] }, at: index + 1)
                        remainders = Set(remainders.map { $0 > index ? $0 + 1 : $0 })
                        remainders.insert(index + 1)
                        askedAgain = true
                    }
                } else if !stopped, wanted == nil, call.reply == nil, call.partial != nil, !lastFailureIsForGood, !left.isEmpty,
                          call.files.count > Self.batchSize {
                    // What was asked about again broke off as well: this server cuts its answers short, and a request
                    // has to be small enough for its whole answer. What is still unanswered, and everything after
                    // it, is asked about in requests of the usual size, which the run then keeps to. (It was left
                    // unasked: two requests, each answered for as much as fits one answer, and no third.)
                    if fellBackFrom == nil { fellBackFrom = call.files.count }
                    size = Self.batchSize
                    counted = batch.indices.filter { !left.contains($0) }.map { batch[$0] }
                    let rest = left.sorted().map { batch[$0] } + Array(queue[(index + 1)...].joined())
                    queue = Array(queue[...index]) + batches(of: smaller(rest), batchSize: size)
                    remainders = remainders.filter { $0 <= index }
                    askedAgain = true
                }
                requests += 1
                index += 1
                done += counted.reduce(0) { $0 + $1.counted }
                for unit in batch { if let folder = unit.folder { piecesLeft[folder, default: 1] -= 1 } }
                // (What is asked again is still to come for its folders.)
                if askedAgain { hold(from: index) }
                progress(FilingProgress(done: done, total: total))
                await give()
                if stopped { break }
            }
            return requests
        }

        _ = await askAll(units)

        // The second look. Left out: a single file with no answer; a loose folder with no answer for it or for
        // anything in it. Look-alike: an answer whose place is new but for how a kept folder's name is written.
        var unanswered: [String] = []
        var secondLook = 0
        if !stopped {
            // What a failed request asked about is not asked about a second time, unless a later request was
            // answered for it (the smaller requests after a large one that failed).
            let failed = Set(calls.filter { $0.error != nil }.flatMap(\.files)).subtracting(calls.flatMap(\.answered))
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
                secondLook = await askAll(again, also: also, wanted: wanted)
            }
            if !stopped {
                unanswered = units.filter { $0.folder == nil && answers[$0.asked[0].path] == nil && !failed.contains($0.asked[0].path) }.map { $0.asked[0].path }
                for path in unanswered { setAside.append(.init(file: path, answer: "", why: "No answer from the model, though asked twice")) }
            }
        }

        let all = proposals(from: answers, units: units, survey: survey, kept: kept, children: shortlist.children, by: model.name, batch: id,
                            reusing: &made)
        await give(everything: true)
        var run = FilingRun(id: id, started: started, seconds: Date().timeIntervalSince(started), model: model.name, home: survey.home.path,
                            folders: survey.order.count, looseFiles: units.filter { $0.folder == nil }.count + Set(units.compactMap(\.folder)).count,
                            cutShort: survey.cutShort, calls: calls, proposals: all.proposals, setAside: setAside + all.setAside, stopped: stopped)
        run.insideItems = units.filter { $0.folder != nil }.reduce(0) { $0 + $1.asked.count - 1 }
        // Only the folders every request about which was answered: a failed or stopped request replaces nothing.
        run.askedFolders = answeredWhole().sorted().map { HomeSurvey.url(of: $0, home: survey.home).standardized.path }
        run.secondLook = secondLook
        run.unanswered = unanswered
        run.fellBackFrom = fellBackFrom
        if let price = model.price {
            var cost = calls.compactMap(\.reply).reduce(0) { sum, reply in
                let fresh = Double(reply.inputTokens - reply.cachedTokens)
                return sum + (fresh * price.input + Double(reply.cachedTokens) * price.cached + Double(reply.outputTokens) * price.output) / 1_000_000
            }
            // A request that ended with no reply after part of its answer had come (stopped, the connection lost,
            // the answer cut off) was paid for all the same: all that was sent, and what had been written. What
            // it used never came, so it is told from the lengths. (Left out, a stopped run cost "$0" and the
            // month's limit never saw it.)
            let estimated = calls.filter { $0.reply == nil && $0.used == nil }.reduce(0.0) { sum, call in
                guard let partial = call.partial else { return sum }
                return sum + (Double(Self.tokens(in: call.request)) * price.input + Double(Self.tokens(in: partial)) * price.output) / 1_000_000
            }
            // A request the server did answer, with something that could not be used (cut off at the model's
            // limit): paid for like any other, and the server said what it used. (It cost "$0" in the record.)
            cost += calls.filter { $0.reply == nil }.compactMap(\.used).reduce(0.0) { sum, used in
                let fresh = Double(used.inputTokens - used.cachedTokens)
                return sum + (fresh * price.input + Double(used.cachedTokens) * price.cached + Double(used.outputTokens) * price.output) / 1_000_000
            }
            if estimated > 0 {
                cost += estimated
                run.estimatedPart = estimated
            }
            run.cost = cost
        }
        return run
    }

    /// One item of a model's answer.
    struct Answer: Decodable, Equatable {
        var file: String
        var action: String
        var to: String
        var reason: String

        var said: String { action + (to.isEmpty ? "" : " to " + to) + (reason.isEmpty ? "" : " (\(reason))") }
    }

    /// Reads the answers out of a reply's text as it comes: every item of its list that is whole so far. A reply
    /// is one object holding a list of objects, so an item is whole when the second brace open is closed again.
    /// This is also how a reply that was cut off is read (a model stopped at its limit of output in the middle of
    /// its answer): the items that are whole count, where the text as a whole is no JSON.
    struct AnswerReader {
        private var bytes: [UInt8] = []
        private var at = 0
        private var depth = 0
        private var inString = false
        private var escaped = false
        private var itemStart: Int?
        /// How many answers were read so far.
        private(set) var count = 0
        /// The text taken so far.
        var text: String { String(decoding: bytes, as: UTF8.self) }

        /// Takes more of the text; the answers that became whole with it.
        mutating func read(_ more: String) -> [Answer] {
            bytes.append(contentsOf: more.utf8)
            var found: [Answer] = []
            // Bytes will do: a quote, a backslash and a brace are never part of another character in UTF-8.
            while at < bytes.count {
                let byte = bytes[at]
                if inString {
                    if escaped { escaped = false } else if byte == 0x5C { escaped = true } else if byte == 0x22 { inString = false }
                } else if byte == 0x22 {
                    inString = true
                } else if byte == 0x7B {
                    depth += 1
                    if depth == 2 { itemStart = at }
                } else if byte == 0x7D {
                    if depth == 2, let start = itemStart {
                        if let item = try? JSONDecoder().decode(Answer.self, from: Data(bytes[start...at])) { found.append(item) }
                        itemStart = nil
                    }
                    depth -= 1
                }
                at += 1
            }
            count += found.count
            return found
        }

        /// Every whole answer in a reply's text.
        static func answers(in text: String) -> [Answer] {
            var reader = AnswerReader()
            return reader.read(text)
        }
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
    static let inARepository = "A git repository: nothing is filed into one"

    /// The git repository a place is, or is inside (a path from the home): one the survey met, or one found on the
    /// disk on the way up from the place, wherever it is. Nil when there is none.
    static func repository(around place: String, survey: HomeSurvey) -> String? {
        let known = Set(survey.repositories.map { $0.lowercased() })
        var parts = place.split(separator: "/").map(String.init)
        while !parts.isEmpty {
            let path = parts.joined(separator: "/")
            if known.contains(path.lowercased()) || HomeSurvey.isRepository(HomeSurvey.url(of: path, home: survey.home)) { return path }
            parts.removeLast()
        }
        return nil
    }

    /// The answers made proposals, after the program's own checks. In order: the single files, then each loose
    /// folder followed by what in it was answered for on its own.
    ///
    /// `made`: the proposals made before, by what each says. What is said again is the proposal made then, with
    /// its id, so that a run can make its proposals over as answers come and tell what is new.
    static func proposals(from answers: [String: Answer], units: [Unit], survey: HomeSurvey, kept: [String: String], children: [String: [String]],
                          by: String, batch: String, reusing made: inout [String: Proposal]) -> (proposals: [Proposal], setAside: [FilingRun.SetAside]) {
        var proposals: [Proposal] = []
        var setAside: [FilingRun.SetAside] = []
        // Where each folder asked about goes, once its answer is known to be one that can be carried out: for
        // telling that an answer for something inside it says nothing new.
        var goesTo: [String: String] = [:]
        var trashed: Set<String> = []

        func parent(_ path: String) -> String { (path as NSString).deletingLastPathComponent }
        func make(_ entry: HomeSurvey.File, _ action: Proposal.Action, to: String? = nil, name: String? = nil, reason: String,
                  contents: Bool = false, flag: String? = nil) {
            let says = [entry.path, action.rawValue, to ?? "\u{0}", name ?? "\u{0}", reason, contents ? "contents" : "", flag ?? "\u{0}"].joined(separator: "\u{1}")
            if let before = made[says] {
                proposals.append(before)
                return
            }
            var proposal = Proposal(by: by, batch: batch, item: survey.url(of: entry), action: action,
                                    to: to.map { $0.isEmpty ? survey.home : survey.home.appendingPathComponent($0, isDirectory: true) }, name: name, reason: reason)
            if contents { proposal.contents = true }
            proposal.flag = flag
            if let inside = entry.inside { proposal.inside = HomeSurvey.url(of: inside, home: survey.home).standardized.path }
            made[says] = proposal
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
                if repository(around: place, survey: survey) != nil {
                    setAside.append(.init(file: entry.path, answer: item.said, why: inARepository))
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
