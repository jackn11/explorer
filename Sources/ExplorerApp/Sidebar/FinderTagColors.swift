import AppKit
import ExplorerCore
import ExplorerSystem

/// The colour of each tag, from Finder's tag list.
///
/// A file carries only the names of its tags; the colour that goes with a name is in Finder's list (Finder
/// Settings > Tags). Answered from the list as last read, without touching the disk. A name the list does
/// not hold falls back to the seven standard colour names (a file tagged "Red" on another Mac is red here
/// too, as in Finder).
public final class FinderTagColors: TagColorProviding {
    private let content: any SidebarContentProviding
    /// The standard names for label numbers 1 to 7: the system's (localized) and Finder's English ones.
    private let standardNumbers: [String: Int]
    /// Name to label number for every tag of Finder's list; rebuilt when the list changes.
    private var listed: [String: Int] = [:]

    /// Finder's own English names for the label numbers (its `TG_COLOR_1` to `TG_COLOR_7` strings).
    static let englishNames = ["Gray", "Green", "Purple", "Blue", "Yellow", "Red", "Orange"]

    /// - Parameters:
    ///   - content: the sidebar's contents (the app's `SidebarModel`), which hold Finder's tag list.
    ///   - standardLabels: the system's names for the colour labels, by label number, with "None" at 0
    ///     (`NSWorkspace.shared.fileLabels`).
    public init(content: any SidebarContentProviding, standardLabels: [String] = NSWorkspace.shared.fileLabels) {
        self.content = content
        var numbers: [String: Int] = [:]
        for (index, name) in Self.englishNames.enumerated() {
            numbers[name] = index + 1
        }
        for (number, name) in standardLabels.enumerated() where (1...7).contains(number) && !name.isEmpty {
            numbers[name] = number
        }
        standardNumbers = numbers
        rebuild()
        content.observe(self) { [weak self] in
            self?.rebuild()
        }
    }

    /// Finder's label number for a tag name: 0 no colour, 1 grey, 2 green, 3 purple, 4 blue, 5 yellow,
    /// 6 red, 7 orange.
    public func labelNumber(forTag name: String) -> Int {
        listed[name] ?? standardNumbers[name] ?? 0
    }

    /// Every tag of the user's, in Finder's order.
    public var tagNames: [String] { content.allTags.map(\.name) }

    private func rebuild() {
        var numbers: [String: Int] = [:]
        // The tags the sidebar shows are known as soon as the sidebar is; the whole list follows.
        for item in content.snapshot.section(.tags)?.items ?? [] {
            if case .tag(let name, let colorIndex) = item.kind {
                numbers[name] = colorIndex
            }
        }
        for tag in content.allTags {
            numbers[tag.name] = tag.colorIndex
        }
        listed = numbers
    }
}
