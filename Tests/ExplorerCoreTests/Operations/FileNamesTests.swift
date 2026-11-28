import Foundation
import Testing
@testable import ExplorerCore

/// Finder's rules for typed names.
@Suite struct FileNamesTests {
    @Test func aSlashIsAColonOnDiskAndBack() {
        #expect(FileNames.onDisk("notes 1/2.txt") == "notes 1:2.txt")
        #expect(FileNames.shown("notes 1:2.txt") == "notes 1/2.txt")
        #expect(FileNames.onDisk("plain.txt") == "plain.txt")
    }

    @Test func namesThatCannotBeUsedAtAll() {
        #expect(FileNames.refusal(of: "", showsHiddenFiles: false) == .empty)
        #expect(FileNames.refusal(of: "   ", showsHiddenFiles: false) == .empty)
        #expect(FileNames.refusal(of: "a:b", showsHiddenFiles: false) == .notAllowed("a:b"))
        #expect(FileNames.refusal(of: ".", showsHiddenFiles: true) == .notAllowed("."))
        #expect(FileNames.refusal(of: "..", showsHiddenFiles: true) == .notAllowed(".."))
        // 255 bytes fit, 256 do not; an accented letter counts as the bytes it takes.
        #expect(FileNames.refusal(of: String(repeating: "a", count: 255), showsHiddenFiles: false) == nil)
        let long = String(repeating: "a", count: 256)
        #expect(FileNames.refusal(of: long, showsHiddenFiles: false) == .tooLong(long))
        #expect(FileNames.refusal(of: String(repeating: "é", count: 128), showsHiddenFiles: false) != nil)
        // A name that begins with a dot is refused while hidden files are not shown (the item would
        // vanish), and only asked about while they are.
        #expect(FileNames.refusal(of: ".hidden", showsHiddenFiles: false) == .beginsWithDot)
        #expect(FileNames.refusal(of: ".hidden", showsHiddenFiles: true) == nil)
        #expect(FileNames.refusal(of: "report.pdf", showsHiddenFiles: false) == nil)
        #expect(FileNames.refusal(of: "a/b", showsHiddenFiles: false) == nil)       // typed "/" is fine
    }

    @Test func extensions() {
        #expect(FileNames.fileExtension(of: "report.pdf") == ".pdf")
        #expect(FileNames.fileExtension(of: "archive.tar.gz") == ".gz")
        #expect(FileNames.fileExtension(of: "README") == "")
        #expect(FileNames.fileExtension(of: ".profile") == "")
        #expect(FileNames.fileExtension(of: "ends with dot.") == "")
        #expect(FileNames.fileExtension(of: "Version 2. final draft") == "")
        #expect(FileNames.stem(of: "report.pdf") == "report")
        #expect(FileNames.stem(of: "README") == "README")
        #expect(FileNames.stem(of: ".profile") == ".profile")
    }

    @Test func whatIsAskedBeforeARename() {
        #expect(FileNames.questions(renaming: "a.txt", to: "b.txt", isPlainFolder: false).isEmpty)
        #expect(FileNames.questions(renaming: "a.txt", to: "a.md", isPlainFolder: false) == [.changesExtension(from: ".txt", to: ".md")])
        // Another way of writing the same extension is no change.
        #expect(FileNames.questions(renaming: "a.JPG", to: "b.jpg", isPlainFolder: false).isEmpty)
        #expect(FileNames.questions(renaming: "a.txt", to: "a", isPlainFolder: false) == [.removesExtension(".txt")])
        #expect(FileNames.questions(renaming: "a", to: "a.txt", isPlainFolder: false) == [.addsExtension(".txt")])
        // A folder's dot is part of its name, but one that is added may turn it into a package.
        #expect(FileNames.questions(renaming: "v1.2", to: "v1.3", isPlainFolder: true) == [.addsExtension(".3")])
        #expect(FileNames.questions(renaming: "Photos", to: "Pictures", isPlainFolder: true).isEmpty)
        #expect(FileNames.questions(renaming: "Tool", to: "Tool.app", isPlainFolder: true) == [.addsExtension(".app")])
        // A leading dot is asked about once, when it is new.
        #expect(FileNames.questions(renaming: "notes", to: ".notes", isPlainFolder: false) == [.beginsWithDot])
        #expect(FileNames.questions(renaming: ".a", to: ".b", isPlainFolder: false).isEmpty)
    }

    @Test func theFirstFreeNameCountsFromTwoBeforeTheExtension() {
        var taken: Set<String> = []
        func free(_ name: String, ext: Bool) -> String { FileNames.firstFree(name, hasExtension: ext) { taken.contains($0) } }
        #expect(free("untitled folder", ext: false) == "untitled folder")
        taken = ["untitled folder"]
        #expect(free("untitled folder", ext: false) == "untitled folder 2")
        taken = ["untitled folder", "untitled folder 2", "untitled folder 3"]
        #expect(free("untitled folder", ext: false) == "untitled folder 4")
        taken = ["report.pdf"]
        #expect(free("report.pdf", ext: true) == "report 2.pdf")
        // A folder's dot is not an extension.
        taken = ["v1.2"]
        #expect(free("v1.2", ext: false) == "v1.2 2")
    }
}

extension FileNamesTests {
    @Test func duplicatesAreNamedAsFinderNamesThem() {
        var taken: Set<String> = []
        func name(_ original: String, ext: Bool = true) -> String {
            FileNames.duplicateName(of: original, hasExtension: ext) { taken.contains($0) }
        }
        #expect(name("report.pdf") == "report copy.pdf")
        taken = ["report copy.pdf"]
        #expect(name("report.pdf") == "report copy 2.pdf")
        taken = ["report copy.pdf", "report copy 2.pdf"]
        #expect(name("report.pdf") == "report copy 3.pdf")
        taken = []
        #expect(name("README") == "README copy")
        // A folder's dot is part of its name.
        #expect(name("v1.2", ext: false) == "v1.2 copy")
    }
}
