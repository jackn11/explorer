<p align="center"><img src="docs/images/icon.png" width="128" alt="Explorer's icon"></p>

# Explorer

The open source version of Finder for the Mac, so you can change
anything about it.

<p align="center"><img src="docs/images/1-columns.png" width="70%" alt="Explorer in column view"></p>

Explorer is a native AppKit app written in Swift, with no private API. Its one library from outside Apple
is [Sparkle](https://sparkle-project.org), which installs updates. Where
Finder keeps something (its sidebar, its settings, its searches, its tags), Explorer reads Finder's own, so
both stay in step.

## Easy install

1. [Download Explorer](../../releases/latest/download/Explorer.dmg) (the latest version).
2. Open it and drag **Explorer** into **Applications**.
3. Open Explorer. The app is not notarized by Apple, so the first time macOS refuses to open it: go to
   System Settings > Privacy & Security, click **Open Anyway** next to Explorer, and confirm.

Explorer needs macOS 27 or later, on a Mac with Apple silicon. It looks for a newer version once a day and
asks before installing one (Explorer > Check for Updates… looks now; switch it off in Explorer's Settings).

## What it does

Everything you use in Finder works the same way: column, list, icon and gallery views, the sidebar,
Spotlight search, Quick Look, the preview pane, Get Info, tags, and copying, moving and Move to Trash with
Put Back and undo.

What's different:

- **Open source.** Change anything about it.
- **Search by meaning.** "Semantic Search" finds documents by what they are about, including the words in
  pictures and what is said in videos. It runs on your Mac and sends nothing anywhere.
- **A path you can type.** The folder's full path stands along the bottom of the window: click it and type
  to go anywhere. Option-C copies the selected item's path.
- **Send to Open Dialog** (Command-Return) hands the selected file to another app's Open or Save dialog.
- **Return opens, F2 renames**, as in Windows. To have Return rename as in Finder, untick "Return opens the
  selected item" in Settings.

| | |
|---|---|
| ![List view](docs/images/2-list.png) | ![Icon view](docs/images/3-icons.png) |
| ![Gallery view](docs/images/4-gallery.png) | ![Semantic Search](docs/images/5-semantic-search.png) |

## Permissions

Explorer asks for what a feature needs, when it first needs it:

- **Full Disk Access** (System Settings > Privacy & Security), to show every folder as Finder does.
  Explorer explains this the first time it runs; without it macOS asks folder by folder.
- **Automation: Finder**, for Move to Trash. Explorer asks Finder to do it, which is what makes Put Back
  work for every item.
- **Accessibility**, for Send to Open Dialog only.
- **Local Network**, for the Network page only.

## Search by meaning

Semantic Search reads your Documents, Desktop and Downloads folders, or the folders you choose in Explorer's
Settings, the files you opened or changed most recently first. The first time it is used, Explorer
downloads its search model once (about 200 MB): Snowflake's
[arctic-embed-m v1.5](https://huggingface.co/Snowflake/snowflake-arctic-embed-m-v1.5) (Apache License 2.0),
converted for Apple's Core ML ([scripts/semantic/README.md](scripts/semantic/README.md)). Everything then
runs on your Mac and nothing is sent anywhere. Until the model is in, or if it can't be downloaded, Apple's
own language model is used, which finds far less. The model, the index and the transcripts are kept in
`~/Library/Application Support/Explorer`.

## Making Explorer the file viewer

The first time it opens, Explorer asks whether to become the Mac's default file viewer: folders you open,
and "Show in Finder" in other apps, then go to Explorer (folders from your next login on). Change it any time
with "Use Explorer as the default file viewer" in Explorer's Settings, and switch back to Finder there before
deleting Explorer.

## Building from source

Needs Xcode 27 or later (Swift 6.4) on macOS 27.

```sh
git clone <this repository> explorer
cd explorer
scripts/build-app.sh --install      # builds, signs and puts Explorer in ~/Applications
```

`scripts/build-app.sh` alone leaves the app in `build/Explorer.app`. `scripts/make-release.sh` makes the
.dmg and .zip in `dist/`; it says at its top how to sign them with a Developer ID and have them notarized.

## Development

- `scripts/test.sh` runs the tests (`EXPLORER_TEST_FILTER=<pattern>` for some of them). The UI tests make
  real windows outside every display or behind the desktop picture, so you can keep working while they
  run; they never touch your files. `scripts/uitest.sh` also saves pictures of the windows to
  `build/snapshots/`.
- `scripts/mac-clean.sh` finds anything a stopped test run left behind; `scripts/mac-logs.sh` shows the
  app's log.
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) explains how the code is laid out and the rules it keeps.

## Privacy

Explorer sends nothing about your files anywhere. It looks for computers on your local network for the
Network page, connects to servers you ask it to, and, if macOS does not have its speech model for your
language yet, asks macOS to fetch it. Its log holds counts and fixed words, never a file's name or a path.

## License

MIT: see [LICENSE](LICENSE).
