import ExplorerCore
import Foundation
import Testing
@testable import ExplorerApp

@Suite struct NavigationHistoryTests {
    private func place(_ name: String) -> Location { .folder(URL(fileURLWithPath: "/fixtures/" + name, isDirectory: true)) }

    @Test func visitingAddsBackStepsAndDropsForward() {
        var history = NavigationHistory(place("a"))
        #expect(!history.canGoBack && !history.canGoForward)
        history.visit(place("b"))
        history.visit(place("c"))
        #expect(history.current.location == place("c"))
        #expect(history.backList.map(\.location) == [place("b"), place("a")])
        #expect(history.goBack()?.location == place("b"))
        #expect(history.forward.map(\.location) == [place("c")])
        history.visit(place("d"))
        #expect(!history.canGoForward)
        #expect(history.backList.map(\.location) == [place("b"), place("a")])
    }

    @Test func visitingThePlaceShownChangesNothing() {
        var history = NavigationHistory(place("a"))
        history.visit(place("a"))
        #expect(!history.canGoBack)
    }

    @Test func backAndForwardBringTheSelectionBack() {
        var history = NavigationHistory(place("a"))
        let picked = [URL(fileURLWithPath: "/fixtures/a/one.txt")]
        history.rememberSelection(picked)
        history.visit(place("b"))
        #expect(history.goBack()?.selection == picked)
        #expect(history.goForward()?.location == place("b"))
        #expect(history.goForward() == nil)
    }

    @Test func jumpMovesSeveralStepsAndStopsAtTheEnd() {
        var history = NavigationHistory(place("a"))
        for name in ["b", "c", "d"] { history.visit(place(name)) }
        #expect(history.jump(by: -2)?.location == place("b"))
        #expect(history.jump(by: 5)?.location == place("d"))
        #expect(history.jump(by: 1) == nil)
        #expect(history.jump(by: -10)?.location == place("a"))
    }

    @Test func replacingTheCurrentPlaceAddsNoStep() {
        var history = NavigationHistory(place("a"))
        history.visit(place("b"))
        history.replaceCurrent(place("b renamed"))
        #expect(history.current.location == place("b renamed"))
        #expect(history.backList.map(\.location) == [place("a")])
    }

    @Test func theMenuListsRunFromTheNearestPlaceOutwards() {
        var history = NavigationHistory(place("a"))
        for name in ["b", "c", "d", "e"] { history.visit(place(name)) }
        history.jump(by: -2)
        #expect(history.current.location == place("c"))
        #expect(history.backList.map(\.location) == [place("b"), place("a")])
        #expect(history.forwardList.map(\.location) == [place("d"), place("e")])
    }

    @Test func retreatTakesBackTheLastVisit() {
        var history = NavigationHistory(place("a"))
        history.rememberSelection([URL(fileURLWithPath: "/fixtures/a/one.txt")])
        history.visit(place("b"))
        #expect(history.retreat()?.location == place("a"))
        #expect(history.current.selection.map(\.path) == ["/fixtures/a/one.txt"])
        #expect(!history.canGoBack && !history.canGoForward)
        #expect(history.retreat() == nil)
        #expect(history.current.location == place("a"))
    }

    @Test func aHistoryPutBackTogetherKeepsItsOrderAndTheLimit() {
        let entries = (0..<(NavigationHistory.limit + 5)).map { NavigationHistory.Entry(location: place(String($0))) }
        let history = NavigationHistory(back: entries, current: NavigationHistory.Entry(location: place("now")),
                                        forward: [NavigationHistory.Entry(location: place("next"))])
        #expect(history.back.count == NavigationHistory.limit)
        #expect(history.back.first?.location == place("5"))          // the farthest five are dropped
        #expect(history.backList.first?.location == place(String(NavigationHistory.limit + 4)))
        #expect(history.current.location == place("now"))
        #expect(history.forwardList.map(\.location) == [place("next")])
    }

    @Test func backRemembersAtMostTheLimit() {
        var history = NavigationHistory(place("0"))
        for index in 1...(NavigationHistory.limit + 20) { history.visit(place(String(index))) }
        #expect(history.back.count == NavigationHistory.limit)
        #expect(history.back.first?.location == place("20"))
    }
}
