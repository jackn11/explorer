import Testing
@testable import ExplorerCore

/// Finder's shorter names for kinds: the longest name that fits is written, and a name is never made longer.
@Suite struct KindNamesTests {
    /// Room counted in characters here; the list view counts in points.
    private func fitted(_ kind: String, room: Int) -> String {
        KindNames.fitting(kind) { $0.count <= room }
    }

    @Test func theTableIsFindersNinetyFiveNamesInThirtySixRows() {
        #expect(KindNames.rows.count == 36)
        #expect(KindNames.rows.reduce(0) { $0 + $1.count } == 95)
        // Every row goes from a longer name to a shorter one.
        for row in KindNames.rows {
            #expect(row.count >= 2)
            for (longer, shorter) in zip(row, row.dropFirst()) { #expect(shorter.count < longer.count, "\(longer) → \(shorter)") }
        }
    }

    @Test func aKindThatFitsIsWrittenAsItIs() {
        #expect(fitted("PDF document", room: 40) == "PDF document")
        #expect(fitted("PNG image", room: 9) == "PNG image")
        // Never made longer: Finder's rows start with names the system no longer uses.
        #expect(fitted("PDF", room: 100) == "PDF")
        #expect(fitted("Word document", room: 100) == "Word document")
    }

    /// What Finder's Recents window showed in its narrow Kind column (2026-11-25).
    @Test func aKindThatDoesNotFitGetsTheLongestShorterNameThatDoes() {
        #expect(fitted("PDF document", room: 8) == "PDF")
        #expect(fitted("MPEG-4 movie", room: 8) == "Movie")
        #expect(fitted("QuickTime movie", room: 8) == "QT movie")
        #expect(fitted("QuickTime movie", room: 6) == "Movie")
        #expect(fitted("Keynote Presentation", room: 10) == "Keynote")
        #expect(fitted("Portable Network Graphics image", room: 12) == "PNG image")
        #expect(fitted("Portable Network Graphics image", room: 5) == "PNG")
        #expect(fitted("JPEG image", room: 6) == "JPEG")
        #expect(fitted("Microsoft Word 97 - 2004 document", room: 14) == "Word document")
        #expect(fitted("Application", room: 5) == "App")
        // The system's spelling need not be the table's.
        #expect(fitted("pdf DOCUMENT", room: 4) == "PDF")
    }

    @Test func whenNothingFitsTheShortestNameIsWritten() {
        #expect(fitted("PDF document", room: 2) == "PDF")
        #expect(fitted("MPEG-4 movie", room: 1) == "Movie")
    }

    @Test func aKindFinderHasNoRowForIsLeftAlone() {
        #expect(fitted("Markdown Document", room: 3) == "Markdown Document")
        #expect(fitted("Folder", room: 2) == "Folder")
        #expect(KindNames.shorterForms(of: "Markdown Document").isEmpty)
        // A row's shortest name has nothing after it.
        #expect(KindNames.shorterForms(of: "Movie").isEmpty)
        #expect(KindNames.shorterForms(of: "Internet location") == ["URL"])
        #expect(KindNames.shorterForms(of: "Rich Text Document with Attachments") == ["RTF Document with Attachments", "RTF with Attachments", "RTFD"])
    }
}
