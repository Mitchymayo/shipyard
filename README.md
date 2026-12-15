# Shipyard

A small macOS menu bar app that keeps the Downloads folder in order. It reads each new download on your Mac, offers a clear name and a folder for it, and offers to move an installer to the Trash once its app is installed. Nothing moves until you say so, and every move can be undone.

Written in Swift with AppKit. It builds with one shell script and does not need Xcode.

## What it does

- **Documents:** a PDF called `Invoice.pdf` is read, and Shipyard offers `2026-03-03 Amazon Invoice.pdf` in `~/Documents/Receipts and Invoices/2026`. The date and sender come from the document's own text. A file with a clear name keeps it and gets the date in front.
- **Installers:** a `.dmg` or `.pkg` whose app is already in Applications gets an offer to move it to the Trash.
- **Extra copies:** a file with exactly the same contents as another one says `Same as report.pdf` and gets an offer to move it to the Trash. Shipyard compares what is inside, never just the name. The file that arrived first stays, and so does one it has already filed.
- **One click each:** the menu lists every offer. Choose Rename and Move, Move to Trash, Skip or Show in Finder. A skipped file is not offered again unless it changes.
- **Everything else:** the newest files and folders it has no offer for are listed too, up to five, each with one click to keep it, trash it or show it in Finder. Keep moves it by kind: videos to Videos (or Movies if you have no Videos folder), pictures to Pictures, audio to Music, documents to Documents. Archives, installers, code and folders have no Keep button. If there are more, a row opens Downloads.
- **Undo:** the last ten moves are in the menu. Undo puts the file back under its old name, including out of the Trash. If another file has taken that name since, it comes back as "name 2". A move leaves the list once its file is gone for good, for example after the Trash is emptied.
- **Empty Trash:** one row in the panel empties the Trash through Finder. It asks first, because that cannot be undone. macOS asks once whether Shipyard may control Finder.
- **At the notch:** if you also run [Island](https://github.com/Mitchymayo/island), a new offer shows under the notch with a button to file it, and one to undo that.
- **Badge on the icon:** a small number on the box icon is how many items are in Downloads, so a growing pile is hard to miss.

Files it has no good offer for are listed without a suggestion and otherwise left alone: videos, archives, pictures with no recognisable document in them, and documents with a clear name and no known kind.

## Privacy

Everything is read on this Mac with PDFKit and Vision. Nothing is sent anywhere. The text of a file is never saved or logged; only the proposed name is kept, so a file is read once. When a PDF has no known sender or kind, its first line (up to six words) becomes the proposed name, so those few words are kept too. To spot extra copies it keeps a fingerprint (SHA-256) of files that are the same size, never their contents. Offers for Island sit in `~/Library/Application Support/Shipyard/notch`, readable only by you.

## Requirements

- macOS 14 or later.
- Xcode Command Line Tools: `xcode-select --install`.

## Build and run

```sh
./build.sh
open build/Shipyard.app
```

macOS asks once for access to Downloads, and once for Documents the first time a file is moved there. The build signs with the "District Dev" certificate if [District](https://github.com/Mitchymayo/district)'s `setup-signing.sh` has been run, so those permissions survive rebuilds.

## How it is put together

| File | Job |
|---|---|
| `src/Rules.swift` | Names and files a document from its text, and matches installers to apps. No file access, so `verify/main.swift` checks it on every build. |
| `src/Extract.swift` | Reads text from PDFs and pictures. |
| `src/Same.swift` | Finds files with exactly the same contents. |
| `src/Notch.swift` | Hands offers to Island and takes its clicks. Shipyard still does every move itself. |
| `src/Yard.swift` | Scans Downloads, moves files, keeps the undo list. |
| `src/Watcher.swift` | Notices when Downloads changes and waits for it to go quiet. |
| `src/main.swift` | The menu, and the command line flags below. |

The menu bar app runs a copy of itself (`--scan-json`) for each scan. That helper reads the files and exits, so the text-reading frameworks do not stay loaded: the app idles at about 14 MB instead of about 160 MB.

## Trying it without touching real files

```sh
B=build/Shipyard.app/Contents/MacOS/Shipyard
$B --scan                      # print the offers for the real Downloads; changes nothing
$B --downloads /tmp/dl --documents /tmp/docs --apps /tmp/apps --state /tmp/state.json --accept-all
$B --downloads /tmp/dl --documents /tmp/docs --apps /tmp/apps --state /tmp/state.json --undo-all
```

`--accept-all` and `--undo-all` refuse to run unless `--downloads`, `--documents` and `--state` are all given, so they can never act on the real Downloads by accident.

## Status

A personal project, shared as is. The kinds of document and the list of senders it knows are short lists at the top of `src/Rules.swift`.

## License

MIT. See `LICENSE`.
