import AppKit
import ServiceManagement

// `Shipyard --scan-json` is the helper the menu bar app runs for each scan: it reads the
// files, prints its offers as JSON and exits, so the text-reading frameworks never stay
// loaded in the app that sits in the menu bar.
// `Shipyard --scan` prints what it would offer and changes nothing. The other flags point
// it at scratch folders so accepting and undoing can be tried safely:
//   --downloads <dir> --documents <dir> --apps <dir> --state <file> [--scan | --accept-all | --undo-all]
let arguments = CommandLine.arguments
func option(_ name: String) -> String? {
    arguments.firstIndex(of: name).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
}

let standard = Yard.standard()
let yard = Yard(downloads: option("--downloads").map { URL(fileURLWithPath: $0) } ?? standard.downloads,
                documents: option("--documents").map { URL(fileURLWithPath: $0) } ?? standard.documents,
                appFolders: option("--apps").map { [URL(fileURLWithPath: $0)] } ?? standard.appFolders,
                stateFile: option("--state").map { URL(fileURLWithPath: $0) } ?? standard.stateFile)

func describe(_ p: Proposal) -> String {
    if let app = p.app { return "TRASH  \(p.file.lastPathComponent)  (\(app) is installed)" }
    if let same = p.same { return "TRASH  \(p.file.lastPathComponent)  (same as \(same.lastPathComponent))" }
    return "MOVE   \(p.file.lastPathComponent)  ->  \(p.folder.map { $0.path + "/" } ?? "")\(p.name ?? "")"
}

if arguments.contains("--scan-json") {
    struct Found: Codable { let proposals: [Proposal]; let settled: Bool }
    let result = yard.scan()
    FileHandle.standardOutput.write((try? JSONEncoder().encode(Found(proposals: result.proposals, settled: result.settled))) ?? Data())
    exit(0)
}

if arguments.contains("--scan") || arguments.contains("--accept-all") || arguments.contains("--undo-all") {
    // The flags that change files only work on folders named on the command line, never
    // on the real Downloads and Documents by default.
    let changesFiles = arguments.contains("--accept-all") || arguments.contains("--undo-all")
    if changesFiles, ["--downloads", "--documents", "--state"].contains(where: { (option($0) ?? "--").hasPrefix("--") }) {
        print("--accept-all and --undo-all need --downloads, --documents and --state.")
        exit(2)
    }
    // Pretend the clock is a little ahead so files written a moment ago count as finished.
    let found = yard.scan(now: Date().addingTimeInterval(10)).proposals
    if arguments.contains("--undo-all") {
        for move in yard.history {
            do { try yard.undo(move); print("UNDONE \(move.to)  ->  \(move.from)") } catch { print("FAILED \(error.localizedDescription)") }
        }
    } else {
        for p in found {
            print(describe(p))
            if arguments.contains("--accept-all") {
                do { print("  done: \(try yard.accept(p).path)") } catch { print("  FAILED \(error.localizedDescription)") }
            }
        }
        if found.isEmpty { print("Nothing to sort.") }
    }
    exit(0)
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let panel = GlassPanel(width: 340)
    private var proposals: [Proposal] = [] { didSet { notch?.publish(proposals) } }
    private var notch: Notch?
    private var watcher: Watcher?
    private var scanning = false
    private var scanAgain = false
    private var scanFailed = false
    private var fallback: Timer?
    private let work = DispatchQueue(label: "shipyard.scan", qos: .utility)

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = AppDelegate.icon(badge: 0)
            button.imagePosition = .imageOnly
        }
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePanel)
        yard.pruneHistory()
        notch = Notch(folder: yard.stateFile.deletingLastPathComponent().appendingPathComponent("notch")) { [weak self] in
            self?.answer($0) ?? Notch.Answer(ok: false, text: "Shipyard is closing.")
        }
        watcher = Watcher(folder: yard.downloads) { [weak self] in self?.rescan() }
        // A slow second look, in case the folder watcher misses something or could not start.
        fallback = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in self?.rescan() }
        rescan()
    }

    /// Reading files happens off the main thread; one scan at a time.
    private func rescan() {
        if scanning { scanAgain = true; return }
        scanning = true
        work.async {
            let result = AppDelegate.scanInHelper()
            DispatchQueue.main.async {
                self.scanning = false
                self.scanFailed = result == nil
                // A scan that failed keeps the last good list, so a crash never reads as "tidy".
                if let result { self.proposals = result.proposals }
                self.showCount()
                if self.panel.isOpen { self.panel.reload() }
                if self.scanAgain { self.scanAgain = false; self.rescan() }
                else if result?.settled == false { self.watcher?.soon(5) }
            }
        }
    }

    private struct Found: Codable { let proposals: [Proposal]; let settled: Bool }

    /// Runs this same program as a helper that reads the files and exits.
    /// nil when the helper crashed, hung or printed something unreadable.
    private static func scanInHelper() -> Found? {
        let helper = Process()
        helper.executableURL = Bundle.main.executableURL
        helper.arguments = Array(CommandLine.arguments.dropFirst()) + ["--scan-json"]
        let out = Pipe()
        helper.standardOutput = out
        helper.standardError = FileHandle.nullDevice
        guard (try? helper.run()) != nil else { return nil }
        // A file that stalls the reader must not stop every later scan.
        DispatchQueue.global().asyncAfter(deadline: .now() + 90) { if helper.isRunning { helper.terminate() } }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        helper.waitUntilExit()
        return try? JSONDecoder().decode(Found.self, from: data)
    }

    /// How many things are in Downloads right now: files and folders, not hidden ones.
    private var itemsInDownloads: Int {
        ((try? FileManager.default.contentsOfDirectory(at: yard.downloads, includingPropertiesForKeys: nil,
                                                        options: [.skipsHiddenFiles])) ?? []).count
    }

    /// Puts the number of items in Downloads on the icon, so a growing pile is hard to miss.
    private func showCount() {
        let count = itemsInDownloads
        statusItem.button?.image = AppDelegate.icon(badge: count)
        statusItem.button?.setAccessibilityLabel("Shipyard, \(count) items in Downloads, \(proposals.count) to sort")
    }

    /// The box, with a small badge on its top right corner when there is something to count.
    /// It is one flat shape with the number cut out of the badge, so macOS can tint it for a
    /// light or dark menu bar like any other menu bar icon.
    static func icon(badge: Int) -> NSImage {
        let box = NSImage(systemSymbolName: "shippingbox", accessibilityDescription: "Shipyard")?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
        let text = badge > 99 ? "99+" : "\(badge)"
        let font = NSFont.systemFont(ofSize: 9, weight: .bold)
        let textSize = (text as NSString).size(withAttributes: [.font: font])
        let badgeWidth = max(12, ceil(textSize.width) + 6)
        let boxSize = box?.size ?? NSSize(width: 18, height: 16)
        let width = badge > 0 ? boxSize.width - 4 + badgeWidth : boxSize.width
        let image = NSImage(size: NSSize(width: width, height: 20), flipped: false) { _ in
            box?.draw(in: NSRect(x: 0, y: 1, width: boxSize.width, height: boxSize.height))
            guard badge > 0, let context = NSGraphicsContext.current?.cgContext else { return true }
            let pill = NSRect(x: width - badgeWidth, y: 8, width: badgeWidth, height: 12)
            // A clear ring keeps the badge apart from the box behind it.
            context.setBlendMode(.clear)
            NSBezierPath(roundedRect: pill.insetBy(dx: -1.5, dy: -1.5), xRadius: 7.5, yRadius: 7.5).fill()
            context.setBlendMode(.normal)
            NSColor.black.setFill()
            NSBezierPath(roundedRect: pill, xRadius: 6, yRadius: 6).fill()
            context.setBlendMode(.destinationOut)
            (text as NSString).draw(at: NSPoint(x: pill.midX - textSize.width / 2, y: pill.midY - textSize.height / 2 + 0.5),
                                    withAttributes: [.font: font, .foregroundColor: NSColor.black])
            return true
        }
        image.isTemplate = true
        return image
    }

    @objc private func togglePanel() {
        guard let button = statusItem.button else { return }
        panel.toggle(under: button) { [weak self] in self?.rows() ?? [] }
    }

    /// How many files without an offer fit on the screen under everything else. The panel does not
    /// scroll, so a full list would push Quit off the bottom of a small screen. Sizes in points.
    private var roomForOthers: Int {
        guard let screen = statusItem.button?.window?.screen else { return 5 }
        let offers = CGFloat(min(proposals.count, 4)) * 104 + (proposals.count > 4 ? 24 : 0)
        let undo = yard.history.isEmpty ? 0 : 38 + CGFloat(min(yard.history.count, 5)) * 28
        let rest: CGFloat = 260 // headers, notes, separators and the rows at the bottom
        return max(0, Int((screen.visibleFrame.maxY - screen.frame.minY - rest - offers - undo) / 72))
    }

    /// Everything the panel shows, read fresh each time it opens or reloads.
    private func rows() -> [GlassRow] {
        let inFolder = itemsInDownloads == 1 ? "1 item in Downloads" : "\(itemsInDownloads) items in Downloads"
        var rows: [GlassRow] = [.header(proposals.isEmpty ? inFolder : "\(inFolder), \(proposals.count) to sort")]
        if watcher == nil { rows.append(.note("Shipyard cannot see Downloads. Allow it in System Settings, Privacy.")) }
        if scanFailed { rows.append(.note("The last scan did not finish.")) }

        for p in proposals.prefix(4) {
            var lines: [String] = []
            var yes = "Rename"
            if let app = p.app {
                lines.append("\(app) is already installed")
                yes = "Move to Trash"
            } else if let same = p.same {
                lines.append("Same as \(same.lastPathComponent)")
                let home = same.deletingLastPathComponent()
                if home.standardizedFileURL != yard.downloads.standardizedFileURL {
                    lines.append("Kept in: \(home.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))")
                }
                yes = "Move to Trash"
            } else {
                lines.append("Rename to: \(p.name ?? "")")
                if let folder = p.folder {
                    lines.append("Move to: \(folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))")
                    yes = "Rename and Move"
                }
            }
            rows.append(.card(title: p.file.lastPathComponent, lines: lines, buttons: [
                (yes, { [weak self] in self?.accept(p) }),
                ("Skip", { [weak self] in self?.skip(p) }),
                ("Show in Finder", { [weak self] in self?.panel.close(); NSWorkspace.shared.activateFileViewerSelecting([p.file]) }),
            ]))
        }
        if proposals.count > 4 { rows.append(.note("and \(proposals.count - 4) more")) }

        // Everything else in the folder, so a file with no offer does not look overlooked.
        yard.pruneHistory()
        let others = yard.others(than: proposals)
        let shown = min(5, others.count, roomForOthers)
        if !others.isEmpty {
            if !proposals.isEmpty {
                rows.append(.separator)
                rows.append(.header("No suggestion"))
            }
            for item in others.prefix(shown) {
                typealias Button = (title: String, run: () -> Void)
                let show: Button = ("Show in Finder", { [weak self] in
                    self?.panel.close()
                    NSWorkspace.shared.activateFileViewerSelecting([item.file])
                })
                let trash: Button = ("Trash", { [weak self] in self?.sort { _ = try yard.trash(item) } })
                var buttons = [show, trash]
                if let folder = yard.home(for: item) {
                    let keep: Button = ("Keep in \(folder.lastPathComponent)", { [weak self] in self?.sort { _ = try yard.keep(item) } })
                    buttons = [keep, trash, show]
                }
                rows.append(.card(title: item.file.lastPathComponent, lines: [], buttons: buttons))
            }
            if others.count > shown {
                rows.append(.action(title: "and \(others.count - shown) more in Downloads", run: { NSWorkspace.shared.open(yard.downloads) }))
            }
        }

        if !yard.history.isEmpty {
            rows.append(.separator)
            rows.append(.header("Recently sorted"))
            for move in yard.history.prefix(5) {
                let name = URL(fileURLWithPath: move.to).lastPathComponent
                rows.append(.action(title: "Undo: \(name)", run: { [weak self] in self?.undo(move) }))
            }
        }

        rows.append(.separator)
        rows.append(.action(title: "Scan Now", run: { [weak self] in self?.rescan() }))
        rows.append(.action(title: "Empty Trash…", run: { [weak self] in self?.emptyTrash() }))
        rows.append(.action(title: "Launch at Login", checked: SMAppService.mainApp.status == .enabled,
                            run: { [weak self] in self?.toggleLogin() }))
        rows.append(.action(title: "Quit Shipyard", run: { NSApp.terminate(nil) }))
        return rows
    }

    /// Asks first, then has Finder empty the Trash. Emptying cannot be undone, and it also
    /// removes any installers Shipyard moved there, so those leave the undo list.
    private func emptyTrash() {
        let ask = NSAlert()
        ask.alertStyle = .warning
        ask.messageText = "Empty the Trash?"
        ask.informativeText = "Everything in the Trash is deleted for good, including files Shipyard moved there. This cannot be undone."
        ask.addButton(withTitle: "Cancel")
        ask.addButton(withTitle: "Empty Trash")
        ask.buttons[1].hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        guard ask.runModal() == .alertSecondButtonReturn else { return }

        var error: NSDictionary?
        NSAppleScript(source: "tell application \"Finder\" to empty the trash")?.executeAndReturnError(&error)
        if let error {
            // -1743: the person said no when macOS asked whether Shipyard may control Finder.
            let denied = (error[NSAppleScript.errorNumber] as? Int) == -1743
            let failed = NSAlert()
            failed.messageText = "The Trash was not emptied"
            failed.informativeText = denied
                ? "Shipyard needs permission to ask Finder. Allow it in System Settings, Privacy & Security, Automation."
                : (error[NSAppleScript.errorMessage] as? String ?? "Finder did not say why.")
            failed.runModal()
        }
        rescan()
    }

    private func attempt(_ what: () throws -> Void) {
        do { try what() } catch {
            panel.close()
            let alert = NSAlert()
            alert.messageText = "Shipyard could not do that"
            alert.informativeText = error.localizedDescription
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
        rescan()
    }

    /// The offer leaves the list at once, so the panel shows the result without waiting for the next scan.
    private func settle(_ p: Proposal) {
        proposals.removeAll { $0.key == p.key }
        showCount()
        panel.reload()
    }

    private func accept(_ p: Proposal) {
        attempt { try yard.accept(p) }
        settle(p)
    }

    /// Carries out a click on Island's line under the notch. Problems go back there as text: an alert
    /// here would come from an app the person was not using.
    private func answer(_ request: Notch.Request) -> Notch.Answer {
        defer { rescan() }
        do {
            switch request.action {
            case "accept":
                guard let p = proposals.first(where: { $0.key == request.key }) else {
                    return Notch.Answer(ok: false, text: "That file is no longer waiting to be sorted.")
                }
                let to = try yard.accept(p)
                proposals.removeAll { $0.key == p.key }
                showCount()
                if panel.isOpen { panel.reload() }
                let done = p.same != nil ? "Moved to the Trash" : p.folder == nil ? "Renamed" : "Filed in \(to.deletingLastPathComponent().pathComponents.suffix(2).joined(separator: "/"))"
                return Notch.Answer(ok: true, text: done, undo: to.path)
            case "undo":
                guard let move = yard.history.first(where: { $0.to == request.key }) else {
                    return Notch.Answer(ok: false, text: "That can no longer be undone.")
                }
                try yard.undo(move)
                return Notch.Answer(ok: true, text: "Back in Downloads")
            default:
                return Notch.Answer(ok: false, text: "Shipyard does not know that request.")
            }
        } catch { return Notch.Answer(ok: false, text: error.localizedDescription) }
    }

    func applicationWillTerminate(_ notification: Notification) { notch?.stop() }

    private func skip(_ p: Proposal) {
        yard.skip(p)
        settle(p)
        rescan()
    }

    private func sort(_ how: () throws -> Void) {
        attempt(how)
        showCount()
        panel.reload()
    }

    private func undo(_ move: Move) {
        attempt { try yard.undo(move) }
    }

    private func toggleLogin() {
        attempt {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        }
    }
}

// One Shipyard at a time: two would overwrite each other's undo list. A copy pointed at
// scratch folders for testing is allowed alongside the real one.
if option("--state") == nil, let id = Bundle.main.bundleIdentifier,
   NSRunningApplication.runningApplications(withBundleIdentifier: id).count > 1 {
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
