import Foundation
import Testing
@testable import ExplorerSystem

/// An app's interface written out by hand, in the shape Accessibility showed for an Open dialog on macOS
/// 27.0 (an experiment: a window "open-panel" with buttons "OKButton" and "CancelButton", the files in a
/// browser of lists, a search field, a pop-up of the folders above). No app is looked at by these tests.
struct Part: InterfaceElement {
    var role: String
    var subrole = ""
    var identifier = ""
    var parts: [Part] = []

    static func window(_ identifier: String, _ parts: [Part]) -> Part { Part(role: "AXWindow", subrole: "AXStandardWindow", identifier: identifier, parts: parts) }
    static func sheet(_ identifier: String, _ parts: [Part]) -> Part { Part(role: "AXSheet", identifier: identifier, parts: parts) }
    static func button(_ identifier: String) -> Part { Part(role: "AXButton", identifier: identifier) }
    static func group(_ parts: [Part]) -> Part { Part(role: "AXGroup", parts: parts) }

    /// The inside of an Open dialog: split view with the sidebar and the files, the row of buttons.
    static func dialogParts(rows: Int = 400, okIdentifier: String = "OKButton") -> [Part] {
        let names = (0..<rows).map { _ in Part(role: "AXRow", parts: [Part(role: "AXCell", parts: [Part(role: "AXTextField")])]) }
        return [
            Part(role: "AXSplitGroup", parts: [
                Part(role: "AXScrollArea", parts: [Part(role: "AXOutline", identifier: "_NS:8", parts: names)]),
                Part(role: "AXSplitGroup", parts: [Part(role: "AXBrowser", identifier: "ColumnView", parts: [Part(role: "AXScrollArea", parts: [Part(role: "AXList", parts: names)])])]),
            ]),
            Part(role: "AXPopUpButton", identifier: "where popup"),
            Part(role: "AXTextField", subrole: "AXSearchField", identifier: "Search"),
            group([button("CancelButton"), button(okIdentifier)]),
        ]
    }
}

@Suite struct OpenDialogsTests {
    @Test func anOpenDialogIsFoundAsAWindowOfItsOwn() throws {
        let windows = [Part.window("", [Part.group([Part.button("other")])]), Part.window("open-panel", Part.dialogParts())]
        let found = try #require(OpenDialogShape.dialog(among: windows))
        #expect(found.dialog.identifier == "open-panel")
        #expect(found.confirm.identifier == "OKButton")
        #expect(found.confirm.role == "AXButton")
    }

    @Test func anOpenDialogIsFoundAsASheetOnAWindowHoweverDeep() throws {
        let direct = [Part.window("", [Part.group([]), Part.sheet("open-panel", Part.dialogParts())])]
        #expect(OpenDialogShape.dialog(among: direct)?.confirm.identifier == "OKButton")
        // A sheet on a sheet (an app's own sheet asking for a file).
        let nested = [Part.window("", [Part.sheet("", [Part.group([]), Part.sheet("open-panel", Part.dialogParts())])])]
        #expect(OpenDialogShape.dialog(among: nested)?.dialog.role == "AXSheet")
    }

    /// Firefox draws its windows itself: a window lists its page and its three buttons as its parts and
    /// no sheet, so its Open dialog was not found ("No app is waiting for a file" with the dialog in
    /// plain view, 2026-11-25). The app names the dialog as its focused window, and it is above the
    /// element that has the keyboard: looked at when the windows do not show it.
    @Test func aSheetItsWindowDoesNotListIsFoundAsTheAppsFocusedWindow() throws {
        let page = Part.window("", [Part.group([Part.group([])]), Part.button(""), Part.button(""), Part.button("")])
        let windows = [page, page, page]
        #expect(OpenDialogShape.dialog(among: windows) == nil)
        let sheet = Part.sheet("open-panel", Part.dialogParts())
        var asked = 0
        let found = try #require(OpenDialogShape.dialog(among: windows) {
            asked += 1
            return [sheet, page]
        })
        #expect(found.dialog.role == "AXSheet")
        #expect(found.confirm.identifier == "OKButton")
        #expect(asked == 1)
        // The windows come first, and the app is not asked for more when one of them shows the dialog.
        let own = [Part.window("open-panel", Part.dialogParts())]
        let fromWindows = OpenDialogShape.dialog(among: own) {
            asked += 1
            return []
        }
        #expect(fromWindows?.dialog.role == "AXWindow")
        #expect(asked == 1)
        // A focused window that is no dialog (another sheet, the page itself) is still none; a Save dialog
        // is one.
        #expect(OpenDialogShape.dialog(among: windows) { [Part.sheet("other-panel", Part.dialogParts()), page] } == nil)
        let save = OpenDialogShape.dialog(among: windows) { [Part.sheet("save-panel", Part.dialogParts()), page] }
        #expect(save.map { OpenDialogShape.isSaveDialog($0.dialog) } == true)
        #expect(OpenDialogShape.dialog(among: windows) { [] } == nil)
    }

    /// A Save dialog (Save As, an export) is found like an Open dialog and told apart from one.
    @Test func aSaveDialogIsFoundAndKnownForOne() {
        let asWindow = OpenDialogShape.dialog(among: [Part.window("save-panel", Part.dialogParts())])
        #expect(asWindow.map { OpenDialogShape.isSaveDialog($0.dialog) } == true)
        #expect(asWindow?.confirm.identifier == "OKButton")
        // As a sheet on a document's window (how Keynote shows its export).
        let onDocument = OpenDialogShape.dialog(among: [Part.window("", [Part.sheet("save-panel", Part.dialogParts())])])
        #expect(onDocument.map { OpenDialogShape.isSaveDialog($0.dialog) } == true)
        let open = OpenDialogShape.dialog(among: [Part.window("open-panel", Part.dialogParts())])
        #expect(open.map { OpenDialogShape.isSaveDialog($0.dialog) } == false)
    }

    @Test func whatIsNotAnOpenDialogIsNotTakenForOne() {
        // A window that only has a button of that name, an Open dialog without its button, an element of
        // that name that is neither a window nor a sheet, and no windows at all.
        #expect(OpenDialogShape.dialog(among: [Part.window("", [Part.button("OKButton")])]) == nil)
        #expect(OpenDialogShape.dialog(among: [Part.window("open-panel", Part.dialogParts(okIdentifier: "Something"))]) == nil)
        #expect(OpenDialogShape.dialog(among: [Part.window("", [Part(role: "AXGroup", identifier: "open-panel", parts: Part.dialogParts())])]) == nil)
        #expect(OpenDialogShape.dialog(among: [Part]()) == nil)
    }

    @Test func theListedFilesAreNeverLookedInto() {
        // A button of the right name among the listed files is not the dialog's button, and a folder of a
        // hundred thousand items does not slow the search: the lists are passed over whole.
        var looked = 0
        var budget = 10_000
        let parts = Part.dialogParts(rows: 100_000)
        _ = OpenDialogShape.first(in: Part.window("open-panel", parts), budget: &budget) { _ in looked += 1; return false }
        #expect(looked < 20)
        let hidden = Part.window("open-panel", [Part(role: "AXScrollArea", parts: [Part(role: "AXOutline", parts: [Part(role: "AXRow", parts: [Part.button("OKButton")])])])])
        #expect(OpenDialogShape.dialog(among: [hidden]) == nil)
        // The search gives up rather than go on for ever in a window of another shape.
        var small = 5
        let deep = Part.window("", (0..<50).map { _ in Part.group([Part.group([Part.button("x")])]) })
        #expect(OpenDialogShape.first(in: deep, budget: &small) { $0.identifier == "nothing" } == nil)
        #expect(small == 0)
    }

    @Test func theGoToFolderFieldIsATextFieldAndTheSearchFieldIsNot() {
        #expect(OpenDialogShape.isTextEntry(Part(role: "AXTextField")))
        #expect(OpenDialogShape.isTextEntry(Part(role: "AXComboBox")))
        #expect(OpenDialogShape.isTextEntry(Part(role: "AXTextArea")))
        #expect(!OpenDialogShape.isTextEntry(Part(role: "AXTextField", subrole: "AXSearchField")))
        #expect(!OpenDialogShape.isTextEntry(Part(role: "AXButton")))
        #expect(!OpenDialogShape.isTextEntry(Part(role: "AXBrowser")))
    }

    @Test func aPathIsTypedInPiecesThatNeverCutACharacterInTwo() {
        let path = "/Users/Shared/A Folder/r\u{E9}sum\u{E9} \u{1F4C4} final \u{1F600}\u{1F600}\u{1F600}\u{1F600}\u{1F600}\u{1F600}\u{1F600}\u{1F600}\u{1F600}.pdf"
        for limit in [1, 2, 3, 16, 200] {
            let pieces = OpenDialogShape.pieces(of: path, limit: limit)
            #expect(pieces.flatMap { $0 } == Array(path.utf16))
            #expect(pieces.allSatisfy { !$0.isEmpty && ($0.count <= max(limit, 2)) })
            // No piece ends on the first half of a character or starts on the second.
            #expect(pieces.allSatisfy { !UTF16.isLeadSurrogate($0[$0.count - 1]) && !UTF16.isTrailSurrogate($0[0]) })
            #expect(pieces.map { String(decoding: $0, as: UTF16.self) }.joined() == path)
        }
        #expect(OpenDialogShape.pieces(of: "").isEmpty)
    }

    @Test func theRealHandOffDoesNothingOutsideTheInstalledApp() async {
        // A test process is not the app: it is never allowed, finds no dialog and gives nothing, whatever
        // this Mac's settings say, and so never looks into another app or sends a key.
        #expect(!SystemOpenDialogs.isTheApp)
        let dialogs = SystemOpenDialogs()
        #expect(!dialogs.isAllowed())
        dialogs.askToBeAllowed()
        #expect(await dialogs.waitingDialog() == nil)
        let made = WaitingOpenDialog(processIdentifier: 1, applicationName: "Nothing", buttonTitle: "Open")
        #expect(await dialogs.give(URL(fileURLWithPath: "/System/Library/CoreServices/SystemVersion.plist"), to: made) == .notAllowed)
    }
}
