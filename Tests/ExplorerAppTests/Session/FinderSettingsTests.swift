import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

extension UITests {
    /// How Explorer's settings are filled from Finder's: everything once, then only what Finder alone has a
    /// setting for.
    @Suite struct FinderSettingsTests {
        /// Finder's settings as its preference file would give them, with a few keys set.
        private func finder(_ keys: [String: Any] = [:]) -> FinderPreferences {
            FinderPreferences(finder: keys, global: [:])
        }

        @Test func atFirstUseEverythingIsAsFinderHasIt() {
            var preferences = finder(["FXPreferredViewStyle": "Nlsv", "ShowPathbar": true, "ShowStatusBar": true])
            preferences.columnView.fontSize = 17
            preferences.columnView.columnWidth = 260
            preferences.keepsFoldersOnTop = true
            preferences.opensFoldersInTabs = false
            let settings = BrowserSettings(finder: preferences)
            #expect(settings.viewStyle == .list)
            #expect(settings.showsPathBar)
            #expect(settings.showsStatusBar)
            #expect(settings.columnTextSize == 17)
            #expect(settings.columnWidth == 260)
            #expect(settings.keepsFoldersOnTop)
            #expect(!settings.opensFoldersInTabs)
        }

        /// A setting changed in Explorer's View Options is Explorer's own from then on: Finder's is no
        /// longer followed for it, and it is saved with the rest.
        @Test func settingsChangedInViewOptionsAreNoLongerFollowed() {
            var settings = BrowserSettings(finder: finder(["FXPreferredViewStyle": "clmv"]))
            settings.columnTextSize = 14
            settings.iconShowsThumbnails = false
            settings.ownSettings = ["columnTextSize", "iconShowsThumbnails"]
            var changed = finder()
            changed.columnView.fontSize = 17
            changed.listView.textSize = 16
            changed.iconView.showsIconPreview = true
            settings.follow(changed)
            #expect(settings.columnTextSize == 14)
            #expect(!settings.iconShowsThumbnails)
            // The others still follow Finder.
            #expect(settings.listTextSize == 16)
            // Saved and read back.
            let read = BrowserSettings(dictionary: settings.dictionary(), startingFrom: BrowserSettings())
            #expect(read.ownSettings == ["columnTextSize", "iconShowsThumbnails"])
            #expect(read == settings)
        }

        /// View > Show View Options: Finder's options for the front window's view; a change applies at once.
        /// Column view's options are every folder's, and Explorer's own once changed; those of icons and
        /// of a gallery are the folder's own. The same item hides the window.
        @Test func viewOptionsChangeTheViewsSettings() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            world.windows.parksWindows = true
            let place = Location.folder(URL(fileURLWithPath: "/fixtures/a"))
            func icons() -> BrowserSettings { world.settings.inForce(at: place, in: .icon) }
            func gallery() -> BrowserSettings { world.settings.inForce(at: place, in: .gallery) }
            let controller = BrowserWindowController(services: world.services, location: place)
            controller.setViewStyle(.column)
            controller.toggleViewOptions(nil)
            let options = try #require(ViewOptionsController.shared)
            #expect(options.isShown)
            #expect(options.panel?.title == "a")
            // Finder's top of the window (the folder's own view, grouping and order), then the view's options.
            // (No "Show Library Folder" here: the folder shown is not the home folder.)
            let top: Set<String> = ["Always open in", "Browse in", "Group By:", "Sort By:", "Restore to Defaults"]
            #expect(Set(options.controls.keys) == top.union(["Text size:", "Show icon preview", "Show preview column",
                                                             "Resize columns to fit filenames"]))
            let size = try #require(options.controls["Text size:"] as? NSPopUpButton)
            size.selectItem(withTitle: "15")
            size.sendAction(size.action, to: size.target)
            #expect(world.settings.current.columnTextSize == 15)
            #expect(world.settings.current.ownSettings.contains("columnTextSize"))
            let preview = try #require(options.controls["Show preview column"] as? NSButton)
            preview.state = preview.state == .on ? .off : .on
            preview.sendAction(preview.action, to: preview.target)
            #expect(world.settings.current.columnShowsPreview == (preview.state == .on))

            // Icon view: its own options.
            controller.setViewStyle(.icon)
            controller.toggleViewOptions(nil)
            #expect(!options.isShown)
            controller.toggleViewOptions(nil)
            // (And Finder's "Use as Defaults", which column view does not have.)
            #expect(Set(options.controls.keys) == top.union(["Icon size:", "Grid spacing:", "Text size:", "Show icon preview", "Label position:",
                                                             "Show item info", "Background:", "Background color", "Use as Defaults"]))
            // Label position, item info and the background are the folder's own once chosen here.
            let label = try #require(options.controls["Label position:"] as? NSPopUpButton)
            #expect(label.itemTitles == ["Bottom", "Right"] && label.titleOfSelectedItem == "Bottom")
            label.selectItem(withTitle: "Right")
            label.sendAction(label.action, to: label.target)
            #expect(!icons().iconLabelOnBottom && world.settings.current.iconLabelOnBottom)
            let background = try #require(options.controls["Background:"] as? NSPopUpButton)
            #expect(background.titleOfSelectedItem == "Default")
            background.selectItem(withTitle: "Color")
            background.sendAction(background.action, to: background.target)
            #expect(icons().iconBackground == "#FFFFFF" && world.settings.current.iconBackground == nil)
            let well = try #require(options.controls["Background color"] as? NSColorWell)
            #expect(!well.isHidden)
            well.color = NSColor(srgbRed: 0, green: 0.5, blue: 1, alpha: 1)
            well.sendAction(well.action, to: well.target)
            #expect(icons().iconBackground == "#0080FF")
            // A picture: asked for in an Open panel under Finder's words. Cancelled, or not a picture: the
            // background stays; a picture: its file is the background.
            #expect(background.itemTitles == ["Default", "Color", "Picture"])
            func choosePicture(_ chosen: URL?) async throws {
                let popup = try #require(options.controls["Background:"] as? NSPopUpButton)
                world.windows.chosenItems = [chosen]
                popup.selectItem(withTitle: "Picture")
                popup.sendAction(popup.action, to: popup.target)
                await options.pictureTask?.value
            }
            try await choosePicture(nil)
            #expect(world.windows.itemQuestions.last == "Select the picture that will appear in the background of “a”.")
            #expect(icons().iconBackground == "#0080FF")
            #expect((options.controls["Background:"] as? NSPopUpButton)?.titleOfSelectedItem == "Color")
            try await choosePicture(URL(fileURLWithPath: "/fixtures/a/notes.txt"))
            #expect(icons().iconBackground == "#0080FF")
            try await choosePicture(URL(fileURLWithPath: "/fixtures/pictures/wall.png"))
            #expect(icons().iconBackground == "/fixtures/pictures/wall.png")
            #expect((options.controls["Background:"] as? NSPopUpButton)?.titleOfSelectedItem == "Picture")
            #expect((options.controls["Background color"] as? NSColorWell)?.isHidden == true)
            let iconSize = try #require(options.controls["Icon size:"] as? NSSlider)
            iconSize.doubleValue = 128
            iconSize.sendAction(iconSize.action, to: iconSize.target)
            #expect(icons().iconViewIconSize == 128 && world.settings.current.iconViewIconSize == 64)
            // Gallery view: the strip's thumbnails, the preview column, pictures of the contents.
            controller.setViewStyle(.gallery)
            controller.toggleViewOptions(nil)
            controller.toggleViewOptions(nil)
            #expect(Set(options.controls.keys) == top.union(["Thumbnail size:", "Show preview column", "Show icon preview", "Use as Defaults"]))
            let thumbnails = try #require(options.controls["Thumbnail size:"] as? NSSlider)
            #expect(thumbnails.doubleValue == 48)
            thumbnails.doubleValue = 96
            thumbnails.sendAction(thumbnails.action, to: thumbnails.target)
            #expect(gallery().galleryThumbnailSize == 96 && world.settings.current.galleryThumbnailSize == 48)
            let pictures = try #require(options.controls["Show icon preview"] as? NSButton)
            #expect(pictures.state == .on)
            pictures.state = .off
            pictures.sendAction(pictures.action, to: pictures.target)
            #expect(!gallery().galleryShowsThumbnails && world.settings.current.galleryShowsThumbnails)
            // Only what is every folder's became Explorer's own.
            #expect(world.settings.current.ownSettings == ["columnTextSize", "columnShowsPreview"])
            // Restore to Defaults, in the folder's gallery: the gallery has the general options again; its
            // icons keep theirs.
            var findersNow = finder()
            findersNow.iconView.iconSize = 80
            findersNow.columnView.fontSize = 14
            world.services.finderPreferences = { [findersNow] in findersNow }
            let restoring = ViewOptionsController(services: world.services)
            restoring.show(for: controller)
            func restore() throws -> NSButton { try #require(restoring.controls["Restore to Defaults"] as? NSButton) }
            #expect(try restore().isEnabled)
            try restore().sendAction(restore().action, to: restore().target)
            #expect(gallery().galleryThumbnailSize == 48 && gallery().galleryShowsThumbnails)
            #expect(icons().iconViewIconSize == 128 && world.settings.current.columnTextSize == 15)
            // Once more, with nothing of the folder's own left in this view: what was changed here for
            // every folder is Finder's again.
            #expect(try restore().isEnabled)
            try restore().sendAction(restore().action, to: restore().target)
            #expect(world.settings.current.ownSettings.isEmpty)
            #expect(world.settings.current.iconViewIconSize == 80)
            #expect(world.settings.current.columnTextSize == 14)
            #expect(icons().iconViewIconSize == 128)
            #expect(try !restore().isEnabled)
            // The first change made after that can be restored at once (the button stayed off until the
            // window was filled again).
            let again = try #require(restoring.controls["Show icon preview"] as? NSButton)
            again.state = .off
            again.sendAction(again.action, to: again.target)
            #expect(!gallery().galleryShowsThumbnails)
            #expect(try restore().isEnabled)
            restoring.hide()
            // The menu item says what it does.
            let item = NSMenuItem(title: "", action: #selector(BrowserWindowController.toggleViewOptions(_:)), keyEquivalent: "")
            #expect(controller.validateUserInterfaceItem(item) && item.title == "Hide View Options")
            options.hide()
            controller.window?.close()
        }

        /// Finder's "Always open in … view" and "Browse in … view": a folder with the first box ticked opens
        /// in that view whatever view the window had; with the second unticked, the window goes back to
        /// its own view when it leaves the folder. Explorer keeps the rule itself; a change of view in the
        /// folder changes the rule with it, as the box's name does.
        @Test func aFolderCanAlwaysOpenInAViewOfItsOwn() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            world.windows.parksWindows = true
            let folderA = URL(fileURLWithPath: "/fixtures/a", isDirectory: true)
            let a = Location.folder(folderA), b = Location.folder(URL(fileURLWithPath: "/fixtures/b", isDirectory: true))
            let sub = Location.folder(URL(fileURLWithPath: "/fixtures/a/sub", isDirectory: true))
            let controller = BrowserWindowController(services: world.services, location: a)
            controller.setViewStyle(.list)
            controller.toggleViewOptions(nil)
            let options = try #require(ViewOptionsController.shared)
            func box(_ caption: String) throws -> NSButton { try #require(options.controls[caption] as? NSButton) }
            func set(_ caption: String, _ on: Bool) throws {
                let button = try box(caption)
                button.state = on ? .on : .off
                button.sendAction(button.action, to: button.target)
            }
            #expect(try box("Always open in").title == "Always open in list view")
            #expect(try box("Always open in").state == .off)
            #expect(try !box("Browse in").isEnabled)
            try set("Always open in", true)
            // The rule holds the view. (The folder's order and grouping are its own like every folder's.)
            #expect(controller.folderViewRules.rule(for: folderA) == FolderViewRules.Rule(viewStyle: .list, browses: true))
            #expect(try box("Browse in").title == "Browse in list view")
            #expect(try box("Browse in").isEnabled && box("Browse in").state == .on)

            // Another folder in column view, and back: the folder is in its list again.
            controller.open(b)
            #expect(try box("Always open in").state == .off)
            controller.setViewStyle(.column)
            controller.open(a)
            #expect(controller.viewStyle == .list)
            // Folders opened from it keep the view.
            controller.open(sub)
            #expect(controller.viewStyle == .list)
            // Without "Browse in": leaving the folder, the window has the view it came with.
            controller.setViewStyle(.column)
            controller.open(a)
            #expect(controller.viewStyle == .list)
            try set("Browse in", false)
            #expect(controller.folderViewRules.rule(for: folderA)?.browses == false)
            // The folder's order and grouping are its own too: changed here, they are the folder's.
            controller.state.setSort(SortRule(key: .size))
            controller.state.setGroup(.kind)
            #expect(controller.viewMemory.entry(for: a, in: .list) == ViewMemory.Entry(sortKey: .size, ascending: false, group: .kind))
            controller.open(b)
            #expect(controller.viewStyle == .column)
            // (Out of the folder, in column view, the window has column view's order and grouping.)
            #expect(controller.state.sort.key == .name && controller.state.group == GroupKey.none)
            // Back and Forward count as going there too.
            controller.goBack(nil)
            #expect(controller.location == a)
            #expect(controller.viewStyle == .list)
            #expect(controller.state.sort.key == .size && controller.state.group == .kind)
            // The view changed in the folder: it opens in the new one from now on.
            controller.setViewStyle(.icon)
            #expect(controller.folderViewRules.rule(for: folderA)?.viewStyle == .icon)
            #expect(try box("Always open in").title == "Always open in icon view")
            world.settings.update { $0.viewStyle = .column }
            let second = BrowserWindowController(services: world.services, location: a)
            #expect(second.viewStyle == .icon)
            // Unticked: the folder is like any other again.
            try set("Always open in", false)
            #expect(controller.folderViewRules.rule(for: folderA) == nil)
            #expect(world.services.store.object(forKey: FolderViewRules.key) == nil)
            options.hide()
            controller.window?.close()
            second.window?.close()
        }

        /// Finder's "Show Library Folder" (View Options, in the home folder only): the Library folder's own
        /// hidden mark is changed, which Finder sees too, so it is asked first; Cancel changes nothing.
        @Test func showLibraryFolderIsOfferedAtHomeAndAsksBeforeChangingTheFolder() async throws {
            defer { HiddenWindows.closeAll() }
            let scratch = try BrowserScratch()
            let library = try scratch.makeFolder("Library")
            var hidden = URLResourceValues()
            hidden.isHidden = true
            var marked = library
            try marked.setResourceValues(hidden)
            func isHidden() -> Bool {
                var fresh = library
                fresh.removeAllCachedResourceValues()
                return (try? fresh.resourceValues(forKeys: [.isHiddenKey]))?.isHidden ?? false
            }
            let world = TestWorld()
            world.windows.parksWindows = true
            let controller = BrowserWindowController(services: world.services, location: .folder(scratch.url), places: SystemPlaces(home: scratch.url))
            #expect(!controller.showsLibraryFolder)
            controller.toggleViewOptions(nil)
            let options = try #require(ViewOptionsController.shared)
            func box() throws -> NSButton { try #require(options.controls["Show Library Folder"] as? NSButton) }
            #expect(try box().state == .off)
            // Cancel: nothing changes, and the box says so again.
            world.windows.answers = [.alertSecondButtonReturn]
            try box().state = .on
            try box().sendAction(try box().action, to: try box().target)
            await options.libraryTask?.value
            #expect(world.windows.asked.last?.messageText == "Do you want to show the Library folder?")
            #expect(world.windows.asked.last?.buttons.map(\.title) == ["Show", "Cancel"])
            #expect(isHidden())
            #expect(try box().state == .off)
            // Show.
            world.windows.answers = [.alertFirstButtonReturn]
            try box().state = .on
            try box().sendAction(try box().action, to: try box().target)
            await options.libraryTask?.value
            #expect(!isHidden())
            #expect(controller.showsLibraryFolder)
            #expect(try box().state == .on)
            // Not in any other folder.
            controller.open(.folder(library))
            #expect(options.controls["Show Library Folder"] == nil)
            options.hide()
            controller.window?.close()
        }

        /// View Options' Group By and Sort By choose for the window, and follow what the menus chose.
        @Test func viewOptionsChooseTheGroupingAndTheOrder() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            world.windows.parksWindows = true
            let controller = BrowserWindowController(services: world.services, location: .folder(URL(fileURLWithPath: "/fixtures/a")))
            controller.toggleViewOptions(nil)
            let options = try #require(ViewOptionsController.shared)
            func popup(_ caption: String) throws -> NSPopUpButton { try #require(options.controls[caption] as? NSPopUpButton) }
            #expect(try popup("Group By:").itemTitles == GroupKey.offered(inCloud: false).map(\.title))
            #expect(try popup("Group By:").titleOfSelectedItem == "None")
            #expect(try popup("Sort By:").titleOfSelectedItem == "Name")
            let groups = try popup("Group By:")
            groups.selectItem(withTitle: "Size")
            groups.sendAction(groups.action, to: groups.target)
            #expect(controller.state.group == .size)
            let sorts = try popup("Sort By:")
            sorts.selectItem(withTitle: "Kind")
            sorts.sendAction(sorts.action, to: sorts.target)
            #expect(controller.state.sort.key == .kind)
            // Chosen in the menus: the window of options follows.
            controller.toggleGroups(nil)
            #expect(try popup("Group By:").titleOfSelectedItem == "None")
            controller.state.chooseSort(by: .dateModified)
            #expect(try popup("Sort By:").titleOfSelectedItem == "Date Modified")
            options.hide()
            controller.window?.close()
        }

        @Test func keysFinderNeverWroteGiveFindersDefaults() {
            let settings = BrowserSettings(finder: finder())
            #expect(settings.viewStyle == .icon)                 // Finder's default view
            #expect(!settings.showsPathBar)
            #expect(!settings.showsStatusBar)
            #expect(settings == BrowserSettings(finder: finder()))
        }

        @Test func afterwardsOnlyWhatFinderAloneDecidesIsFollowed() {
            var settings = BrowserSettings(finder: finder(["FXPreferredViewStyle": "clmv"]))
            // What the user changed in Explorer's own windows.
            settings.viewStyle = .list
            settings.showsPathBar = true
            settings.sidebarWidth = 231
            let before = settings

            var changed = finder(["FXPreferredViewStyle": "icnv", "ShowPathbar": false])
            changed.columnView.fontSize = 15
            changed.columnView.showsPreviewColumn = false
            changed.keepsFoldersOnTop = !before.keepsFoldersOnTop
            changed.opensFoldersInTabs = !before.opensFoldersInTabs
            changed.listView.usesRelativeDates = !before.usesRelativeDates
            settings.follow(changed)

            // Explorer's own stay as they were.
            #expect(settings.viewStyle == .list)
            #expect(settings.showsPathBar)
            #expect(settings.sidebarWidth == 231)
            // Finder's are taken over.
            #expect(settings.columnTextSize == 15)
            #expect(!settings.columnShowsPreview)
            #expect(settings.keepsFoldersOnTop == !before.keepsFoldersOnTop)
            #expect(settings.opensFoldersInTabs == !before.opensFoldersInTabs)
            #expect(settings.usesRelativeDates == !before.usesRelativeDates)
        }

        @Test func iconViewTakesFindersIconSizeAndGridSpacing() {
            var preferences = finder()
            preferences.iconView.iconSize = 104
            preferences.iconView.gridSpacing = 54
            var settings = BrowserSettings(finder: preferences)
            #expect(settings.iconViewIconSize == 104)
            #expect(settings.iconGridSpacing == 54)
            // Changed in Finder later: followed.
            preferences.iconView.iconSize = 48
            preferences.iconView.gridSpacing = 80
            settings.follow(preferences)
            #expect(settings.iconViewIconSize == 48)
            #expect(settings.iconGridSpacing == 80)
            // Values that make no sense are not taken over.
            preferences.iconView.iconSize = 4000
            preferences.iconView.gridSpacing = -.infinity
            settings.follow(preferences)
            #expect(settings.iconViewIconSize == 48)
            #expect(settings.iconGridSpacing == 80)
            // They survive being saved and read back.
            let read = BrowserSettings(dictionary: settings.dictionary(), startingFrom: BrowserSettings())
            #expect(read.iconViewIconSize == 48 && read.iconGridSpacing == 80)
        }

        @Test func aTextSizeThatMakesNoSenseIsNotTakenOver() {
            var settings = BrowserSettings(finder: finder())
            let size = settings.columnTextSize
            var odd = finder()
            odd.columnView.fontSize = 400
            odd.columnView.columnWidth = 3
            settings.follow(odd)
            #expect(settings.columnTextSize == size)
            #expect(settings.columnWidth >= 100)
        }

        @Test func becomingActiveReadsFindersSettingsAgainAndEveryWindowHearsOfIt() async throws {
            let world = TestWorld()
            let folder = try BrowserScratch()        // removes itself when the test lets go of it
            let box = FinderBox(finder())
            let delegate = AppDelegate(services: { world.services }, sessionFile: folder.url.appendingPathComponent("Session.json"),
                                       initialSearchScope: { .thisMac }, fullDiskAccess: { .granted },
                                       finderSettings: { box.value })
            // Before the app has started there is nothing to follow.
            #expect(delegate.followFinderSettings() == nil)
            delegate.newWindow(nil)
            defer { delegate.windows?.controllers.forEach { $0.window?.close() } }

            // The first reading brings the settings in line with Finder's.
            await delegate.followFinderSettings()?.value
            var heard: [BrowserSettings] = []
            world.settings.observe(delegate) { heard.append($0) }
            // Nothing changed in Finder since: nobody is told.
            await delegate.followFinderSettings()?.value
            #expect(heard.isEmpty)
            // The column text size was changed in Finder's View Options.
            var changed = finder()
            changed.columnView.fontSize = 19
            box.set(changed)
            delegate.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
            #expect(await HiddenWindows.waitUntil { world.settings.current.columnTextSize == 19 })
            #expect(heard.count == 1)
        }
    }
}

/// Holds what "Finder's settings" are for a test, readable from any thread.
nonisolated final class FinderBox: @unchecked Sendable {
    // `@unchecked Sendable`: the value is read and written under `lock`.
    private let lock = NSLock()
    private var held: FinderPreferences

    init(_ value: FinderPreferences) { held = value }
    var value: FinderPreferences { lock.withLock { held } }
    func set(_ value: FinderPreferences) { lock.withLock { held = value } }
}
