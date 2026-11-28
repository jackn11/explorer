import ExplorerCore
import Foundation

/// What Finder's criteria rows say, as a tree: the rows under the search field ("Kind is PDF", "Last opened
/// date is within last 7 days", "Name contains report"), grouped as Finder groups them (all of them, any of
/// them, none of them; Option-click on "+" makes such a group). `query` gives the Spotlight query text.
///
/// Each kind of row says whether its string is **Finder's own** (in its binary, or in searches it saves) or
/// **our reading** (built from the same parts by analogy), in the same way `SpotlightQueries` does.
public indirect enum SearchCriterion: Equatable, Sendable, Codable {
    /// Every one of these.
    case all([SearchCriterion])
    /// At least one of these.
    case any([SearchCriterion])
    /// None of these.
    case none([SearchCriterion])

    /// "Kind is …": one of Spotlight's kind groups. **Finder's own** (`SpotlightQueries.kind`).
    case kind(SpotlightQueries.KindGroup)
    /// "Kind is …" by uniform type: items whose type is, or conforms to, it:
    /// `(kMDItemContentTypeTree = public.archive)`. **Finder's own** strings for Application
    /// (`com.apple.application`), Archive (`public.archive`), Document (`public.content`) and Text
    /// (`public.text`): each is in Finder's binary, written this way. Which row writes which is **our
    /// reading**, as is Executable (`public.executable`); to be checked against searches saved by Finder.
    case contentType(String)
    /// "Kind is Other …": a kind by a word of its name or of its type. **Finder's own** string, from a
    /// search saved by Finder: `((kMDItemContentTypeTree = "word*"cdw)) || ((kMDItemKind = "word*"cdw))`.
    case kindNamed(String)
    /// "Name …": the name matched as the comparison says.
    case name(TextComparison, String)
    /// "Contents contains …". **Our reading** (`SpotlightQueries.contents`).
    case contents(String)
    /// "<date> is …": created, last modified or last opened.
    case date(SpotlightQueries.DateAttribute, DateCondition)
    /// "File extension is …". **Finder's own** (`SpotlightQueries.fileExtension`).
    case fileExtension(String)
    /// "Tags contains …" (a tag by name). **Finder's own** template (`SpotlightQueries.tag`).
    case tag(String)
    /// A row of query text as written ("Raw Query" in Finder's attribute list).
    case rawQuery(String)
    /// A row about any other Spotlight attribute, by its name in queries (`kMDItemAuthors`): the rows of
    /// the attributes Finder lists under "Other…". **Our reading**, built like the Name and date rows.
    case attribute(String, AttributeCondition)
    /// "File visibility": visible items, invisible items, or both. **Finder's own** strings
    /// (`kMDItemFSInvisible = 0`, `= 1`, `= *` are in its binary).
    case visibility(Visibility)
    /// "File label": a colour label by Finder's number for it (1 … 7; 0 for none). **Our reading**.
    case label(Int)
    /// "System files are included" (true) or "aren't included". No query text: when they are included the
    /// search runs without the filter that leaves system files out, as Finder's does.
    case systemFiles(Bool)
    /// "Spotlight items are included" (true) or "aren't included": mail messages, contacts and chats among
    /// the results. No query text; included, that part of the filter is left off. **Our reading**.
    case spotlightItems(Bool)

    /// How a name is compared: Finder's choices for a text attribute.
    public enum TextComparison: String, Equatable, Sendable, CaseIterable, Codable {
        case matches
        case contains
        case beginsWith
        case endsWith
        case isExactly
        case isNot
    }

    /// What a row about any attribute asks for, by the kind of value the attribute holds.
    public enum AttributeCondition: Equatable, Sendable, Codable {
        case text(TextComparison, String)
        /// The number is in the attribute's own unit (bytes for a size).
        case number(NumberComparison, Double)
        case date(DateCondition)
        /// "Yes" or "No".
        case flag(Bool)
    }

    /// How a number is compared: Finder's choices.
    public enum NumberComparison: String, Equatable, Sendable, CaseIterable, Codable {
        case equals
        case isGreaterThan
        case isLessThan
        case isNot
    }

    /// The choices of the "File visibility" row.
    public enum Visibility: String, Equatable, Sendable, CaseIterable, Codable {
        case visible
        case invisible
        case either
    }

    /// What a date row asks for.
    public enum DateCondition: Equatable, Sendable, Codable {
        /// "is within last N days/weeks/months/years".
        case withinLast(Int, SpotlightQueries.DateUnit)
        /// "is today".
        case today
        /// "is yesterday".
        case yesterday
        /// "is this week".
        case thisWeek
        /// "is this month".
        case thisMonth
        /// "is this year".
        case thisYear
        /// "is before <day>" (the day itself not included).
        case before(Date)
        /// "is after <day>" (the day itself not included).
        case after(Date)
        /// "is exactly <day>".
        case exactly(Date)
    }

    /// The Spotlight query for the criterion; nil when it asks for nothing (an empty group, an empty name).
    /// Days given as dates are taken in `calendar` (the user's own, with their time zone) from midnight.
    public func query(calendar: Calendar = .current) -> String? {
        switch self {
        case .all(let parts): return SpotlightQueries.all(parts.compactMap { $0.query(calendar: calendar) })
        case .any(let parts): return SpotlightQueries.any(parts.compactMap { $0.query(calendar: calendar) })
        case .none(let parts): return SpotlightQueries.none(parts.compactMap { $0.query(calendar: calendar) })
        case .kind(let group):
            return SpotlightQueries.kind(group)
        case .contentType(let type):
            // Written bare, as Finder writes them; anything but a plain type name goes between quotes.
            let isPlain = !type.isEmpty && type.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }
            return isPlain ? "(kMDItemContentTypeTree = \(type))" : "(kMDItemContentTypeTree = \"\(SpotlightQueries.escaped(type))\")"
        case .kindNamed(let text):
            let bare = text.trimmingCharacters(in: .whitespaces)
            guard !bare.isEmpty else { return nil }
            let word = SpotlightQueries.escaped(bare)
            return "((kMDItemContentTypeTree = \"\(word)*\"cdw)) || ((kMDItemKind = \"\(word)*\"cdw))"
        case .name(let comparison, let text):
            return Self.name(comparison, text)
        case .contents(let text):
            return SpotlightQueries.contents(text)
        case .date(let attribute, let condition):
            return Self.date(attribute.rawValue, condition, calendar: calendar)
        case .fileExtension(let text):
            let bare = text.trimmingCharacters(in: .whitespaces)
            return bare.isEmpty ? nil : SpotlightQueries.fileExtension(bare)
        case .tag(let name):
            let bare = name.trimmingCharacters(in: .whitespaces)
            return bare.isEmpty ? nil : SpotlightQueries.tag(named: bare)
        case .rawQuery(let text):
            let bare = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return bare.isEmpty ? nil : bare
        case .attribute(let name, let condition):
            switch condition {
            case .text(let comparison, let text): return Self.textClause(name, comparison, text)
            case .number(let comparison, let number): return Self.number(name, comparison, number)
            case .date(let when): return Self.date(name, when, calendar: calendar)
            case .flag(let isSet): return "(\(name) == \(isSet ? 1 : 0))"
            }
        case .visibility(let which):
            switch which {
            case .visible: return "(kMDItemFSInvisible = 0)"
            case .invisible: return "(kMDItemFSInvisible = 1)"
            case .either: return "(kMDItemFSInvisible = *)"
            }
        case .label(let number):
            return "(kMDItemFSLabel = \(number))"
        case .systemFiles, .spotlightItems:
            // These change how the search runs, not what it asks for: see `filter`.
            return nil
        }
    }

    /// True when a row "System files are included" is among the top rows.
    public var includesSystemFiles: Bool { topRows.contains(.systemFiles(true)) }

    /// True when a row "Spotlight items are included" is among the top rows.
    public var includesSpotlightItems: Bool { topRows.contains(.spotlightItems(true)) }

    private var topRows: [SearchCriterion] {
        if case .all(let parts) = self { return parts }
        return [self]
    }

    /// "Name matches" is Finder's own (`(kMDItemDisplayName = "word*"cdw)`, the string a smart folder saved
    /// by Finder holds); the other comparisons are **our reading**, with the wildcards placed as the words
    /// say and case and accents ignored as Finder does.
    static func name(_ comparison: TextComparison, _ text: String) -> String? {
        textClause(SpotlightQueries.Attribute.displayName, comparison, text)
    }

    /// A text attribute compared: "matches" by words (`"word*"cdw`, one clause a word), the others with
    /// the wildcards placed as the words say, case and accents ignored.
    static func textClause(_ attribute: String, _ comparison: TextComparison, _ text: String) -> String? {
        let bare = text.trimmingCharacters(in: .whitespaces)
        guard !bare.isEmpty else { return nil }
        let value = SpotlightQueries.escaped(bare)
        switch comparison {
        case .matches:
            let clauses = SpotlightQueries.terms(in: bare).map { SpotlightQueries.clause(for: $0, attribute: attribute) }
            return clauses.isEmpty ? nil : clauses.joined(separator: " && ")
        case .contains: return "(\(attribute) = \"*\(value)*\"cd)"
        case .beginsWith: return "(\(attribute) = \"\(value)*\"cd)"
        case .endsWith: return "(\(attribute) = \"*\(value)\"cd)"
        case .isExactly: return "(\(attribute) = \"\(value)\"cd)"
        case .isNot: return "(\(attribute) != \"\(value)\"cd)"
        }
    }

    /// A number compared. Whole numbers are written without a fraction.
    static func number(_ attribute: String, _ comparison: NumberComparison, _ number: Double) -> String {
        let written = number == number.rounded() && abs(number) < 1e15 ? String(Int64(number)) : String(number)
        switch comparison {
        case .equals: return "(\(attribute) == \(written))"
        case .isGreaterThan: return "(\(attribute) > \(written))"
        case .isLessThan: return "(\(attribute) < \(written))"
        case .isNot: return "(\(attribute) != \(written))"
        }
    }

    /// "within last" is **Finder's own** template (`SpotlightQueries.withinLast`); today, yesterday and
    /// "this week/month/year" use the `$time` functions Finder's binary holds ready-made ranges of
    /// (`InRange(%@,$time.this_week,$time.this_week(+1))`); before, after and exactly are **our reading**,
    /// with days from midnight in the user's time zone.
    static func date(_ attribute: String, _ condition: DateCondition, calendar: Calendar) -> String {
        switch condition {
        case .withinLast(let count, let unit):
            return SpotlightQueries.withinLast(count, unit, ofAttribute: attribute)
        case .today:
            return SpotlightQueries.inRange(attribute, from: "$time.today", to: "$time.today(+1d)")
        case .yesterday:
            return SpotlightQueries.inRange(attribute, from: "$time.today(-1d)", to: "$time.today")
        case .thisWeek:
            return SpotlightQueries.inRange(attribute, from: "$time.this_week", to: "$time.this_week(+1)")
        case .thisMonth:
            return SpotlightQueries.inRange(attribute, from: "$time.this_month", to: "$time.this_month(+1)")
        case .thisYear:
            return SpotlightQueries.inRange(attribute, from: "$time.this_year", to: "$time.this_year(+1)")
        case .before(let day):
            return "(\(attribute) < \(iso(calendar.startOfDay(for: day))))"
        case .after(let day):
            let next = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: day)) ?? day
            return "(\(attribute) >= \(iso(next)))"
        case .exactly(let day):
            let start = calendar.startOfDay(for: day)
            let next = calendar.date(byAdding: .day, value: 1, to: start) ?? day
            return SpotlightQueries.inRange(attribute, from: iso(start), to: iso(next))
        }
    }

    // MARK: Carried by a place

    /// The rows as a place carries them: their query, and the rows themselves to show them again. Nil when
    /// they ask for nothing (no rows, or rows with nothing filled in).
    public func filter(calendar: Calendar = .current) -> SearchFilter? {
        let query = query(calendar: calendar)
        // (Keys in one order every time: the same rows are then the same bytes, and the same filter.)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        // Rows that ask for nothing are no filter, unless one of them changes how the search runs.
        guard query != nil || includesSystemFiles || includesSpotlightItems, let rows = try? encoder.encode(self) else { return nil }
        return SearchFilter(query: query ?? "", rows: rows, includesSystemFiles: includesSystemFiles,
                            includesSpotlightItems: includesSpotlightItems)
    }

    /// The rows a place carries; nil when they cannot be read (written by another version).
    public init?(filter: SearchFilter) {
        guard let rows = try? JSONDecoder().decode(SearchCriterion.self, from: filter.rows) else { return nil }
        self = rows
    }

    /// A moment as the query language writes it: `$time.iso(2026-11-25T08:00:00Z)`.
    static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return "$time.iso(\(formatter.string(from: date)))"
    }
}

/// A suggestion chosen in the search field, which stands there as a token (Finder's "Kind: PDF", a tag, a
/// date): its words and what it filters by.
public struct SearchToken: Codable, Equatable, Sendable {
    /// Finder's heading for its kind of suggestion: "Filenames", "Kinds", "Dates", "Tags".
    public var heading: String
    /// The words on the token.
    public var title: String
    public var criterion: SearchCriterion

    public init(heading: String, title: String, criterion: SearchCriterion) {
        self.heading = heading
        self.title = title
        self.criterion = criterion
    }
}

extension SearchFilter {
    /// The tokens a place carries; none when it has none or they cannot be read (written by another
    /// version).
    public var searchTokens: [SearchToken] {
        guard !tokens.isEmpty else { return [] }
        return (try? JSONDecoder().decode([SearchToken].self, from: tokens)) ?? []
    }

    /// What a search place carries for its criteria rows and the tokens in its search field together:
    /// the query of both, and each of them to be shown again. Nil when together they ask for nothing.
    public static func make(rows: SearchCriterion?, tokens: [SearchToken], calendar: Calendar = .current) -> SearchFilter? {
        let ofRows = rows?.filter(calendar: calendar)
        guard !tokens.isEmpty else { return ofRows }
        // (Keys in one order every time: the same tokens are then the same bytes, and the same filter.)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let encoded = try? encoder.encode(tokens) else { return ofRows }
        var parts: [String] = []
        if let query = ofRows?.query, !query.isEmpty { parts.append(query) }
        parts += tokens.compactMap { $0.criterion.query(calendar: calendar) }
        // With no rows the place still carries a list of rows: an empty one.
        let noRows = (try? encoder.encode(SearchCriterion.all([]))) ?? Data()
        var filter = ofRows ?? SearchFilter(query: "", rows: noRows)
        filter.query = SpotlightQueries.all(parts) ?? ""
        filter.tokens = encoded
        return filter
    }
}

extension SpotlightQueries.KindGroup: Codable {}
extension SpotlightQueries.DateAttribute: Codable {}
extension SpotlightQueries.DateUnit: Codable {}
