import Foundation
import Observation

/// The peers a pai-sho process knows, refreshed from its `List` every two
/// seconds while a screen watches it.
@MainActor
@Observable
public final class PeerStore {
    public let client: DaemonClient
    /// Open pages at `<name>.pai-sho` (a Mac with the daemon's resolver) rather
    /// than at the address each port is bound at (iOS).
    public let opensByName: Bool

    public private(set) var peers: [Peer] = []
    /// The ports this machine exposes, as last listed
    public private(set) var exposed: [ExposedPort] = []
    /// Keys this pai-sho turned away in the last hour, latest first: someone
    /// who tried an invitation of ours that had expired or was used.
    public private(set) var refused: [Refused] = []
    /// Why the last refresh failed, kept only while there are no peers to show
    public private(set) var problem: String?
    public private(set) var loadedOnce = false
    /// The last refresh reached pai-sho. Until it does, `peers` are the ones
    /// it listed last time, kept so the list is there while it starts.
    public private(set) var reachable = false
    /// Whether this app has its own pai-sho running (iOS), set by the app.
    /// Nil where pai-sho is a service of its own (the Mac).
    public var processRunning: Bool?
    /// The title of each port's front page, as last read. Kept across
    /// launches, and while a peer is away.
    public private(set) var pageTitles: [PortID: String] = [:]
    /// Reads a front page's title.
    @ObservationIgnored var readTitle: @Sendable (URL) async -> FrontPage.Answer = FrontPage.read
    /// The bound ports whose title was asked for, and where. One that goes
    /// away leaves, so it is asked for again when it comes back.
    @ObservationIgnored private var asked: [PortID: URL] = [:]
    /// Those of them that did not answer
    @ObservationIgnored private var silent: Set<PortID> = []
    @ObservationIgnored private var queue: [PortID] = []
    @ObservationIgnored private var reading = 0
    /// Front pages read at once
    static let readers = 4
    private let defaults: UserDefaults

    public init(client: DaemonClient, opensByName: Bool, defaults: UserDefaults = .standard) {
        self.client = client
        self.opensByName = opensByName
        self.defaults = defaults
        let saved = defaults.dictionary(forKey: Self.titlesKey) as? [String: String] ?? [:]
        for (key, title) in saved {
            if let id = PortID(storageKey: key) { pageTitles[id] = title }
        }
        peers = Self.known(in: defaults)
    }

    static let knownKey = "knownPeers"

    /// The peers pai-sho listed last, as they were: who they are and what
    /// they expose, not whether they are online.
    static func known(in defaults: UserDefaults) -> [Peer] {
        let rows = defaults.array(forKey: knownKey) as? [[String: Any]] ?? []
        return rows.compactMap { row in
            guard let key = row["key"] as? String else { return nil }
            let ports = (row["ports"] as? [Int] ?? []).compactMap { UInt16(exactly: $0) }
            return Peer(key: key, name: row["name"] as? String, ports: ports)
        }
    }

    /// A peer announces its ports once connected. Until then, it keeps the
    /// ones it had last time (not bound, so shown greyed out).
    nonisolated static func keepingPorts(of known: [Peer], in listed: [Peer]) -> [Peer] {
        let ports = Dictionary(known.map { ($0.key, $0.ports) }, uniquingKeysWith: { a, _ in a })
        return listed.map { peer in
            guard peer.ports.isEmpty, !peer.online, let kept = ports[peer.key] else { return peer }
            var waiting = peer
            waiting.ports = kept
            return waiting
        }
    }

    private func rememberKnown(_ peers: [Peer]) {
        let rows: [[String: Any]] = peers.map { peer in
            var row: [String: Any] = ["key": peer.key, "ports": peer.ports.map(Int.init)]
            if let name = peer.name { row["name"] = name }
            return row
        }
        let before = Self.known(in: defaults).map { [$0.key, $0.name ?? "", $0.ports.description] }
        let after = peers.map { [$0.key, $0.name ?? "", $0.ports.description] }
        if before != after { defaults.set(rows, forKey: Self.knownKey) }
    }

    /// What to say beside a peer's name.
    public func status(of peer: Peer) -> PeerStatus {
        if !reachable { return processRunning == false ? .stopped : .starting }
        if peer.online { return .online }
        if peer.asleep { return .asleep }
        if peer.dialing { return .connecting }
        return .offline
    }

    static let titlesKey = "pageTitles"

    /// What to call a peer's port: its front page's title, or its number when
    /// it has none.
    public func name(of id: PortID) -> String {
        pageTitles[id] ?? String(id.port)
    }

    /// Whether another port of the same peer goes by the same name.
    public func sharesName(_ id: PortID) -> Bool {
        guard let title = pageTitles[id], let peer = peer(id.peer) else { return false }
        return peer.ports.contains { $0 != id.port && pageTitles[PortID(peer: id.peer, port: $0)] == title }
    }

    /// Ask each port that has just been bound for its title.
    private func askTitles() {
        var here: [PortID: URL] = [:]
        for peer in peers where peer.online {
            for port in peer.ports {
                let id = PortID(peer: peer.key, port: port)
                if let url = url(for: id) { here[id] = url }
            }
        }
        let new = here.filter { asked[$0.key] != $0.value }.keys
        asked = here
        silent.formIntersection(here.keys)
        queue.append(contentsOf: new.filter { !queue.contains($0) }.sorted { $0.storageKey < $1.storageKey })
        readNext()
    }

    /// A page opened at `id`. If its front page did not answer before, it may
    /// now.
    public func opened(_ id: PortID) {
        guard silent.remove(id) != nil, !queue.contains(id) else { return }
        queue.append(id)
        readNext()
    }

    private func readNext() {
        while reading < Self.readers, !queue.isEmpty {
            let id = queue.removeFirst()
            guard let url = asked[id] else { continue }
            reading += 1
            Task {
                let answer = await readTitle(url)
                reading -= 1
                // One that has gone or moved since is asked again.
                if asked[id] == url { note(answer, for: id) }
                readNext()
            }
        }
    }

    private func note(_ answer: FrontPage.Answer, for id: PortID) {
        switch answer {
        case .title(let title): remember(title: title, for: id)
        case .untitled: remember(title: nil, for: id)
        case .unknown: silent.insert(id)
        }
    }

    func remember(title: String?, for id: PortID) {
        guard pageTitles[id] != title else { return }
        pageTitles[id] = title
        var saved = defaults.dictionary(forKey: Self.titlesKey) as? [String: String] ?? [:]
        saved[id.storageKey] = title
        defaults.set(saved, forKey: Self.titlesKey)
    }

    /// Refresh until the calling task is cancelled.
    public func watch() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(2))
        }
    }

    public func refresh() async {
        do {
            show(try await client.listing())
        } catch {
            loadedOnce = true
            reachable = false
            problem = error.localizedDescription
            // Keep showing who they are; nothing is online or bound now.
            let known = peers.map { Peer(key: $0.key, name: $0.name, ports: $0.ports) }
            if known != peers { peers = known }
            asked = [:]
        }
    }

    func show(_ listing: Listing) {
        let next = Self.keepingPorts(of: Self.known(in: defaults), in: listing.peers)
        loadedOnce = true
        reachable = true
        problem = nil
        if next != peers { peers = next }
        if listing.exposed != exposed { exposed = listing.exposed }
        if listing.refused != refused { refused = listing.refused }
        rememberKnown(next)
        noteReached()
        askTitles()
    }

    /// Take up an invitation, and say how it came out. A refused one leaves
    /// nothing behind.
    @discardableResult
    public func accept(handle: String, name: String) async throws -> AcceptOutcome {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let outcome = try await client.accept(handle: handle, name: trimmed.isEmpty ? nil : trimmed)
        await refresh()
        return outcome
    }

    /// Forget a peer, here and in pai-sho. To reach it again takes a new
    /// invitation.
    public func forget(_ peer: Peer) async throws {
        try await client.forget(peer: peer.key)
        let known = Self.known(in: defaults).filter { $0.key != peer.key }
        rememberKnown(known)
        peers.removeAll { $0.key == peer.key }
        await refresh()
    }

    /// Call a peer by a new name, here and in pai-sho. A blank name changes
    /// nothing.
    public func rename(_ peer: Peer, to name: String) async throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != peer.name else { return }
        try await client.rename(peer: peer.key, to: trimmed)
        await refresh()
    }

    /// Let each of `peers`, given by key, open this machine's `port`.
    public func expose(port: UInt16, to peers: [String]) async throws {
        try await client.expose(port: port, to: peers)
        await refresh()
    }

    /// Stop `peer`, given by its key, from opening `port`, or everyone when
    /// no peer is given.
    public func unexpose(port: UInt16, to peer: String? = nil) async throws {
        try await client.unexpose(port: port, to: peer)
        await refresh()
    }

    /// Who can open `port`, by key. Empty when it is not exposed.
    public func grantees(of port: UInt16) -> [String] {
        exposed.first { $0.port == port }?.to ?? []
    }

    /// What to call the peer with this key. One pai-sho no longer lists goes
    /// by the start of its key.
    public func title(forKey key: String) -> String {
        peer(key).map { title(for: $0) } ?? String(key.prefix(8))
    }

    public func peer(_ key: String) -> Peer? {
        peers.first { $0.key == key }
    }

    /// Each port's page address, as last reached. A port keeps its local
    /// number across restarts, so the page there comes back at the same
    /// address once the port is bound again.
    public private(set) var reached: [PortID: URL] = [:]

    private func noteReached() {
        for peer in peers {
            for port in peer.ports {
                let id = PortID(peer: peer.key, port: port)
                if let url = url(for: id), reached[id] != url { reached[id] = url }
            }
        }
    }

    public func url(for id: PortID) -> URL? {
        guard let peer = peer(id.peer) else { return nil }
        return peer.pageURL(port: id.port, byName: opensByName, label: peer.hostLabel(among: peers))
    }

    /// The peer's title, with the start of its key when another peer has the
    /// same title.
    public func title(for peer: Peer) -> String {
        if peers.filter({ $0.title == peer.title }).count > 1 {
            return "\(peer.title) \(peer.key.prefix(8))"
        }
        return peer.title
    }
}

public enum PeerStatus: String, Sendable {
    case online, asleep, connecting, offline
    /// This app's pai-sho is starting, and has not listed its peers yet
    case starting
    /// This app's pai-sho is stopped
    case stopped
}
