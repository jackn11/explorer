import AppKit
import Testing
@testable import ExplorerApp

/// Explorer as the Mac's file viewer: the one question at the first launch, the box in Settings, and the
/// entry for folders in Launch Services' list. No dialog is shown and nothing on the Mac is changed: the
/// question goes to the test's recorder, and the setting is a stand-in.
extension UITests {
    @Suite struct FileViewerQuestionTests {
        @Test func askedOnceAndMakeDefaultMakesExplorerTheFileViewer() async {
            let world = TestWorld()
            world.windows.answers = [.alertFirstButtonReturn]
            #expect(await FileViewerQuestion.askIfNeeded(services: world.services, on: nil))
            #expect(world.windows.asked.map(\.messageText) == ["Make Explorer your default file viewer?"])
            #expect(world.windows.asked.first?.buttons.map(\.title) == ["Make Default", "Not Now"])
            #expect(world.fileViewer.madeExplorer == 1)
            #expect(world.store.bool(forKey: FileViewerQuestion.askedKey))
            // Not again, whatever it is now.
            world.fileViewer.isExplorer = false
            #expect(await FileViewerQuestion.askIfNeeded(services: world.services, on: nil) == false)
            #expect(world.windows.asked.count == 1)
        }

        @Test func notNowChangesNothingAndIsNotAskedAgain() async {
            let world = TestWorld()
            world.windows.answers = [.alertSecondButtonReturn]
            #expect(await FileViewerQuestion.askIfNeeded(services: world.services, on: nil))
            #expect(world.fileViewer.madeExplorer == 0)
            #expect(world.store.bool(forKey: FileViewerQuestion.askedKey))
            #expect(await FileViewerQuestion.askIfNeeded(services: world.services, on: nil) == false)
        }

        @Test func notAskedWhereExplorerIsTheFileViewerAlreadyOrNothingCanBeTold() async {
            let already = TestWorld()
            already.fileViewer.isExplorer = true
            #expect(await FileViewerQuestion.askIfNeeded(services: already.services, on: nil) == false)
            #expect(already.windows.asked.isEmpty)
            #expect(already.store.bool(forKey: FileViewerQuestion.askedKey))
            // Nothing can be told (the setting the app uses outside its running copy): not asked, not settled.
            let unknown = TestWorld()
            unknown.fileViewer.isExplorer = nil
            #expect(await FileViewerQuestion.askIfNeeded(services: unknown.services, on: nil) == false)
            #expect(unknown.windows.asked.isEmpty)
            #expect(!unknown.store.bool(forKey: FileViewerQuestion.askedKey))
        }

        @Test func aChangeTheSystemDidNotTakeIsSaid() async {
            let world = TestWorld()
            world.fileViewer.succeeds = false
            world.windows.answers = [.alertFirstButtonReturn, .alertFirstButtonReturn]
            #expect(await FileViewerQuestion.askIfNeeded(services: world.services, on: nil))
            #expect(world.windows.asked.map(\.messageText) == ["Make Explorer your default file viewer?",
                                                              "Explorer could not be made the default file viewer"])
        }

        @Test func theBoxInSettingsShowsAndChangesIt() {
            let world = TestWorld()
            let settings = SettingsWindowController(services: world.services)
            settings.refresh()
            #expect(!settings.fileViewerBox.isHidden && settings.fileViewerBox.state == .off)
            settings.fileViewerBox.state = .on
            settings.boxChanged(settings.fileViewerBox)
            #expect(world.fileViewer.madeExplorer == 1 && settings.fileViewerBox.state == .on)
            settings.fileViewerBox.state = .off
            settings.boxChanged(settings.fileViewerBox)
            #expect(world.fileViewer.restoredFinder == 1 && settings.fileViewerBox.state == .off)
            // Where nothing can be told, there is no box.
            world.fileViewer.isExplorer = nil
            settings.refresh()
            #expect(settings.fileViewerBox.isHidden)
        }

        @Test func theFolderEntryInLaunchServicesList() {
            let other: [String: Any] = ["LSHandlerContentType": "public.html", "LSHandlerRoleAll": "org.example.browser"]
            let oldFolders: [String: Any] = ["LSHandlerContentType": "public.folder", "LSHandlerRoleAll": "org.example.files"]
            let made = SystemFileViewerSetting.withFolderHandler("com.example.explorer", in: [other, oldFolders])
            #expect(made.count == 2)
            #expect(made.first?["LSHandlerRoleAll"] as? String == "org.example.browser")
            #expect(made.last?["LSHandlerContentType"] as? String == "public.folder")
            #expect(made.last?["LSHandlerRoleAll"] as? String == "com.example.explorer")
            let back = SystemFileViewerSetting.withoutFolderHandler(made)
            #expect(back.count == 1 && back.first?["LSHandlerContentType"] as? String == "public.html")
            #expect(SystemFileViewerSetting.withoutFolderHandler([]).isEmpty)
        }
    }
}
