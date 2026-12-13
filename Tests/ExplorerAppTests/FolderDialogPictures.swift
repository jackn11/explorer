import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

extension UITests {
    /// Pictures of the folder dialog, to be looked at: over the README's made-up home (`DemoFiles`), on a folder
    /// two levels down, at the size it opens at (dark and light) and at its least, drawn behind the desktop picture
    /// as every picture test's.
    ///
    /// Runs only when the pictures folder is named `folder-dialog-pictures`. The made-up files are written to
    /// `/Users/Shared/Explorer Demo` and taken away afterwards; the test refuses to run if that folder is there.
    @Suite(.serialized) struct FolderDialogPictures {
        nonisolated static var requested: Bool {
            (ProcessInfo.processInfo.environment["EXPLORER_SNAPSHOT_DIR"] ?? "").hasSuffix("folder-dialog-pictures")
        }

        @Test(.enabled(if: HiddenWindows.picturesPossible && FolderDialogPictures.requested))
        func picturesOfTheFolderDialog() async throws {
            let fm = FileManager.default
            let root = ReadmePictures.root
            guard !fm.fileExists(atPath: root.path) else {
                Issue.record("\(root.path) is there already; it is left alone")
                return
            }
            defer {
                HiddenWindows.closeAll()
                try? fm.removeItem(at: root)
            }
            try DemoFiles.make(at: root)
            let projects = root.appendingPathComponent("Documents/Projects", isDirectory: true)
            for name in ["Kitchen", "Website", "Taxes 2026"] {
                try fm.createDirectory(at: projects.appendingPathComponent(name, isDirectory: true), withIntermediateDirectories: true)
            }

            let sidebar = FixtureSidebarContent(ReadmePictures.sidebar(), allTags: ReadmePictures.tags)
            let world = TestWorld()
            let volumes = VolumeMonitor()
            volumes.start()
            let tagColors = FinderTagColors(content: sidebar)
            world.services.sources = LiveSources(volumes: volumes, tagColors: tagColors)
            world.services.icons = SystemIcons()
            world.services.places = SidebarPlaces(content: sidebar, home: root)
            world.services.tagColors = tagColors
            world.services.components = LiveComponents(sidebarContent: sidebar, volumes: volumes, home: root)
            var places = SystemPlaces(home: root)
            places.computerName = { "Test Mac" }

            let shots: [(String, NSSize, NSAppearance.Name)] = [
                ("folder-dialog", FolderDialog.defaultSize, .darkAqua),
                ("folder-dialog-light", FolderDialog.defaultSize, .aqua),
                ("folder-dialog-narrow", FolderDialog.minimumSize, .darkAqua),
            ]
            for (name, size, appearance) in shots {
                let dialog = FolderDialog(message: "Choose where these go", startingIn: projects, services: world.services, places: places)
                let window = try #require(dialog.window as? ExplorerWindow)
                window.appearance = NSAppearance(named: appearance)
                try HiddenWindows.show(window, .belowDesktop, size: size)
                window.drawAsFocusedWindow()
                let read = await HiddenWindows.waitUntil(15) {
                    guard let strip = dialog.browser.content as? ColumnStripViewController, !strip.panes.isEmpty else { return false }
                    return strip.panes.allSatisfy { pane in
                        if case .loaded = pane.list.state { return true }
                        return false
                    }
                }
                #expect(read)
                await HiddenWindows.settle(0.8)
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                try HiddenWindows.saveSnapshot(window, named: name)
                dialog.cancel()
                dialog.close()
                HiddenWindows.closeAll()
                await HiddenWindows.settle(0.2)
            }
        }
    }
}
