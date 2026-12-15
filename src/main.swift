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

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var proposals: [Proposal] = []
    private var watcher: Watcher?
    private var scanning = false
    private var scanAgain = false
    private var scanFailed = false
    private var fallback: Timer?
    private let work = DispatchQueue(label: "shipyard.scan", qos: .utility)

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "shippingbox", accessibilityDescription: "Shipyard")
            image?.isTemplate = true
            button.image = image
            button.imagePosition = .imageLeading
            if image == nil { button.title = "S" }
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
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
                self.statusItem.button?.title = self.proposals.isEmpty ? "" : " \(self.proposals.count)"
                self.statusItem.button?.setAccessibilityLabel("Shipyard, \(self.proposals.count) files to sort")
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

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let header = NSMenuItem(title: proposals.isEmpty ? "Downloads is tidy" : "\(proposals.count) to sort in Downloads", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        if watcher == nil { menu.addItem(note("Shipyard cannot see Downloads. Allow it in System Settings, Privacy.")) }
        if scanFailed { menu.addItem(note("The last scan did not finish.")) }

        for p in proposals.prefix(12) {
            let item = NSMenuItem(title: p.file.lastPathComponent, action: nil, keyEquivalent: "")
            let sub = NSMenu()
            var yes = "Rename"
            if let app = p.app {
                sub.addItem(note("\(app) is already installed"))
                yes = "Move to Trash"
            } else {
                sub.addItem(note("Rename to: \(p.name ?? "")"))
                if let folder = p.folder {
                    sub.addItem(note("Move to: \(folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))"))
                    yes = "Rename and Move"
                }
            }
            sub.addItem(.separator())
            sub.addItem(action(yes, #selector(accept(_:)), p.key))
            sub.addItem(action("Skip", #selector(skip(_:)), p.key))
            sub.addItem(action("Show in Finder", #selector(reveal(_:)), p.key))
            item.submenu = sub
            menu.addItem(item)
        }
        if proposals.count > 12 { menu.addItem(note("and \(proposals.count - 12) more")) }

        if !yard.history.isEmpty {
            menu.addItem(.separator())
            menu.addItem(note("Recently sorted"))
            for move in yard.history.prefix(10) {
                let name = URL(fileURLWithPath: move.to).lastPathComponent
                menu.addItem(action("Undo: \(name)", #selector(undo(_:)), move.to))
            }
        }

        menu.addItem(.separator())
        menu.addItem(action("Scan Now", #selector(scanNow), ""))
        let login = action("Launch at Login", #selector(toggleLogin), "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(NSMenuItem(title: "Quit Shipyard", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func note(_ text: String) -> NSMenuItem {
        let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    /// `id` names the file the item is about, so a rescan while the menu is open can never
    /// make a click land on a different file.
    private func action(_ title: String, _ selector: Selector, _ id: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        item.representedObject = id
        return item
    }

    private func proposal(_ sender: NSMenuItem) -> Proposal? {
        proposals.first { $0.key == sender.representedObject as? String }
    }

    private func attempt(_ what: () throws -> Void) {
        do { try what() } catch {
            let alert = NSAlert()
            alert.messageText = "Shipyard could not do that"
            alert.informativeText = error.localizedDescription
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
        rescan()
    }

    @objc private func accept(_ sender: NSMenuItem) {
        guard let p = proposal(sender) else { return }
        attempt { try yard.accept(p) }
    }

    @objc private func skip(_ sender: NSMenuItem) {
        guard let p = proposal(sender) else { return }
        yard.skip(p)
        rescan()
    }

    @objc private func reveal(_ sender: NSMenuItem) {
        guard let p = proposal(sender) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([p.file])
    }

    @objc private func undo(_ sender: NSMenuItem) {
        guard let move = yard.history.first(where: { $0.to == sender.representedObject as? String }) else { return }
        attempt { try yard.undo(move) }
    }

    @objc private func scanNow() { rescan() }

    @objc private func toggleLogin() {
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
