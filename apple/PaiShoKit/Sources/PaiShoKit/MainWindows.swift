#if os(macOS)
import SwiftUI

/// The app's open windows, and what the menu bar has asked one of them to
/// show.
@MainActor
@Observable
public final class MainWindows {
    enum Request: Equatable {
        case item(SidebarItem)
        /// The Expose Port sheet
        case expose
    }

    /// The id the app gives its window group
    public nonisolated static let id = "main"

    /// Brings the app in front of the others. Replaced in tests, which must not.
    @ObservationIgnored public var activate: () -> Void = { NSApp.activate(ignoringOtherApps: true) }

    private var open: [NSWindow] = []
    private(set) var request: Request?
    /// The window the request is for. Nil when it is for one still opening.
    @ObservationIgnored private weak var target: NSWindow?

    public init() {}

    var isOpen: Bool { !open.isEmpty }

    /// Bring the frontmost window forward, or open one with `opening` when
    /// all are closed, and have it show `request`.
    func show(_ request: Request?, opening: () -> Void) {
        let window = NSApp.orderedWindows.first { open.contains($0) } ?? open.last
        target = window
        self.request = request
        if let window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            opening()
        }
        activate()
    }

    /// The request, if it is for `window`. It is handed over once.
    func take(for window: NSWindow) -> Request? {
        guard let request, target == nil || target === window else { return nil }
        self.request = nil
        return request
    }

    func opened(_ window: NSWindow) {
        if !open.contains(window) { open.append(window) }
    }

    func closed(_ window: NSWindow) {
        open.removeAll { $0 === window }
    }
}

extension View {
    /// Lists this view's window among the open ones, and hands `act` what the
    /// menu bar asks of it.
    func onMenuBarRequest(_ act: @escaping (MainWindows.Request) -> Void) -> some View {
        modifier(MenuBarRequests(act: act))
    }
}

private struct MenuBarRequests: ViewModifier {
    let act: (MainWindows.Request) -> Void
    @Environment(MainWindows.self) private var windows: MainWindows?
    @State private var held = Held()

    /// The window this view is in, held weakly, or it would keep itself alive.
    private struct Held {
        weak var window: NSWindow?
    }

    func body(content: Content) -> some View {
        content
            .background(WindowReader { window in
                held.window = window
                opened()
            })
            // A closed window may be kept, and the same one shown again.
            .onAppear(perform: opened)
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
                if let window = held.window, note.object as? NSWindow === window { windows?.closed(window) }
            }
            .onChange(of: windows?.request) { take() }
    }

    private func opened() {
        guard let window = held.window else { return }
        windows?.opened(window)
        take(opening: true)
    }

    private func take(opening: Bool = false) {
        guard let window = held.window, let request = windows?.take(for: window) else { return }
        Task {
            // A sheet presented while the window is still coming up is
            // sometimes dropped, so give the window a moment first.
            if opening, request == .expose { try? await Task.sleep(for: .milliseconds(500)) }
            act(request)
        }
    }
}

/// Says which window it is in, once it is.
private struct WindowReader: NSViewRepresentable {
    let found: (NSWindow) -> Void

    func makeNSView(context: Context) -> Reader {
        let view = Reader()
        view.found = found
        return view
    }

    func updateNSView(_ view: Reader, context: Context) {}

    final class Reader: NSView {
        var found: (NSWindow) -> Void = { _ in }

        override func viewDidMoveToWindow() {
            // Not during the view update that moved it.
            Task { @MainActor [weak self] in
                if let self, let window { found(window) }
            }
        }
    }
}
#endif
