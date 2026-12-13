import AppKit
import ExplorerCore
import ExplorerSearch
import ExplorerSystem
import Testing
@testable import ExplorerApp

extension UITests {
    /// Searching by meaning from the window's own search field: the search's kind (Spotlight's, or by
    /// meaning) chosen in the scope bar, with the toolbar's button and from the sidebar's row; the order
    /// its matches are listed in; and what the scope bar says of the index. A stand-in answers for the
    /// index: nothing of the user's is read.
    @Suite struct SearchByMeaningTests {
        /// An index of two documents that finds nothing, tells who listens when it changes, and counts how
        /// often it was told that a search is on its way.
        private nonisolated final class StubSearch: SemanticSearching, @unchecked Sendable {
            let folders = [URL(fileURLWithPath: "/fixtures/Choir", isDirectory: true)]
            private let lock = NSLock()
            private var held = SemanticIndexStatus()
            private var readied = 0
            private var listeners: [AsyncStream<SemanticIndexStatus>.Continuation] = []

            init() {
                held.files = 2
                held.passages = 7
                held.seconds = 1.5
            }

            var prepared: Int { lock.withLock { readied } }
            func prepareToSearch() { lock.withLock { readied += 1 } }
            func status() async -> SemanticIndexStatus { lock.withLock { held } }
            func build(fresh: Bool, onProgress: @escaping @Sendable (SemanticIndexStatus) -> Void) async -> SemanticIndexStatus {
                lock.withLock { held }
            }
            func search(_ query: String, limit: Int, within folders: [URL]?) async -> [SemanticMatch] { [] }

            func changes() -> AsyncStream<SemanticIndexStatus> {
                let (stream, continuation) = AsyncStream.makeStream(of: SemanticIndexStatus.self)
                lock.withLock { listeners.append(continuation) }
                return stream
            }

            /// The index changes by itself.
            func change(_ body: (inout SemanticIndexStatus) -> Void) {
                let (status, hearing) = lock.withLock { () -> (SemanticIndexStatus, [AsyncStream<SemanticIndexStatus>.Continuation]) in
                    body(&held)
                    return (held, listeners)
                }
                for listener in hearing { listener.yield(status) }
            }
        }

        private let start = folderPlace("/fixtures/a")
        private let folder = URL(fileURLWithPath: "/fixtures/a", isDirectory: true)

        private func world(searchingByMeaning: Bool = true) -> (TestWorld, StubSearch) {
            let world = TestWorld()
            let search = StubSearch()
            if searchingByMeaning { world.services.semanticSearch = search }
            return (world, search)
        }

        // MARK: The kind of a search

        /// Until another kind is chosen, what is typed is searched by Spotlight. The scope bar offers both
        /// kinds; the one chosen there finds the same words in the same place without a step in the
        /// history, and is the kind of every search typed from then on, in every window.
        @Test func theScopeBarSwitchesASearchBetweenSpotlightAndMeaning() throws {
            let (world, _) = world()
            let (controller, _) = makeBrowser(world)
            controller.initialSearchScope = { .currentFolder }
            controller.search("seating plan")
            #expect(controller.location == .search("seating plan", .folder(folder)))
            let bar = controller.scopeBar
            #expect(bar.offersKinds && bar.kind == .spotlight)
            #expect(bar.kinds.segmentCount == 2)
            #expect((0..<2).map { bar.kinds.label(forSegment: $0) ?? "" } == ["Spotlight", "Semantic"])
            #expect(bar.kinds.selectedSegment == 0 && !bar.kinds.isHidden)
            #expect(!bar.saveButton.isHidden && !bar.addButton.isHidden && bar.foldersButton.isHidden)

            bar.chooseKind(segment: 1)
            #expect(controller.location == .search("seating plan", .folder(folder), nil, .semantic))
            #expect(controller.history.backList.map(\.location) == [start])
            #expect(bar.kind == .semantic && bar.kinds.selectedSegment == 1)
            // A search by meaning has no criteria rows and is no smart folder: "Folders…" stands there.
            #expect(bar.saveButton.isHidden && bar.addButton.isHidden && !bar.foldersButton.isHidden)
            #expect(world.settings.current.searchKind == .semantic)
            // Where it looks is chosen as for any search.
            #expect(bar.shownChoices == [.thisMac, .folder(folder), .other])
            bar.choose(segment: 0)
            #expect(controller.location == .search("seating plan", .thisMac, nil, .semantic))
            // Other words: still by meaning.
            controller.search("tea rota")
            #expect(controller.location == .search("tea rota", .thisMac, nil, .semantic))
            // The search over, the next one typed is by meaning too, here and in another window.
            controller.endSearch()
            #expect(controller.location == start)
            controller.search("altos")
            #expect(controller.location == .search("altos", .folder(folder), nil, .semantic))
            let (other, _) = makeBrowser(world, at: "/fixtures/b")
            other.search("tenors")
            #expect(other.location == .search("tenors", .thisMac, nil, .semantic))

            // Back to Spotlight: the same words again, and searches typed from now on.
            bar.chooseKind(segment: 0)
            #expect(controller.location == .search("altos", .folder(folder)))
            #expect(bar.kind == .spotlight && bar.kinds.selectedSegment == 0)
            #expect(!bar.saveButton.isHidden && !bar.addButton.isHidden && bar.foldersButton.isHidden)
            #expect(world.settings.current.searchKind == .spotlight)
            #expect(controller.history.backList.map(\.location) == [start])
            other.window?.close()
            controller.window?.close()
        }

        /// The kind of the search made last is the kind of the next ones, in every window: a search by
        /// meaning that is already shown (one that came back with the session, say) and gets other words
        /// makes what is typed after it a search by meaning too, and the same for Spotlight's.
        @Test func theKindOfTheSearchMadeLastIsKept() throws {
            defer { HiddenWindows.closeAll() }
            let (world, _) = world()
            let (controller, _) = makeBrowser(world)
            let (other, _) = makeBrowser(world)
            let settings = world.services.settings
            let start = controller.location
            #expect(settings.current.searchKind == .spotlight)

            // A search by meaning shown without having been chosen here: the setting is Spotlight's still.
            controller.open(.search("", .thisMac, nil, .semantic))
            #expect(settings.current.searchKind == .spotlight)
            #expect(controller.searchKindInForce == .semantic && other.searchKindInForce == .spotlight)
            // Words typed there are looked for by meaning, and so is what is typed after that search is over.
            controller.search("tea rota")
            #expect(controller.location == .search("tea rota", .thisMac, nil, .semantic))
            #expect(settings.current.searchKind == .semantic)
            #expect(other.searchKindInForce == .semantic)
            controller.endSearch()
            #expect(controller.location == start)
            controller.search("choir seating plan")
            #expect(controller.location.searchKind == .semantic)

            // The same the other way: a Spotlight search being shown, with other words, makes the next
            // searches Spotlight's.
            other.open(.search("minutes", .thisMac))
            #expect(settings.current.searchKind == .semantic && other.searchKindInForce == .spotlight)
            other.search("minutes of march")
            #expect(other.location == .search("minutes of march", .thisMac))
            #expect(settings.current.searchKind == .spotlight)
            controller.endSearch()
            #expect(controller.searchKindInForce == .spotlight)
            try HiddenWindows.checkNothingVisible()
            controller.window?.close()
            other.window?.close()
        }

        /// Criteria rows and tokens narrow Spotlight's searches only: a search by meaning leaves them
        /// behind, and never looks on the connected servers, which are not read by meaning.
        @Test func aSearchByMeaningHasNoRowsNoTokensAndNoServers() throws {
            let (world, _) = world()
            let (controller, _) = makeBrowser(world)
            controller.search("budget")
            let rows = SearchCriterion.all([.kind(.pdf)])
            controller.scopeBar.criteria.show(rows)
            controller.applyCriteria()
            controller.searchIn(.network)
            guard case .search("budget", .network, let filter?, .spotlight) = controller.location else {
                Issue.record("the search is \(controller.location)")
                return
            }
            #expect(filter == rows.filter())

            controller.searchWith(.semantic)
            #expect(controller.location == .search("budget", .thisMac, nil, .semantic))
            #expect(!controller.scopeBar.criteria.hasRows)
            #expect(!controller.scopeBar.shownChoices.contains(.network))
            // And nothing is suggested under the search field: a suggestion would become a token.
            #expect(controller.searchSuggestions(for: "pdf").isEmpty)
            controller.searchWith(.spotlight)
            #expect(controller.location == .search("budget", .thisMac))
            #expect(!controller.searchSuggestions(for: "pdf").isEmpty)
            controller.window?.close()
        }

        /// Search by Name matches names, which Spotlight does: in a search by meaning it makes the search
        /// Spotlight's, with its words, and adds its row.
        @Test func searchByNameMakesASearchByMeaningSpotlights() throws {
            let (world, _) = world()
            let (controller, _) = makeBrowser(world)
            controller.searchWith(.semantic)
            controller.search("minutes")
            #expect(controller.location == .search("minutes", .thisMac, nil, .semantic))
            controller.searchByName(nil)
            #expect(controller.location.searchKind == .spotlight)
            #expect(controller.scopeBar.criteria.hasRows)
            #expect(controller.scopeBar.kind == .spotlight)
            controller.window?.close()
        }

        /// Where files cannot be searched by meaning there is no choice: the bar offers none, every search
        /// is Spotlight's whatever was chosen where they can, and asking for the other kind does nothing.
        @Test func withoutSearchByMeaningEverySearchIsSpotlights() throws {
            let (world, _) = world(searchingByMeaning: false)
            world.settings.update { $0.searchKind = .semantic }
            let (controller, _) = makeBrowser(world)
            #expect(controller.searchKindInForce == .spotlight)
            controller.search("notes")
            #expect(controller.location == .search("notes", .thisMac))
            #expect(!controller.scopeBar.offersKinds && controller.scopeBar.kinds.isHidden)
            controller.searchWith(.semantic)
            controller.toggleSemanticSearch(nil)
            controller.showSemanticSearch()
            #expect(controller.location == .search("notes", .thisMac))
            #expect(controller.sortKeysOffered == SortKey.general)
            controller.window?.close()
        }

        // MARK: The sidebar's row

        /// The sidebar's Semantic Search row shows a search by meaning with nothing in it, titled as the
        /// row, in the window's own file view; what is typed then is looked for by meaning, and the row
        /// stays the highlighted one for as long as such a search is shown. Emptying the field leaves it,
        /// as it leaves any search.
        @Test func theSidebarsRowStartsASearchByMeaning() throws {
            let (world, _) = world()
            let (controller, _) = makeBrowser(world)
            let sidebar = world.components.sidebars[0]
            sidebar.userChooses(.semanticSearchStart)
            #expect(controller.location == .search("", .thisMac, nil, .semantic))
            #expect(controller.showsFiles)
            #expect(controller.window?.tab.title == "Semantic Search")
            #expect(sidebar.current.last == .semanticSearchStart)
            #expect(controller.scopeBar.kind == .semantic && controller.scopeBar.view.superview != nil)
            #expect(world.settings.current.searchKind == .semantic)
            #expect(controller.history.backList.map(\.location) == [start])

            controller.searchFieldTextChanged("where the altos sit")
            controller.search("where the altos sit")
            #expect(controller.location == .search("where the altos sit", .thisMac, nil, .semantic))
            #expect(sidebar.current.last == .semanticSearchStart)
            #expect(controller.window?.tab.title == "Searching “This Mac”")
            // The row again, in a search by meaning: its words stay.
            sidebar.userChooses(.semanticSearchStart)
            #expect(controller.location == .search("where the altos sit", .thisMac, nil, .semantic))

            controller.searchFieldTextChanged("")
            #expect(controller.location == start)
            #expect(sidebar.current.last == start)
            controller.window?.close()
        }

        /// The row stands under Recents, and only where files can be searched by meaning.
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
            // What a click on it shows.
            let row = with.sections[0].items[1]
            #expect(SidebarDestinations(home: URL(fileURLWithPath: "/fixtures/home", isDirectory: true)).action(for: row)
                    == .show(.search("", .thisMac, nil, .semantic)))
        }

        // MARK: The order of the matches

        /// A search by meaning lists its best match first, in every view, column view too, whatever order
        /// the place before it had. An order chosen there is kept for searches by meaning alone:
        /// Spotlight's searches and column view's other places keep theirs.
        @Test func aSearchByMeaningListsTheBestMatchFirstInEveryView() throws {
            let (world, _) = world()
            let (controller, _) = makeBrowser(world)
            for style in [ViewStyle.list, .icon, .column, .gallery] {
                controller.setViewStyle(style)
                #expect(controller.state.sort.key == .name, "\(style)")
                controller.searchWith(.spotlight)
                controller.search("choir")
                #expect(controller.state.sort.key == .name, "\(style)")
                // The same words by meaning, without a step in the history: best first.
                controller.searchWith(.semantic)
                #expect(controller.state.sort.key == .relevance && controller.state.sort.ascending, "\(style)")
                controller.endSearch()
                #expect(controller.state.sort.key == .name, "\(style)")
                // Typed as a search by meaning from the start.
                controller.search("choir")
                #expect(controller.location.searchKind == .semantic)
                #expect(controller.state.sort.key == .relevance, "\(style)")
                controller.endSearch()
            }

            // Another order chosen in a search by meaning, in column view: that of searches by meaning
            // from then on, and of nothing else.
            controller.setViewStyle(.column)
            controller.search("choir")
            controller.state.chooseSort(by: .dateModified)
            controller.endSearch()
            #expect(controller.state.sort.key == .name)
            controller.search("tenors")
            #expect(controller.state.sort.key == .dateModified)
            controller.state.chooseSort(by: .relevance)
            #expect(controller.state.sort.key == .relevance)
            controller.searchWith(.spotlight)
            #expect(controller.state.sort.key == .name)
            controller.window?.close()
        }

        /// Sort By offers Relevance in a search by meaning, first, and nowhere else: View > Sort By has
        /// the item in the menu only there.
        @Test func sortByOffersRelevanceOnlyInASearchByMeaning() throws {
            let (world, _) = world()
            let (controller, _) = makeBrowser(world)
            let item = NSMenuItem(title: "Relevance", action: #selector(BrowserWindowController.sortBy(_:)), keyEquivalent: "")
            item.representedObject = SortKey.relevance.rawValue
            #expect(controller.sortKeysOffered == SortKey.general)
            #expect(!controller.validateUserInterfaceItem(item) && item.isHidden)
            controller.search("choir")
            #expect(!controller.validateUserInterfaceItem(item) && item.isHidden)

            controller.searchWith(.semantic)
            #expect(controller.sortKeysOffered == [.relevance] + SortKey.general)
            #expect(controller.validateUserInterfaceItem(item) && !item.isHidden && item.state == .on)
            let name = NSMenuItem(title: "Name", action: #selector(BrowserWindowController.sortBy(_:)), keyEquivalent: "")
            name.representedObject = SortKey.name.rawValue
            controller.sortBy(name)
            #expect(controller.state.sort.key == .name)
            #expect(controller.validateUserInterfaceItem(item) && item.state == .off)
            controller.sortBy(item)
            #expect(controller.state.sort.key == .relevance)
            // The background's menu lists it first there, and not in Spotlight's search.
            func offered() -> [String] {
                ContextMenus.menu(for: [], in: controller).item(withTitle: "Sort By")?.submenu?.items.map(\.title) ?? []
            }
            #expect(offered().first == "Relevance" && offered().count == 9)
            controller.searchWith(.spotlight)
            #expect(offered().first == "Name" && offered().count == 8)
            controller.searchWith(.semantic)

            // The main menu has the item, out of sight until the menu asks about it in such a search.
            // (A menu asks about its items before it opens, the ones out of sight too.)
            let sort = try #require(MainMenu.make().item(withTitle: "View")?.submenu?.item(withTitle: "Sort By")?.submenu)
            let inMenu = try #require(sort.items.first { $0.representedObject as? String == SortKey.relevance.rawValue })
            #expect(inMenu.title == "Relevance" && inMenu.isHidden)
            inMenu.target = controller
            sort.update()
            #expect(!inMenu.isHidden && inMenu.isEnabled)
            controller.endSearch()
            sort.update()
            #expect(inMenu.isHidden)
            controller.window?.close()
        }

        // MARK: What the bar says

        /// While a search by meaning is shown the scope bar says what the index holds, the whole of it
        /// when the pointer rests there, and follows the index as it changes; when even the best match
        /// listed is far from what was asked it says so instead. A Spotlight search says none of it.
        @Test func theScopeBarSaysWhatTheIndexHolds() async throws {
            let (world, search) = world()
            let (controller, _) = makeBrowser(world)
            let bar = controller.scopeBar
            controller.searchWith(.semantic)
            controller.search("seating")
            #expect(await HiddenWindows.waitUntil { bar.note == "2 documents" })
            #expect(bar.noteToolTip == "2 documents, 7 passages from Choir, indexed in 1.5 seconds.")

            // The index reads what changed: the bar follows it.
            search.change {
                $0.isBuilding = true
                $0.filesFound = 9
                $0.filesRead = 4
            }
            #expect(await HiddenWindows.waitUntil { bar.note == "Indexing 4 of 9…" })
            search.change {
                $0.isBuilding = false
                $0.files = 9
                $0.passages = 30
                $0.revision += 1
            }
            #expect(await HiddenWindows.waitUntil { bar.note == "9 documents" })

            // The search listed its matches, the best of them far from what was asked.
            func listed(_ place: Location, far: Bool) {
                NotificationCenter.default.post(name: SemanticSource.didList, object: nil,
                                                userInfo: [SemanticSource.placeKey: place, SemanticSource.countKey: 3, SemanticSource.farKey: far])
            }
            listed(controller.location, far: true)
            #expect(bar.note == "No close matches")
            #expect(controller.bestMatchIsFar)
            // (Another window's search says nothing here.)
            listed(.search("something else", .thisMac, nil, .semantic), far: false)
            #expect(bar.note == "No close matches")
            // Other words: the counts again until their matches are listed.
            controller.search("altos")
            #expect(bar.note == "9 documents")
            listed(controller.location, far: false)
            #expect(bar.note == "9 documents")

            // Spotlight's search has its own note, or none; leaving the search stops the listening.
            controller.searchWith(.spotlight)
            #expect(bar.note.isEmpty && bar.noteToolTip == nil)
            #expect(controller.semanticListening == nil)
            search.change { $0.files = 12 }
            await HiddenWindows.settle(0.1)
            #expect(bar.note.isEmpty)
            controller.window?.close()
        }

        /// Without a model to read with, the bar says that.
        @Test func theBarSaysWhenThereIsNoModel() async throws {
            let (world, search) = world()
            search.change { $0.modelAvailable = false }
            let (controller, _) = makeBrowser(world)
            controller.showSemanticSearch()
            #expect(await HiddenWindows.waitUntil { controller.scopeBar.note == "Apple’s language model isn’t on this Mac" })
            #expect(controller.scopeBar.noteToolTip == "Apple’s language model isn’t on this Mac, so nothing can be searched by meaning.")
            controller.window?.close()
        }

        /// While a question is typed the search is told that one is on its way (what answers it may take
        /// a moment to be ready), before it is asked once the typing rests. Spotlight's searches tell it
        /// nothing.
        @Test func typingTellsTheSearchThatAQuestionIsOnItsWay() async throws {
            let (world, search) = world()
            let (controller, _) = makeBrowser(world)
            controller.searchDelay = .milliseconds(50)
            controller.searchFieldTextChanged("alt")
            #expect(search.prepared == 0)
            #expect(await HiddenWindows.waitUntil { controller.location == .search("alt", .thisMac) })
            controller.endSearch()

            controller.searchWith(.semantic)
            controller.searchFieldTextChanged("altos")
            #expect(search.prepared == 1 && controller.location == start)
            #expect(await HiddenWindows.waitUntil { controller.location == .search("altos", .thisMac, nil, .semantic) })
            controller.window?.close()
        }

        // MARK: The bar itself

        /// A bar too narrow for everything keeps where to search and its buttons; what gives way, in
        /// order, is the note, "Search:", and last the kinds.
        @Test func aNarrowBarKeepsTheChoicesAndItsButtons() {
            typealias Bar = SearchScopeBarController
            func fit(_ width: CGFloat, note: CGFloat = 80) -> Bar.Fit {
                Bar.fit(width: width, label: 44, choices: 200, note: note, kinds: 124, buttons: 74)
            }
            // Everything but the note needs 32 + 52 + 200 + 130 + 74 = 488; the note at least 68 more.
            #expect(fit(700) == Bar.Fit())
            #expect(fit(556) == Bar.Fit())
            #expect(fit(555) == Bar.Fit(note: false))
            #expect(fit(488) == Bar.Fit(note: false))
            #expect(fit(487) == Bar.Fit(note: false, label: false))
            #expect(fit(436) == Bar.Fit(note: false, label: false))
            #expect(fit(435) == Bar.Fit(note: false, label: false, kinds: false))
            // A short note needs only its own width.
            #expect(fit(528, note: 30) == Bar.Fit())
            #expect(fit(525, note: 30) == Bar.Fit(note: false))
            // Without kinds to offer, their room is the others'.
            #expect(Bar.fit(width: 360, label: 44, choices: 200, note: 0, kinds: 0, buttons: 74) == Bar.Fit(note: false))
        }

        /// In a window too narrow for all of it, the bar leaves out what gives way and nothing runs under
        /// its buttons; made wide again, everything is back.
        @Test func theBarFitsANarrowWindow() async throws {
            defer { HiddenWindows.closeAll() }
            let (world, _) = world()
            let (controller, _) = makeBrowser(world)
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 1100, height: 500))
            controller.searchWith(.semantic)
            controller.initialSearchScope = { .currentFolder }
            controller.search("where the altos sit")
            let bar = controller.scopeBar
            #expect(await HiddenWindows.waitUntil { bar.note == "2 documents" })
            await HiddenWindows.settle(0.2)
            #expect(bar.shown == SearchScopeBarController.Fit())
            #expect(!bar.kinds.isHidden && !bar.label.isHidden && !bar.noteLabel.isHidden)

            window.setContentSize(NSSize(width: BrowserWindowController.minimumWidth, height: 500))
            await HiddenWindows.settle(0.3)
            window.contentView?.layoutSubtreeIfNeeded()
            print("narrow bar: \(bar.view.bounds.width) wide, shows \(bar.shown)")
            // Whatever is shown stands left of the buttons, and the buttons inside the bar.
            let folders = bar.foldersButton.convert(bar.foldersButton.bounds, to: bar.view)
            #expect(folders.maxX <= bar.view.bounds.maxX - 11.5)
            let choices = bar.choices.convert(bar.choices.bounds, to: bar.view)
            let firstButton = bar.kinds.isHidden ? folders : bar.kinds.convert(bar.kinds.bounds, to: bar.view)
            #expect(choices.maxX <= firstButton.minX - 7.5, "the choices end at \(choices.maxX), the buttons start at \(firstButton.minX)")
            #expect(!bar.choices.isHidden && !bar.foldersButton.isHidden)

            window.setContentSize(NSSize(width: 1100, height: 500))
            await HiddenWindows.settle(0.3)
            #expect(bar.shown == SearchScopeBarController.Fit())
            try HiddenWindows.checkNothingVisible()
            controller.window?.close()
        }

        // MARK: Kept with the session

        /// A search by meaning comes back with the session as one; what the versions with a page of
        /// their own for it wrote comes back as a search by meaning with nothing typed.
        @Test func aSearchByMeaningComesBackWithTheSession() throws {
            let places: [Location] = [
                .search("where the altos sit", .thisMac, nil, .semantic),
                .search("tea", .folder(folder), nil, .semantic),
                .search("", .thisMac, nil, .semantic),
                .search("tea", .places([folder]), nil, .semantic),
                .search("tea", .thisMac),
            ]
            for place in places {
                let written = try JSONEncoder().encode(SessionSnapshot.Place(place))
                #expect(try JSONDecoder().decode(SessionSnapshot.Place.self, from: written).location == place)
            }
            // Spotlight's searches are written as they always were.
            #expect(SessionSnapshot.Place(.search("tea", .thisMac)).searchKind == nil)
            var old = SessionSnapshot.Place(.recents)
            old.kind = "semanticsearch"
            #expect(old.location == .search("", .thisMac, nil, .semantic))
            // A kind written by a later version is searched by Spotlight.
            var later = SessionSnapshot.Place(.search("tea", .thisMac))
            later.searchKind = "something new"
            #expect(later.location == .search("tea", .thisMac))
        }

        // MARK: The words

        /// What the bar says while films and recordings wait to be transcribed.
        @Test func theWordsSayWhatIsBeingTranscribed() {
            var status = SemanticIndexStatus()
            #expect(SemanticSearchStatus.transcribing(status) == "")
            status.videosWaiting = 1
            #expect(SemanticSearchStatus.transcribing(status) == " Transcribing 1 video…")
            status.recordingsWaiting = 3
            #expect(SemanticSearchStatus.transcribing(status) == " Transcribing 1 video and 3 recordings…")
            status.videosWaiting = 0
            status.recordingsWaiting = 1
            #expect(SemanticSearchStatus.transcribing(status) == " Transcribing 1 recording…")
        }

        /// While the search model is fetched (the first time) the words say how far it is; once it could
        /// not be fetched, the whole of it says what is used instead.
        @Test func theWordsSayHowTheSearchModelIsDoing() {
            let folders = [URL(fileURLWithPath: "/fixtures/Choir", isDirectory: true)]
            var status = SemanticIndexStatus()
            #expect(SemanticSearchStatus.short(status) == "Nothing indexed yet")
            #expect(SemanticSearchStatus.full(status, folders: folders) == "Nothing indexed yet in Choir.")
            status.modelDownload = 0.45
            #expect(SemanticSearchStatus.short(status) == "Getting the search model… 45%")
            #expect(SemanticSearchStatus.full(status, folders: folders) == "Downloading the search model, once (about 200 MB): 45%.")
            status.modelDownload = nil
            status.isBuilding = true
            #expect(SemanticSearchStatus.short(status) == "Looking for documents…")
            #expect(SemanticSearchStatus.full(status, folders: folders) == "Looking for documents in Choir…")
            status.isBuilding = false
            status.files = 1
            status.passages = 3
            status.seconds = 1.5
            #expect(SemanticSearchStatus.short(status) == "1 document")
            status.files = 2
            status.passages = 7
            status.modelDownloadFailed = true
            #expect(SemanticSearchStatus.short(status) == "2 documents")
            #expect(SemanticSearchStatus.full(status, folders: folders)
                    == "2 documents, 7 passages from Choir, indexed in 1.5 seconds. The search model could not be downloaded, so Apple’s general model is used until Explorer starts again.")
        }

        /// Pictures by what they show: while the picture model is fetched the words say how far it is
        /// (the documents are searched meanwhile), and the whole of it says how many pictures are read
        /// that way, or that the model could not be fetched.
        @Test func theWordsSayHowThePictureModelIsDoing() {
            var status = SemanticIndexStatus()
            status.files = 2
            status.passages = 7
            status.seconds = 1.5
            let folders = [URL(fileURLWithPath: "/fixtures/Choir", isDirectory: true)]
            let plain = "2 documents, 7 passages from Choir, indexed in 1.5 seconds."
            #expect(SemanticSearchStatus.full(status, folders: folders) == plain)
            status.pictureModelDownload = 0.3
            #expect(SemanticSearchStatus.short(status) == "Getting the picture model… 30%")
            #expect(SemanticSearchStatus.full(status, folders: folders) == plain + " Downloading the picture model, once (about 660 MB): 30%.")
            // Reading documents comes first.
            status.isBuilding = true
            status.filesFound = 9
            status.filesRead = 4
            #expect(SemanticSearchStatus.short(status) == "Indexing 4 of 9…")
            status.isBuilding = false
            status.pictureModelDownload = nil
            status.pictureModelDownloadFailed = true
            #expect(SemanticSearchStatus.short(status) == "2 documents")
            #expect(SemanticSearchStatus.full(status, folders: folders)
                    == plain + " The picture model could not be downloaded yet, so pictures are found by their words for now.")
            status.pictureModelDownloadFailed = false
            // On a phone's hotspot or in Low Data Mode it is not fetched unasked: the whole says what it waits for.
            status.pictureModelWaits = true
            #expect(SemanticSearchStatus.short(status) == "2 documents")
            #expect(SemanticSearchStatus.full(status, folders: folders)
                    == plain + " The picture model is downloaded once this Mac is off a phone’s hotspot and Low Data Mode; until then pictures are found by their words.")
            status.pictureModelWaits = false
            status.pictures = 1
            #expect(SemanticSearchStatus.full(status, folders: folders) == plain + " 1 picture or video found by what it shows.")
            status.pictures = 240
            #expect(SemanticSearchStatus.full(status, folders: folders) == plain + " 240 pictures and videos found by what they show.")
        }
    }
}
