import Foundation
import Testing
@testable import ExplorerSystem

/// Rich text, Word files and saved web pages: each read by the reader named for what the file is, a web page
/// as text (nothing in it run or fetched), and nothing over the size AppKit's readers are given.
@Suite struct RichTextReaderTests {
    private func scratch() throws -> URL {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("explorer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static let page = """
        <!DOCTYPE html><html><head><title>Heron notes</title><style>.marsh{color:teal}</style>
        <script>var kettle = "never shown to a reader";</script></head>
        <body><h1>The marsh at dawn</h1><p>A heron stood by the reeds &amp; waited.</p><img src="http://example.invalid/far.png"></body></html>
        """

    @Test func aSavedPageIsReadAsTheTextOfItsPage() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        func save(_ name: String, _ main: [String: Any]) throws -> URL {
            let archive: [String: Any] = [
                "WebMainResource": main,
                "WebSubresources": [["WebResourceData": Data("body{margin:0}".utf8), "WebResourceURL": "http://example.invalid/main.css", "WebResourceMIMEType": "text/css"]],
            ]
            let file = folder.appendingPathComponent(name)
            try PropertyListSerialization.data(fromPropertyList: archive, format: .binary, options: 0).write(to: file)
            return file
        }
        let saved = try save("Heron.webarchive", ["WebResourceData": Data(Self.page.utf8), "WebResourceURL": "http://example.invalid/", "WebResourceMIMEType": "text/html",
                                                  "WebResourceTextEncodingName": "UTF-8", "WebResourceFrameName": ""])
        #expect(DocumentText.kind(of: saved) == .rich)
        let text = try #require(DocumentText.text(of: saved))
        #expect(text.contains("Heron notes") && text.contains("The marsh at dawn") && text.contains("A heron stood by the reeds & waited."))
        #expect(!text.contains("kettle") && !text.contains("teal") && !text.contains("margin") && !text.contains("<"))
        // In the encoding the archive names.
        let latin = try #require("<html><body><p>Un héron près de l’étang, déjà.</p></body></html>".data(using: .windowsCP1252))
        let french = try save("Étang.webarchive", ["WebResourceData": latin, "WebResourceURL": "http://example.invalid/", "WebResourceMIMEType": "text/html",
                                                   "WebResourceTextEncodingName": "windows-1252"])
        #expect(DocumentText.text(of: french)?.contains("Un héron près de l’étang, déjà.") == true)
        // A file by that name that is no saved page gives nothing.
        let other = folder.appendingPathComponent("Not one.webarchive")
        try Data("just some words".utf8).write(to: other)
        #expect(DocumentText.text(of: other) == nil)
    }

    @Test func aWordFileIsReadByWhatItReallyIs() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        func write(_ text: String, _ name: String) throws -> URL {
            let file = folder.appendingPathComponent(name)
            try Data(text.utf8).write(to: file)
            return file
        }
        // A ".doc" written as a web page (as Word's "Web Page" format, and many exports, are).
        let web = try write(Self.page, "Report.doc")
        let read = try #require(DocumentText.text(of: web))
        #expect(read.contains("The marsh at dawn") && read.contains("A heron stood by the reeds & waited.") && !read.contains("kettle"))
        // A ".doc" that is rich text, and rich text itself.
        let rich = "{\\rtf1\\ansi{\\fonttbl{\\f0 Helvetica;}}\\f0\\fs24 A kettle on the stove.\\par Tulips by the door.}"
        #expect(DocumentText.text(of: try write(rich, "Letter.doc"))?.contains("A kettle on the stove.") == true)
        let letter = try #require(DocumentText.text(of: try write(rich, "Letter.rtf")))
        #expect(letter.contains("A kettle on the stove.") && letter.contains("Tulips by the door.") && !letter.contains("fonttbl"))
        // Plain words under a rich-text name are read as they are.
        #expect(DocumentText.text(of: try write("only plain words here", "Plain.rtf")) == "only plain words here")
        // A package of rich text: the text in it.
        let package = folder.appendingPathComponent("Album.rtfd", isDirectory: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try Data(rich.utf8).write(to: package.appendingPathComponent("TXT.rtf"))
        #expect(DocumentText.text(of: package)?.contains("Tulips by the door.") == true)
        // What tells a web page: a tag at the start and one of HTML's own.
        #expect(DocumentText.looksLikeAWebPage(Data("\u{FEFF}  <HTML><Body>x".utf8)) && DocumentText.looksLikeAWebPage(Data("<?xml version='1.0'?><html xmlns='x'>".utf8)))
        #expect(!DocumentText.looksLikeAWebPage(Data("{\\rtf1 <html>".utf8)) && !DocumentText.looksLikeAWebPage(Data("<note>to self</note>".utf8)))
    }

    @Test func aFileTooLargeForTheReadersIsLeftToItsName() throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        // (Rich text at its start, then nothing: a file of that size that takes no room on the disk.)
        for name in ["Huge.rtf", "Huge.doc", "Huge.webarchive"] {
            let file = folder.appendingPathComponent(name)
            try Data("{\\rtf1\\ansi A heron.}".utf8).write(to: file)
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: UInt64(DocumentText.mostForAppKit) + 1)
            try handle.close()
            let started = Date()
            #expect(DocumentText.text(of: file) == nil, "\(name)")
            #expect(Date().timeIntervalSince(started) < 1, "\(name)")
        }
        // One just under it is read.
        let fits = folder.appendingPathComponent("Fits.rtf")
        try Data("{\\rtf1\\ansi A heron.}".utf8).write(to: fits)
        #expect(DocumentText.text(of: fits)?.contains("A heron.") == true)
    }
}
