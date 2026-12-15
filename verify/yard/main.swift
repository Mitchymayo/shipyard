import Foundation

// Checks the list of other files, Move to Trash and Undo on a scratch folder. Run by build.sh.
// The one file it moves to the real Trash is taken back out by the Undo check.
var failures = 0
func expect<T: Equatable>(_ got: T, _ want: T, _ what: String) {
    if got != want { failures += 1; print("✗ \(what): got \(got), wanted \(want)") }
}
let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent("shipyard-check-\(UUID().uuidString)")
let downloads = root.appendingPathComponent("Downloads")
try! fm.createDirectory(at: downloads.appendingPathComponent("a folder"), withIntermediateDirectories: true)
func put(_ name: String, _ text: String = "x") {
    usleep(20_000) // so arrival times differ
    try! Data(text.utf8).write(to: downloads.appendingPathComponent(name))
}
for name in ["clip.mp4", "shot.png", "half.zip.crdownload", ".hidden", "offered.pdf", "last.txt"] { put(name) }
let yard = Yard(downloads: downloads, documents: root.appendingPathComponent("Documents"), appFolders: [],
                stateFile: root.appendingPathComponent("state/state.json"))
let offer = Proposal(file: downloads.appendingPathComponent("offered.pdf"), key: "k", name: "new.pdf")
func names() -> [String] { yard.others(than: [offer]).map(\.file.lastPathComponent) }

expect(names(), ["last.txt", "shot.png", "clip.mp4", "a folder"], "newest first, without offers, hidden files and unfinished downloads")

let clip = yard.others(than: []).first { $0.file.lastPathComponent == "clip.mp4" }!
try! yard.trash(clip)
expect(names().contains("clip.mp4"), false, "a trashed file leaves the list")
expect(yard.history.first?.trashed, true, "the move is recorded")
try! yard.undo(yard.history[0])
expect(names().contains("clip.mp4"), true, "undo brings the file back")
expect(yard.history.count, 0, "an undone move leaves the record")

let shot = yard.others(than: []).first { $0.file.lastPathComponent == "shot.png" }!
put("shot.png", "another file with the same name")
expect((try? yard.trash(shot)) == nil, true, "a file replaced since the list was made is not trashed")
expect(names().contains("shot.png"), true, "the replacement is still there")

// Keeping: each kind has a folder beside Documents; kinds with no clear home have none.
for name in ["a.pdf", "b.docx", "c.xlsx", "d.txt", "e.mov", "f.mp3", "g.jpg", "h.zip", "i.dmg", "j.swift"] { put(name) }
func item(_ name: String) -> Item { yard.others(than: []).first { $0.file.lastPathComponent == name }! }
func home(_ name: String) -> String { yard.home(for: item(name))?.lastPathComponent ?? "-" }
expect(["a.pdf", "b.docx", "c.xlsx", "d.txt"].map(home), Array(repeating: "Documents", count: 4), "documents go to Documents")
expect(["clip.mp4", "e.mov", "f.mp3", "g.jpg"].map(home), ["Movies", "Movies", "Music", "Pictures"], "media go by kind")
expect(["h.zip", "i.dmg", "j.swift", "a folder"].map(home), ["-", "-", "-", "-"], "no guess for archives, installers, code and folders")
try! fm.createDirectory(at: root.appendingPathComponent("Videos"), withIntermediateDirectories: true)
expect(home("clip.mp4"), "Videos", "a Videos folder is used when there is one")
try! Data("already here".utf8).write(to: root.appendingPathComponent("Videos/clip.mp4"))
expect(try! yard.keep(item("clip.mp4")).lastPathComponent, "clip 2.mp4", "keeping never overwrites a file")
expect(names().contains("clip.mp4"), false, "a kept file leaves Downloads")
try! yard.undo(yard.history[0])
expect(names().contains("clip.mp4"), true, "undo brings a kept file back")

try? fm.removeItem(at: root)
if failures > 0 { print("\(failures) check(s) failed"); exit(1) }
print("✓ file list, trash and undo checks pass")
