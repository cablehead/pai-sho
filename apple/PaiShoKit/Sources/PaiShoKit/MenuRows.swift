import Foundation

/// The app's own pai-sho, which its Running switch starts and stops.
@MainActor
public protocol RunningSwitch: AnyObject {
    var running: Bool { get }
    /// Why it could not start or stop
    var problem: String? { get }
    /// Start it, or stop it and wait until it has.
    func turn(on: Bool) async
}

#if os(macOS)
/// A line of the menu bar's menu.
struct MenuRow: Equatable {
    enum Kind: Equatable {
        /// The app's name and state, beside the switch. While `busy`, the
        /// switch waits for pai-sho to start or stop.
        case top(state: String, on: Bool, failed: Bool, busy: Bool)
        /// A machine: a dot, green while it is `up`, then its name, with its
        /// state at the right
        case machine(up: Bool, state: String?)
        /// Something to pick, or nothing when `pick` is nil. `under` a
        /// machine it is indented. The `detail` is at the right.
        case item(detail: String?, pick: Pick?, under: Bool)
        /// A hidden item that Cmd and `key` pick. On a visible one, the key
        /// gets a column of its own, and pushes every `detail` to its left.
        case shortcut(key: String, pick: Pick)
        case line
    }

    enum Pick: Equatable {
        case show(MainWindows.Request?)
        case settings
        case quit
    }

    /// What tells it from the other rows, while the menu changes
    var id: String
    var title = ""
    var kind: Kind
}

extension MenuRow {
    /// The whole menu. `turning` is what the switch was just set to, until
    /// pai-sho has done it.
    @MainActor
    static func all(store: PeerStore, process: some RunningSwitch, turning: Bool?) -> [MenuRow] {
        let up = process.running && store.reachable && turning != false
        var rows = [top(store: store, process: process, turning: turning), line("peers")]

        for peer in store.peers {
            let status = up ? store.status(of: peer) : .stopped
            // While pai-sho is off, the top says so for all of them.
            let state = up && status != .online ? status.rawValue : nil
            rows.append(MenuRow(id: peer.key, title: store.title(for: peer), kind: .machine(up: status == .online, state: state)))
            if peer.ports.isEmpty {
                rows.append(item("\(peer.key) none", "No ports", nil))
            }
            for port in peer.ports {
                let id = PortID(peer: peer.key, port: port)
                // A peer that has just gone can keep its addresses for a while.
                let open = status == .online && peer.address(port: port) != nil
                rows.append(item(id.storageKey, name(of: id, in: store), open ? .show(.item(.port(id))) : nil))
            }
            rows.append(line(peer.key))
        }

        rows.append(MenuRow(id: "mac", title: "This Mac", kind: .machine(up: up, state: nil)))
        for exposed in store.exposed {
            let to = names(exposed.to.map { store.title(forKey: $0) })
            rows.append(item("mac:\(exposed.port)", "Port \(exposed.port)", up ? .show(.item(.exposed(exposed.port))) : nil, detail: to))
        }
        rows += [
            item("expose", "Expose Port\u{2026}", up ? .show(.expose) : nil),
            line("mac"),
            item("open", "Open Pai Sho", .show(nil), under: false),
            item("settings", "Settings\u{2026}", .settings, detail: "\u{2318} ,", under: false),
            MenuRow(id: "settings key", title: "Settings\u{2026}", kind: .shortcut(key: ",", pick: .settings)),
            item("quit", "Quit Pai Sho", .quit, detail: "\u{2318} Q", under: false),
            MenuRow(id: "quit key", title: "Quit Pai Sho", kind: .shortcut(key: "q", pick: .quit)),
        ]
        return rows
    }

    @MainActor
    private static func top(store: PeerStore, process: some RunningSwitch, turning: Bool?) -> MenuRow {
        let on = turning ?? process.running
        let state: String
        var failed = false
        if turning == false {
            state = "Turning off..."
        } else if turning == nil, let problem = process.problem {
            state = problem
            failed = true
        } else if !on {
            state = "Off"
        } else if !store.reachable {
            state = "Starting..."
        } else if store.peers.isEmpty {
            state = "No peers"
        } else {
            let online = store.peers.filter(\.online).count
            state = "\(online) of \(store.peers.count) \(store.peers.count == 1 ? "peer" : "peers") online"
        }
        return MenuRow(id: "top", title: "Pai Sho", kind: .top(state: state, on: on, failed: failed, busy: turning != nil))
    }

    private static func line(_ after: String) -> MenuRow {
        MenuRow(id: "after \(after)", kind: .line)
    }

    private static func item(
        _ id: String, _ title: String, _ pick: Pick?, detail: String? = nil, under: Bool = true
    ) -> MenuRow {
        MenuRow(id: id, title: title, kind: .item(detail: detail, pick: pick, under: under))
    }

    /// What the sidebar calls a port, with its number when another port of
    /// the peer goes by the same name.
    @MainActor
    static func name(of id: PortID, in store: PeerStore) -> String {
        store.sharesName(id) ? "\(store.name(of: id)) (\(id.port))" : store.name(of: id)
    }

    /// "to studio-mac, env-a", or how many there are when that is long.
    static func names(_ peers: [String]) -> String {
        if peers.isEmpty { return "to no one" }
        let all = "to " + peers.sorted().joined(separator: ", ")
        return peers.count == 1 || all.count <= 28 ? all : "to \(peers.count) peers"
    }
}
#endif
