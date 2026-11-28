import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import ExplorerCore

/// Locked copies of PDFs, on PDFs made here in a throwaway folder.
@MainActor @Suite(.serialized) struct PDFEditsTests {
    private let folder: URL

    init() throws {
        folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("explorer-tests-pdfs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func cleanUp() { try? FileManager.default.removeItem(at: folder) }

    private func names() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    /// A PDF of two blank pages.
    private func pdf(_ name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        var box = CGRect(x: 0, y: 0, width: 200, height: 300)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        for _ in 0..<2 {
            context.beginPDFPage(nil)
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }

    /// Add Password: a copy beside the PDF, named as the system's own action names it, that opens only
    /// with the password. The PDF itself stays as it is, and nothing is replaced.
    @Test func aCopyThatOpensOnlyWithThePasswordIsWrittenBesideThePDF() throws {
        defer { cleanUp() }
        let original = try pdf("Contract.pdf")
        let before = try Data(contentsOf: original)
        #expect(!PDFEdits.isLocked(original))
        let copy = try PDFEdits.lockedCopy(of: original, password: "correct horse")
        #expect(copy.lastPathComponent == "Contract (Encrypted).pdf")
        #expect(PDFEdits.isLocked(copy))
        let opened = try #require(PDFDocument(url: copy))
        #expect(!opened.unlock(withPassword: "wrong"))
        #expect(opened.unlock(withPassword: "correct horse"))
        #expect(opened.pageCount == 2)
        #expect(try Data(contentsOf: original) == before)
        #expect(try PDFEdits.lockedCopy(of: original, password: "another").lastPathComponent == "Contract (Encrypted) 2.pdf")
        // Refused: a PDF that has a password already, no password at all, a file that is no PDF.
        #expect(throws: FileChangeError.self) { try PDFEdits.lockedCopy(of: copy, password: "x") }
        #expect(throws: FileChangeError.self) { try PDFEdits.lockedCopy(of: original, password: "") }
        let text = folder.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: text)
        #expect(throws: FileChangeError.self) { try PDFEdits.lockedCopy(of: text, password: "x") }
        #expect(!PDFEdits.isLocked(text))
        #expect(names() == ["Contract (Encrypted) 2.pdf", "Contract (Encrypted).pdf", "Contract.pdf", "notes.txt"])
    }

    /// Through the app's file changes: the copies are made, and Undo moves them to the Trash.
    @Test func addingAPasswordIsUndone() async throws {
        defer { cleanUp() }
        let a = try pdf("a.pdf"), b = try pdf("b.pdf")
        let trash = folder.appendingPathComponent("trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let operations = FileOperations(trash: { item in
            let place = trash.appendingPathComponent(item.lastPathComponent)
            try FileManager.default.moveItem(at: item, to: place)
            return place
        })
        let made = try await operations.lockPDFs([a, b], password: "open sesame")
        #expect(made.map(\.lastPathComponent) == ["a (Encrypted).pdf", "b (Encrypted).pdf"])
        #expect(made.allSatisfy(PDFEdits.isLocked))
        #expect(operations.undoManager.undoActionName == "Add Password")
        operations.undoManager.undo()
        await operations.idle()
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).sorted() == ["a (Encrypted).pdf", "b (Encrypted).pdf"])
        #expect(names() == ["a.pdf", "b.pdf", "trash"])
    }
}
