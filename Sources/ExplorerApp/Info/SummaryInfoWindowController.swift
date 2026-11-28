import AppKit
import ExplorerCore

/// What several items come to together: how many they are, what they are, and their sizes added up.
nonisolated struct InfoSummary: Equatable, Sendable {
    /// How many items were asked about.
    var count = 0
    /// The sizes of everything added up (the files of folders too), in bytes and as taken on disk. Nil
    /// until measured.
    var size: Int64?
    var onDisk: Int64?
    /// How many of the items are folders, applications and other packages, and plain files.
    var folders = 0
    var applications = 0
    var documents = 0
    /// "Where", when every item is in the same folder.
    var place: String?

    /// Finder's words for what the items are: "3 documents", "2 folders", or each kind with its number.
    var kinds: String {
        func words(_ count: Int, _ one: String, _ several: String) -> String? {
            count == 0 ? nil : "\(count) \(count == 1 ? one : several)"
        }
        let parts = [words(documents, "document", "documents"), words(folders, "folder", "folders"),
                     words(applications, "application", "applications")].compactMap { $0 }
        return parts.isEmpty ? "--" : parts.joined(separator: ", ")
    }

    /// What can be said without reading file contents: how many, what kinds, where.
    static func outline(of urls: [URL]) -> InfoSummary {
        var summary = InfoSummary()
        summary.count = urls.count
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isApplicationKey]
        for url in urls {
            let values = try? url.resourceValues(forKeys: keys)
            if values?.isApplication == true {
                summary.applications += 1
            } else if values?.isDirectory == true, values?.isPackage != true {
                summary.folders += 1
            } else {
                summary.documents += 1
            }
        }
        let parents = Set(urls.map { $0.deletingLastPathComponent().standardizedFileURL.path })
        if parents.count == 1, let first = urls.first { summary.place = InfoReader.place(of: first) }
        return summary
    }

    /// Adds up the sizes of everything, folders' files included. Reads the disk file by file: call it off
    /// the main thread. Nil when `stop` said to stop.
    static func sizes(of urls: [URL], stop: () -> Bool) -> (size: Int64, onDisk: Int64)? {
        var size: Int64 = 0
        var onDisk: Int64 = 0
        for url in urls {
            if stop() { return nil }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .totalFileSizeKey, .fileSizeKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey])
            if values?.isDirectory == true {
                guard let measured = InfoReader.measure(url, stop: stop) else { return nil }
                size += measured.size
                onDisk += measured.onDisk
            } else {
                size += Int64(values?.totalFileSize ?? values?.fileSize ?? 0)
                onDisk += Int64(values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? 0)
            }
        }
        return (size, onDisk)
    }
}

/// Finder's "Multiple Item Info" window: one window about a whole selection (File > Get Summary Info,
/// Control-Command-I; and what Get Info shows for more than ten items). It says how many items there are,
/// what they are, where they are when they share a folder, and their sizes added up, which are worked out
/// off the main thread while the window already shows.
final class SummaryInfoWindowController: NSWindowController, NSWindowDelegate {
    private let services: AppServices
    private(set) var urls: [URL]
    private(set) var summary = InfoSummary()
    let countLabel = NSTextField(labelWithString: "")
    let sizeLabel = NSTextField(labelWithString: "")
    let rows = InfoRowsView()
    var onClose: ((SummaryInfoWindowController) -> Void)?
    /// The adding-up under way; tests wait for it.
    private(set) var measuring: Task<Void, Never>?
    private var generation = 0

    init(urls: [URL], services: AppServices) {
        self.urls = urls
        self.services = services
        let window = ExplorerWindow(contentRect: NSRect(x: 0, y: 0, width: InfoWindowController.Metrics.width, height: 150),
                                    styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.title = "Multiple Item Info"
        super.init(window: window)
        window.delegate = self
        build()
        show(urls)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private func build() {
        countLabel.font = .boldSystemFont(ofSize: 13)
        sizeLabel.font = .systemFont(ofSize: 11)
        sizeLabel.textColor = .secondaryLabelColor
        let content = FlippedView(frame: NSRect(x: 0, y: 0, width: InfoWindowController.Metrics.width, height: 150))
        countLabel.frame = NSRect(x: 16, y: 14, width: content.bounds.width - 32, height: 18)
        sizeLabel.frame = NSRect(x: 16, y: 34, width: content.bounds.width - 32, height: 16)
        rows.frame = NSRect(x: 0, y: 64, width: content.bounds.width, height: 80)
        content.addSubview(countLabel)
        content.addSubview(sizeLabel)
        content.addSubview(rows)
        window?.contentView = content
    }

    /// Shows a selection (the inspector hands over each new one): what can be said at once, then the sizes.
    func show(_ urls: [URL]) {
        self.urls = urls
        generation += 1
        let token = generation
        measuring?.cancel()
        summary = InfoSummary()
        summary.count = urls.count
        render()
        measuring = Task { [weak self] in
            let outline = await Task.detached { InfoSummary.outline(of: urls) }.value
            guard let self, self.generation == token else { return }
            self.summary = outline
            self.render()
            let sizes = await BackgroundWork.run(stoppable: { cancelled in InfoSummary.sizes(of: urls, stop: { cancelled.isSet }) })
            guard self.generation == token, let sizes else { return }
            self.summary.size = sizes.size
            self.summary.onDisk = sizes.onDisk
            self.render()
        }
    }

    /// Finder's lines for a selection.
    static func lines(_ summary: InfoSummary) -> [InfoRowsView.Line] {
        var lines = [InfoRowsView.Line(caption: "Kind", value: summary.kinds)]
        var size = "Calculating…"
        if let bytes = summary.size {
            size = InfoReader.bytes(bytes)
            if let onDisk = summary.onDisk { size += " (" + InfoReader.size(onDisk) + " on disk)" }
        }
        lines.append(InfoRowsView.Line(caption: "Size", value: size, isDim: true))
        if let place = summary.place { lines.append(InfoRowsView.Line(caption: "Where", value: place)) }
        return lines
    }

    private func render() {
        let number = NumberFormatter.localizedString(from: NSNumber(value: summary.count), number: .decimal)
        countLabel.stringValue = summary.count == 1 ? "1 item" : "\(number) items"
        sizeLabel.stringValue = summary.size.map { InfoReader.size($0) } ?? "Calculating size…"
        rows.show(Self.lines(summary))
        guard let window, let content = window.contentView else { return }
        rows.frame = NSRect(x: 0, y: 64, width: content.bounds.width, height: rows.height)
        let height = 64 + rows.height + 16
        let top = window.frame.maxY
        window.setContentSize(NSSize(width: InfoWindowController.Metrics.width, height: height))
        window.setFrameTopLeftPoint(NSPoint(x: window.frame.minX, y: top))
    }

    func windowWillClose(_ notification: Notification) {
        generation += 1
        measuring?.cancel()
        onClose?(self)
    }
}
