#if os(macOS)
import SwiftUI

/// What the sidebar and the Port menu can do with this Mac's ports, handed
/// down by the window they act on.
public struct ExposeActions {
    /// The port whose page is open
    var open: UInt16?
    /// That port, while a peer can open it
    var stoppable: UInt16?
    /// Open the Expose Port sheet.
    var expose: () -> Void
    var stop: (UInt16) -> Void
}

extension EnvironmentValues {
    @Entry var exposeActions: ExposeActions?
}

extension FocusedValues {
    @Entry var exposeActions: ExposeActions?
}

/// The Port menu, between View and Window. An action that has nothing to act
/// on is dimmed rather than hidden.
public struct ExposeCommands: Commands {
    @FocusedValue(\.exposeActions) private var actions

    public init() {}

    public var body: some Commands {
        CommandMenu("Port") {
            Button("Expose Port…") { actions?.expose() }
                .disabled(actions == nil)
            Button(actions?.stoppable.map { "Stop Exposing \($0)" } ?? "Stop Exposing") {
                if let actions, let port = actions.stoppable { actions.stop(port) }
            }
            .disabled(actions?.stoppable == nil)
        }
    }
}

/// The ports this Mac exposes, each with who can open it, and a row to expose
/// another. For the sidebar's This Mac section.
public struct ExposedRows: View {
    let store: PeerStore
    @Environment(\.exposeActions) private var actions

    public init(store: PeerStore) {
        self.store = store
    }

    /// A port stays listed while its page is open, even once no peer can open
    /// it, so that unticking the last peer does not close the page.
    private var ports: [UInt16] {
        let exposed = store.exposed.map(\.port)
        guard let open = actions?.open, !exposed.contains(open) else { return exposed }
        return (exposed + [open]).sorted()
    }

    public var body: some View {
        ForEach(ports, id: \.self) { port in
            NavigationLink(value: SidebarItem.exposed(port)) {
                ThingRow(name: String(port), detail: names(port), bound: store.reachable)
            }
            .contextMenu {
                if !store.grantees(of: port).isEmpty {
                    Button("Stop Exposing", systemImage: "stop.circle") { actions?.stop(port) }
                }
            }
            .accessibilityIdentifier("exposed-\(port)")
        }
        Button {
            actions?.expose()
        } label: {
            Label("Expose Port…", systemImage: "plus")
        }
        .buttonStyle(.borderless)
        .disabled(!store.reachable)
        .accessibilityIdentifier("expose-port")
    }

    private func names(_ port: UInt16) -> String {
        let titles = store.grantees(of: port).map { store.title(forKey: $0) }
        return titles.isEmpty ? "No one" : titles.sorted().joined(separator: ", ")
    }
}

/// An exposed port: a box for each peer, ticked when it can open the port,
/// and a button to stop exposing it.
struct ExposedPortPage: View {
    let store: PeerStore
    let port: UInt16
    @State private var failure: Failure?
    @Environment(\.exposeActions) private var actions

    /// Every peer, and anyone else the port is still granted to.
    private var keys: [String] {
        let known = store.peers.map(\.key)
        return known + store.grantees(of: port).filter { !known.contains($0) }
    }

    var body: some View {
        let to = store.grantees(of: port)
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Port \(String(port))")
                        .font(.title2.bold())
                    Text(to.isEmpty ? "Not exposed. No peer can open it." : "Exposed from this Mac while Pai Sho is open.")
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Peers that can open it")
                        .font(.headline)
                    ForEach(keys, id: \.self) { key in
                        Toggle(store.title(forKey: key), isOn: Binding(
                            get: { to.contains(key) },
                            set: { on in set(key, on) }
                        ))
                        .toggleStyle(.checkbox)
                        .accessibilityIdentifier("grant-\(store.title(forKey: key))")
                    }
                }
                Button("Stop Exposing") { actions?.stop(port) }
                    .disabled(to.isEmpty)
                    .accessibilityIdentifier("stop-exposing")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(32)
        }
        .disabled(!store.reachable)
        .failureAlert($failure)
    }

    private func set(_ key: String, _ on: Bool) {
        Task {
            do {
                if on {
                    try await store.expose(port: port, to: [key])
                } else {
                    try await store.unexpose(port: port, to: key)
                }
            } catch {
                failure = Failure(title: "Couldn't change who can open \(port)", message: error.localizedDescription)
            }
        }
    }
}

/// Expose a port: its number, and which peers can open it.
struct ExposeSheet: View {
    /// What the sheet opens with.
    struct Start: Identifiable {
        let id = UUID()
        var port: UInt16?
    }

    let store: PeerStore
    /// Called with the port once it is exposed.
    let done: (UInt16) -> Void
    @State private var text: String
    @State private var chosen: Set<String> = []
    @State private var busy = false
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss
    @FocusState private var portFocused: Bool

    init(store: PeerStore, start: Start, done: @escaping (UInt16) -> Void) {
        self.store = store
        self.done = done
        _text = State(initialValue: start.port.map { String($0) } ?? "")
    }

    /// What typing leaves in the port field: digits, and no more than a port
    /// number has.
    nonisolated static func digits(_ typed: String) -> String {
        String(typed.filter { $0.isASCII && $0.isNumber }.prefix(5))
    }

    nonisolated static func port(_ text: String) -> UInt16? {
        UInt16(text).flatMap { $0 > 0 ? $0 : nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Expose a Port")
                .font(.headline)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 14) {
                GridRow {
                    Text("Port").gridColumnAlignment(.trailing)
                    HStack {
                        TextField("Port", text: $text, prompt: Text("8080"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .monospacedDigit()
                            .frame(width: 80)
                            .focused($portFocused)
                            .onChange(of: text) { _, typed in
                                let digits = Self.digits(typed)
                                if digits != typed { text = digits }
                            }
                            .accessibilityIdentifier("port")
                        Text("1 to 65535")
                            .font(.callout)
                            .foregroundStyle(text.isEmpty || Self.port(text) != nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                    }
                }
                GridRow {
                    Text("To")
                    if store.peers.isEmpty {
                        Text("No peers yet. Add one first.")
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(store.peers) { peer in
                                Toggle(store.title(for: peer), isOn: Binding(
                                    get: { chosen.contains(peer.key) },
                                    set: { if $0 { chosen.insert(peer.key) } else { chosen.remove(peer.key) } }
                                ))
                                .toggleStyle(.checkbox)
                                .accessibilityIdentifier("to-\(store.title(for: peer))")
                            }
                        }
                    }
                }
            }
            if let problem {
                Text(problem).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Expose", action: expose)
                    .keyboardShortcut(.defaultAction)
                    .disabled(Self.port(text) == nil || chosen.isEmpty)
                    .accessibilityIdentifier("expose")
            }
        }
        .disabled(busy)
        .padding(20)
        .frame(width: 400)
        .onAppear { portFocused = true }
    }

    private func expose() {
        guard !busy, let port = Self.port(text), !chosen.isEmpty else { return }
        busy = true
        problem = nil
        Task {
            do {
                try await store.expose(port: port, to: chosen.sorted())
                done(port)
                dismiss()
            } catch {
                problem = error.localizedDescription
            }
            busy = false
        }
    }
}
#endif
