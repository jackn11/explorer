import AppKit
import ExplorerCore
import ExplorerSystem

/// Handing the selected item to another app's Open dialog, and sending another app's Save dialog to a folder.
///
/// The dialog an app puts up for choosing a file is macOS's own and cannot be replaced (`OpenDialogs.swift`
/// in ExplorerSystem has the reasons). So the file is chosen here instead: while the other app's dialog is
/// waiting, the item is selected in Explorer and Command-Return sends the dialog to it and presses its
/// button, as if it had been picked there.
extension BrowserWindowController {
    /// File > Send to Open or Save Dialog (Command-Return).
    @objc public func sendSelectionToOpenDialog(_ sender: Any?) {
        Task { await handSelectionToOpenDialog() }
    }

    /// The whole of the command; returns when it is over.
    ///
    /// An Open dialog gets the one selected item and has its button pressed. A Save dialog is sent to a
    /// folder and left there for the name and the button: the selected folder, or the folder the selected
    /// file is in, or with nothing selected the folder the window shows.
    func handSelectionToOpenDialog() async {
        let selected = content.selectedItems
        guard selected.count <= 1 else {
            services.feedback.errorSound()
            return
        }
        let dialogs = services.openDialogs
        guard dialogs.isAllowed() else {
            let alert = NSAlert()
            alert.messageText = "Explorer needs your permission to work other apps' Open and Save dialogs"
            alert.informativeText = "In System Settings > Privacy & Security > Accessibility, turn on Explorer. "
                + "Then select the file again and press Command-Return."
            alert.addButton(withTitle: "Ask for Permission")
            alert.addButton(withTitle: "Cancel")
            if await services.windows.ask(alert, in: window) == .alertFirstButtonReturn {
                dialogs.askToBeAllowed()
            }
            return
        }
        guard let dialog = await dialogs.waitingDialog() else {
            await tell("No app is waiting for a file",
                       "Start the upload in the other app first (or its File > Open, or its Save or Export). When its dialog is "
                           + "showing, come back here, select the file or go to the folder, and press Command-Return.")
            return
        }
        let target: URL
        if dialog.isSaveDialog {
            if let item = selected.first {
                target = item.isFolder ? item.url : item.url.deletingLastPathComponent()
            } else if let folder = location.folderURL {
                target = folder
            } else {
                services.feedback.errorSound()
                return
            }
        } else if let item = selected.first {
            target = item.url
        } else {
            services.feedback.errorSound()
            return
        }
        guard let problem = await dialogs.give(target, to: dialog) else { return }
        // The other app is in front by now: Explorer comes back to say what happened.
        services.windows.activateApp()
        let (message, details) = Self.wording(for: problem, dialog: dialog)
        await tell(message, details)
    }

    private func tell(_ message: String, _ details: String) async {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = details
        alert.addButton(withTitle: "OK")
        _ = await services.windows.ask(alert, in: window)
    }

    /// What is said when the hand-off did not go through.
    static func wording(for problem: OpenDialogHandOffError, dialog: WaitingOpenDialog) -> (message: String, details: String) {
        let app = dialog.applicationName
        let button = dialog.buttonTitle.isEmpty ? (dialog.isSaveDialog ? "Save" : "Open") : dialog.buttonTitle
        switch problem {
        case .notAllowed:
            return ("Explorer is not allowed to work other apps' dialogs",
                    "Turn on Explorer in System Settings > Privacy & Security > Accessibility.")
        case .noDialog:
            return ("\(app) is no longer waiting for a file", "Its Open dialog has gone. Nothing was chosen.")
        case .appNotReached:
            return ("\(app) could not be brought to the front", "Nothing was chosen. Its Open dialog is still waiting.")
        case .goToFolderDidNotOpen:
            return ("\(app)'s dialog did not take the path",
                    "Its Go to Folder field did not come up, so nothing was chosen. The dialog is still waiting.")
        case .pathNotTaken:
            return ("\(app)'s dialog could not go to the item", "Nothing was chosen. The dialog is still waiting.")
        case .notAccepted:
            return ("\(app)'s dialog does not take this item",
                    "Its \u{201C}\(button)\u{201D} button stayed off, so the dialog may only take other kinds of items. "
                        + "It is showing the item's folder and is still waiting.")
        }
    }
}
