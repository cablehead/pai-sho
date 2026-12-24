import Foundation
import Network
import Testing
@testable import PaiShoKit

@Suite struct FrontPageTitle {
    @Test func aTitleIsReadAsATabShowsIt() {
        #expect(FrontPage.title(in: "<html><head><title>n3</title>") == "n3")
        #expect(FrontPage.title(in: "<TITLE data-x=\"1\">\n  Tom &amp; Jerry&#39;s\n board &#x2192; one </TITLE>") == "Tom & Jerry's board \u{2192} one")
        #expect(FrontPage.title(in: "<!-- <title>old</title> --><title>new</title>") == "new")
        #expect(FrontPage.title(in: "<title>first</title><svg><title>icon</title></svg>") == "first")
        // An entity it doesn't know, or that names no character, stays.
        #expect(FrontPage.title(in: "<title>a &foo; &#x110000; &amp;lt;</title>") == "a &foo; &#x110000; &lt;")
        #expect(FrontPage.title(in: "<title>  </title>") == nil)
        #expect(FrontPage.title(in: "<h1>No title</h1>") == nil)
    }

    @Test func aLongTitleIsCut() throws {
        let title = try #require(FrontPage.title(in: "<title>\(String(repeating: "a", count: 500))</title>"))
        #expect(title.count == FrontPage.longest && title.hasSuffix("a\u{2026}"))
    }

    @Test func aRedirectIsFollowedWithinTheSite() throws {
        let opened = try #require(URL(string: "http://mac.localhost:3042/"))
        #expect(FrontPage.follows(try #require(URL(string: "http://mac.localhost:3042/login")), from: opened))
        #expect(FrontPage.follows(try #require(URL(string: "https://mac.localhost:3042/")), from: opened))
        #expect(!FrontPage.follows(try #require(URL(string: "http://mac.localhost:3043/")), from: opened))
        #expect(!FrontPage.follows(try #require(URL(string: "https://example.com/")), from: opened))
    }

    private func read(_ reply: String) async throws -> (FrontPage.Answer, Int) {
        let server = try await Server(reply)
        let answer = await FrontPage.read(try #require(URL(string: "http://mac.localhost:\(server.port)/")))
        return (answer, server.asked)
    }

    private static func page(_ status: String, _ body: String, type: String = "text/html") -> String {
        "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
    }

    @Test func aPageIsAskedForOnce() async throws {
        let (answer, asked) = try await read(Self.page("200 OK", "<title>n3</title>"))
        #expect(answer == .title("n3") && asked == 1)
    }

    @Test func whatHasNoTitleGoesWithoutOne() async throws {
        #expect(try await read(Self.page("200 OK", "<h1>hi</h1>")).0 == .untitled)
        #expect(try await read(Self.page("200 OK", "{\"title\":1}", type: "application/json")).0 == .untitled)
        #expect(try await read(Self.page("404 Not Found", "<title>404</title>")).0 == .untitled)
        // Gone for now, not renamed
        #expect(try await read(Self.page("502 Bad Gateway", "<title>502</title>")).0 == .unknown)
    }

    @Test func aRedirectOffTheSiteHasNoTitle() async throws {
        let away = "HTTP/1.1 302 Found\r\nLocation: https://example.com/\r\nContent-Length: 0\r\n\r\n"
        let (answer, asked) = try await read(away)
        #expect(answer == .untitled && asked == 1)
    }

    /// Something that isn't a web server: one that speaks first, and one that
    /// never answers, which is not asked again over https.
    @Test func whatIsNotAPageSaysNothing() async throws {
        #expect(try await read("SSH-2.0-OpenSSH_9.9\r\n").0 == .unknown)
        let (answer, asked) = try await read("")
        #expect(answer == .unknown && asked == 1)
    }
}

@MainActor @Suite struct ThingNames {
    private let id = PortID(peer: "abc123", port: 3042)

    private func store(_ asks: Asks) throws -> PeerStore {
        let defaults = try #require(UserDefaults(suiteName: "ThingNames-\(UUID())"))
        let store = PeerStore(client: DaemonClient(socketPath: "/nonexistent"), opensByName: false, defaults: defaults)
        store.readTitle = { await asks.answer($0) }
        return store
    }

    private func listing(online: Bool = true, ports: [UInt16: UInt16]) -> Listing {
        let at = online ? ports.mapValues { "127.0.0.1:\($0)" } : [:]
        return Listing(peers: [Peer(key: "abc123", name: "mac", online: online, ports: ports.keys.sorted(), boundAt: at)], exposed: [])
    }

    private func settle(_ store: PeerStore, _ asks: Asks, count: Int) async throws {
        for _ in 0..<200 where await asks.urls.count < count { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(20))
    }

    @Test func aPortIsAskedOnceUntilItComesBack() async throws {
        let asks = Asks(.title("n3"))
        let store = try store(asks)
        #expect(store.name(of: id) == "3042")
        store.show(listing(ports: [3042: 3042]))
        store.show(listing(ports: [3042: 3042]))
        try await settle(store, asks, count: 1)
        store.show(listing(ports: [3042: 3042]))
        try await settle(store, asks, count: 1)
        #expect(await asks.urls.map(\.absoluteString) == ["http://mac.localhost:3042/"])
        #expect(store.name(of: id) == "n3")

        // Away, it keeps its name. Back, it is asked again, and may have
        // another, or none.
        store.show(listing(online: false, ports: [3042: 3042]))
        #expect(store.name(of: id) == "n3")
        await asks.set(.untitled)
        store.show(listing(ports: [3042: 3042]))
        try await settle(store, asks, count: 2)
        #expect(store.name(of: id) == "3042")
    }

    @Test func oneThatDidNotAnswerKeepsItsNameAndIsAskedWhenOpened() async throws {
        let asks = Asks(.unknown)
        let store = try store(asks)
        store.remember(title: "n3", for: id)
        store.show(listing(ports: [3042: 3042]))
        try await settle(store, asks, count: 1)
        #expect(store.name(of: id) == "n3")
        await asks.set(.title("n4"))
        store.opened(id)
        try await settle(store, asks, count: 2)
        #expect(store.name(of: id) == "n4")
        store.opened(id)
        try await settle(store, asks, count: 3)
        #expect(await asks.urls.count == 2)
    }

    @Test func twoWithOneNameAreToldApart() async throws {
        let asks = Asks(.title("n3"))
        let store = try store(asks)
        store.show(listing(ports: [3042: 3042, 3043: 3043]))
        try await settle(store, asks, count: 2)
        #expect(store.sharesName(id))
        store.show(listing(ports: [3042: 3042]))
        #expect(!store.sharesName(id))
    }
}

/// Stands in for reading front pages.
private actor Asks {
    var urls: [URL] = []
    private var reply: FrontPage.Answer
    init(_ reply: FrontPage.Answer) { self.reply = reply }
    func set(_ reply: FrontPage.Answer) { self.reply = reply }
    func answer(_ url: URL) -> FrontPage.Answer {
        urls.append(url)
        return reply
    }
}

/// A server that sends the same reply to every connection, or none when it is
/// empty.
private final class Server: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "test-server")
    private var count = 0
    private var open: [NWConnection] = []
    var port: UInt16 { listener.port?.rawValue ?? 0 }
    /// Connections that sent something
    var asked: Int { queue.sync { count } }

    init(_ reply: String) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [unowned self] connection in
            open.append(connection)
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
                guard data?.isEmpty == false else { return }
                self?.count += 1
                guard !reply.isEmpty else { return }
                connection.send(content: Data(reply.utf8), isComplete: true, completion: .contentProcessed { _ in })
            }
        }
        await withCheckedContinuation { ready in
            listener.stateUpdateHandler = { if $0 == .ready { ready.resume() } }
            listener.start(queue: queue)
        }
    }

    deinit { listener.cancel() }
}
