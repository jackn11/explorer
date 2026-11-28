import AppKit
import Testing
@testable import ExplorerApp

/// Looking for a newer Explorer: Check for Updates… in the app's menu and the switch in Settings, both there
/// only when the app has something to look for. Sparkle itself never runs here: the updates are a recorder.
extension UITests {
    @Suite struct UpdatesTests {
        @Test func checkForUpdatesIsInTheAppMenuOnlyWhenThereIsSomethingToLookFor() throws {
            // The app object the delegate's start reaches for (NSApp), there even when this test runs alone.
            _ = NSApplication.shared
            // Without updates (a copy built without a list of releases): hidden, and switched off.
            let plain = TestWorld()
            let quiet = AppDelegate(services: { plain.services })
            quiet.checkForUpdates(nil)
            let bar = MainMenu.make()
            let item = try #require(bar.item(withTitle: "Explorer")?.submenu?.items.first { $0.title == "Check for Updates…" })
            #expect(item.isHidden)
            quiet.showUpdatesItem(in: bar)
            #expect(item.isHidden && !quiet.validateMenuItem(item))
            // With them: shown, on while a check can start, and choosing it looks now.
            let world = TestWorld()
            let updates = RecordingUpdates()
            world.services.updates = updates
            let delegate = AppDelegate(services: { world.services })
            delegate.checkForUpdates(nil)
            #expect(updates.checks == 1)
            delegate.showUpdatesItem(in: bar)
            #expect(!item.isHidden && delegate.validateMenuItem(item))
            updates.canCheck = false
            #expect(!delegate.validateMenuItem(item))
        }

        @Test func theBoxInSettingsSwitchesAutomaticChecks() {
            let world = TestWorld()
            let without = SettingsWindowController(services: world.services)
            without.refresh()
            #expect(without.updatesBox.isHidden)
            let updates = RecordingUpdates()
            world.services.updates = updates
            let settings = SettingsWindowController(services: world.services)
            settings.refresh()
            #expect(!settings.updatesBox.isHidden && settings.updatesBox.state == .on)
            settings.updatesBox.state = .off
            settings.boxChanged(settings.updatesBox)
            #expect(!updates.checksAutomatically)
            settings.refresh()
            #expect(settings.updatesBox.state == .off)
        }
    }
}
