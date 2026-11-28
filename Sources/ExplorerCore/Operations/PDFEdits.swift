import Foundation
import PDFKit

/// Files made from PDFs. No UI, no sound; nothing is touched but the files named. Call these off the main
/// thread.
public enum PDFEdits {
    /// Writes a copy of the PDF that opens only with `password`, beside it and named as the system's own
    /// "Encrypt PDF Documents" action names its results: "<name> (Encrypted).pdf" (the next free name when
    /// that is taken). The PDF itself stays as it is. Returns the copy.
    ///
    /// Throws for a file that is not a PDF that can be read, and for one that has a password already (a
    /// locked PDF cannot be read to be written again).
    public static func lockedCopy(of url: URL, password: String) throws(FileChangeError) -> URL {
        let name = url.lastPathComponent
        guard !password.isEmpty else { throw .other("a password of no letters would lock nothing") }
        guard let document = PDFDocument(url: url) else { throw .other("“\(name)” is not a PDF that can be read") }
        guard !document.isLocked else { throw .other("“\(name)” has a password already") }
        let folder = url.deletingLastPathComponent()
        let temporary = folder.appendingPathComponent(".explorer-\(UUID().uuidString.prefix(8)).partial")
        var keepsTemporary = false
        defer { if !keepsTemporary { try? FileManager.default.removeItem(at: temporary) } }
        let options: [PDFDocumentWriteOption: Any] = [.userPasswordOption: password, .ownerPasswordOption: password]
        guard document.write(to: temporary, withOptions: options) else { throw .notPermitted(folder) }
        let base = url.deletingPathExtension().lastPathComponent + " (Encrypted)"
        let free = FileNames.firstFree(base + ".pdf", hasExtension: true) { FileChanges.exists(folder.appendingPathComponent($0)) }
        let made = folder.appendingPathComponent(free)
        keepsTemporary = true
        try CopyEngine.publish(temporary, as: made)
        return made
    }

    /// Whether a PDF asks for a password before it opens. False for a file that is no PDF.
    public static func isLocked(_ url: URL) -> Bool {
        PDFDocument(url: url)?.isLocked ?? false
    }
}
