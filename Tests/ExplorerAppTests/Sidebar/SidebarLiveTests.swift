import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

/// The sidebar on the real thing: Finder's own lists, the mounted volumes and Finder's tag list, read as
/// the app reads them, shown in a window that can never be seen. Only shapes are checked and printed
/// (kinds and counts), never a name or a path; clicks go to recorders, so nothing is opened or started.
extension UITests {
    @Suite struct SidebarLiveTests {
        private func word(_ kind: SidebarItem.Kind) -> String {
            switch kind {
            case .recents: return "recents"
            case .shared: return "shared"
            case .airDrop: return "airDrop"
            case .semanticSearch: return "semanticSearch"
            case .filing: return "filing"
            case .iCloudDrive: return "iCloudDrive"
            case .home: return "home"
            case .folder: return "folder"
            case .file: return "file"
            case .volume(_, let ejectable): return ejectable ? "volume(ejectable)" : "volume"
            case .computer: return "computer"
            case .network: return "network"
            case .trash: return "trash"
            case .tag: return "tag"
            case .allTags: return "allTags"
            case .unresolved: return "unresolved"
            }
        }

        @Test func theRealSidebarLoadsAndEveryRowDoesSomething() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let monitor = VolumeMonitor()
            monitor.start()
            let store = SidebarStore(lists: FinderSidebarLists(), volumes: monitor)
            let model = SidebarModel(store: store, activation: NotificationCenter())
            model.start()
            defer {
                store.stop()
                monitor.stop()
            }
            let sidebar = SidebarViewController(content: model, volumes: monitor, disks: DiskGrouping(), services: world.services)
            let spy = SidebarSpy()
            sidebar.delegate = spy
            _ = try hostOffDisplay(sidebar, size: NSSize(width: 220, height: 900))
            #expect(await HiddenWindows.waitUntil(20) { store.hasLoaded && monitor.hasLoaded })
            await model.waitForTags()
            await HiddenWindows.settle(0.2)

            let outline = sidebar.outlineView
            // Finder's sidebar always has Recents at the top and "All Tags…" at the bottom.
            let nodes = (0..<outline.numberOfRows).compactMap { outline.item(atRow: $0) as? SidebarNode }
            #expect(nodes.first?.item?.kind == .recents)
            #expect(nodes.last?.item?.kind == .allTags)
            #expect(nodes.compactMap(\.item).count == model.snapshot.sections.reduce(0) { $0 + $1.items.count })

            var shape: [String] = []
            for (row, node) in nodes.enumerated() {
                guard let item = node.item else {
                    shape.append("|")
                    continue
                }
                shape.append(word(item.kind))
                let cell = try #require(outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarCellView)
                #expect(cell.iconView.image != nil)
                #expect(!cell.titleField.stringValue.isEmpty)
                if case .allTags = item.kind { continue }
                // A click on the row does exactly one thing.
                let before = (spy.chosen.count, world.workspace.opened.count, world.feedback.errorSounds)
                outline.scrollRowToVisible(row)
                let rect = outline.rect(ofRow: row)
                HiddenWindows.click(outline, at: NSPoint(x: rect.midX, y: rect.midY))
                let after = (spy.chosen.count, world.workspace.opened.count, world.feedback.errorSounds)
                let changes = (after.0 - before.0) + (after.1 - before.1) + (after.2 - before.2)
                #expect(changes == 1, "a \(word(item.kind)) row did \(changes) things")
                if item.kind != .unresolved {
                    #expect(after.2 == before.2, "a \(word(item.kind)) row only made the error sound")
                }
            }
            // The startup disk is among the volumes the monitor lists and gets the internal disk's symbol.
            let root = monitor.volumes.first { $0.isRootFileSystem }
            let startup = try #require(root)
            #expect(sidebar.glyph(for: SidebarItem(id: "x", title: "x", kind: .volume(startup.url, ejectable: false), url: startup.url)).symbol == "internaldrive")

            // "All Tags…" lists Finder's whole tag list: the rows it adds are the tags Finder hides.
            let hidden = model.allTags.filter { !$0.isVisible }.count
            let rowsBefore = outline.numberOfRows
            let last = outline.rect(ofRow: outline.numberOfRows - 1)
            outline.scrollRowToVisible(outline.numberOfRows - 1)
            HiddenWindows.click(outline, at: NSPoint(x: last.midX, y: last.midY))
            #expect(sidebar.showsAllTags)
            #expect(outline.numberOfRows == rowsBefore + hidden)
            print("Sidebar (live): \(nodes.compactMap(\.item).count) rows: \(shape.joined(separator: " ")); Finder's tag list holds \(model.allTags.count) tags, \(hidden) of them not in the sidebar")
            try HiddenWindows.checkNothingVisible()
        }
    }
}
