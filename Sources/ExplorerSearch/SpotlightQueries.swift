import Foundation

/// Finder's query strings, in Spotlight's query language.
///
/// Every function here is pure text: nothing is run and nothing touches the disk. Each one says where its
/// string comes from:
///
///  - **Finder's own**: the string, or its template, was read from files Finder itself wrote or ships
///    (saved searches written by Finder, Finder's canned searches, the text inside Finder's binary).
///  - **Our reading**: how we believe Finder builds it, until it is checked against a search saved by
///    Finder. Finder builds typed text with functions no header declares, so those strings cannot be read
///    off directly.
public enum SpotlightQueries {
    // MARK: - Typed text

    /// One piece of typed text: a word, or a phrase typed between quotation marks.
    public struct Term: Sendable, Hashable {
        /// The text to look for, as typed (not yet escaped).
        public var text: String
        /// True for a phrase whose closing quotation mark has been typed: it matches as whole words.
        /// False for a plain word, and for a phrase still being typed: they match the start of a word.
        public var isExact: Bool

        /// A term from its text and whether it is a closed phrase.
        public init(text: String, isExact: Bool) {
            self.text = text
            self.isExact = isExact
        }
    }

    /// Splits typed text into the terms that each have to match.
    ///
    /// Words are separated by white space. Text between quotation marks (straight or curly) stays one
    /// term, spaces included. A quotation mark opens a phrase only at the start of a word; anywhere else
    /// it is an ordinary character. An opening mark with no closing mark yet (the phrase is still being
    /// typed) makes everything after it one term that is not exact. Empty phrases are dropped.
    ///
    /// **Our reading**, shaped on `mdfind -interpret`, Apple's own typed-text reader, which calls the same
    /// undeclared builder Finder's binary imports: in sealed system folders its counts equal ours for
    /// plain words, for closed phrases (which match whole words) and for a phrase left open (which matches
    /// like a word).
    public static func terms(in text: String) -> [Term] {
        var terms: [Term] = []
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if character.isWhitespace {
                index = text.index(after: index)
            } else if isOpeningQuote(character) {
                let start = text.index(after: index)
                if let close = text[start...].firstIndex(where: isClosingQuote) {
                    append(Term(text: String(text[start..<close]), isExact: true), to: &terms)
                    index = text.index(after: close)
                } else {
                    append(Term(text: String(text[start...]), isExact: false), to: &terms)
                    index = text.endIndex
                }
            } else {
                let end = text[index...].firstIndex(where: \.isWhitespace) ?? text.endIndex
                append(Term(text: String(text[index..<end]), isExact: false), to: &terms)
                index = end
            }
        }
        return terms
    }

    private static func isOpeningQuote(_ character: Character) -> Bool { character == "\"" || character == "\u{201C}" }
    private static func isClosingQuote(_ character: Character) -> Bool { character == "\"" || character == "\u{201D}" }

    private static func append(_ term: Term, to terms: inout [Term]) {
        let trimmed = term.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { terms.append(Term(text: trimmed, isExact: term.isExact)) }
    }

    /// Makes text safe to put between the double quotes of a query value, so it is matched as written:
    /// a backslash goes before `\`, `"`, `*`, `?` and `$`.
    ///
    /// Checked on macOS 27.0 with files whose names hold each of the characters (a test keeps it
    /// checked): with the backslash each is matched literally. Left alone, `"` ends the value, `\`
    /// swallows the next character and `*` matches any run of characters. A value that starts with
    /// `$time.` and a function name (`$time.now`) is read as a point in time even between quotes, so a
    /// file with that text in its name is not found; a `$` anywhere else is harmless, and escaping it
    /// everywhere is simpler and does no harm. `?` matches only itself either way; it is escaped because
    /// the query language is documented to treat it as "any one character". An apostrophe needs nothing.
    public static func escaped(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count + 2)
        for character in text {
            if character == "\\" || character == "\"" || character == "*" || character == "?" || character == "$" {
                result.append("\\")
            }
            result.append(character)
        }
        return result
    }

    /// The query for text typed into Finder's search box, searching names and contents; nil when the text
    /// holds nothing to search for (an empty search runs no query).
    ///
    /// One clause per term, joined with ` && `. A word gives `(** = "word*"cdw)`: **Finder's own** string
    /// for one typed word (smart folders saved by Finder). `**` is every attribute or the contents; `c`
    /// and `d` ignore case and accents; `w` matches at the start of a word.
    ///
    /// **Our reading** for everything beyond one word: several words as one clause each (the counts equal
    /// `mdfind -interpret` for every pair tried in sealed system folders), and a closed phrase as
    /// `(** = "two words"cdw)`, whole words with no `*` (likewise equal to `mdfind -interpret`).
    public static func typedText(_ text: String) -> String? {
        clauses(for: text, attribute: "**")
    }

    /// The query for Finder's "Search by Name": the same terms, matched against the name alone, one
    /// `(kMDItemDisplayName = "word*"cdw)` per word; nil when the text holds nothing to search for.
    ///
    /// **Our reading.** The string for one word is the one a Finder smart folder holds for a
    /// "Name matches" row; Finder builds its name-only search with an undeclared function, so whether that
    /// produces exactly this is not yet checked.
    public static func nameOnly(_ text: String) -> String? {
        clauses(for: text, attribute: Attribute.displayName)
    }

    /// The query for text that has to be in a file's contents, one `(kMDItemTextContent = "word*"cdw)` per
    /// word; nil when the text holds nothing to search for.
    ///
    /// **Our reading**: the one-word string is in a smart folder saved by Finder (combined there with a
    /// typed-text clause); which criteria row writes it is inferred.
    public static func contents(_ text: String) -> String? {
        clauses(for: text, attribute: Attribute.textContent)
    }

    private static func clauses(for text: String, attribute: String) -> String? {
        let parts = terms(in: text).map { clause(for: $0, attribute: attribute) }
        return parts.isEmpty ? nil : parts.joined(separator: " && ")
    }

    /// One term's clause: `(** = "word*"cdw)`, or without the `*` for a closed phrase.
    static func clause(for term: Term, attribute: String = "**") -> String {
        "(\(attribute) = \"\(escaped(term.text))\(term.isExact ? "" : "*")\"cdw)"
    }

    // MARK: - Kinds

    /// Spotlight's kind groups, by the number the index stores for each item in `_kMDItemGroupId`.
    ///
    /// **Finder's own**: its binary holds the strings `_kMDItemGroupId = N` for N from 1 to 16 and from 18
    /// to 21. Which number is which kind is written down nowhere public. It was matched on macOS 27.0 in
    /// two ways, both kept as tests:
    ///
    ///  - in `/System/Library` twelve of the groups have both items and a keyword, and each holds exactly
    ///    as many items as `mdfind -interpret kind:<keyword>` finds (Apple's own reader of typed kinds);
    ///    all the groups together hold every item there exactly once (`other` is what no other takes);
    ///  - sample files of known types in a scratch folder land in the group expected (a mail message in
    ///    1, a calendar event in 6, and so on for every group but applications), and `kind:<keyword>`
    ///    finds the same files there.
    ///
    /// Numbers 2, 5 and 19 to 21 are not named here: no file was found or made that lands in them. Use
    /// `kindGroup(id:)` for those.
    public enum KindGroup: Int, Sendable, CaseIterable {
        /// Mail messages: Spotlight's group "Mail & Messages".
        case mailAndMessages = 1
        /// System Settings panes.
        case systemSettings = 3
        /// Font files.
        case fonts = 4
        /// Calendar events: Spotlight's group "Events & Reminders".
        case eventsAndReminders = 6
        /// Movies.
        case movies = 7
        /// Applications.
        case applications = 8
        /// Folders.
        case folders = 9
        /// Music and other audio.
        case music = 10
        /// PDF documents.
        case pdf = 11
        /// Presentations.
        case presentations = 12
        /// Images.
        case images = 13
        /// Documents: text, word-processor files and other content no narrower group takes.
        case documents = 14
        /// Source code and web pages: Spotlight's "Developer".
        case developer = 15
        /// Spreadsheets.
        case spreadsheets = 16
        /// Everything no other group takes (archives, bundles, data files).
        case other = 18

        /// The word for this group after `kind:` in typed searches, as `mdfind -interpret` reads it; nil
        /// for `other`, which has none. Used to check the numbers against Apple's own reader.
        public var keyword: String? {
            switch self {
            case .mailAndMessages: return "message"
            case .systemSettings: return "settings"
            case .fonts: return "font"
            case .eventsAndReminders: return "events & reminders"
            case .movies: return "movie"
            case .applications: return "app"
            case .folders: return "folder"
            case .music: return "music"
            case .pdf: return "pdf"
            case .presentations: return "presentation"
            case .images: return "image"
            case .documents: return "document"
            case .developer: return "developer"
            case .spreadsheets: return "spreadsheet"
            case .other: return nil
            }
        }
    }

    /// Items of one kind: `(_kMDItemGroupId = 13)` for images. **Finder's own** string.
    public static func kind(_ group: KindGroup) -> String {
        kindGroup(id: group.rawValue)
    }

    /// Items in the kind group with this number, for the groups `KindGroup` does not name.
    public static func kindGroup(id: Int) -> String {
        "(\(Attribute.groupID) = \(id))"
    }

    // MARK: - Dates

    /// The date attributes of Finder's criteria rows. **Finder's own** table
    /// (`SlicesAttributeNameOverrides.strings` in Finder.app names exactly these).
    public enum DateAttribute: String, Sendable, CaseIterable {
        /// "Created date".
        case created = "kMDItemContentCreationDate"
        /// "Last modified date".
        case modified = "kMDItemFSContentChangeDate"
        /// "Last opened date".
        case lastOpened = "kMDItemLastUsedDate"
    }

    /// The units of a "within last" row (Finder offers days, weeks, months and years), with the letter
    /// the query language uses for each.
    ///
    /// `d` is in the strings Finder saves. The other letters are **our reading**: Finder's template leaves
    /// room for a unit after the number (`$time.today(-%@%@)`), and these are the letters the engine
    /// takes on macOS 27.0 with the meaning wanted. A test keeps that checked with files of known age: a
    /// file 20 days old is inside `-3w` and `-1M` and outside `-2w`, one 45 days old is inside `-2M` and
    /// outside `-1M`, one 400 days old is inside `-2Y` and outside `-1Y`. The capitals matter: the engine
    /// takes a lower-case `m` or `y` too, but not as months or years (the same files are then outside).
    public enum DateUnit: String, Sendable, CaseIterable {
        /// Days: `-30d`.
        case days = "d"
        /// Weeks of seven days: `-2w`.
        case weeks = "w"
        /// Calendar months: `-6M`.
        case months = "M"
        /// Years: `-1Y`.
        case years = "Y"
    }

    /// Items whose date falls within the last `count` units, today included:
    /// `InRange(kMDItemContentCreationDate,$time.today(-30d),$time.today(+1d))`.
    ///
    /// **Finder's own** template, `InRange(%@,$time.today(-%@%@),$time.today(+1d))`, and its own string
    /// when the unit is days. A negative count is treated as zero (today only).
    public static func withinLast(_ count: Int, _ unit: DateUnit = .days, of attribute: DateAttribute) -> String {
        withinLast(count, unit, ofAttribute: attribute.rawValue)
    }

    /// The same for any date attribute, by name.
    public static func withinLast(_ count: Int, _ unit: DateUnit = .days, ofAttribute attribute: String) -> String {
        inRange(attribute, from: "$time.today(-\(max(count, 0))\(unit.rawValue))", to: "$time.today(+1d)")
    }

    /// Items whose attribute lies between two values: `InRange(attribute,from,to)`. The bounds are query
    /// expressions such as `$time.today`, `$time.this_week(+1)` or `$time.iso(2026-11-01T00:00:00Z)`, used
    /// as given. **Finder's own** template (`InRange(%@,%@,%@)` is in its binary, beside ready-made ones
    /// such as `InRange(%@,$time.this_week,$time.this_week(+1))`); which of its date rows fill it in, and
    /// with what, is still to be read off searches saved by Finder.
    public static func inRange(_ attribute: String, from: String, to: String) -> String {
        "InRange(\(attribute),\(from),\(to))"
    }

    // MARK: - Tags

    /// The seven tag colours, by the number Finder stores for each (the old label number; the same
    /// numbering as `NSWorkspace.fileLabels` on macOS 27.0).
    public enum TagColor: Int, Sendable, CaseIterable {
        /// Gray, label 1.
        case gray = 1
        /// Green, label 2.
        case green = 2
        /// Purple, label 3.
        case purple = 3
        /// Blue, label 4.
        case blue = 4
        /// Yellow, label 5.
        case yellow = 5
        /// Red, label 6.
        case red = 6
        /// Orange, label 7.
        case orange = 7
    }

    /// Items carrying a tag.
    ///
    /// A tag with no colour gives `(kMDItemUserTags = "Name"cd)`. A colour tag also finds items that only
    /// have the old colour label and no tag at all:
    /// `(kMDItemUserTags = "Purple"cd) || ((_kMDItemFinderLabel = 3) && (kMDItemUserTags != "*"))`.
    ///
    /// **Finder's own** template (`(%@ = "%@"cd) || ((_kMDItemFinderLabel = %d) && (kMDItemUserTags != "*"))`
    /// is in its binary, and the strings are those of the tag searches Finder's sidebar saves, which are
    /// scoped to `tagScopes`). A test checks the label half with a file that has only a colour label.
    public static func tag(named name: String, color: TagColor? = nil) -> String {
        let byName = "(\(Attribute.userTags) = \"\(escaped(name))\"cd)"
        guard let color else { return byName }
        return "\(byName) || ((\(Attribute.finderLabel) = \(color.rawValue)) && (\(Attribute.userTags) != \"*\"))"
    }

    /// The scopes of the tag searches Finder's sidebar saves: this Mac and indexed server volumes.
    public static let tagScopes = [SpotlightScope.computer, SpotlightScope.networkIndexed]

    // MARK: - Other criteria rows

    /// Items whose file name ends in an extension: `(_kMDItemFileName = "*.ttf"c)`. The extension may be
    /// given with or without its dot. **Finder's own** string for a "File extension is" row (template
    /// `(%@ = "*%@"c)` in its binary).
    public static func fileExtension(_ fileExtension: String) -> String {
        let bare = fileExtension.drop { $0 == "." }
        return "(\(Attribute.fileName) = \"*.\(escaped(String(bare)))\"c)"
    }

    // MARK: - Combining

    /// Every one of the queries has to match: each in parentheses, joined with ` && `. Nil when there are
    /// none (nothing to require).
    ///
    /// The operators and the parentheses are **Finder's own** (templates `(%@)`, ` && `, `(!(%@))` and
    /// `((%@) || (%@))` in its binary, and its saved searches). How Finder nests several rows is
    /// **our reading**; the engine reads these forms the same way whatever the nesting.
    public static func all(_ queries: [String]) -> String? {
        joined(queries, with: " && ")
    }

    /// At least one of the queries has to match: each in parentheses, joined with ` || `. Nil when there
    /// are none.
    public static func any(_ queries: [String]) -> String? {
        joined(queries, with: " || ")
    }

    /// The query must not match: `!(query)`.
    public static func not(_ query: String) -> String {
        "!(\(query))"
    }

    /// None of the queries may match: `(!(a)) && (!(b))`. Nil when there are none.
    public static func none(_ queries: [String]) -> String? {
        all(queries.map(not))
    }

    private static func joined(_ queries: [String], with separator: String) -> String? {
        queries.isEmpty ? nil : queries.map { "(\($0))" }.joined(separator: separator)
    }

    // MARK: - Finder's two options

    /// What stands in for Finder's "user files only" option: nothing Spotlight marks as a system support
    /// file. **Our reading**: the public attribute behind "no support files" (`MDSystemFile` is the only
    /// value it takes in `/Library` and in CoreServices, and `!=` also keeps items that have no value).
    public static let userFilesOnlyClause = "kMDItemSupportFileType != MDSystemFile"

    /// What stands in for Finder's "Finder files only" option: no mail messages, contacts or chats.
    /// **Finder's own** string, word for word from its binary.
    public static let finderFilesOnlyClause =
        "kMDItemContentType != com.apple.mail.emlx && kMDItemContentType != com.apple.addressbook.person"
        + " && kMDItemContentType != com.apple.ichat.ichat"

    /// The query with the public filter that stands in for Finder's two private options:
    /// `(<query>) && (kMDItemSupportFileType != MDSystemFile) && (kMDItemContentType != … )`.
    ///
    /// Finder turns "user files only" and "Finder files only" on through functions no header declares, so
    /// Explorer cannot set them and narrows the query instead. `SpotlightRequest.queryString` applies this
    /// to every request whose `appliesFinderFilter` is true. A smart folder is saved with the user's query
    /// and the two flags, never with this filter.
    public static func finderFilter(_ query: String) -> String {
        finderFilter(query, finderFilesOnly: true)
    }

    /// The same, with or without the part that stands in for "Finder files only" (a search with a row
    /// "Spotlight items are included" leaves it off, and still leaves out system files).
    public static func finderFilter(_ query: String, finderFilesOnly: Bool) -> String {
        finderFilesOnly ? "(\(query)) && (\(userFilesOnlyClause)) && (\(finderFilesOnlyClause))"
            : "(\(query)) && (\(userFilesOnlyClause))"
    }

    // MARK: - Attribute names

    /// The Spotlight attribute names the strings above use. Several are in no SDK header
    /// (`_kMDItemGroupId`, `_kMDItemFinderLabel`, `_kMDItemFileName`, `kMDItemUserTags`); they are
    /// attribute names inside query text, taken from Finder's own strings, not symbols the app links.
    enum Attribute {
        static let displayName = "kMDItemDisplayName"
        static let textContent = "kMDItemTextContent"
        static let groupID = "_kMDItemGroupId"
        static let userTags = "kMDItemUserTags"
        static let finderLabel = "_kMDItemFinderLabel"
        static let fileName = "_kMDItemFileName"
    }
}
