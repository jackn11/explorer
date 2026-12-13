# How Explorer is built

Explorer is a Swift package (Swift 6 language mode, for macOS 26 and later) with one dependency:
[Sparkle](https://sparkle-project.org), which installs updates and is used only by
`Sources/ExplorerApp/Services/Updates.swift`. `scripts/build-app.sh` turns its executable into an app bundle;
everything else is plain `swift build` and `swift test`.

## Modules

Each may use only the ones above it:

| module | what it holds |
|---|---|
| `ExplorerCore` | The model (items, places, sorting, grouping), paths, folder listing and watching (`DirectorySource`, `DirectoryWatcher`), and the file operations with their undo (`FileOperations`, `CopyEngine`). No UI. |
| `ExplorerSystem` | What is read from or handed to macOS and Finder: Finder's settings and sidebar lists, volumes, the network, Open and Save dialogs, the search by meaning (`SemanticIndex`, the document readers, the transcripts of films and recordings). The deprecated LSSharedFileList calls live behind the C target `CSharedFileList`. |
| `ExplorerSearch` | The Spotlight engine (`MDQuery`) and Finder's query strings: typed keywords, criteria, saved searches. |
| `ExplorerApp` | The AppKit UI, as a library so that tests drive it in-process. Main-actor by default. One window is SwiftUI: Settings, drawn by the system's grouped form so that it looks as System Settings does on whichever macOS it runs (`SettingsWindowController`). |
| `Explorer` | The executable: an entry point only. |

## Rules the code keeps

- **Apple's controls, as Finder uses them.** Column view is a strip of view-based tables, the list an
  outline view, the sidebar Finder's own lists read through LSSharedFileList, search the same Spotlight
  queries Finder's search box makes. Words, order, shortcuts and behaviour follow Finder's.
- **No private API.** The build checks the symbols the binary imports and refuses undeclared ones.
- **Nothing blocks the main thread on the disk.** Every system API that calls back on a thread of its own
  (FSEvents, MDQuery, thumbnails, copyfile, NetFS, unmounting) is wrapped below `ExplorerApp` and offered
  to it as async functions, streams or main-actor callbacks. `ExplorerApp` never hands a closure to such an
  API: a main-actor closure called from another thread traps at run time in Swift 6.
- **One gateway to the outside.** In `ExplorerApp`, everything that reaches beyond the app's own views
  goes through `AppServices` (`Sources/ExplorerApp/Services`): sounds, the clipboard, other apps, windows
  and dialogs put on screen, stored settings. `scripts/check-sources.sh` fails the build otherwise, and the
  tests replace every service with a silent stand-in.
- **Errors are values.** No `try!`, no force unwraps on what comes from the disk, the system or the user.

## Tests

`swift test` runs more than a thousand tests with Swift Testing. The UI tests build real windows from a `TestWorld`
(`Tests/ExplorerAppTests/Support/TestDoubles.swift`: recorders for sounds, other apps, windows and
dialogs; a private clipboard; settings kept in memory; stand-in item sources and icons) and show them
through `HiddenWindows`, outside every display or behind the desktop picture, never with the keyboard.
Files a test needs are made in a scratch folder named `explorer-tests-<uuid>` and removed. Picture tests
save what the windows look like when `EXPLORER_SNAPSHOT_DIR` is set (`scripts/uitest.sh`).

Two things a test of a view cannot prove: that a click reaches the view in the real window (a view in a
toolbar that is not opaque lets the window take the press for a drag), and that a key reaches it (a file
view takes Option with a letter for a name being typed). For those, ask the window what a point lands on,
and take keys that must work everywhere in `ExplorerWindow.keyCommand`.

## Search by meaning

Documents in the indexed folders are read by kind (`DocumentText`), cut into passages, and each passage,
with the folders and the file's name in front of it, is turned into a vector by a model on the Mac
(`CoreMLTextEmbedding` for an open model converted for Core ML, `AppleTextEmbedding` otherwise). A search
turns the words typed into a vector the same way and lists the files whose passages lie closest, files
named by what was typed first. Films and recordings are transcribed by Apple's on-device speech model
(`AppleMediaTranscriber`) in the background, and their transcripts are read like documents. The service
(`LiveSemanticSearch`) watches the folders and keeps the index up to date, reading only what changed.

What is typed in the search field is looked for one of two ways (`SearchKind`): by Spotlight, or by meaning.
The bar under the toolbar chooses between them while a search is shown, the toolbar's button beside the
search field switches as well, and the choice is kept for the searches that follow
(`BrowserSettings.searchKind`). A search by meaning is a place like any typed search (`Location.search` of
the kind `.semantic`), so it is shown in the window's own views. Its items come from `SemanticSource`: the
index's closest files in the scope searched, each carrying its place among them (`FileItem.rank`), which
the views sort by until another order is chosen (`SortKey.relevance`, remembered apart from Spotlight's
searches in `ViewMemory`). The source looks again when the index holds something new, and says when it has
listed its matches (`SemanticSource.didList`), which is how the bar knows that even the best one is far
from what was asked.
Every reader has a limit to what it takes of one file. Rich text and Word files go to AppKit's readers, each
named by what the file's first bytes are and none over 64 MB (`DocumentText.richText`); a web page under any
name, a page Safari saved among them, is read as text, with nothing in it run, drawn or fetched.

The open model is kept as one function to each length a passage is padded to, with every shape fixed and
its attention written out (`scripts/semantic/convert.py`): in that make it runs on the neural engine, where
a passage costs the processor next to nothing. A question is read on the processor, so that a search never
waits for the neural engine. A Mac that holds the model's earlier make (one function for all lengths, read
on the processor) reads with it until the newer one has been fetched behind everything else
(`SemanticModelFetching.betters`), and then takes its index up with that: the two give the same vectors.

Reading is work nobody waits at the screen for, and is done that way (`SemanticIndex.Pace`): on a queue of
utility priority; with every worker only while a build someone asked for is on its way (a search asks for
one when it finds the index empty), with one when the index brings itself up to date; with one that rests as long as it
worked while the Mac saves power or runs hot; and not at all when it has to cool down. What a build has read
is kept on the disk while it runs (after a minute, then at growing intervals), and what it did not get to
stays in the index as it was. Nothing is read while Explorer holds more memory than a quarter of the Mac's
(`SemanticIndex.mostHeld`). A change in the folders is worth a look only when the index could read it
(`TreeWatcher.matters`): not inside a folder
that tools fill, not a file of a kind that is not read. Where the folders hold more than the index takes,
what people write and look at is chosen before source code and files of rows (`SemanticIndex.chosen`); source
code gives twenty passages at most, and a file that is one long run of packed code (`DocumentText.isPacked`)
its beginning alone.

A look goes through the folders once, an entry at a time (`DocumentText.walk`: a folder is read with
`readdir`, and a file is asked about only when its name is a document's), and keeps no more of what it passes
than the index could take (`SemanticIndex.Gathered`): what a look holds does not grow with the number of
files under the folders. Where going through them takes long (millions of files), the looks the index takes
by itself leave twenty times that long between them (`LiveSemanticSearch.restBeforeLook`); a build someone
asked for is never held back.

What the index holds lies on the disk, and nothing of a passage is held in memory (`SemanticStore.swift`).
The passages' vectors (16 bits a number), how each passage starts, the pictures' vectors and the files' rare
words are rows of four files that only grow at their end (`GrowingFile`); a ledger (`IndexLedger`) says which
model read them and where each file's rows lie, and is the one part written whole, in one step, after the
rows it names are on the disk. A file that is read has its rows added at the end and is searched from that
moment; what the index held of it before is no longer pointed at, and when such leftovers are more than half
of a file the four are written anew without them (`SemanticIndex.tidy`). A search reads the vectors a block
at a time, on several cores when there are many (`HalfRows.closeness`). So what Explorer holds does not grow
with what has been read, bringing the index up to date costs what changed and never the whole of it, and a
start takes up the ledger and reads nothing else. An index kept the earlier way (index.json beside three
files of numbers, read whole into memory and written whole at every save) is taken up once and kept this way
from then on.

Pictures, a few frames of the most recent films, and the pages of a PDF that are scans also get a vector
from a second model that puts pictures and words in one space (`PictureEmbedding`; `CoreMLPictureEmbedding`
with its own tokenizer, `PairMergeTokenizer`), kept beside the passages' vectors; a search asks both and reads
a picture's score on the passages' scale. The service fetches that model (`SemanticModelDownload.pictures`)
when it was asked for in Settings (`SemanticSearchPictures`), or by itself when the disk has room to spare,
and hands it to the index while it runs (`SemanticIndex.use(pictures:)`). A fetch the connection cuts off
keeps what has come in a hidden file beside the models and the next one asks for the rest alone; the check
of the whole zip against its SHA-256 stands as before. A picture the model cannot read at the moment (the Mac
is saving power or running hot, or the model could not be run) is in the index by its words and is owed the
reading (`SemanticIndex.Held.owed`), which a later look gives it; a PDF read before there was a model is owed it too,
and then only its scanned pages are looked at, its words are not read again. Numbers, codes and words the text model cuts into pieces are
kept per file as they are written (`RareWords`), so that a file that holds the exact ones asked for stands
higher.
