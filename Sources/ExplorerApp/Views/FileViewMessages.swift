import AppKit
import ExplorerCore

/// The one line a file view shows in place of its rows when the place could not be listed.
public enum FileViewMessages {
    /// Why a place could not be listed, in plain words. For a folder that is missing or may not be read
    /// these are Finder's own sentences (its strings A14 and NE57).
    public static func text(for failure: ListingFailure) -> String {
        switch failure {
        case .notFound(let url):
            return "The folder “\(name(of: url))” can’t be found."
        case .notAFolder(let url):
            return "“\(name(of: url))” isn’t a folder."
        case .noPermission(let url):
            return "The folder “\(name(of: url))” can’t be opened because you don’t have permission to see its contents."
        case .other(let text):
            return text
        }
    }

    /// A folder's name as Finder shows it (":" in a name on disk is shown as "/").
    private static func name(of url: URL) -> String {
        let name = url.lastPathComponent
        return name.isEmpty ? "/" : name.replacingOccurrences(of: ":", with: "/")
    }

    /// A centred, grey, wrapping label for the line. Hidden until there is something to say.
    public static func makeLabel() -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: "")
        label.alignment = .center
        label.textColor = .secondaryLabelColor
        label.isSelectable = false
        label.isHidden = true
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    /// Puts the label in the middle of `view`, above its other subviews, never wider than the view.
    public static func install(_ label: NSTextField, in view: NSView) {
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            label.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -24),
        ])
    }

    /// Shows the line for a failed listing, or hides it for any other state.
    public static func show(_ state: ItemList.State, in label: NSTextField) {
        if case .failed(let failure) = state {
            label.stringValue = text(for: failure)
            label.isHidden = false
        } else {
            label.stringValue = ""
            label.isHidden = true
        }
    }
}
