import AppKit
import Testing
@testable import ExplorerApp

/// The one-time explanation about Full Disk Access. No dialog is shown: the question goes to the test's
/// recorder, which answers from a script.
extension UITests {
    @Suite struct FullDiskAccessTests {
        @Test func theExplanationIsShownOnceAndTheFirstButtonOpensTheSettingsPane() async {
            let world = TestWorld()
            world.windows.answers = [.alertFirstButtonReturn]
            let shown = await FullDiskAccess.explainIfNeeded(services: world.services, on: nil, state: { .notGranted })
            #expect(shown)
            #expect(world.windows.asked.count == 1)
            #expect(world.windows.asked.first?.buttons.map(\.title) == ["Open System Settings", "Not Now"])
            #expect(world.workspace.opened.map(\.urls) == [[FullDiskAccess.settingsPane].compactMap { $0 }])
            #expect(world.store.bool(forKey: FullDiskAccess.firstLaunchKey))
            // Not again.
            let again = await FullDiskAccess.explainIfNeeded(services: world.services, on: nil, state: { .notGranted })
            #expect(!again)
            #expect(world.windows.asked.count == 1)
        }

        @Test func notNowOpensNothingAndIsNotAskedAgain() async {
            let world = TestWorld()
            world.windows.answers = [.alertSecondButtonReturn]
            #expect(await FullDiskAccess.explainIfNeeded(services: world.services, on: nil, state: { .unknown }))
            #expect(world.workspace.opened.isEmpty)
            #expect(world.store.bool(forKey: FullDiskAccess.firstLaunchKey))
        }

        @Test func withAccessAlreadyGrantedNothingIsAsked() async {
            let world = TestWorld()
            #expect(await FullDiskAccess.explainIfNeeded(services: world.services, on: nil, state: { .granted }) == false)
            #expect(world.windows.asked.isEmpty)
            #expect(world.store.bool(forKey: FullDiskAccess.firstLaunchKey))
        }

        @Test func theProbeSaysUnknownWhenThereIsNothingToTry() {
            let nowhere = URL(fileURLWithPath: "/explorer-tests-no-such-home-\(UUID().uuidString)", isDirectory: true)
            #expect(FullDiskAccess.probe(home: nowhere) == .unknown)
        }
    }
}
