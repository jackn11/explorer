import AppKit
import ExplorerCore
import ExplorerSearch
import Testing
@testable import ExplorerApp

extension UITests {
    /// The suggestions under the search field: what is offered for the words typed, the list and its keys,
    /// and what choosing one does to the search.
    @Suite struct SearchSuggestionTests {
        private func place(_ path: String) -> Location { .folder(URL(fileURLWithPath: path, isDirectory: true)) }

        @Test func theWordsTypedAreOfferedAsANameAndAsTheKindsAndTagsTheyBegin() {
            let tags = ["Red", "Reports 2026", "Work"]
            let found = SearchSuggestions.suggestions(for: " re ", tags: tags)
            #expect(found.map(\.heading) == ["Filenames", "Tags", "Tags"])
            #expect(found.map(\.title) == ["Name matches: re", "Red", "Reports 2026"])
            #expect(found.map(\.criterion) == [.name(.matches, "re"), .tag("Red"), .tag("Reports 2026")])
            // A kind of Finder's Kind list, by the start of its name, whatever the capitals.
            let kinds = SearchSuggestions.suggestions(for: "p", tags: tags)
            #expect(kinds.map(\.title) == ["Name matches: p", "PDF", "Presentation"])
            #expect(kinds.dropFirst().map(\.criterion) == [.kind(.pdf), .kind(.presentations)])
            #expect(SearchSuggestions.suggestions(for: "IMAGE", tags: []).map(\.title) == ["Name matches: IMAGE", "Image"])
            // A later word of a tag's name counts too; "Any" is no kind to filter by.
            // (A year that is typed is also offered as a date: `aTypedDayMonthOrYearIsOfferedAsADate`.)
            #expect(SearchSuggestions.suggestions(for: "2026", tags: tags).map(\.title) == ["Name matches: 2026", "2026", "Reports 2026"])
            #expect(SearchSuggestions.suggestions(for: "any", tags: []).map(\.title) == ["Name matches: any"])
            #expect(SearchSuggestions.suggestions(for: "   ", tags: tags).isEmpty)
            // Dates, by the start of Finder's words for them: each becomes "Last modified date is …".
            let today = SearchSuggestions.suggestions(for: "to", tags: tags)
            #expect(today.map(\.heading) == ["Filenames", "Dates"])
            #expect(today.last?.title == "Today" && today.last?.criterion == .date(.modified, .today))
            #expect(SearchSuggestions.suggestions(for: "this", tags: []).dropFirst().map(\.title) == ["This Week", "This Month", "This Year"])
            #expect(SearchSuggestions.suggestions(for: "week", tags: []).last?.criterion == .date(.modified, .thisWeek))
            // The rows of a search with one more.
            let name = found[0], tag = found[1]
            #expect(SearchSuggestions.adding(name, to: nil) == .name(.matches, "re"))
            #expect(SearchSuggestions.adding(tag, to: .name(.matches, "re")) == .all([.name(.matches, "re"), .tag("Red")]))
            #expect(SearchSuggestions.adding(tag, to: .all([.kind(.pdf), .kind(.images)])) == .all([.kind(.pdf), .kind(.images), .tag("Red")]))
        }

        /// A day, a month or a year that is typed is offered as a date: exactly the day, or the days of
        /// the month or year. Without its year, the latest one that is not in the future.
        @Test func aTypedDayMonthOrYearIsOfferedAsADate() throws {
            var calendar = Calendar(identifier: .gregorian)
            calendar.locale = Locale(identifier: "en_US")
            calendar.timeZone = try #require(TimeZone(identifier: "Europe/Lisbon"))
            func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
                calendar.date(from: DateComponents(year: year, month: month, day: day)) ?? .distantPast
            }
            let now = day(2026, 11, 26).addingTimeInterval(15 * 3600)
            func typed(_ text: String) -> (title: String, criterion: SearchCriterion)? {
                SearchSuggestions.typedDate(text, now: now, calendar: calendar)
            }
            func span(_ first: Date, _ end: Date) -> SearchCriterion {
                .all([.date(.modified, .after(first.addingTimeInterval(-86_400))), .date(.modified, .before(end))])
            }
            // A day, however it is written; without a year, the latest that has been.
            #expect(typed("12 nov")?.title == "November 12, 2026")
            #expect(typed("12 nov")?.criterion == .date(.modified, .exactly(day(2026, 11, 12))))
            #expect(typed("Nov 12, 2025")?.criterion == .date(.modified, .exactly(day(2025, 11, 12))))
            #expect(typed("2026-11-12")?.criterion == .date(.modified, .exactly(day(2026, 11, 12))))
            #expect(typed("december 3")?.criterion == .date(.modified, .exactly(day(2025, 12, 3))))
            // A month, and a year.
            #expect(typed("october")?.title == "October 2026")
            #expect(typed("october")?.criterion == span(day(2026, 10, 1), day(2026, 11, 1)))
            #expect(typed("dec")?.criterion == span(day(2025, 12, 1), day(2026, 1, 1)))
            #expect(typed("March 2024")?.criterion == span(day(2024, 3, 1), day(2024, 4, 1)))
            #expect(typed("2024")?.title == "2024")
            #expect(typed("2024")?.criterion == span(day(2024, 1, 1), day(2025, 1, 1)))
            // What is no date is none: a word, a number, a day that does not exist.
            #expect(typed("report") == nil && typed("12") == nil && typed("31 feb") == nil && typed("ma") == nil)
            // In the list, under Dates, after Finder's own words for dates.
            let offered = SearchSuggestions.suggestions(for: "oct", tags: [], now: now, calendar: calendar)
            #expect(offered.map(\.heading) == ["Filenames", "Dates"])
            #expect(offered.last?.title == "October 2026")
        }

        @Test func theListHasAHeadingOverEachKindOfSuggestion() {
            let found = SearchSuggestions.suggestions(for: "p", tags: ["Personal"])
            #expect(SearchSuggestionPanel.lines(for: found) == [.heading("Filenames"), .suggestion(0), .heading("Kinds"), .suggestion(1),
                                                                .suggestion(2), .heading("Tags"), .suggestion(3)])
            #expect(SearchSuggestionPanel.lines(for: []).isEmpty)
        }

        /// A chosen suggestion becomes a token of the search field and the words go (Finder's tokens): a
        /// search starts where none is shown (in the folder, as a typed search does), and a search that is
        /// shown gets the token added. The criteria rows are left alone; words typed next are searched
        /// with the tokens; a token taken away goes from the search at once, and the last one ends it.
        @Test func aChosenSuggestionBecomesATokenOfTheSearch() async throws {
            let world = TestWorld()
            let controller = BrowserWindowController(services: world.services, location: place("/fixtures/a"))
            controller.initialSearchScope = { .currentFolder }
            let folder = URL(fileURLWithPath: "/fixtures/a", isDirectory: true)
            let pdf = SearchSuggestion(heading: "Kinds", title: "PDF", criterion: .kind(.pdf))
            controller.applySearchSuggestion(pdf)
            #expect(controller.searchTokens == [pdf.token])
            #expect(controller.location == .search("", .folder(folder), SearchFilter.make(rows: nil, tokens: [pdf.token])))
            #expect(!controller.scopeBar.criteria.hasRows)
            // One more, in the search that is shown: after the token there is. A name's token says "Name: …".
            let name = SearchSuggestion(heading: "Filenames", title: "Name matches: plan", criterion: .name(.matches, "plan"))
            #expect(name.token == SearchToken(heading: "Filenames", title: "Name: plan", criterion: .name(.matches, "plan")))
            controller.applySearchSuggestion(name)
            let both = SearchFilter.make(rows: nil, tokens: [pdf.token, name.token])
            #expect(controller.location == .search("", .folder(folder), both))
            #expect(both?.query == SearchCriterion.all([.kind(.pdf), .name(.matches, "plan")]).query())
            // Back leaves the search for the folder.
            #expect(controller.history.backList.map(\.location) == [place("/fixtures/a")])
            // Words typed after the tokens are searched with them.
            controller.search("budget")
            #expect(controller.location == .search("budget", .folder(folder), both))
            // A token deleted in the field goes from the search at once.
            controller.searchFieldTextChanged("budget", tokens: [name.token])
            #expect(controller.location == .search("budget", .folder(folder), SearchFilter.make(rows: nil, tokens: [name.token])))
            // Nothing left in the field: the search ends, and its tokens with it.
            controller.searchFieldTextChanged("", tokens: [])
            #expect(controller.location == place("/fixtures/a"))
            #expect(controller.searchTokens.isEmpty)
            // Forward to the search again: its tokens come back with the place.
            #expect(controller.state.goForward())
            #expect(controller.location == .search("budget", .folder(folder), SearchFilter.make(rows: nil, tokens: [name.token])))
            #expect(controller.searchTokens == [name.token])
            // A window that comes back with the session has them too.
            let saved = SessionSnapshot.Place(controller.location)
            #expect(saved.location == controller.location)
            // The rows of another search do not stay when a search with tokens alone is shown.
            controller.scopeBar.showCriteria(SearchCriterion.all([.kind(.pdf)]).filter())
            #expect(controller.scopeBar.criteria.hasRows)
            controller.scopeBar.showCriteria(SearchFilter.make(rows: nil, tokens: [name.token]))
            #expect(!controller.scopeBar.criteria.hasRows)
            controller.window?.close()
        }

        /// In the window: a suggestion taken with Return stands in the field as a token, the words typed
        /// next come after it, and Delete takes the token away like a letter. The keyboard stays in the
        /// field throughout.
        @Test func aTokenStandsInTheSearchFieldAmongTheWords() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let (controller, _) = makeBrowser(world, at: "/fixtures/a")
            controller.searchDelay = .seconds(30)
            controller.initialSearchScope = { .currentFolder }
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 1200, height: 600))
            await HiddenWindows.settle(0.2)
            let bar = controller.toolbarController
            let field = try #require(bar.searchItem?.searchField)
            #expect(window.makeFirstResponder(field))
            func hasKeyboard() -> Bool { field.currentEditor() != nil && window.firstResponder === field.currentEditor() }
            var editor = try #require(field.currentEditor())
            let folder = URL(fileURLWithPath: "/fixtures/a", isDirectory: true)
            let pdf = SearchToken(heading: "Kinds", title: "PDF", criterion: .kind(.pdf))

            // "p", Down to the kind, Return: the letter becomes the token.
            editor.insertText("p")
            #expect(bar.suggestionPanel.suggestions.map(\.title) == ["Name matches: p", "PDF", "Presentation"])
            #expect(bar.searchFieldCommand(#selector(NSResponder.moveDown(_:))))
            #expect(bar.searchFieldCommand(#selector(NSResponder.moveDown(_:))))
            #expect(bar.searchFieldCommand(#selector(NSResponder.insertNewline(_:))))
            #expect(bar.searchContent(of: field).tokens == [pdf])
            #expect(bar.searchContent(of: field).words.isEmpty)
            #expect(controller.location == .search("", .folder(folder), SearchFilter.make(rows: nil, tokens: [pdf])))
            #expect(hasKeyboard())
            // Words typed next stand after the token and are searched with it.
            editor.insertText("report")
            #expect(bar.searchContent(of: field).words == "report")
            #expect(bar.searchContent(of: field).tokens == [pdf])
            controller.search("report")
            #expect(controller.location == .search("report", .folder(folder), SearchFilter.make(rows: nil, tokens: [pdf])))
            #expect(bar.searchContent(of: field).words == "report")
            #expect(hasKeyboard())
            // The keyboard elsewhere and back: the token is still a token, in the field and in the search.
            #expect(window.makeFirstResponder(nil))
            #expect(field.currentEditor() == nil)
            #expect(bar.searchContent(of: field).tokens == [pdf])
            #expect(bar.searchContent(of: field).words == "report")
            #expect(controller.searchTokens == [pdf])
            #expect(window.makeFirstResponder(field))
            editor = try #require(field.currentEditor())
            #expect(bar.searchContent(of: field).tokens == [pdf])
            #expect(bar.searchContent(of: field).words == "report")
            // (Taking the keyboard selects the field's text: the insertion point goes to its end.)
            editor.selectedRange = NSRange(location: (editor.string as NSString).length, length: 0)
            // A picture pasted in is no token: it is taken out again.
            let stray = NSMutableAttributedString(attributedString: NSAttributedString(attachment: NSTextAttachment(data: Data([1, 2, 3]), ofType: "public.data")))
            #expect(SearchFieldContent.hasStrayAttachments(stray))
            SearchFieldContent.removeStrayAttachments(from: stray)
            #expect(stray.length == 0)
            // Delete, letter by letter: the words go, then the space and the token, and the search ends.
            for _ in 0..<6 { editor.deleteBackward(nil) }
            #expect(bar.searchContent(of: field).words.isEmpty && bar.searchContent(of: field).tokens == [pdf])
            #expect(controller.searchTokens == [pdf])
            editor.deleteBackward(nil)
            editor.deleteBackward(nil)
            #expect(bar.searchContent(of: field).tokens.isEmpty)
            #expect(controller.location == place("/fixtures/a"))
            #expect(hasKeyboard())
            // The field is plain again for the next words.
            editor.insertText("plan")
            #expect(field.stringValue == "plan")
            controller.window?.close()
        }

        /// For a look at a token in the search field (scripts/uitest.sh): while the field is typed in, and
        /// with the keyboard elsewhere. The window is behind the wallpaper.
        @Test(.enabled(if: HiddenWindows.picturesPossible)) func pictureOfATokenInTheSearchField() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let (controller, _) = makeBrowser(world, at: "/fixtures/a")
            controller.searchDelay = .seconds(30)
            controller.initialSearchScope = { .currentFolder }
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .belowDesktop, size: NSSize(width: 1300, height: 420))
            await HiddenWindows.settle(0.3)
            let bar = controller.toolbarController
            let field = try #require(bar.searchItem?.searchField)
            #expect(window.makeFirstResponder(field))
            let editor = try #require(field.currentEditor())
            editor.insertText("p")
            #expect(bar.searchFieldCommand(#selector(NSResponder.moveDown(_:))))
            #expect(bar.searchFieldCommand(#selector(NSResponder.moveDown(_:))))
            #expect(bar.searchFieldCommand(#selector(NSResponder.insertNewline(_:))))
            editor.insertText("report")
            await HiddenWindows.settle(0.3)
            try HiddenWindows.checkNothingVisible()
            try HiddenWindows.saveSnapshot(window, named: "search-field-token-typing")
            #expect(window.makeFirstResponder(nil))
            await HiddenWindows.settle(0.3)
            try HiddenWindows.saveSnapshot(window, named: "search-field-token-resting")
            // For comparison: plain words, with the keyboard elsewhere.
            #expect(window.makeFirstResponder(field))
            let again = try #require(field.currentEditor())
            again.selectAll(nil)
            again.insertText("report")
            #expect(bar.searchContent(of: field).tokens.isEmpty)
            #expect(window.makeFirstResponder(nil))
            await HiddenWindows.settle(0.3)
            try HiddenWindows.saveSnapshot(window, named: "search-field-plain-resting")
            controller.window?.close()
        }

        /// Words deleted in the search field with keys (Command-Delete) end the search and leave the keyboard in the field for the next words; the
        /// field's clear button, Escape and Return on an empty field hand the keyboard to the files.
        @Test func deletingTheWordsWithKeysKeepsTheKeyboardInTheSearchField() async throws {
            defer { HiddenWindows.closeAll() }
            // Which events mean the user is done with the field.
            #expect(!BrowserToolbarController.leavesSearchField(nil))
            #expect(!BrowserToolbarController.leavesSearchField((.keyDown, 51)))      // Delete
            #expect(!BrowserToolbarController.leavesSearchField((.keyDown, 0)))       // a letter
            #expect(!BrowserToolbarController.leavesSearchField((.appKitDefined, 0)))
            #expect(BrowserToolbarController.leavesSearchField((.keyDown, 36)))       // Return
            #expect(BrowserToolbarController.leavesSearchField((.keyDown, 53)))       // Escape
            #expect(BrowserToolbarController.leavesSearchField((.leftMouseUp, 0)))    // the clear button

            let world = TestWorld()
            let (controller, files) = makeBrowser(world, at: "/fixtures/a")
            controller.searchDelay = .seconds(30)
            controller.initialSearchScope = { .currentFolder }
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 1200, height: 600))
            await HiddenWindows.settle(0.2)
            let bar = controller.toolbarController
            let field = try #require(bar.searchItem?.searchField)
            #expect(window.makeFirstResponder(field))
            func hasKeyboard() -> Bool { field.currentEditor() != nil && window.firstResponder === field.currentEditor() }
            #expect(hasKeyboard())
            // Words are typed and searched for.
            field.currentEditor()?.insertText("report")
            #expect(field.stringValue == "report")
            controller.search("report")
            let folder = URL(fileURLWithPath: "/fixtures/a", isDirectory: true)
            #expect(controller.location == .search("report", .folder(folder)))
            #expect(hasKeyboard())
            let focused = world.components.contentViews.map(\.focusCount).reduce(0, +)

            // Command-Delete in the field: its words go, and a moment later the field sends its action by
            // itself, while the event in hand is still that key.
            bar.currentEvent = { (.keyDown, 51) }
            field.currentEditor()?.deleteToBeginningOfLine(nil)
            #expect(field.stringValue.isEmpty)
            field.sendAction(field.action, to: field.target)
            #expect(controller.location == place("/fixtures/a"))
            #expect(hasKeyboard())
            #expect(world.components.contentViews.map(\.focusCount).reduce(0, +) == focused)
            // The next words go into the field.
            field.currentEditor()?.insertText("plan")
            #expect(field.stringValue == "plan")

            // Emptied with the clear button: the keyboard goes to the files, as before.
            controller.search("plan")
            field.stringValue = ""
            bar.currentEvent = { (.leftMouseUp, 0) }
            field.sendAction(field.action, to: field.target)
            #expect(controller.location == place("/fixtures/a"))
            #expect(world.components.contentViews.map(\.focusCount).reduce(0, +) == focused + 1)
            _ = files
            controller.window?.close()
        }

        /// In the window: typing brings the list up under the field; Down and Up move through the
        /// suggestions (never onto a heading), Return takes the highlighted one and empties the field,
        /// Escape closes the list. With nothing highlighted, Return is the field's own (a plain search).
        @Test func theListFollowsTheSearchFieldAndItsKeys() async throws {
            defer { HiddenWindows.closeAll() }
            let world = TestWorld()
            let (controller, _) = makeBrowser(world, at: "/fixtures/a")
            controller.searchDelay = .seconds(30)
            controller.initialSearchScope = { .currentFolder }
            let window = try #require(controller.window as? ExplorerWindow)
            try HiddenWindows.show(window, .offDisplay, size: NSSize(width: 1200, height: 600))
            await HiddenWindows.settle(0.2)
            let bar = controller.toolbarController
            let field = try #require(bar.searchItem?.searchField)
            func type(_ text: String) {
                field.stringValue = text
                bar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
            }
            #expect(!bar.searchFieldCommand(#selector(NSResponder.moveDown(_:))))
            type("p")
            let panel = bar.suggestionPanel
            #expect(panel.suggestions.map(\.title) == ["Name matches: p", "PDF", "Presentation"])
            #expect(panel.parent === window)
            #expect(panel.hiddenPlacement == .offDisplay)
            #expect(panel.highlighted == nil)
            // Return with nothing highlighted is not the list's.
            #expect(!bar.searchFieldCommand(#selector(NSResponder.insertNewline(_:))))
            #expect(bar.searchFieldCommand(#selector(NSResponder.moveDown(_:))))
            #expect(panel.highlighted == 0)
            #expect(bar.searchFieldCommand(#selector(NSResponder.moveDown(_:))))
            #expect(bar.searchFieldCommand(#selector(NSResponder.moveDown(_:))))
            #expect(bar.searchFieldCommand(#selector(NSResponder.moveDown(_:))))
            #expect(panel.highlighted == 2)
            #expect(bar.searchFieldCommand(#selector(NSResponder.moveUp(_:))))
            #expect(panel.highlighted == 1)
            // VoiceOver is told what is highlighted (the list itself never has the keyboard).
            #expect(bar.lastSuggestionAnnouncement == "Kinds: PDF")
            // Return: the kind becomes a row, the letter typed goes.
            #expect(bar.searchFieldCommand(#selector(NSResponder.insertNewline(_:))))
            #expect(panel.suggestions.isEmpty)
            // (The kind stands in the field as a token: `aTokenStandsInTheSearchFieldAmongTheWords`.)
            let token = SearchToken(heading: "Kinds", title: "PDF", criterion: .kind(.pdf))
            #expect(bar.searchContent(of: field).words.isEmpty && bar.searchContent(of: field).tokens == [token])
            let folder = URL(fileURLWithPath: "/fixtures/a", isDirectory: true)
            #expect(controller.location == .search("", .folder(folder), SearchFilter.make(rows: nil, tokens: [token])))
            // Escape closes the list and leaves the words; Up from the first suggestion un-highlights.
            type("re")
            #expect(!panel.suggestions.isEmpty)
            #expect(bar.searchFieldCommand(#selector(NSResponder.moveDown(_:))))
            #expect(bar.searchFieldCommand(#selector(NSResponder.moveUp(_:))))
            #expect(panel.highlighted == nil)
            #expect(bar.searchFieldCommand(#selector(NSResponder.cancelOperation(_:))))
            #expect(panel.suggestions.isEmpty)
            #expect(field.stringValue == "re")
            // Emptied, the field has no list.
            type("x")
            type("")
            #expect(panel.suggestions.isEmpty)
            try HiddenWindows.checkNothingVisible()
            controller.window?.close()
        }
    }
}
