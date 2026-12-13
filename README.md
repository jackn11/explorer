<p align="center"><img src="docs/images/icon.png" width="128" alt="Explorer's icon"></p>

# Explorer

The open source version of Finder for the Mac, so you can change anything about it.

**[Download Explorer](../../releases/latest/download/Explorer.dmg)** (macOS 26 or later, Apple silicon), then
follow [Easy install](#easy-install).

<p align="center"><img src="docs/images/1-columns.png" width="70%" alt="Explorer in column view"></p>

## What it does

Everything you use in Finder works the same way. What's different:

- **Open source.** Change anything about it.
- **Semantic Search.** Finds documents by what they are about, and pictures and videos by what they show,
  including text in pictures and speech in videos.
- **Filing.** Suggests a folder for each loose file in Downloads and on your Desktop. Nothing moves until
  you approve it. Pay as you go in the app, or use your own OpenAI or OpenRouter key.
- **A path you can type.** The folder's full path is at the bottom of the window: click it and type to go
  anywhere. Option-C copies the selected item's path.
- **Send to Open Dialog.** When another app asks for a file, select it in Explorer and press Command-Enter.
- **Return opens, F2 renames**, as in Windows. Settings can switch Return back to renaming, as in Finder.

<br>

<p align="center">Ask a question, find the file that answers it.</p>

<p align="center"><img src="docs/images/5-semantic-search.png" width="70%" alt="Semantic Search answering a question about a trip"></p>

<br>

<p align="center">Explorer suggests a folder for each loose file. You approve.</p>

<p align="center"><img src="docs/images/6-filing.png" width="70%" alt="Filing: suggested folders for the files in Downloads, waiting for review"></p>

<br>

<p align="center">Uploading a file? Select it in Explorer and press Command-Enter.</p>

<p align="center"><img src="docs/images/7-send-to-open-dialog.gif" width="70%" alt="Send to Open Dialog: a web page asks for a file, a picture is selected in Explorer, Command-Enter hands it to the page's Open dialog, and an arrow points from the picture to its row on the page"></p>

## Privacy

- Nothing about your files leaves your Mac unless you set up Filing ([details](#privacy-details)).
- Semantic Search runs on your Mac.

## Easy install

Explorer needs macOS 26 or later, on a Mac with Apple silicon.

1. [Download Explorer](../../releases/latest/download/Explorer.dmg) (the latest version).
2. Open it and drag **Explorer** into **Applications**.
3. Open Explorer. The app is not notarized by Apple, so the first time macOS refuses to open it: go to
   System Settings > Privacy & Security, click **Open Anyway** next to Explorer, and confirm.

On first launch Explorer asks for [Full Disk Access](#permissions) and whether to be your
[default file viewer](#making-explorer-the-file-viewer). **Not Now** is fine for both.

## Details

### What works as in Finder

Column, list, icon and gallery views, the sidebar, Spotlight search, Quick Look, the preview pane, Get Info,
tags, and copying, moving and Move to Trash with Put Back and undo.

Where Finder keeps something (its sidebar, its settings, its searches, its tags), Explorer reads Finder's
own, so both stay in step.

### Permissions

Explorer asks for what a feature needs, when it first needs it:

- **Full Disk Access** (System Settings > Privacy & Security), to show every folder as Finder does.
  Explorer explains this the first time it runs; without it macOS asks folder by folder.
- **Automation: Finder**, for Move to Trash. Explorer asks Finder to do it, which is what makes Put Back
  work for every item.
- **Accessibility**, for Send to Open Dialog only: it is how Explorer works another app's Open or Save
  dialog.
- **Local Network**, for the Network page only.

### Semantic Search

Type in the search field as always and choose **Semantic** in the bar under the toolbar, or click the
button right of the search field: the files found are listed in the same views as any search, the best
match first. **Spotlight**, in the same bar, searches as Finder does. The choice is kept for the searches
that follow, and Semantic Search in the sidebar starts one.

It reads your Documents, Desktop and Downloads folders, or the folders you choose with the **Folders…**
button in that bar, the files you opened or changed most recently first.
It reads in the background, on the Neural Engine, so it takes little of the processor, and more gently
still in Low Power Mode. It takes up to 20,000 files; where the folders hold more, documents, pictures and
videos are chosen before source code and data files.

The first time it is used, Explorer downloads its search model once (about 200 MB): Snowflake's
[arctic-embed-m v1.5](https://huggingface.co/Snowflake/snowflake-arctic-embed-m-v1.5) (Apache License 2.0),
converted for Apple's Core ML ([scripts/semantic/README.md](scripts/semantic/README.md)). Everything then
runs on your Mac and nothing is sent anywhere. Until the model is in, or if it can't be downloaded, Apple's
own language model is used, which finds far less.

Pictures and videos are found by what they show, and so are the scanned pages of a PDF, with a second
model: the text and picture parts of Google's
[EmbeddingGemma 2](https://huggingface.co/google/embeddinggemma-2) (Apache License 2.0), in
[FluidInference's conversion](https://huggingface.co/FluidInference/embeddinggemma-2-coreml) for Core ML. It is
a 660 MB download and takes about 870 MB on the disk, so Explorer fetches it by itself only when the disk has
more than 10 GB free, and not over a phone's hotspot or in Low Data Mode: there it waits for another
connection. A download the connection cuts off goes on where it stopped. **Find pictures and videos by
what's in them** in Explorer > Settings… turns it on or off: on, the model is fetched at once over whatever
connection there is; off, it is taken off the disk again and pictures are found by the words in them. While
the model is on its way, Settings shows how far the download is, and **Download Now** when it is waiting for
another connection.

The models, the index and the transcripts are kept in `~/Library/Application Support/Explorer`.

### Filing

Filing is in the sidebar. **Suggest Places** asks a language model where the loose files and folders in
Downloads and on your Desktop belong, in a folder you already have or in a new one. Its suggestions wait under
**To Review**, grouped by folder and about twenty at a time: untick what you disagree with, give a group
another folder, send a file to the Trash with the button at the end of its row, then file the rest in one
step. Nothing moves before that. What the model would leave where it is waits under **Leave Where They Are**,
where the sparkles button on a file's row asks again about that file alone, for another place. A suggestion
you unticked is not made again, and nothing is ever suggested into a git repository. Undo puts a filing's
suggestions back as they were. **History** lists every change, and Put Back returns any of them to where it
was; what you put back waits under Leave Where They Are.

Asking a model costs a little each time. The first time, you choose one of two ways to pay:

- **Explorer Credit:** buy $5, $10 or $20 in the app, by card. Requests use it at 1.5 times what the
  model's provider charges.
- **Your own key** for OpenAI or OpenRouter, which Explorer keeps in your Keychain. Filing 100 files costs
  about 10¢ with OpenAI's gpt-6.2-sol. Another server that speaks OpenAI's API can be entered too, but only
  those two have been tried.

Once it is set up, Explorer also suggests places for new files by itself, about ten minutes after they
arrive. Suggestions stop for the month once they have cost $10, whichever way they were asked for. The
round button beside Suggest Places turns the automatic ones off, changes how you pay or changes the limit.

[Privacy details](#privacy-details) lists what is sent to the model.

### Making Explorer the file viewer

The first time it opens, Explorer asks whether to become the Mac's default file viewer: folders you open,
and "Show in Finder" in other apps, then go to Explorer (folders from your next login on). Change it any time
with "Use Explorer as the default file viewer" in Explorer's Settings. Before deleting Explorer, switch back
to Finder there.

### Updates

Explorer looks for a newer version once a day and asks before installing one. Explorer > Check for Updates…
looks now. To stop the daily check, switch off "Automatically check for updates" in Explorer's Settings.

### Privacy details

Explorer sends nothing about your files anywhere unless you set up Filing. Where it uses the network:

- **Network page:** it looks for computers on your local network, and connects to servers you ask it to.
- **Updates:** it looks for a newer version once a day, in this repository's releases on GitHub.
- **Semantic Search:** it downloads its search model once, from the same releases (once more if you have
  the one Explorer 0.1.24 or earlier fetched, which ran on the processor), and its picture model when the
  disk has room for it or you turn that on in Settings. If macOS does not have its speech model
  for your language yet, it asks macOS to fetch it.
- **Filing**, only after you buy credit or give it a key: it sends the names of your folders and of the
  newest files in them and, for each loose file or folder in Downloads and on the Desktop, its name, its
  date, where it was downloaded from and its first 300 characters (read on your Mac, including text in
  PDFs and pictures). With your own key this goes to the service you chose; with credit, to OpenRouter and
  whoever runs the model. It keeps a copy of each request on your Mac for 30 days.
- **Explorer Credit:** when you choose how to pay, Explorer asks its credit site what it sells and, once you
  have bought, how much credit is left. Card payments are handled by Stripe. The site keeps a record of
  payments and of the key it gives your copy of Explorer; it never sees your files.

Its log holds counts and fixed words, never a file's name or a path.

## For developers

### How it is built

Explorer is a native AppKit app written in Swift (its Settings window alone is SwiftUI), with no private
API. Its one library from outside Apple is [Sparkle](https://sparkle-project.org), which installs updates.
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) explains how the code is laid out and the rules it keeps.

### Building from source

Needs Xcode 27 or later (Swift 6.4). The app it builds runs on macOS 26 and later.

```sh
git clone <this repository> explorer
cd explorer
scripts/build-app.sh --install      # builds, signs and puts Explorer in ~/Applications
```

`scripts/build-app.sh` alone leaves the app in `build/Explorer.app`. `scripts/make-release.sh` makes the
.dmg and .zip in `dist/`; it says at its top how to sign them with a Developer ID and have them notarized,
or with a certificate of your own (`scripts/make-signing-certificate.sh`), so that macOS keeps the
permissions people gave Explorer when they update.

### Tests and tools

- `scripts/test.sh` runs the tests (`EXPLORER_TEST_FILTER=<pattern>` for some of them). The UI tests make
  real windows outside every display or behind the desktop picture, so you can keep working while they
  run; they never touch your files. `scripts/uitest.sh` also saves pictures of the windows to
  `build/snapshots/`.
- `scripts/mac-clean.sh` finds anything a stopped test run left behind; `scripts/mac-logs.sh` shows the
  app's log.

## License

MIT: see [LICENSE](LICENSE).
