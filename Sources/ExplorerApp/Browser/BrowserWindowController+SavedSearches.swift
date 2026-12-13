import AppKit
import ExplorerCore
import ExplorerSearch

extension BrowserWindowController {
    /// File > New Smart Folder: a new window with an empty search on This Mac and the scope bar, where
    /// criteria rows are added with "+" and the search is kept with Save.
    @objc public func newSmartFolder(_ sender: Any?) {
        show([.search("", .thisMac)], in: .newWindow)
    }

    /// File > Show Search Criteria, while a smart folder is shown (Finder has it in the smart folder's
    /// action menu): the smart folder becomes a search that can be changed. Where it looks goes to the
    /// scope bar, and what it looks for to the rows under it, as one Raw Query row holding the file's own
    /// query (the rows Finder wrote into the file are in a form of Finder's own, and are not read). Rows
    /// can be added, and Save keeps the result as a smart folder under a name of its own; the file that
    /// was opened is not changed.
    @objc public func showSearchCriteria(_ sender: Any?) {
        guard case .savedSearch(let file) = state.location else { return }
        searchCriteriaLoad = Task { [weak self] in
            let saved = await Task.detached { try? SavedSearch(contentsOf: file) }.value
            guard let self, case .savedSearch(let shown) = self.state.location, shown == file else { return }
            guard let saved else {
                self.services.feedback.errorSound()
                return
            }
            let (area, origin) = Self.searchArea(for: saved)
            var rows: [SearchCriterion] = saved.isPlaceholder ? [] : [.rawQuery(saved.rawQuery)]
            // Finder's two options, as its rows say them: both off is "System files are included".
            if !saved.userFilesOnly {
                rows.append(.systemFiles(true))
            } else if !saved.finderFilesOnly {
                rows.append(.spotlightItems(true))
            }
            self.searchOrigin = origin
            self.state.go(to: .search("", area, rows.isEmpty ? nil : SearchCriterion.all(rows).filter()), as: .explicit)
        }
    }

    /// Where a smart folder looks, in the scope bar's terms, and the folder to offer beside "This Mac":
    /// the whole Mac (also when the file names no place), the connected servers, or the folders it lists
    /// (one: that folder; several: those places).
    nonisolated static func searchArea(for saved: SavedSearch) -> (area: SearchArea, origin: URL?) {
        let origin = saved.currentFolderPaths.first.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let paths = saved.scopes.filter { $0.hasPrefix("/") }
        if !paths.isEmpty, paths.count == saved.scopes.count {
            let folders = paths.map { URL(fileURLWithPath: $0, isDirectory: true) }
            return folders.count == 1 ? (.folder(folders[0]), folders[0]) : (.places(folders), origin)
        }
        if saved.scopes.contains(SpotlightScope.network) || saved.scopes.contains(SpotlightScope.networkIndexed) {
            return (.network, origin)
        }
        return (.thisMac, origin)
    }

    /// Save, in the scope bar: the search as a smart folder (a `.savedSearch` file in Saved Searches, in
    /// the Library folder), under a name the user gives. Finder opens such files too. A file of that name
    /// is never replaced: the user is asked for another name.
    func saveSearch() {
        // (A search by meaning has no Spotlight query for a smart folder to hold.)
        guard case .search(let words, let area, let filter, .spotlight) = state.location,
              let request = LiveSources.searchRequest(text: words, area: area, filter: filter),
              let folder = services.savedSearchesFolder else {
            services.feedback.errorSound()
            return
        }
        let field = NSTextField(string: PlaceTitle.name(of: state.location))
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        field.setAccessibilityLabel("Name")
        let alert = NSAlert()
        alert.messageText = "Save this search as a smart folder"
        alert.informativeText = "It goes in Saved Searches, in your Library folder. Finder opens it too."
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        // Finder's "Add To Sidebar" box, ticked as Finder's is: the smart folder becomes a favourite (where
        // Finder's list can be changed; the first time that is asked about once).
        let canAddToSidebar = sidebar.canAddFavorites
        if canAddToSidebar {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Add To Sidebar"
            alert.suppressionButton?.state = .on
        }
        let saved = SavedSearch.make(query: request.rawQuery, scopes: request.scopes, typedText: words,
                                     startedIn: searchStartFolder()?.path,
                                     includesSystemFiles: filter?.includesSystemFiles ?? false,
                                     includesSpotlightItems: filter?.includesSpotlightItems ?? false)
        Task { [weak self] in
            guard let self else { return }
            guard await self.services.windows.ask(alert, in: self.window) == .alertFirstButtonReturn else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            // Finder's rules for a typed name (a "/" is a ":" on disk), with room for the extension.
            guard FileNames.refusal(of: name + ".savedSearch", showsHiddenFiles: false) == nil else {
                await self.tell(SavedSearchMessages.badName(name))
                return
            }
            let target = folder.appendingPathComponent(FileNames.onDisk(name) + ".savedSearch", isDirectory: false)
            let outcome = await Task.detached { Self.write(saved, to: target) }.value
            switch outcome {
            case .written:
                if canAddToSidebar, alert.suppressionButton?.state == .on { self.sidebar.addFavorites([target]) }
            case .exists: await self.tell(SavedSearchMessages.exists(name))
            case .failed(let reason): await self.tell(SavedSearchMessages.failed(name, reason))
            }
        }
    }

    /// "Other…" in a criteria row: the list of every attribute a row can be about. The one chosen becomes
    /// the row's and stays in the pop-up; the boxes ticked "In Menu" stay there too.
    func chooseSearchAttribute(forRow row: Int) {
        Task { [weak self] in
            guard let self else { return }
            let all = SearchAttributeList.everything(schema: await self.services.searchAttributes())
            let editor = self.scopeBar.criteria
            let list = AttributeListView(attributes: all, inMenu: editor.menuAttributes.map(\.name))
            let answer = await self.services.windows.ask(SearchAttributeChooser.alert(with: list), in: self.window)
            guard answer == .alertFirstButtonReturn else {
                editor.cancelOther(row: row)
                return
            }
            editor.adoptMenu(ticked: list.inMenu, from: all)
            if let chosen = list.selected {
                editor.useAttribute(chosen, forRow: row)
            } else {
                editor.cancelOther(row: row)
            }
        }
    }

    enum SaveOutcome: Sendable {
        case written
        case exists
        case failed(String)
    }

    /// Writes the file, making the folder when there is none; never over a file that is there.
    nonisolated static func write(_ saved: SavedSearch, to target: URL) -> SaveOutcome {
        do {
            let data = try saved.data()
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: target.path) { return .exists }
            try data.write(to: target, options: .withoutOverwriting)
            return .written
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            return .exists
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}

enum SavedSearchMessages {
    static func badName(_ name: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = name.isEmpty ? "The search needs a name." : "The name “\(name)” can't be used."
        alert.informativeText = "Try a name without “:” that does not start with a dot."
        return alert
    }

    static func exists(_ name: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "A saved search named “\(name)” already exists."
        alert.informativeText = "Save the search again under another name."
        return alert
    }

    static func failed(_ name: String, _ reason: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "The search “\(name)” couldn't be saved."
        alert.informativeText = reason
        return alert
    }
}
