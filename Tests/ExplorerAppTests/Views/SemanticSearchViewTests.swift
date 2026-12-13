import AppKit
import ExplorerCore
import ExplorerSystem
import Testing
@testable import ExplorerApp

extension UITests {
    /// The Semantic Search page and its sidebar row, with a stand-in for the index: nothing of the user's is
    /// read, and Apple's model is not run.
    @Suite struct SemanticSearchViewTests {
        /// Answers from memory.
        private nonisolated final class StubSearch: SemanticSearching, @unchecked Sendable {
            let folders = [URL(fileURLWithPath: "/fixtures/Choir", isDirectory: true)]
            private let lock = NSLock()
            private var asked: [String] = []
            private var builds = 0
            private var freshness: [Bool] = []
            private var held = SemanticIndexStatus()
            private var readied = 0
            var queries: [String] { lock.withLock { asked } }
            /// How often it was told that a search is on its way.
            var prepared: Int { lock.withLock { readied } }
            func prepareToSearch() { lock.withLock { readied += 1 } }
            /// How often everything was read (asked for anew, or the index was empty).
            var buildCount: Int { lock.withLock { builds } }
            /// Every ask to build, by whether it asked for everything anew.
            var asks: [Bool] { lock.withLock { freshness } }

            init(passages: Int, closeScore: Float? = nil, building: Bool = false, downloading: Double? = nil) {
                held.modelDownload = downloading
                held.files = passages == 0 ? 0 : 2
                held.passages = passages
                held.seconds = 1.5
                held.closeScore = closeScore
                held.isBuilding = building
                held.filesFound = building ? 9 : 0
                held.filesRead = building ? 4 : 0
            }

            func status() async -> SemanticIndexStatus { lock.withLock { held } }

            func build(fresh: Bool, onProgress: @escaping @Sendable (SemanticIndexStatus) -> Void) async -> SemanticIndexStatus {
                lock.withLock {
                    freshness.append(fresh)
                    // Everything is read when that is asked for or nothing is there; else nothing changed.
                    if fresh || held.passages == 0 {
                        builds += 1
                        held.files = 2
                        held.passages = 7
                        held.revision += 1
                    }
                    held.isBuilding = false
                    return held
                }
            }

            func search(_ query: String, limit: Int, within folders: [URL]?) async -> [SemanticMatch] {
                lock.withLock { asked.append(query) }
                guard query.contains("choir") else { return [] }
                return [SemanticMatch(url: URL(fileURLWithPath: "/fixtures/Choir/Concert seating.docx"), score: 0.71, snippet: "The altos sit behind the piano"),
                        SemanticMatch(url: URL(fileURLWithPath: "/fixtures/Choir/Tea rota.txt"), score: 0.33, snippet: "Bring cups on Thursday")]
            }
        }

        /// Hears what the page tells its window.
        private final class Listener: BrowserContentDelegate {
            var opened: [[String]] = []
            var selections = 0
            func contentSelectionDidChange(_ content: any BrowserContentView) { selections += 1 }
            func contentSummaryDidChange(_ content: any BrowserContentView) {}
            func content(_ content: any BrowserContentView, didMoveTo location: Location, because reason: LocationChangeReason) {}
            func content(_ content: any BrowserContentView, open items: [FileItem], modifiers: NSEvent.ModifierFlags) { opened.append(items.map(\.name)) }
            func content(_ content: any BrowserContentView, menuFor items: [FileItem]) -> NSMenu? { nil }
            func content(_ content: any BrowserContentView, beginPathEntryWith text: String) {}
            func contentToggleQuickLook(_ content: any BrowserContentView) {}
        }

        @Test func thePageListsWhatIsFoundBestFirstAndItsMatchesAreFiles() async throws {
            let world = TestWorld()
            let stub = StubSearch(passages: 7)
            world.services.semanticSearch = stub
            let page = SemanticSearchViewController(services: world.services)
            let listener = Listener()
            page.delegate = listener
            page.show(.semanticSearch, selecting: [])
            #expect(await HiddenWindows.waitUntil { (page.statusLabel.toolTip ?? "").contains("7 passages") })
            #expect(page.statusLabel.stringValue == "2 documents")
            #expect(page.statusLabel.toolTip == "2 documents, 7 passages from Choir, indexed in 1.5 seconds.")
            // An index that is there is not read anew when the page is shown: it is brought up to date
            // with what has changed, quietly.
            #expect(await HiddenWindows.waitUntil { stub.asks == [false] && page.building == nil })
            #expect(stub.buildCount == 0)
            #expect(page.statusLabel.stringValue == "2 documents")
            #expect(page.statusLabel.toolTip == "2 documents, 7 passages from Choir, indexed in 1.5 seconds.")
            #expect(page.messageLabel.stringValue == SemanticSearchViewController.Wording.empty)

            page.field.stringValue = "altos seating in the choir"
            page.search(page.field.stringValue)
            await page.searching?.value
            #expect(stub.queries == ["altos seating in the choir"])
            #expect(page.matches.map(\.url.lastPathComponent) == ["Concert seating.docx", "Tea rota.txt"])
            #expect(page.table.numberOfRows == 2)
            #expect(page.messageLabel.isHidden)
            #expect(page.summary == ContentSummary(state: .loaded, itemCount: 2, selectedCount: 0))
            // Right of the name stands where the file is: its folder's full path (the file's own on hover).
            #expect(page.table.tableColumns.map(\.title) == ["Name", "Path", "Passage", "Match"])
            let place = (page.tableView(page.table, viewFor: page.table.tableColumns[1], row: 0) as? NSTableCellView)?.textField
            #expect(place?.stringValue == "/fixtures/Choir")
            #expect(place?.toolTip == "/fixtures/Choir/Concert seating.docx")
            #expect(place?.lineBreakMode == .byTruncatingHead)
            // A selected match is a file to the rest of the window; Return (or a double-click) opens it.
            page.table.selectRowIndexes([0], byExtendingSelection: false)
            #expect(page.selectedItems.map(\.url.path) == ["/fixtures/Choir/Concert seating.docx"])
            #expect(listener.selections >= 1)
            page.openSelection()
            #expect(listener.opened == [["Concert seating.docx"]])
            // Words brought from elsewhere (the toolbar's button, with what its search field held) are
            // put in the field and looked for; none leave the field as it is.
            page.take(query: "  choir seating ")
            await page.searching?.value
            #expect(page.field.stringValue == "choir seating" && stub.queries.last == "choir seating")
            #expect(page.matches.count == 2)
            page.take(query: " ")
            #expect(page.field.stringValue == "choir seating" && stub.queries.count == 2)
            // Nothing close: said so. An empty field asks nothing.
            page.field.stringValue = "a puppy asleep on the sofa"
            page.search("a puppy asleep on the sofa")
            await page.searching?.value
            #expect(page.matches.isEmpty)
            #expect(page.messageLabel.stringValue == SemanticSearchViewController.Wording.nothing)
            page.search("  ")
            #expect(stub.queries.count == 3)
            page.close()
        }

        /// With a model whose scores tell a match from none: a match under its mark is grey, and when even
        /// the best one is under it the page says that nothing close was found.
        @Test func aMatchThatIsOnlyTheNearestIsGreyAndThePageSaysWhenNothingIsClose() async throws {
            func names(_ page: SemanticSearchViewController) -> [NSColor?] {
                let column = page.table.tableColumns[0]
                return (0..<page.table.numberOfRows).map { (page.tableView(page.table, viewFor: column, row: $0) as? NSTableCellView)?.textField?.textColor }
            }
            let world = TestWorld()
            world.services.semanticSearch = StubSearch(passages: 7, closeScore: 0.5)
            let page = SemanticSearchViewController(services: world.services)
            page.show(.semanticSearch, selecting: [])
            #expect(await HiddenWindows.waitUntil { (page.statusLabel.toolTip ?? "").contains("7 passages") })
            page.search("choir")
            await page.searching?.value
            // 0.71 is close, 0.33 is not.
            #expect(names(page) == [.labelColor, .secondaryLabelColor])
            // A file found by its name is what was asked for: never grey, however far its text is.
            #expect(page.isFar(SemanticMatch(url: URL(fileURLWithPath: "/fixtures/Choir/Tea rota.txt"), score: 0.1, snippet: "")))
            #expect(!page.isFar(SemanticMatch(url: URL(fileURLWithPath: "/fixtures/Choir/Tea rota.txt"), score: 0.1, snippet: "", byName: true)))
            #expect((page.statusLabel.toolTip ?? "").contains("7 passages"))
            page.close()

            let strict = TestWorld()
            strict.services.semanticSearch = StubSearch(passages: 7, closeScore: 0.8)
            let far = SemanticSearchViewController(services: strict.services)
            far.show(.semanticSearch, selecting: [])
            #expect(await HiddenWindows.waitUntil { (far.statusLabel.toolTip ?? "").contains("7 passages") })
            far.search("choir")
            await far.searching?.value
            #expect(far.statusLabel.stringValue == SemanticSearchViewController.Wording.far)
            #expect(names(far) == [.secondaryLabelColor, .secondaryLabelColor])
            // With a model whose scores do not tell, nothing is grey and nothing is said.
            far.close()
        }

        /// While the search model is fetched (the first time): how far it is on the line and in its tooltip,
        /// and what is happening where results go. Once it could not be fetched, the tooltip says what is
        /// used instead.
        @Test func whileTheModelIsFetchedThePageSaysHowFarItIs() async throws {
            let world = TestWorld()
            let stub = StubSearch(passages: 0, downloading: 0.45)
            world.services.semanticSearch = stub
            let page = SemanticSearchViewController(services: world.services)
            page.show(.semanticSearch, selecting: [])
            #expect(await HiddenWindows.waitUntil { page.statusLabel.stringValue == "Getting the search model… 45%" })
            #expect(page.statusLabel.toolTip == "Downloading the search model, once (about 200 MB): 45%.")
            #expect(page.messageLabel.stringValue == SemanticSearchViewController.Wording.downloading)
            page.close()
            var fellBack = SemanticIndexStatus()
            fellBack.files = 2
            fellBack.passages = 7
            fellBack.seconds = 1.5
            fellBack.modelDownloadFailed = true
            #expect(SemanticSearchViewController.shortStatus(fellBack) == "2 documents")
            #expect(SemanticSearchViewController.statusLine(fellBack, folders: stub.folders)
                    == "2 documents, 7 passages from Choir, indexed in 1.5 seconds. The search model could not be downloaded, so Apple’s general model is used until Explorer starts again.")
        }

        /// While a question is typed the search is told that one is on its way (what answers it may take a
        /// moment to be ready), before it is asked once the typing rests.
        @Test func typingTellsTheSearchThatAQuestionIsOnItsWay() async throws {
            let world = TestWorld()
            let stub = StubSearch(passages: 7)
            world.services.semanticSearch = stub
            let page = SemanticSearchViewController(services: world.services)
            page.show(.semanticSearch, selecting: [])
            #expect(await HiddenWindows.waitUntil { page.statusLabel.stringValue == "2 documents" })
            #expect(stub.prepared == 0)
            page.field.stringValue = "altos"
            page.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: page.field))
            #expect(stub.prepared == 1 && stub.queries.isEmpty)
            #expect(await HiddenWindows.waitUntil { stub.queries == ["altos"] })
            page.close()
        }

        /// Pictures by what they show: while the picture model is fetched the line says how far it is (the
        /// documents are searched meanwhile), and the tooltip says how many pictures are read that way, or
        /// that the model could not be fetched.
        @Test func theLineAndItsTooltipSayHowThePictureModelIsDoing() {
            var status = SemanticIndexStatus()
            status.files = 2
            status.passages = 7
            status.seconds = 1.5
            let folders = [URL(fileURLWithPath: "/fixtures/Choir", isDirectory: true)]
            let plain = "2 documents, 7 passages from Choir, indexed in 1.5 seconds."
            #expect(SemanticSearchViewController.statusLine(status, folders: folders) == plain)
            status.pictureModelDownload = 0.3
            #expect(SemanticSearchViewController.shortStatus(status) == "Getting the picture model… 30%")
            #expect(SemanticSearchViewController.statusLine(status, folders: folders) == plain + " Downloading the picture model, once (about 660 MB): 30%.")
            // Reading documents comes first on the line.
            status.isBuilding = true
            status.filesFound = 9
            status.filesRead = 4
            #expect(SemanticSearchViewController.shortStatus(status) == "Indexing 4 of 9…")
            status.isBuilding = false
            status.pictureModelDownload = nil
            status.pictureModelDownloadFailed = true
            #expect(SemanticSearchViewController.shortStatus(status) == "2 documents")
            #expect(SemanticSearchViewController.statusLine(status, folders: folders)
                    == plain + " The picture model could not be downloaded yet, so pictures are found by their words for now.")
            status.pictureModelDownloadFailed = false
            // On a phone's hotspot or in Low Data Mode it is not fetched unasked: the tooltip says what it waits for.
            status.pictureModelWaits = true
            #expect(SemanticSearchViewController.shortStatus(status) == "2 documents")
            #expect(SemanticSearchViewController.statusLine(status, folders: folders)
                    == plain + " The picture model is downloaded once this Mac is off a phone’s hotspot and Low Data Mode; until then pictures are found by their words.")
            status.pictureModelWaits = false
            status.pictures = 1
            #expect(SemanticSearchViewController.statusLine(status, folders: folders) == plain + " 1 picture or video found by what it shows.")
            status.pictures = 240
            #expect(SemanticSearchViewController.statusLine(status, folders: folders) == plain + " 240 pictures and videos found by what they show.")
        }

        /// A page opened while the index is being made (another window started it) joins that build, so
        /// that it shows how far the build is and then what it gave: it never sits at "Nothing indexed yet".
        @Test func aPageOpenedDuringABuildJoinsItAndSearchesTheIndexItReplaces() async throws {
            let world = TestWorld()
            let stub = StubSearch(passages: 7, building: true)
            world.services.semanticSearch = stub
            let page = SemanticSearchViewController(services: world.services)
            page.show(.semanticSearch, selecting: [])
            #expect(await HiddenWindows.waitUntil { stub.asks == [false] && page.building == nil })
            #expect((page.statusLabel.toolTip ?? "").hasPrefix("2 documents, 7 passages from Choir"))
            // It joined the build that was running and started none of its own.
            #expect(stub.buildCount == 0)
            // There is no button to read everything again: the index keeps itself up to date. The one
            // button chooses the folders it reads.
            #expect(page.view.subviews.compactMap { ($0 as? NSButton)?.title } == ["Folders…"])
            page.close()
            // The line while a build runs says how far it is.
            var running = SemanticIndexStatus()
            running.passages = 7
            running.files = 2
            running.seconds = 1.5
            running.isBuilding = true
            running.filesFound = 9
            running.filesRead = 4
            #expect(SemanticSearchViewController.statusLine(running, folders: stub.folders) == "Reading 4 of 9 documents in Choir…")
            #expect(SemanticSearchViewController.shortStatus(running) == "Indexing 4 of 9…")
            // While only what changed is read: how many of those, and nothing at all when nothing changed.
            running.changedOnly = true
            #expect(SemanticSearchViewController.statusLine(running, folders: stub.folders) == "Reading 4 of 9 new or changed documents in Choir…")
            running.filesFound = 0
            running.filesRead = 0
            #expect(SemanticSearchViewController.statusLine(running, folders: stub.folders) == "2 documents, 7 passages from Choir, indexed in 1.5 seconds.")
            #expect(SemanticSearchViewController.shortStatus(running) == "2 documents")
        }

        /// Bringing the index up to date for nothing leaves the list alone: what is selected stays
        /// selected and nothing is looked for again. (Every show of the page brings the index up to date;
        /// the list used to be reloaded a moment after it appeared, with nothing selected.)
        @Test func theSelectionOutlastsAnUpdateThatChangesNothing() async throws {
            let world = TestWorld()
            let stub = StubSearch(passages: 7)
            world.services.semanticSearch = stub
            let page = SemanticSearchViewController(services: world.services)
            page.show(.semanticSearch, selecting: [])
            #expect(await HiddenWindows.waitUntil { stub.asks == [false] && page.building == nil })
            page.take(query: "choir")
            await page.searching?.value
            page.table.selectRowIndexes([1], byExtendingSelection: false)
            #expect(page.selectedItems.map(\.name) == ["Tea rota.txt"])
            // Shown again: the index is brought up to date, nothing has changed, nothing is looked for.
            page.show(.semanticSearch, selecting: [])
            #expect(await HiddenWindows.waitUntil { stub.asks == [false, false] && page.building == nil })
            #expect(stub.queries == ["choir"])
            #expect(page.selectedItems.map(\.name) == ["Tea rota.txt"])
            // Read anew, the index is another: the words are looked for again, and the file that was
            // selected still is, since it is still listed.
            page.build(fresh: true)
            #expect(await HiddenWindows.waitUntil { stub.asks == [false, false, true] && page.building == nil })
            await page.searching?.value
            #expect(stub.queries == ["choir", "choir"])
            #expect(page.selectedItems.map(\.name) == ["Tea rota.txt"])
            page.close()
        }

        @Test func anEmptyIndexIsBuiltWhenThePageIsFirstShown() async throws {
            let world = TestWorld()
            let stub = StubSearch(passages: 0)
            world.services.semanticSearch = stub
            let page = SemanticSearchViewController(services: world.services)
            page.show(.semanticSearch, selecting: [])
            #expect(await HiddenWindows.waitUntil { stub.buildCount == 1 && page.building == nil })
            #expect((page.statusLabel.toolTip ?? "").hasPrefix("2 documents, 7 passages from Choir"))
            // Without the service the page says so and asks nothing.
            let none = SemanticSearchViewController(services: TestWorld().services)
            none.show(.semanticSearch, selecting: [])
            #expect(none.messageLabel.stringValue == SemanticSearchViewController.Wording.noService)
            #expect(!none.field.isEnabled)
        }

        @Test func theRowStandsUnderRecentsOnlyWhereSearchByMeaningIsSetUp() {
            let snapshot = SidebarSnapshot(sections: [
                SidebarSection(kind: .top, title: nil, items: [SidebarItem(id: "recents", title: "Recents", kind: .recents),
                                                                 SidebarItem(id: "shared", title: "Shared", kind: .shared)]),
                SidebarSection(kind: .favorites, title: "Favorites", items: []),
            ])
            #expect(SidebarViewController.withSemanticSearch(snapshot, shown: false) == snapshot)
            let with = SidebarViewController.withSemanticSearch(snapshot, shown: true)
            #expect(with.sections[0].items.map(\.title) == ["Recents", "Semantic Search", "Shared"])
            #expect(with.sections[1] == snapshot.sections[1])
            // Put in once only.
            #expect(SidebarViewController.withSemanticSearch(with, shown: true) == with)
            // The row shows the page, which a window puts in place of its file view.
            let world = TestWorld()
            world.services.semanticSearch = StubSearch(passages: 7)
            let (controller, _) = makeBrowser(world, at: "/fixtures/a")
            controller.open(.semanticSearch)
            #expect(controller.content is SemanticSearchViewController)
            #expect(controller.window?.tab.title == "Semantic Search")
            #expect(!controller.showsFiles)
            controller.open(.folder(URL(fileURLWithPath: "/fixtures/a", isDirectory: true)))
            #expect(!(controller.content is SemanticSearchViewController))
            controller.window?.close()
        }
    }
}
