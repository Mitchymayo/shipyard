import Foundation

/// One thing Shipyard offers to do with a file in Downloads: move an installer to the
/// Trash (`app` is set), or rename a document and perhaps move it to `folder`.
struct Proposal: Codable {
    let file: URL
    let key: String
    var app: String?
    var name: String?
    var folder: URL?
}

/// One finished move, kept so it can be put back.
struct Move: Codable {
    let from: String
    let to: String
    let trashed: Bool
    /// The file's size when it was moved, to tell it from another file that later takes its place.
    var size: Int?
}

struct ShipyardError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// The folders Shipyard works in, the scan, and the record of what it did. Paths can be
/// overridden so the whole thing can be tried on a scratch folder.
final class Yard {
    let downloads: URL
    let documents: URL
    let appFolders: [URL]
    let stateFile: URL
    private(set) var skipped: Set<String> = []
    private(set) var history: [Move] = []
    /// What the rules made of each file already read, so a file is only read once. Holds
    /// the proposed name, never the file's text.
    private var known: [String: Naming?] = [:]
    private var cacheFile: URL { stateFile.deletingLastPathComponent().appendingPathComponent("read-cache.json") }
    private let fm = FileManager.default

    private struct Saved: Codable {
        var skipped: [String]
        var history: [Move]
    }

    init(downloads: URL, documents: URL, appFolders: [URL], stateFile: URL) {
        self.downloads = downloads
        self.documents = documents
        self.appFolders = appFolders
        self.stateFile = stateFile
        if let data = try? Data(contentsOf: stateFile), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            skipped = Set(saved.skipped)
            history = saved.history
        }
        if let data = try? Data(contentsOf: cacheFile), let cached = try? JSONDecoder().decode([String: Naming?].self, from: data) {
            known = cached
        }
    }

    static func standard() -> Yard {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return Yard(downloads: home.appendingPathComponent("Downloads"),
                    documents: home.appendingPathComponent("Documents"),
                    appFolders: [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")],
                    stateFile: home.appendingPathComponent("Library/Application Support/Shipyard/state.json"))
    }

    private func save() {
        try? fm.createDirectory(at: stateFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Skips for files that are gone are dropped, so the list cannot grow without end.
        let live = skipped.filter { fm.fileExists(atPath: $0.components(separatedBy: "|").dropLast(2).joined(separator: "|")) }
        skipped = live
        if let data = try? JSONEncoder().encode(Saved(skipped: live.sorted(), history: history)) {
            try? data.write(to: stateFile, options: .atomic)
        }
    }

    /// Installed apps by name, with when each was last installed or updated.
    var installedApps: [String: Date] {
        var out: [String: Date] = [:]
        for folder in appFolders {
            for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasSuffix(".app") {
                let changed = (try? fm.attributesOfItem(atPath: folder.appendingPathComponent(name).path))?[.modificationDate] as? Date
                out[String(name.dropLast(4))] = changed ?? .distantPast
            }
        }
        return out
    }

    /// Identifies one version of one file: its path, when it last changed and its size.
    static func key(for file: URL) -> String? {
        guard let v = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let modified = v.contentModificationDate else { return nil }
        return "\(file.path)|\(Int(modified.timeIntervalSince1970))|\(v.fileSize ?? 0)"
    }

    /// Every file in Downloads that Shipyard has an offer for. `settled` is false when a
    /// file was still being written, so the caller knows to look again shortly.
    func scan(now: Date = Date()) -> (proposals: [Proposal], settled: Bool) {
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey, .creationDateKey]
        guard let files = try? fm.contentsOfDirectory(at: downloads, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
            return ([], true)
        }
        let apps = installedApps
        var settled = true
        var out: [Proposal] = []
        var seen: Set<String> = []
        var learned = false
        for file in files.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
            guard let v = try? file.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            let ext = file.pathExtension.lowercased()
            if ["crdownload", "download", "part", "partial", "tmp"].contains(ext) { settled = false; continue }
            let modified = v.contentModificationDate ?? now
            if now.timeIntervalSince(modified) < 4 { settled = false; continue }
            guard let key = Yard.key(for: file) else { continue }
            seen.insert(key)
            if skipped.contains(key) { continue }

            if let app = Installers.installedApp(forInstaller: file.lastPathComponent, apps: Array(apps.keys)) {
                // Only when the app was installed after this file arrived. An installer that
                // is newer than the app is an update still waiting to be run.
                if let installed = apps[app], installed > (v.creationDate ?? modified) {
                    out.append(Proposal(file: file, key: key, app: app))
                }
                continue
            }
            guard Extract.canRead(file) else { continue }
            let naming: Naming?
            if let cached = known[key] { naming = cached } else {
                let day = Calendar.current.dateComponents([.year, .month, .day], from: v.creationDate ?? modified)
                naming = Rules.propose(fileName: file.lastPathComponent, text: Extract.text(of: file),
                                       fileDate: (day.year ?? 2000, day.month ?? 1, day.day ?? 1))
                known[key] = naming
                learned = true
            }
            guard let naming else { continue }
            let folder = naming.folder.map { documents.appendingPathComponent($0).appendingPathComponent(String(naming.year)) }
            if folder == nil && naming.name == file.lastPathComponent { continue }
            out.append(Proposal(file: file, key: key, name: naming.name, folder: folder))
        }
        let before = known.count
        known = known.filter { seen.contains($0.key) }
        if learned || known.count != before, let data = try? JSONEncoder().encode(known) {
            try? fm.createDirectory(at: cacheFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: cacheFile, options: .atomic)
        }
        return (out, settled)
    }

    /// A path in `folder` that is free: "name.pdf", then "name 2.pdf", and so on.
    private func free(_ name: String, in folder: URL) -> URL {
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = folder.appendingPathComponent(name)
        var n = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
            n += 1
        }
        return candidate
    }

    /// Does what the proposal offers and records it. Returns where the file went.
    @discardableResult
    func accept(_ p: Proposal) throws -> URL {
        guard fm.fileExists(atPath: p.file.path) else { throw ShipyardError("\(p.file.lastPathComponent) is no longer in Downloads.") }
        // The offer was made for one version of the file. If it has been replaced since,
        // the name and folder no longer describe it.
        guard Yard.key(for: p.file) == p.key else {
            throw ShipyardError("\(p.file.lastPathComponent) has changed since Shipyard read it. It will be read again.")
        }
        let size = (try? p.file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        let to: URL
        var trashed = false
        if p.app != nil {
            var result: NSURL?
            try fm.trashItem(at: p.file, resultingItemURL: &result)
            guard let landed = result as URL? else { throw ShipyardError("The Trash did not report where the file went.") }
            to = landed
            trashed = true
        } else {
            let dir = p.folder ?? p.file.deletingLastPathComponent()
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            to = free(p.name ?? p.file.lastPathComponent, in: dir)
            try fm.moveItem(at: p.file, to: to)
        }
        history.insert(Move(from: p.file.path, to: to.path, trashed: trashed, size: size), at: 0)
        history = Array(history.prefix(20))
        save()
        return to
    }

    /// Drops moves that can no longer be undone because the file is gone: deleted, moved
    /// away, or lost when the Trash was emptied. Something deleted for good never stays in
    /// the list.
    func pruneHistory() {
        let live = history.filter { fm.fileExists(atPath: $0.to) }
        guard live.count != history.count else { return }
        history = live
        save()
    }

    /// Leaves the file alone and stops offering it, until the file changes.
    func skip(_ p: Proposal) {
        skipped.insert(p.key)
        save()
    }

    /// Puts a moved file back where it was, under its old name, or "name 2" if another
    /// file has taken that name since. Returns where it went.
    @discardableResult
    func undo(_ move: Move) throws -> URL {
        let to = URL(fileURLWithPath: move.to)
        let from = URL(fileURLWithPath: move.from)
        let sizeNow = (try? to.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        guard fm.fileExists(atPath: to.path), move.size == nil || move.size == sizeNow else {
            history.removeAll { $0.to == move.to }
            save()
            throw ShipyardError("\(to.lastPathComponent) has been moved, changed or deleted since, so it cannot be put back.")
        }
        try fm.createDirectory(at: from.deletingLastPathComponent(), withIntermediateDirectories: true)
        let back = free(from.lastPathComponent, in: from.deletingLastPathComponent())
        try fm.moveItem(at: to, to: back)
        history.removeAll { $0.to == move.to }
        // The same offer comes back on the next scan; that is the point of undo.
        save()
        return back
    }
}
