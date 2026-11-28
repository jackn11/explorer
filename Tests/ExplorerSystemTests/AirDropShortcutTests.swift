import Foundation
import Testing
@testable import ExplorerSystem

/// Explorer's AirDrop shortcut, as a file. (Nothing here runs a shortcut or changes AirDrop.)
@Suite struct AirDropShortcutTests {
    @Test func theShortcutSetsAirDropReceivingFromTheTextItIsGiven() throws {
        let data = try ShortcutAirDropReceiving.workflow()
        let read = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let actions = try #require(read["WFWorkflowActions"] as? [[String: Any]])
        #expect(actions.map { $0["WFWorkflowActionIdentifier"] as? String } == ["is.workflow.actions.detect.text",
                                                                              "is.workflow.actions.setairdropreceiving"])
        // The text from the input is the state.
        let first = try #require(actions[0]["WFWorkflowActionParameters"] as? [String: Any])
        let second = try #require(actions[1]["WFWorkflowActionParameters"] as? [String: Any])
        let state = try #require(second["WFAirDropState"] as? [String: Any])
        let value = try #require(state["Value"] as? [String: Any])
        #expect(value["OutputUUID"] as? String == first["UUID"] as? String)
        #expect(value["Type"] as? String == "ActionOutput")
        #expect(read["WFWorkflowHasShortcutInputVariables"] as? Bool == true)
        #expect(ShortcutAirDropReceiving.shortcutName == "Explorer AirDrop Receiving")
    }

    @Test func eachChoiceHasItsSpellingsLikeliestFirst() {
        #expect(AirDropShortcut.values(for: .noOne).first == "Off")
        #expect(AirDropShortcut.values(for: .contactsOnly) == ["Contacts Only"])
        #expect(AirDropShortcut.values(for: .everyone).first == "Everyone")
        // Finder's words for the choices.
        #expect(AirDropReceiving.allCases.map(\.rawValue) == ["No One", "Contacts Only", "Everyone"])
    }
}
