import SwiftUI

/// The whole app screen: peers and their ports on one side, the chosen port's
/// page on the other. On a phone the two stack and a port pushes its page.
/// `controls` sits above the peers; the iOS app puts Start and Stop there.
public struct PaiShoView<Controls: View>: View {
    let store: PeerStore
    let controls: Controls
    @State private var selection: SidebarItem?
    @State private var sheet: Sheet?
    @State private var columns = NavigationSplitViewVisibility.automatic
    #if os(macOS)
    @State private var exposing: ExposeSheet.Start?
    @State private var failure: Failure?
    #endif
    @State private var open: UInt16?
    @State private var invite: String?
    @State private var inviting: Bool

    enum Sheet: Identifiable {
        #if os(iOS)
        case scan
        case accept(String)
        #else
        /// Add Peer, with an invitation in its box or none
        case add(String)
        #endif

        var id: String {
            switch self {
            #if os(iOS)
            case .scan: return "scan"
            case .accept(let invite): return "accept:" + invite
            #else
            case .add(let invite): return "add:" + invite
            #endif
            }
        }
    }

    /// `invite`, when given, opens the add-a-peer sheet with it filled in.
    /// `open`, when given, opens the first port with that number
    /// once a peer lists it. `inviting` opens the Add Peer sheet (macOS), and
    /// `exposing` the Expose Port sheet with that port filled in (macOS).
    public init(
        store: PeerStore,
        invite: String? = nil,
        open: UInt16? = nil,
        inviting: Bool = false,
        exposing: UInt16? = nil,
        @ViewBuilder controls: () -> Controls
    ) {
        self.store = store
        self.controls = controls()
        _invite = State(initialValue: invite)
        _open = State(initialValue: open)
        _inviting = State(initialValue: inviting)
        launchExposing = exposing
    }

    private let launchExposing: UInt16?

    /// The peer's port being looked at, if that is what is selected.
    private var opened: PortID? {
        if case .port(let id) = selection { return id }
        return nil
    }

    public var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            PeerList(store: store, selection: $selection, controls: controls, onAdd: add)
                .navigationTitle("Pai Sho")
                #if os(macOS)
                .navigationSplitViewColumnWidth(min: 220, ideal: 260)
                #endif
                .toolbar {
                    // Worded, not just an icon: this is how a peer is added.
                    ToolbarItemGroup(placement: .primaryAction) {
                        #if os(iOS)
                        Button(action: add) {
                            // A toolbar shows a Label as its icon alone, so
                            // the words go in by hand.
                            HStack(spacing: 6) {
                                Image(systemName: "qrcode.viewfinder")
                                Text("Add peer")
                            }
                        }
                        .accessibilityIdentifier("Scan")
                        #else
                        Button("Add Peer", action: add)
                        #endif
                    }
                }
        } detail: {
            if let selection = opened, let peer = store.peer(selection.peer) {
                // While the port is down (pai-sho restarting as the app comes
                // back, or the peer reconnecting), keep the page as it was,
                // at the address it comes back at.
                let live = store.url(for: selection)
                if let url = live ?? store.reached[selection] {
                    PortPage(
                        title: "\(store.title(for: peer)) / \(store.name(of: selection))",
                        url: url,
                        onLoad: { store.opened(selection) },
                        onLeave: { self.selection = nil }
                    )
                    #if os(macOS)
                    .startsAtTheTop(besideSidebar: columns != .detailOnly)
                    #endif
                    .overlay(alignment: .top) {
                        if live == nil {
                            Reconnecting(to: store.title(for: peer))
                        }
                    }
                    .animation(.default, value: live == nil)
                } else {
                    ContentUnavailableView(
                        "Not reachable yet",
                        systemImage: "network.slash",
                        description: Text("\(store.title(for: peer)) / \(store.name(of: selection)) opens once \(store.title(for: peer)) is online.")
                    )
                }
            } else if case .exposed(let port) = selection {
                #if os(macOS)
                ExposedPortPage(store: store, port: port)
                #endif
            } else {
                ContentUnavailableView(
                    "Nothing open",
                    systemImage: "network",
                    description: Text("Choose something a peer exposes.")
                )
            }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            #if os(iOS)
            case .scan:
                ScanSheet { code in self.sheet = .accept(code) }
            case .accept(let invite):
                AcceptSheet(store: store, invite: invite) { self.sheet = .scan }
            #else
            case .add(let invite):
                AddPeerSheet(store: store, invite: invite)
            #endif
            }
        }
        #if os(macOS)
        .sheet(item: $exposing) { start in
            ExposeSheet(store: store, start: start) { selection = .exposed($0) }
        }
        .failureAlert($failure)
        .environment(\.exposeActions, exposeActions)
        .focusedSceneValue(\.exposeActions, exposeActions)
        .onMenuBarRequest { request in
            switch request {
            case .item(let item): selection = item
            // One sheet at a time: another that is open stays.
            case .expose: if sheet == nil, exposing == nil { exposeActions.expose() }
            }
        }
        #endif
        .task { await store.watch() }
        .task {
            // On macOS a sheet presented while the window is still coming up
            // is sometimes dropped, so give the window a moment first.
            guard invite != nil || inviting || launchExposing != nil else { return }
            try? await Task.sleep(for: .milliseconds(500))
            #if os(macOS)
            if let launchExposing {
                exposing = .init(port: launchExposing)
                return
            }
            sheet = .add(invite ?? "")
            #else
            if let invite { sheet = .accept(invite) }
            #endif
            invite = nil
            inviting = false
        }
        .onChange(of: store.peers) {
            if let port = open,
               let peer = store.peers.first(where: { $0.ports.contains(port) && $0.address(port: port) != nil }) {
                open = nil
                selection = .port(PortID(peer: peer.key, port: port))
            }
            if let opened, store.peer(opened.peer)?.ports.contains(opened.port) != true {
                self.selection = nil
            }
        }
    }
}

extension PaiShoView {
    /// Opens the way to add a peer: the phone scans an invitation with its
    /// camera, and the Mac shows one and takes a pasted one.
    private func add() {
        #if os(iOS)
        sheet = .scan
        #else
        sheet = .add("")
        #endif
    }
}

#if os(macOS)
extension PaiShoView {
    /// What the sidebar and the Port menu can do with this Mac's ports.
    private var exposeActions: ExposeActions {
        var open: UInt16?
        if case .exposed(let port) = selection { open = port }
        return ExposeActions(
            open: open,
            stoppable: open.flatMap { store.grantees(of: $0).isEmpty ? nil : $0 },
            expose: { exposing = .init() },
            stop: { port in
                Task {
                    do {
                        try await store.unexpose(port: port)
                        if selection == .exposed(port) { selection = nil }
                    } catch {
                        failure = Failure(title: "Couldn't stop exposing \(port)", message: error.localizedDescription)
                    }
                }
            }
        )
    }
}
#endif

/// A row of the sidebar that opens something.
public enum SidebarItem: Hashable, Sendable {
    /// A peer's port
    case port(PortID)
    /// A port of this Mac's that peers can open
    case exposed(UInt16)
}

extension PaiShoView where Controls == EmptyView {
    public init(store: PeerStore, invite: String? = nil, open: UInt16? = nil, inviting: Bool = false) {
        self.init(store: store, invite: invite, open: open, inviting: inviting) { EmptyView() }
    }
}

/// Each peer, online or not, and the ports it exposes to us.
struct PeerList<Controls: View>: View {
    let store: PeerStore
    @Binding var selection: SidebarItem?
    let controls: Controls
    /// Opens the Scan sheet. On an iPad before iPadOS 26 the list carries its
    /// own Add peer row: there the sidebar shows no toolbar button, so the
    /// toolbar's Add peer never appeared.
    var onAdd: () -> Void = {}
    /// The row a peer's forgetting was asked from, which the confirmation
    /// points at.
    @State private var forgetting: String?
    @State private var renaming: Peer?
    @State private var newName = ""
    @State private var failure: Failure?

    var body: some View {
        List(selection: $selection) {
            controls
            #if os(iOS)
            if #unavailable(iOS 26), UIDevice.current.userInterfaceIdiom == .pad {
                Button(action: onAdd) {
                    Label("Add peer", systemImage: "qrcode.viewfinder")
                }
                .accessibilityIdentifier("Add peer row")
            }
            #endif
            ForEach(store.peers) { peer in
                Section {
                    if peer.ports.isEmpty {
                        peerMenu(Text("No ports").foregroundStyle(.tertiary), peer, row: "\(peer.key)/none")
                    }
                    ForEach(peer.ports, id: \.self) { port in
                        let id = PortID(peer: peer.key, port: port)
                        peerMenu(
                            NavigationLink(value: SidebarItem.port(id)) {
                                ThingRow(
                                    name: store.name(of: id),
                                    detail: store.sharesName(id) ? String(port) : nil,
                                    bound: peer.address(port: port) != nil
                                )
                            }
                            .help(whereabouts(id))
                            .accessibilityIdentifier("port-\(port)"),
                            peer, row: "\(peer.key)/\(port)", heading: whereabouts(id), page: store.url(for: id)
                        )
                    }
                } header: {
                    peerMenu(PeerHeader(title: store.title(for: peer), status: store.status(of: peer), path: peer.path), peer, row: "\(peer.key)/header", swipe: false)
                        .accessibilityIdentifier("peer-\(store.title(for: peer))")
                }
            }
            if !store.refused.isEmpty {
                Section {
                    ForEach(store.refused) { refused in
                        RefusedRow(refused: refused)
                    }
                } header: {
                    Text("Turned away")
                } footer: {
                    Text("Tried to connect without a live invitation of yours.")
                }
            }
            Section {
            } footer: {
                Credits()
            }
        }
        .alert(
            "Rename \(renaming.map { store.title(for: $0) } ?? "")",
            isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
            presenting: renaming
        ) { peer in
            TextField("Name", text: $newName)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                let name = newName
                Task {
                    do {
                        try await store.rename(peer, to: name)
                    } catch {
                        failure = Failure(title: "Couldn't rename it", message: error.localizedDescription)
                    }
                }
            }
        }
        .failureAlert($failure)
        .overlay {
            if store.peers.isEmpty {
                ContentUnavailableView {
                    Label("No peers", systemImage: "person.2")
                } description: {
                    if !store.reachable, store.processRunning == true {
                        // The app's own pai-sho is still coming up.
                        Text("Starting pai-sho...")
                    } else if let problem = store.problem {
                        Text(problem)
                    } else if store.loadedOnce {
                        #if os(iOS)
                        Text("Scan an invitation.")
                        #else
                        Text("Click Add Peer to connect another device.")
                        #endif
                    } else {
                        Text("Looking for pai-sho...")
                    }
                }
            }
        }
    }
}

extension PeerList {
    /// What a long press, or a swipe on a peer's ports, offers: rename it, or
    /// forget it after asking.
    @ViewBuilder
    func peerActions(_ peer: Peer, row: String) -> some View {
        Button(role: .destructive) {
            forgetting = row
        } label: {
            Label("Forget \(store.title(for: peer))", systemImage: "trash")
        }
        Button {
            newName = peer.name ?? ""
            renaming = peer
        } label: {
            Label("Rename", systemImage: "pencil")
        }
    }
}

extension PeerList {
    /// The number a row's name stands in for, and the address it answers at
    /// here, for use outside the app: "Port 3093 at env-a.localhost:52311".
    func whereabouts(_ id: PortID) -> String {
        guard let url = store.url(for: id), let host = url.host, let local = url.port else { return "Port \(id.port)" }
        return "Port \(id.port) at \(host):\(local)"
    }

    /// A row of a peer's, with its actions on a long press and a swipe. The
    /// confirmation to forget it points at this row, so it sits next to the
    /// finger rather than wherever the list begins.
    /// `heading` is a line above the menu's actions, and `page` the address
    /// the Mac's menu can copy.
    func peerMenu(_ content: some View, _ peer: Peer, row: String, heading: String? = nil, page: URL? = nil, swipe: Bool = true) -> some View {
        content
            .contextMenu {
                if let heading {
                    Section(heading) {
                        #if os(macOS)
                        if let page {
                            Button("Copy Address") { copyAddress(of: page) }
                        }
                        #endif
                        peerActions(peer, row: row)
                    }
                } else {
                    peerActions(peer, row: row)
                }
            }
            .swipeActions { if swipe { peerActions(peer, row: row) } }
            .confirmationDialog(
                "Forget \(store.title(for: peer))?",
                isPresented: Binding(
                    get: { forgetting == row },
                    set: { if !$0, forgetting == row { forgetting = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Forget", role: .destructive) {
                    Task {
                        do {
                            try await store.forget(peer)
                        } catch {
                            failure = Failure(title: "Couldn't forget it", message: error.localizedDescription)
                        }
                    }
                }
            } message: {
                Text("Its ports close here. To connect again, take up a new invitation from it.")
            }
    }
}

/// An action that failed, for the alert that says so.
struct Failure {
    let title: String
    let message: String
}

extension View {
    /// An alert that says `failure`, until dismissed.
    func failureAlert(_ failure: Binding<Failure?>) -> some View {
        alert(
            failure.wrappedValue?.title ?? "",
            isPresented: Binding(get: { failure.wrappedValue != nil }, set: { if !$0 { failure.wrappedValue = nil } }),
            presenting: failure.wrappedValue
        ) { _ in
            Button("OK") {}
        } message: { failure in
            Text(failure.message)
        }
    }
}

/// "Version 0.5.4 (26)": the release, then the build, as TestFlight shows them.
var appVersion: String {
    let info = Bundle.main.infoDictionary ?? [:]
    let release = info["CFBundleShortVersionString"] as? String ?? "?"
    let build = info["CFBundleVersion"] as? String ?? "?"
    return "Version \(release) (\(build))"
}

struct PeerHeader: View {
    var title: String
    var status: PeerStatus
    /// "direct" or "relay" while online, from a daemon that says
    var path: String? = nil

    private var label: String {
        switch status {
        case .connecting, .starting: return "\(status.rawValue)..."
        case .online where path == "direct": return "direct"
        case .online where path == "relay": return "relayed"
        default: return status.rawValue
        }
    }

    private var dot: Color {
        switch status {
        case .online: return .green
        case .connecting, .starting: return .orange
        default: return Color.secondary.opacity(0.5)
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(dot)
                .frame(width: 8, height: 8)
            Text(title)
            Spacer()
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// A key turned away at the door: the start of the key, why, and how often.
/// Its menu copies the whole key, for `invite <key>`.
struct RefusedRow: View {
    var refused: Refused

    var body: some View {
        HStack {
            Text(refused.key.prefix(8))
                .font(.body.monospaced())
            Text(refused.why)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Text(refused.count == 1 ? "once" : "\(refused.count) tries")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(refused.last, style: .time)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .contextMenu {
            Button {
                #if os(iOS)
                UIPasteboard.general.string = refused.key
                #else
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(refused.key, forType: .string)
                #endif
            } label: {
                Label("Copy key", systemImage: "doc.on.doc")
            }
        }
        .accessibilityIdentifier("refused-\(refused.key.prefix(8))")
    }
}

/// A small note over a page whose port is down for now.
struct Reconnecting: View {
    var to: String
    init(to: String) { self.to = to }

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("Reconnecting to \(to)...")
                .font(.footnote)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .padding(.top, 8)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

/// A row for something that can be opened, greyed out until it can be, with
/// a detail at its end.
struct ThingRow: View {
    var name: String
    var detail: String?
    var bound: Bool

    var body: some View {
        HStack {
            Text(name)
                .monospacedDigit()
                .foregroundStyle(bound ? .primary : .tertiary)
                .lineLimit(1)
            if let detail {
                Spacer()
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(bound ? .secondary : .tertiary)
                    .lineLimit(1)
            }
        }
    }
}
