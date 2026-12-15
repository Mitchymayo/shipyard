import AppKit

/// One line of a glass panel.
enum GlassRow {
    /// A small caption above a group.
    case header(String)
    /// Dim text that wraps. Not clickable.
    case note(String)
    case separator
    /// A clickable line. `detail` sits on the right (a shortcut, say). The panel closes on a click.
    case action(title: String, detail: String = "", checked: Bool = false, enabled: Bool = true, run: () -> Void)
    /// A block about one thing, with its own buttons. The first button is the main one.
    /// The panel stays open on a click; call `reload()` to show the result.
    case card(title: String, lines: [String], buttons: [(title: String, run: () -> Void)])
}

/// The panel that drops from a menu bar icon, drawn on Apple's Liquid Glass on macOS 26
/// and later, and on the standard menu material before that.
final class GlassPanel: NSObject {
    private final class Window: NSPanel {
        var onKey: ((NSEvent) -> Bool)?
        override var canBecomeKey: Bool { true }
        override func keyDown(with event: NSEvent) {
            if onKey?(event) != true { super.keyDown(with: event) }
        }
    }

    private let window: Window
    private let content = Flipped()
    /// The glass (or blur) itself. It sits inside a larger clear window, so the soft shadow
    /// the glass casts has room to fade out. In a window the same size as the glass, that
    /// shadow is cut off square and shows as a darker box around the rounded panel.
    private var holder = NSView()
    private let margin: CGFloat = 40
    private let width: CGFloat
    private var rows: () -> [GlassRow] = { [] }
    private weak var anchor: NSStatusBarButton?
    private var outsideClicks: Any?
    private var lines: [ActionLine] = []
    private var focus = -1

    var isOpen: Bool { window.isVisible }

    init(width: CGFloat) {
        self.width = width
        window = Window(contentRect: NSRect(x: 0, y: 0, width: width, height: 100),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()
        window.isOpaque = false
        window.backgroundColor = .clear
        // The glass draws its own edge and shadow. A window shadow on top of it shows as a
        // dark square layer around the rounded glass.
        window.hasShadow = false
        window.level = .popUpMenu
        window.collectionBehavior = [.transient, .ignoresCycle, .canJoinAllSpaces]
        window.isReleasedWhenClosed = false
        window.setAccessibilityRole(.popover)
        // Dark glass with light text in both light and dark mode, as Island is.
        window.appearance = NSAppearance(named: .darkAqua)

        content.autoresizingMask = [.width, .height]
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            // The same glass as Island: the regular (frosted) style with a 20% black dim, so
            // white text stays readable whatever is behind the panel.
            glass.cornerRadius = 22
            glass.style = .regular
            glass.tintColor = NSColor(white: 0, alpha: 0.2)
            glass.contentView = content
            holder = glass
        } else {
            let blur = NSVisualEffectView()
            blur.material = .menu
            blur.blendingMode = .behindWindow
            blur.state = .active
            blur.wantsLayer = true
            blur.layer?.cornerRadius = 14
            blur.layer?.masksToBounds = true
            blur.addSubview(content)
            holder = blur
        }
        let root = Backdrop()
        root.onClick = { [weak self] in self?.close() }
        root.addSubview(holder)
        window.contentView = root
        window.onKey = { [weak self] event in self?.key(event) ?? false }
        NotificationCenter.default.addObserver(self, selector: #selector(lostKey), name: NSWindow.didResignKeyNotification,
                                               object: window)
    }

    /// Opens the panel under the menu bar icon, or closes it if it is open.
    func toggle(under button: NSStatusBarButton, rows: @escaping () -> [GlassRow]) {
        if isOpen { close(); return }
        self.rows = rows
        anchor = button
        reload()
        window.makeKeyAndOrderFront(nil)
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] _ in self?.close()
        }
    }

    func close() {
        guard isOpen else { return }
        if let monitor = outsideClicks { NSEvent.removeMonitor(monitor) }
        outsideClicks = nil
        window.orderOut(nil)
    }

    @objc private func lostKey() {
        // Clicking the icon again also takes key away; its own click handler closes the panel.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isOpen, !self.window.isKeyWindow, NSApp.modalWindow == nil else { return }
            if let button = self.anchor, let w = button.window,
               w.frame.contains(NSEvent.mouseLocation), NSEvent.pressedMouseButtons != 0 { return }
            self.close()
        }
    }

    /// Builds the rows again, in place. Safe to call when the panel is closed.
    func reload() {
        content.subviews.forEach { $0.removeFromSuperview() }
        lines = []
        focus = -1
        let pad: CGFloat = 6, inner = width - pad * 2
        var y = pad
        for row in rows() {
            let view: NSView
            switch row {
            case .header(let text):
                view = Caption(text, width: inner)
            case .note(let text):
                view = Note(text, width: inner)
            case .separator:
                view = Rule(width: inner)
            case .action(let title, let detail, let checked, let enabled, let run):
                let line = ActionLine(title: title, detail: checked ? "✓" : detail, enabled: enabled, width: inner) { [weak self] in
                    self?.close()
                    run()
                }
                if enabled { lines.append(line) }
                view = line
            case .card(let title, let texts, let buttons):
                view = Card(title: title, lines: texts, buttons: buttons, width: inner)
            }
            view.setFrameOrigin(NSPoint(x: pad, y: y))
            content.addSubview(view)
            y += view.frame.height
        }
        let height = y + pad
        let m = margin
        var frame = NSRect(x: 0, y: 0, width: width + m * 2, height: height + m * 2)
        if let button = anchor, let host = button.window {
            let icon = host.convertToScreen(button.convert(button.bounds, to: nil))
            var x = icon.midX - width / 2
            if let screen = host.screen?.visibleFrame {
                x = min(max(x, screen.minX + 8), screen.maxX - width - 8)
            }
            frame.origin = NSPoint(x: x - m, y: icon.minY - height - 6 - m)
        }
        window.setFrame(frame, display: true)
        holder.frame = NSRect(x: m, y: m, width: width, height: height)
        content.frame = holder.bounds
    }

    /// Arrow keys move through the clickable lines, Return picks one, Escape closes.
    private func key(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 53: close()                                   // Escape
        case 125, 126:                                     // down, up
            guard !lines.isEmpty else { return true }
            if focus >= 0 { lines[focus].lit = false }
            let step = event.keyCode == 125 ? 1 : -1
            focus = focus < 0 ? (step > 0 ? 0 : lines.count - 1) : (focus + step + lines.count) % lines.count
            lines[focus].lit = true
        case 36, 76:                                       // Return, Enter
            if focus >= 0 { lines[focus].press() }
        default: return false
        }
        return true
    }
}

/// The clear area around the glass. A click there closes the panel.
private final class Backdrop: NSView {
    var onClick: (() -> Void)?
    override func mouseDown(with event: NSEvent) { onClick?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class Flipped: NSView {
    override var isFlipped: Bool { true }
}

private func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSTextField {
    let field = NSTextField(labelWithString: text)
    field.font = .systemFont(ofSize: size, weight: weight)
    field.textColor = color
    field.lineBreakMode = .byTruncatingMiddle
    return field
}

private final class Caption: NSView {
    init(_ text: String, width: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 24))
        let field = label(text, size: 11, weight: .semibold, color: .secondaryLabelColor)
        field.frame = NSRect(x: 10, y: 4, width: width - 20, height: 15)
        addSubview(field)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
}

private final class Note: NSView {
    init(_ text: String, width: CGFloat) {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: 11)
        field.textColor = .secondaryLabelColor
        let fit = field.sizeThatFits(NSSize(width: width - 20, height: 400))
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: fit.height + 8))
        field.frame = NSRect(x: 10, y: 4, width: width - 20, height: fit.height)
        addSubview(field)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
}

private final class Rule: NSView {
    init(width: CGFloat) { super.init(frame: NSRect(x: 0, y: 0, width: width, height: 11)) }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.14).setFill()
        NSRect(x: 10, y: 5, width: bounds.width - 20, height: 1).fill()
    }
}

/// Something that lights up under the pointer and can be pressed.
private class Pressable: NSView {
    var lit = false { didSet { needsDisplay = true } }
    let enabled: Bool
    private let run: () -> Void

    init(frame: NSRect, name: String, enabled: Bool, run: @escaping () -> Void) {
        self.enabled = enabled
        self.run = run
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(name)
        setAccessibilityEnabled(enabled)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func press() { if enabled { run() } }
    override func accessibilityPerformPress() -> Bool { press(); return enabled }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }
    override func mouseEntered(with event: NSEvent) { if enabled { lit = true } }
    override func mouseExited(with event: NSEvent) { lit = false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { press() }
    }
}

private final class ActionLine: Pressable {
    init(title: String, detail: String, enabled: Bool, width: CGFloat, run: @escaping () -> Void) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 28), name: title, enabled: enabled, run: run)
        let tone: NSColor = enabled ? .labelColor : .tertiaryLabelColor
        let right = label(detail, size: 12, color: enabled ? .secondaryLabelColor : .tertiaryLabelColor)
        right.alignment = .right
        right.sizeToFit()
        let rw = detail.isEmpty ? 0 : right.frame.width + 4
        right.frame = NSRect(x: width - 10 - rw, y: 6, width: rw, height: 16)
        let left = label(title, size: 13, color: tone)
        left.frame = NSRect(x: 10, y: 5, width: width - 26 - rw, height: 17)
        addSubview(left)
        addSubview(right)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard lit else { return }
        NSColor.labelColor.withAlphaComponent(0.13).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14).fill()
    }
}

/// A button in a card. On macOS 26 and later it is a system glass button, so it catches
/// the light and reacts to the pointer the way the rest of the system's glass does.
private final class Chip: NSButton {
    private var run: () -> Void = {}

    convenience init(title: String, main: Bool, run: @escaping () -> Void) {
        self.init(title: title, target: nil, action: nil)
        self.run = run
        target = self
        action = #selector(pressed)
        font = .systemFont(ofSize: 12, weight: main ? .semibold : .regular)
        controlSize = .regular
        if #available(macOS 26.0, *) {
            bezelStyle = .glass
            borderShape = .capsule
            if main { bezelColor = NSColor.labelColor.withAlphaComponent(0.28) }
        } else {
            bezelStyle = .rounded
            if main { keyEquivalent = "\r" }
        }
        sizeToFit()
    }

    @objc private func pressed() { run() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class Card: NSView {
    init(title: String, lines: [String], buttons: [(title: String, run: () -> Void)], width: CGFloat) {
        let height = CGFloat(8 + 18 + lines.count * 15 + 8 + 28 + 10)
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))
        let head = label(title, size: 13, weight: .medium)
        head.frame = NSRect(x: 10, y: 8, width: width - 20, height: 17)
        addSubview(head)
        var y: CGFloat = 26
        for text in lines {
            let line = label(text, size: 11, color: .secondaryLabelColor)
            line.frame = NSRect(x: 10, y: y, width: width - 20, height: 14)
            line.toolTip = text
            addSubview(line)
            y += 15
        }
        var x: CGFloat = 10
        for (i, button) in buttons.enumerated() {
            let chip = Chip(title: button.title, main: i == 0, run: button.run)
            chip.setFrameOrigin(NSPoint(x: x, y: y + 8))
            addSubview(chip)
            x += chip.frame.width + 6
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(([title] + lines).joined(separator: ". "))
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
}
