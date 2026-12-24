#if os(macOS)
import SwiftUI

/// Pai Sho's icon in the menu bar, and the Settings window, whose one setting
/// hides the icon.
public struct MenuBar: Scene {
    let store: PeerStore
    let process: any RunningSwitch
    let windows: MainWindows
    @AppStorage(Self.shownKey) private var shown = true
    @State private var icon: MenuBarIcon?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    static let shownKey = "menuBarIcon"

    public init(store: PeerStore, process: any RunningSwitch, windows: MainWindows) {
        self.store = store
        self.process = process
        self.windows = windows
    }

    public var body: some Scene {
        Settings {
            Form {
                Toggle("Show Pai Sho in the menu bar", isOn: $shown)
                    .accessibilityIdentifier("menu-bar-icon")
            }
            .padding(24)
            .fixedSize()
        }
        .onChange(of: shown, initial: true) {
            if shown, icon == nil {
                icon = MenuBarIcon(
                    store: store,
                    process: process,
                    windows: windows,
                    openWindow: { openWindow(id: MainWindows.id) },
                    openSettings: { openSettings() },
                    removed: { shown = false }
                )
            } else if !shown {
                icon?.remove()
                icon = nil
            }
        }
    }
}

/// The icon and its menu. SwiftUI's own menu cannot hold a switch, or text at
/// the right, so this is AppKit's. What can be picked is a plain menu item,
/// and only the headings are views, so the keyboard, VoiceOver and the
/// highlight are the system's.
@MainActor
final class MenuBarIcon: NSObject, NSMenuDelegate {
    private let store: PeerStore
    private let process: any RunningSwitch
    private let windows: MainWindows
    private let openWindow: () -> Void
    private let openSettings: () -> Void

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let menu = NSMenu()
    private var visible: NSKeyValueObservation?
    /// What the menu shows
    private var rows: [MenuRow] = []
    private var isOpen = false
    /// What the switch was just set to, until pai-sho has done it
    private var turning: Bool?
    /// Refreshes the peers while no window is open to do it.
    private var watch: Task<Void, Never>?

    init(
        store: PeerStore,
        process: any RunningSwitch,
        windows: MainWindows,
        openWindow: @escaping () -> Void,
        openSettings: @escaping () -> Void,
        removed: @escaping @MainActor () -> Void
    ) {
        self.store = store
        self.process = process
        self.windows = windows
        self.openWindow = openWindow
        self.openSettings = openSettings
        super.init()
        // Four tiles around a board's centre, as on the app's icon.
        item.button?.image = NSImage(systemSymbolName: "circle.grid.cross", accessibilityDescription: "Pai Sho")
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu
        // Dragged out of the menu bar with Cmd, it is the setting turned off.
        item.behavior = .removalAllowed
        item.isVisible = true
        visible = item.observe(\.isVisible, options: .new) { _, change in
            if change.newValue == false { Task { @MainActor in removed() } }
        }
        watchWithoutWindows()
    }

    func remove() {
        visible = nil
        watch?.cancel()
        NSStatusBar.system.removeStatusItem(item)
    }

    private func watchWithoutWindows() {
        watch?.cancel()
        let open = withObservationTracking { windows.isOpen } onChange: { [weak self] in
            Task { @MainActor in
                if let self, self.visible != nil { self.watchWithoutWindows() }
            }
        }
        watch = open ? nil : Task { [store] in await store.watch() }
    }

    // MARK: The menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        update()
    }

    func menuWillOpen(_ menu: NSMenu) {
        isOpen = true
        follow()
        Task { await store.refresh() }
    }

    func menuDidClose(_ menu: NSMenu) {
        isOpen = false
    }

    /// Keep the open menu up to date.
    private func follow() {
        guard isOpen else { return }
        withObservationTracking { update() } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
    }

    /// Bring the menu in line with the peers and pai-sho. A row that is still
    /// there keeps its item, so that a highlight stays where it is.
    private func update() {
        let next = MenuRow.all(store: store, process: process, turning: turning)
        guard next != rows || menu.items.isEmpty else { return }
        for change in next.map(\.id).difference(from: rows.map(\.id)) {
            switch change {
            case .remove(let at, _, _): menu.removeItem(at: at)
            case .insert(let at, _, _): menu.insertItem(blank(for: next[at]), at: at)
            }
        }
        rows = next
        let width = MenuWidth.fitting(rows)
        for (row, item) in zip(rows, menu.items) { fill(item, with: row, width: width) }
    }

    private func blank(for row: MenuRow) -> NSMenuItem {
        if row.kind == .line { return .separator() }
        let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        item.target = self
        return item
    }

    private func fill(_ item: NSMenuItem, with row: MenuRow, width: CGFloat) {
        switch row.kind {
        case .line:
            break
        case .top(let state, let on, let failed, let busy):
            let view = item.view as? TopView ?? TopView { [weak self] in self?.turn(on: $0) }
            view.show(title: row.title, state: state, on: on, failed: failed, busy: busy, width: width)
            item.view = view
            item.title = row.title
            item.setAccessibilityLabel("\(row.title), \(state)")
            item.action = #selector(flip)
        case .machine(let up, let state):
            let view = item.view as? MachineView ?? MachineView()
            view.show(name: row.title, up: up, state: state, width: width)
            item.view = view
            item.title = row.title
            item.setAccessibilityLabel(view.accessibilityLabel())
            item.isEnabled = false
        case .item(let detail, let pick, let under):
            item.indentationLevel = under ? 1 : 0
            item.representedObject = pick
            item.isEnabled = pick != nil
            item.action = #selector(picked(_:))
            write(row, on: item, width: width)
        case .shortcut(let key, let pick):
            item.title = row.title
            item.representedObject = pick
            item.action = #selector(picked(_:))
            item.keyEquivalent = key
            item.isHidden = true
            item.allowsKeyEquivalentWhenHidden = true
        }
    }

    private func write(_ row: MenuRow, on item: NSMenuItem, width: CGFloat) {
        guard case .item(let detail, _, let under) = row.kind else { return }
        let room = width - 2 * MenuWidth.edge - (under ? MenuWidth.indent : 0)
        item.title = MenuWidth.cut(row.title, detail: detail, to: room)
        item.setAccessibilityLabel(detail.map { "\(row.title), \($0)" } ?? row.title)
        guard let detail else { return item.attributedTitle = nil }
        let end = NSMutableParagraphStyle()
        end.tabStops = [NSTextTab(textAlignment: .right, location: room)]
        var look: [NSAttributedString.Key: Any] = [.font: NSFont.menuFont(ofSize: 0), .paragraphStyle: end]
        let text = NSMutableAttributedString(string: "\(item.title)\t", attributes: look)
        // Dimmed, but not on the highlight, where it would be hard to read.
        if !item.isHighlighted { look[.foregroundColor] = NSColor.secondaryLabelColor }
        text.append(NSAttributedString(string: detail, attributes: look))
        item.attributedTitle = text
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        // The item is highlighted once this returns.
        Task {
            let width = MenuWidth.fitting(rows)
            for (row, item) in zip(rows, menu.items) {
                if case .item(_?, _, _) = row.kind { write(row, on: item, width: width) }
                (item.view as? TopView)?.highlight(item.isHighlighted)
            }
        }
    }

    // MARK: What a pick does

    @objc private func picked(_ item: NSMenuItem) {
        switch item.representedObject as? MenuRow.Pick {
        case .show(let request):
            windows.show(request, opening: openWindow)
        case .settings:
            windows.activate()
            openSettings()
        case .quit:
            NSApp.terminate(nil)
        case nil:
            break
        }
    }

    /// The top row picked with the keyboard
    @objc private func flip() {
        turn(on: !(turning ?? process.running))
    }

    private func turn(on: Bool) {
        guard turning == nil else { return }
        turning = on
        update()
        Task {
            await process.turn(on: on)
            store.processRunning = process.running
            await store.refresh()
            turning = nil
            update()
        }
    }
}

/// Where things go in the menu. Its items are laid out by the system, and the
/// numbers here are where it puts them.
@MainActor
enum MenuWidth {
    /// The gap between the menu's edge and its text
    static let edge: CGFloat = 16
    /// How far in the items under a machine are
    static let indent: CGFloat = 12
    static let between: CGFloat = 26
    static let range: ClosedRange<CGFloat> = 290...400

    static func of(_ text: String, _ font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    /// Wide enough for every row, within `range`.
    static func fitting(_ rows: [MenuRow]) -> CGFloat {
        let font = NSFont.menuFont(ofSize: 0)
        let widest = rows.map { row -> CGFloat in
            switch row.kind {
            case .line, .top, .shortcut: return 0
            case .machine(_, let state):
                return indent + of(row.title, .boldSystemFont(ofSize: font.pointSize)) + (state.map { between + of($0, font) } ?? 0)
            case .item(let detail, _, let under):
                return (under ? indent : 0) + of(row.title, font) + (detail.map { between + of($0, font) } ?? 0)
            }
        }.max() ?? 0
        return min(max(widest + 2 * edge, range.lowerBound), range.upperBound)
    }

    /// The title, short enough to leave space for `detail` in `room`.
    static func cut(_ title: String, detail: String?, to room: CGFloat) -> String {
        let font = NSFont.menuFont(ofSize: 0)
        let room = room - (detail.map { between + of($0, font) } ?? 0)
        guard of(title, font) > room else { return title }
        var kept = title
        while !kept.isEmpty, of(kept + "\u{2026}", font) > room { kept.removeLast() }
        return kept.trimmingCharacters(in: .whitespaces) + "\u{2026}"
    }
}

private func label(_ font: NSFont, _ color: NSColor) -> NSTextField {
    let field = NSTextField(labelWithString: "")
    field.font = font
    field.textColor = color
    field.lineBreakMode = .byTruncatingTail
    field.setAccessibilityElement(false)
    return field
}

/// The app's name, how it is doing, and the switch that starts and stops it.
final class TopView: NSView {
    private let title = label(.boldSystemFont(ofSize: NSFont.menuFont(ofSize: 0).pointSize), .labelColor)
    private let state = label(.menuFont(ofSize: NSFont.smallSystemFontSize), .secondaryLabelColor)
    private let toggle = NSSwitch()
    private let turn: (Bool) -> Void
    private var ringed = false

    init(turn: @escaping (Bool) -> Void) {
        self.turn = turn
        super.init(frame: .zero)
        state.maximumNumberOfLines = 3
        state.cell?.wraps = true
        state.cell?.truncatesLastVisibleLine = true
        toggle.controlSize = .small
        toggle.target = self
        toggle.action = #selector(flipped)
        toggle.setAccessibilityLabel("Pai Sho")
        [title, state, toggle].forEach(addSubview)
        // The menu may change the switch's size, so it is held by its edge.
        toggle.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            toggle.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -MenuWidth.edge),
            toggle.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    @objc private func flipped() {
        turn(toggle.state == .on)
    }

    func show(title: String, state: String, on: Bool, failed: Bool, busy: Bool, width: CGFloat) {
        self.title.stringValue = title
        self.state.stringValue = state
        self.state.textColor = failed ? .systemRed : .secondaryLabelColor
        self.state.lineBreakMode = failed ? .byWordWrapping : .byTruncatingTail
        toggle.setAccessibilityHelp(state)
        let now: NSControl.StateValue = on ? .on : .off
        if toggle.state != now { toggle.state = now }
        toggle.isEnabled = !busy

        let text = width - 2 * MenuWidth.edge - toggle.intrinsicContentSize.width - 12
        let height = self.state.sizeThatFits(NSSize(width: text, height: .greatestFiniteMagnitude)).height
        self.title.frame = NSRect(x: MenuWidth.edge - 2, y: 4, width: text, height: 17)
        self.state.frame = NSRect(x: MenuWidth.edge - 2, y: 21, width: text, height: height)
        frame.size = NSSize(width: width, height: 21 + height + 5)
    }

    /// Ring the switch when the arrow keys are on it.
    func highlight(_ on: Bool) {
        ringed = on && NSApp.currentEvent?.type == .keyDown
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard ringed else { return }
        NSColor.keyboardFocusIndicatorColor.setStroke()
        let ring = toggle.frame.insetBy(dx: -3, dy: -3)
        let path = NSBezierPath(roundedRect: ring, xRadius: ring.height / 2, yRadius: ring.height / 2)
        path.lineWidth = 3
        path.stroke()
    }
}

/// A machine's name, with a dot and its state.
final class MachineView: NSView {
    private let name = label(.boldSystemFont(ofSize: NSFont.menuFont(ofSize: 0).pointSize), .labelColor)
    private let state = label(.menuFont(ofSize: 0), .secondaryLabelColor)
    private var up = false

    init() {
        super.init(frame: .zero)
        state.alignment = .right
        [name, state].forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func show(name: String, up: Bool, state: String?, width: CGFloat) {
        self.up = up
        self.name.stringValue = name
        self.name.textColor = up ? .labelColor : .secondaryLabelColor
        self.state.stringValue = state ?? ""
        setAccessibilityLabel([name, state].compactMap { $0 }.joined(separator: ", "))
        frame.size = NSSize(width: width, height: 24)
        // A label keeps a little space on each side of its text.
        let stateWidth = state.map { MenuWidth.of($0, .menuFont(ofSize: 0)) + 6 } ?? 0
        let x = MenuWidth.edge + MenuWidth.indent - 2
        self.state.frame = NSRect(x: width - MenuWidth.edge - stateWidth + 2, y: 4, width: stateWidth, height: 17)
        self.name.frame = NSRect(x: x, y: 4, width: self.state.frame.minX - x - 8, height: 17)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        (up ? NSColor.systemGreen : NSColor.tertiaryLabelColor).setFill()
        NSBezierPath(ovalIn: NSRect(x: MenuWidth.edge, y: 8.5, width: 7, height: 7)).fill()
    }
}
#endif
