import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

/// Files dropped on the sidebar's Filing row: the window shows the Filing page, which asks where they belong as
/// it does for files dropped on it. A scratch home, a stand-in model, records in memory, a window out of sight.
extension UITests {
    @Suite struct FilingSidebarDropTests {
        @Test func aFileDroppedOnTheFilingRowIsAskedAboutOnTheFilingPage() async throws {
            defer { HiddenWindows.closeAll() }
            let home = try BrowserScratch()
            try home.makeFolder("Documents/Garden")
            let dropped = home.makeFile("Documents/Garden/seed catalogue.pdf")
            let model = FilingAutopilotTests.Model()
            var records = FilingRecords.inMemory()
            records.asking = FilingAsking(home: home.url, reading: .bytes, runs: FilingRunStore(),
                                          setup: .inMemory(key: "sk-test", automatic: false), model: { _ in model })
            records.asking!.money = .inMemory(limit: 0)
            let world = TestWorld()
            world.windows.parksWindows = true
            world.services.useFiling(records)
            let controller = BrowserWindowController(services: world.services, location: .folder(home.url),
                                                     places: SystemPlaces(home: home.url))
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay)

            controller.sidebar(controller.sidebar, suggestPlacesFor: [dropped])
            #expect(controller.state.location == .filing)
            let page = try #require(controller.content as? FilingViewController)
            #expect(page.view.window === window)
            await page.suggesting?.value
            #expect(model.asked.count == 1)
            #expect(FilingAutopilotTests.Model.files(in: model.asked[0]) == ["Documents/Garden/seed catalogue.pdf"])
            #expect(page.proposals.map(\.itemURL.lastPathComponent) == ["seed catalogue.pdf"])
        }
    }
}
