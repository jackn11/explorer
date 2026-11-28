import ExplorerCore
import Foundation
import Testing
@testable import ExplorerApp

/// A tab's state: the ways its place changes and what each does to the Back and Forward lists.
@Suite struct BrowserStateTests {
    private func place(_ name: String) -> Location { .folder(URL(fileURLWithPath: "/fixtures/" + name, isDirectory: true)) }
    private func file(_ path: String) -> URL { URL(fileURLWithPath: "/fixtures/" + path) }

    /// A state at "a" with a clock the test moves, and everything it tells its observers.
    private func makeState() -> (BrowserState, FakeClock, () -> [BrowserState.Change]) {
        let clock = FakeClock()
        let state = BrowserState(location: place("a"), viewStyle: .column, now: { clock.time })
        var heard: [BrowserState.Change] = []
        state.observe { heard.append($0) }
        return (state, clock, { heard })
    }

    private func backNames(_ state: BrowserState) -> [Location] { state.history.backList.map(\.location) }

    // MARK: Groups

    /// Finder's Use Groups and Group By: Use Groups switches the groups on by the key last used (Kind at
    /// first) and off again; grouping by name is the plain list in the order of the names.
    @Test func groupsAreSwitchedOnByTheKeyLastUsedAndGroupingByNameSortsByName() {
        let (state, _, heard) = makeState()
        #expect(state.group == .none)
        state.toggleGroups()
        #expect(state.group == .kind)
        state.setGroup(.dateModified)
        state.setGroup(.dateModified)
        state.toggleGroups()
        #expect(state.group == .none)
        state.toggleGroups()
        #expect(state.group == .dateModified)
        #expect(heard() == [.group, .group, .group, .group])
        state.setSort(SortRule(key: .size))
        state.setGroup(.name)
        #expect(state.group == .name)
        #expect(state.sort.key == .name)
        // The session file holds the grouping, and a tab opens with it again.
        #expect(state.sessionTab.group == "name")
        #expect(BrowserState(restoring: state.sessionTab)?.group == .name)
        state.setGroup(.none)
        #expect(state.sessionTab.group == nil)
        #expect(BrowserState(restoring: state.sessionTab)?.group == GroupKey.none)
    }

    // MARK: Explicit

    @Test func anExplicitMoveAddsAStepAndDropsForward() {
        let (state, _, heard) = makeState()
        #expect(state.go(to: place("b"), as: .explicit))
        #expect(state.go(to: place("c"), selecting: [file("c/x.txt")], as: .explicit))
        #expect(state.location == place("c"))
        #expect(backNames(state) == [place("b"), place("a")])
        #expect(heard() == [.location(.explicit, selecting: []), .location(.explicit, selecting: [file("c/x.txt")])])
        state.goBack()
        #expect(state.canGoForward)
        state.go(to: place("d"), as: .explicit)
        #expect(!state.canGoForward)
        #expect(backNames(state) == [place("b"), place("a")])
    }

    @Test func goingToThePlaceShownChangesNothingAndTellsNobody() {
        let (state, _, heard) = makeState()
        for move in [BrowserState.Move.explicit, .browsed, .relocated, .history] {
            #expect(!state.go(to: place("a"), as: move))
        }
        #expect(heard().isEmpty)
        #expect(!state.canGoBack)
    }

    // MARK: Browsed

    @Test func browsingMovesCloseTogetherAreOneStep() {
        let (state, clock, heard) = makeState()
        state.go(to: place("a/1"), as: .browsed)
        clock.advance(0.4)
        state.go(to: place("a/2"), as: .browsed)
        clock.advance(0.9)                       // each within a second of the one before
        state.go(to: place("a/3"), as: .browsed)
        #expect(state.location == place("a/3"))
        #expect(backNames(state) == [place("a")])
        #expect(heard().count == 3)
        #expect(heard().allSatisfy { $0 == .location(.browsed, selecting: []) })
    }

    @Test func aPauseMakesTheNextBrowsingMoveANewStep() {
        let (state, clock, _) = makeState()
        state.go(to: place("a/1"), as: .browsed)
        clock.advance(0.5)
        state.go(to: place("a/2"), as: .browsed)
        clock.advance(1.0)                       // a full second: no longer the same step
        state.go(to: place("a/3"), as: .browsed)
        clock.advance(0.2)
        state.go(to: place("a/4"), as: .browsed)
        #expect(state.location == place("a/4"))
        #expect(backNames(state) == [place("a/2"), place("a")])
    }

    @Test func browsingRightAfterAnExplicitMoveStillLeavesThatPlaceInTheHistory() {
        let (state, clock, _) = makeState()
        state.go(to: place("b"), as: .explicit)
        clock.advance(0.1)
        state.go(to: place("b/1"), as: .browsed)
        #expect(backNames(state) == [place("b"), place("a")])
        // And an explicit move in the middle of browsing ends the step that was being folded.
        clock.advance(0.1)
        state.go(to: place("c"), as: .explicit)
        clock.advance(0.1)
        state.go(to: place("c/1"), as: .browsed)
        #expect(backNames(state) == [place("c"), place("b/1"), place("b"), place("a")])
    }

    @Test func browsingBackToWhereItStartedLeavesNoStepBehind() {
        let (state, clock, _) = makeState()
        state.noteSelection([file("a/picked")])
        state.go(to: place("a/1"), as: .browsed)
        clock.advance(0.3)
        state.go(to: place("a"), as: .browsed)   // a file in the first column was selected again
        #expect(state.location == place("a"))
        #expect(!state.canGoBack && !state.canGoForward)
        // The next move starts a step of its own: "a" is not folded away.
        clock.advance(0.3)
        state.go(to: place("a/2"), as: .browsed)
        #expect(backNames(state) == [place("a")])
    }

    @Test func backRemembersWhatWasSelectedWhenBrowsingBegan() {
        let (state, clock, heard) = makeState()
        state.noteSelection([file("a/1")])
        state.go(to: place("a/1"), as: .browsed)
        clock.advance(0.2)
        state.go(to: place("a/1/x"), as: .browsed)
        state.goBack()
        #expect(state.location == place("a"))
        #expect(heard().last == .location(.history, selecting: [file("a/1")]))
    }

    // MARK: History

    @Test func backForwardAndJumpMoveAlongTheHistoryAndAddNothing() {
        let (state, _, heard) = makeState()
        for name in ["b", "c", "d"] { state.go(to: place(name), as: .explicit) }
        #expect(state.goBack())
        #expect(state.location == place("c"))
        #expect(state.jump(by: -2))
        #expect(state.location == place("a"))
        #expect(!state.goBack())                 // nothing further back
        #expect(!state.canGoBack)
        #expect(state.jump(by: 5))               // stops at the end
        #expect(state.location == place("d"))
        #expect(!state.goForward())
        #expect(!state.jump(by: 0))
        #expect(state.history.back.count == 3)
        #expect(heard().filter { if case .location(.history, _) = $0 { return true } else { return false } }.count == 3)
    }

    @Test func aHistoryMoveGoesToTheNearestEntryForThePlace() {
        let (state, _, _) = makeState()
        for name in ["b", "a", "c"] { state.go(to: place(name), as: .explicit) }     // a, b, a, c
        state.jump(by: -1)                                                           // at the second "a"
        #expect(state.go(to: place("c"), as: .history))                              // one step forward
        #expect(state.location == place("c"))
        #expect(state.go(to: place("a"), as: .history))                              // the nearer "a"
        #expect(backNames(state) == [place("b"), place("a")])
        #expect(state.history.forwardList.map(\.location) == [place("c")])
        #expect(!state.go(to: place("never visited"), as: .history))
        #expect(state.location == place("a"))
    }

    @Test func leavingAPlaceRemembersItsSelectionForTheWayBack() {
        let (state, _, heard) = makeState()
        state.noteSelection([file("a/one.txt"), file("a/two.txt")])
        state.go(to: place("b"), as: .explicit)
        #expect(state.selection.isEmpty)
        state.noteSelection([file("b/three.txt")])
        state.goBack()
        #expect(heard().last == .location(.history, selecting: [file("a/one.txt"), file("a/two.txt")]))
        state.goForward()
        #expect(heard().last == .location(.history, selecting: [file("b/three.txt")]))
    }

    // MARK: Relocated

    @Test func aFolderThatMovedReplacesTheCurrentEntry() {
        let (state, _, heard) = makeState()
        state.go(to: place("b"), as: .explicit)
        state.noteSelection([file("b/x")])
        #expect(state.go(to: place("b renamed"), as: .relocated))
        #expect(state.location == place("b renamed"))
        #expect(backNames(state) == [place("a")])
        #expect(state.selection.isEmpty)         // its items have new addresses
        #expect(heard().last == .location(.relocated, selecting: []))
    }

    // MARK: Limit and lists

    @Test func theHistoryKeepsAtMostAHundredPlaces() {
        let (state, _, _) = makeState()
        for index in 1...150 { state.go(to: place(String(index)), as: .explicit) }
        #expect(state.history.back.count == 100)
        #expect(state.history.backList.first?.location == place("149"))
        #expect(state.history.backList.last?.location == place("50"))
        #expect(state.jump(by: -500))
        #expect(state.location == place("50"))
        #expect(state.history.forwardList.count == 100)
        #expect(state.history.forwardList.first?.location == place("51"))
    }

    // MARK: How it is shown

    @Test func viewSortHiddenFilesAndSelectionTellObserversOnlyWhenTheyChange() {
        let (state, _, heard) = makeState()
        state.setViewStyle(.column)
        state.setViewStyle(.list)
        state.setShowsHidden(false)
        state.setShowsHidden(true)
        state.setSort(SortRule())
        state.noteSelection([])
        state.noteSelection([file("a/x")])
        #expect(heard() == [.viewStyle, .hiddenFiles, .selection])
        #expect(state.viewStyle == .list && state.showsHidden && state.selection == [file("a/x")])
    }

    @Test func choosingASortKeyStartsItsDirectionAndChoosingItAgainFlips() {
        let (state, _, heard) = makeState()
        state.setSort(SortRule(key: .name, foldersFirst: true))
        state.chooseSort(by: .dateModified)
        #expect(state.sort == SortRule(key: .dateModified, ascending: false, foldersFirst: true))   // newest first
        state.chooseSort(by: .dateModified)
        #expect(state.sort == SortRule(key: .dateModified, ascending: true, foldersFirst: true))
        state.chooseSort(by: .name)
        #expect(state.sort == SortRule(key: .name, ascending: true, foldersFirst: true))
        state.chooseSort(by: .name)
        #expect(!state.sort.ascending)
        #expect(heard() == [.sort, .sort, .sort, .sort, .sort])
    }

    /// In column view Finder lists Recents by name, like any other place (seen side by side, 2026-11-25):
    /// Recents' own order is for the list and the icons.
    @Test func inColumnViewRecentsIsListedLikeAnyOtherPlace() {
        let (state, _, _) = makeState()
        state.go(to: .recents, as: .explicit)
        state.setViewStyle(.list)
        #expect(state.sort.key == .dateLastOpened)
        state.setViewStyle(.column)
        #expect(state.sort == state.placeSort)
        #expect(state.sort.key == .name)
        // A sort chosen there is the folders' sort.
        state.chooseSort(by: .kind)
        #expect(state.placeSort.key == .kind)
        #expect(state.recentsSort.key == .dateLastOpened)
        state.setViewStyle(.icon)
        #expect(state.sort.key == .dateLastOpened)
    }

    /// Finder lists Recents by the date each file was last opened, newest first, whatever folders are sorted
    /// by; a sort picked in Recents stays Recents' own.
    @Test func recentsHasAnOrderOfItsOwn() {
        let (state, _, heard) = makeState()
        // In list (and icon) view; column view lists Recents by name (next test).
        state.setViewStyle(.list)
        state.setSort(SortRule(key: .size, ascending: false, foldersFirst: true))
        let folderSort = state.sort
        state.go(to: .recents, as: .explicit)
        #expect(state.sort == SortRule(key: .dateLastOpened, ascending: false, foldersFirst: false))
        #expect(state.placeSort == folderSort)

        // A sort chosen there changes Recents only.
        state.chooseSort(by: .name)
        #expect(state.sort.key == .name)
        #expect(state.recentsSort.key == .name)
        #expect(state.placeSort == folderSort)
        state.go(to: .folder(URL(fileURLWithPath: "/elsewhere", isDirectory: true)), as: .explicit)
        #expect(state.sort == folderSort)
        // And comes back with Recents.
        state.go(to: .recents, as: .explicit)
        #expect(state.sort.key == .name)

        // "Keep folders on top" is about folders: it changes their order, also while Recents is shown,
        // and then says nothing (what is shown did not change).
        let before = heard().count
        state.setFoldersFirst(false)
        #expect(state.placeSort.foldersFirst == false)
        #expect(state.recentsSort.key == .name)
        #expect(heard().count == before)
    }
}
