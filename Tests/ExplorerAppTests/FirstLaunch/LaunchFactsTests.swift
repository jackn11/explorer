import AppKit
import ExplorerSystem
import Testing
@testable import ExplorerApp

extension UITests {
    /// What the app writes to its log at launch: counts and yes or no, never a name.
    @Suite struct LaunchFactsTests {
        @Test func theSidebarFactsAreWrittenOnceWhenFindersListsHaveBeenRead() {
            // Nothing has been read yet: nothing is written.
            let content = FixtureSidebarContent(SidebarSnapshot(sections: []), allTags: [])
            let keeper = NSObject()
            var lines: [String] = []
            LaunchFacts.recordSidebar(content, volumes: { 2 }, keeper: keeper) { lines.append($0) }
            #expect(lines.isEmpty)

            // The lists arrive: one line. A later change writes nothing more.
            let snapshot = Fixture.snapshot()
            content.set(snapshot, allTags: Fixture.allTags)
            #expect(lines.count == 1)
            content.set(snapshot, allTags: [])
            #expect(lines.count == 1)

            let facts = LaunchFacts.Sidebar(snapshot: snapshot, allTags: Fixture.allTags.count, volumes: 2)
            #expect(lines.first == facts.line)
            #expect(facts.favorites == snapshot.sections.first { $0.kind == .favorites }?.items.count)
            #expect(facts.volumes == 2)
            // Counts only: none of the sidebar's titles is in the line.
            for title in snapshot.sections.flatMap(\.items).map(\.title) where title.count > 3 {
                #expect(!facts.line.contains(title), "the line names a sidebar row")
            }
        }

        @Test func theAccessFactSaysOnlyYesNoOrUnknown() {
            var lines: [String] = []
            LaunchFacts.recordAccess(.notGranted) { lines.append($0) }
            LaunchFacts.recordAccess(.granted) { lines.append($0) }
            #expect(lines == ["launch; full disk access: notGranted", "launch; full disk access: granted"])
        }
    }
}
