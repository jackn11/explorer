import AppKit
import ExplorerSearch

/// A token in the search field: a suggestion that was chosen there, drawn as a small rounded label among
/// the words, as Finder's search field shows a kind, a tag or a date. In the field's text it is one
/// character, an attachment that carries what it filters by; Delete takes it away like a letter.
nonisolated final class SearchTokenAttachment: NSTextAttachment {
    let token: SearchToken

    init(token: SearchToken, font: NSFont) {
        self.token = token
        super.init(data: nil, ofType: nil)
        let picture = Self.picture(of: token.title, font: font)
        // What VoiceOver says for the token.
        picture.accessibilityDescription = token.title
        image = picture
        // The label stands on the line of the words: its box reaches as far under the baseline as letters do.
        bounds = NSRect(x: 0, y: font.descender, width: picture.size.width, height: picture.size.height)
    }

    /// A token is never read back from an archive (a token that was copied and pasted comes back as a
    /// plain picture, which the field takes out again).
    required init?(coder: NSCoder) { return nil }

    static let padding: CGFloat = 5

    /// The label as a picture: the words on a rounded ground of the accent colour, drawn when it is shown
    /// (so that it follows light and dark).
    static func picture(of title: String, font: NSFont) -> NSImage {
        let small = NSFont.systemFont(ofSize: max(font.pointSize - 1, 9))
        let measured = (title as NSString).size(withAttributes: [.font: small])
        let whole = NSSize(width: (measured.width + 2 * padding).rounded(.up), height: (font.ascender - font.descender).rounded(.up))
        return NSImage(size: whole, flipped: false) { rect in
            NSColor.controlAccentColor.withAlphaComponent(0.3).setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4).fill()
            (title as NSString).draw(at: NSPoint(x: padding, y: ((rect.height - measured.height) / 2).rounded()),
                                     withAttributes: [.font: small, .foregroundColor: NSColor.labelColor])
            return true
        }
    }
}

/// What the search field holds: tokens, and the words typed around them.
enum SearchFieldContent {
    /// The tokens of a field's text in their order, and its words (what is no token, without the spaces
    /// at its ends).
    static func read(_ text: NSAttributedString) -> (words: String, tokens: [SearchToken]) {
        var tokens: [SearchToken] = []
        var pieces: [String] = []
        let whole = text.string as NSString
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if let attachment = value as? SearchTokenAttachment {
                tokens.append(attachment.token)
            } else if value == nil {
                // (Words typed before a token and after it are one search: a space between them.)
                let piece = whole.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
                if !piece.isEmpty { pieces.append(piece) }
            }
        }
        return (pieces.joined(separator: " "), tokens)
    }

    /// True when the text holds an attachment that is no token (a picture or a file pasted or dropped in).
    static func hasStrayAttachments(_ text: NSAttributedString) -> Bool {
        var found = false
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, stop in
            if value != nil, !(value is SearchTokenAttachment) {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    /// Takes the attachments that are no tokens out of the text.
    static func removeStrayAttachments(from text: NSMutableAttributedString) {
        var stray: [NSRange] = []
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if value != nil, !(value is SearchTokenAttachment) { stray.append(range) }
        }
        for range in stray.reversed() { text.deleteCharacters(in: range) }
    }

    /// The field's text for tokens and words: each token's label with a space after it, then the words.
    static func text(words: String, tokens: [SearchToken], font: NSFont) -> NSAttributedString {
        let made = NSMutableAttributedString()
        for token in tokens {
            made.append(NSAttributedString(attachment: SearchTokenAttachment(token: token, font: font)))
            made.append(NSAttributedString(string: " "))
        }
        made.append(NSAttributedString(string: words))
        made.addAttributes(plain(font), range: NSRange(location: 0, length: made.length))
        return made
    }

    /// How words in the field are written.
    static func plain(_ font: NSFont) -> [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: NSColor.labelColor]
    }
}

extension SearchSuggestion {
    /// The suggestion as a token of the search field: its words (a name as "Name: report") and what it
    /// filters by.
    var token: SearchToken {
        let prefix = "Name matches: "
        let words = heading == "Filenames" && title.hasPrefix(prefix) ? "Name: " + title.dropFirst(prefix.count) : title
        return SearchToken(heading: heading, title: words, criterion: criterion)
    }
}
