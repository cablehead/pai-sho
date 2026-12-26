import Foundation
import Testing
@testable import PaiShoKit

@Suite struct ListReply {
    @Test func aPortOpensWhereItIsBound() throws {
        // An iOS daemon: every peer at 127.0.0.1, port 8080 taken, so it
        // listens on another.
        let reply = """
        {"List":{"me":"m","daemon":"0.5.4-dev","peers":[{"key":"abcdefgh1234","name":"mac",\
        "online":true,"admission":"code","they_expose":[8080,3000],"ip":"127.0.0.1",\
        "bound":[3000,8080],"bound_at":[{"port":3000,"at":"127.0.0.1:3000"},\
        {"port":8080,"at":"127.0.0.1:52311"}]}],"i_expose":[],"grants":[]}}
        """
        let peers = try DaemonClient.peers(fromListReply: Data(reply.utf8))
        let peer = try #require(peers.first)
        #expect(peer.ports == [8080, 3000])
        #expect(peer.pageURL(port: 8080, byName: false)?.absoluteString == "http://mac.localhost:52311/")
        #expect(peer.pageURL(port: 3000, byName: false)?.absoluteString == "http://mac.localhost:3000/")
        #expect(peer.pageURL(port: 8080, byName: true)?.absoluteString == "http://mac.pai-sho:8080/")
    }

    @Test func aPageThatFailsOverHttpIsTriedOverHttps() throws {
        // A peer serving TLS on the port, such as an n2 board on 3042.
        let url = try #require(URL(string: "http://mac.localhost:3042/"))
        #expect(Peer.secureRetry(for: url)?.absoluteString == "https://mac.localhost:3042/")
        let secure = try #require(URL(string: "https://mac.localhost:3042/"))
        #expect(Peer.secureRetry(for: secure) == nil)
    }

    @Test func aPortNotBoundYetHasNoPage() throws {
        let reply = """
        {"List":{"me":"m","peers":[{"key":"k","name":null,"online":false,"admission":"code",\
        "they_expose":[80],"ip":"127.0.0.1","bound":[],"bound_at":[]}],"i_expose":[],"grants":[]}}
        """
        let peer = try #require(try DaemonClient.peers(fromListReply: Data(reply.utf8)).first)
        #expect(peer.pageURL(port: 80, byName: false) == nil)
    }

    @Test func anOlderDaemonOpensAtItsSurface() throws {
        // No bound_at: a port listens at the surface ip and its own number.
        let reply = """
        {"List":{"me":"m","peers":[{"key":"k","name":null,"online":true,"admission":"code",\
        "they_expose":[80],"ip":"127.0.1.2","bound":[80]}],"i_expose":[],"grants":[]}}
        """
        let peer = try #require(try DaemonClient.peers(fromListReply: Data(reply.utf8)).first)
        #expect(peer.boundAt == nil)
        #expect(peer.pageURL(port: 80, byName: true)?.absoluteString == "http://127.0.1.2:80/")
    }

    @Test func aPeerThatSaidGoodbyeIsAsleep() throws {
        let reply = """
        {"List":{"me":"m","peers":[\
        {"key":"a","name":"phone","online":false,"asleep":true,"admission":"code","they_expose":[],"ip":null,"bound":[]},\
        {"key":"b","name":"old","online":false,"admission":"code","they_expose":[],"ip":null,"bound":[]}\
        ],"i_expose":[],"grants":[]}}
        """
        let peers = try DaemonClient.peers(fromListReply: Data(reply.utf8))
        #expect(peers.first { $0.key == "a" }?.asleep == true)
        // A daemon older than `asleep` leaves it out.
        #expect(peers.first { $0.key == "b" }?.asleep == false)
    }

    @Test func anOnlinePeerSaysItsPath() throws {
        let reply = """
        {"List":{"me":"m","peers":[\
        {"key":"a","name":"mac","online":true,"path":"relay","admission":"code","they_expose":[],"ip":null,"bound":[]},\
        {"key":"b","name":"old","online":true,"admission":"code","they_expose":[],"ip":null,"bound":[]}\
        ],"i_expose":[],"grants":[]}}
        """
        let peers = try DaemonClient.peers(fromListReply: Data(reply.utf8))
        #expect(peers.first { $0.key == "a" }?.path == "relay")
        // A daemon older than `path` leaves it out.
        #expect(peers.first { $0.key == "b" }?.path == nil)
    }

    @Test func aPeerBeingRedialedIsDialing() throws {
        let reply = """
        {"List":{"me":"m","peers":[\
        {"key":"a","name":"mac","online":false,"dialing":true,"admission":"code","they_expose":[],"ip":null,"bound":[]},\
        {"key":"b","name":"old","online":false,"admission":"code","they_expose":[],"ip":null,"bound":[]}\
        ],"i_expose":[],"grants":[]}}
        """
        let peers = try DaemonClient.peers(fromListReply: Data(reply.utf8))
        #expect(peers.first { $0.key == "a" }?.dialing == true)
        // A daemon older than `dialing` leaves it out.
        #expect(peers.first { $0.key == "b" }?.dialing == false)
    }

    @Test func aSleepReplyIsOkOrRefused() throws {
        try DaemonClient.ok(fromReply: Data(#""Ok""#.utf8))
        #expect(throws: DaemonError.refused("no")) {
            try DaemonClient.ok(fromReply: Data(#"{"Error":"no"}"#.utf8))
        }
    }

    @Test func anExposedPortNamesWhoCanOpenIt() throws {
        // `--all` is no exception: it makes a grant for each peer.
        let reply = """
        {"List":{"me":"m","peers":[],"i_expose":[3000,8080],"grants":[\
        {"port":8080,"to":"b"},{"port":3000,"to":"a"},{"port":8080,"to":"a"}]}}
        """
        #expect(try DaemonClient.exposed(fromListReply: Data(reply.utf8)) == [
            ExposedPort(port: 3000, to: ["a"]),
            ExposedPort(port: 8080, to: ["a", "b"]),
        ])
    }

    @Test func onlinePeersComeFirst() throws {
        let reply = """
        {"List":{"me":"m","peers":[\
        {"key":"a","name":"a","online":false,"admission":"code","they_expose":[],"ip":null,"bound":[]},\
        {"key":"b","name":"b","online":true,"admission":"code","they_expose":[],"ip":null,"bound":[]}\
        ],"i_expose":[],"grants":[]}}
        """
        let peers = try DaemonClient.peers(fromListReply: Data(reply.utf8))
        #expect(peers.map(\.key) == ["b", "a"])
    }

    @Test func anErrorIsRefused() {
        #expect(throws: DaemonError.refused("nope")) {
            try DaemonClient.peers(fromListReply: Data(#"{"Error":"nope"}"#.utf8))
        }
    }

    @Test func anInviteReplyIsTheInvitation() throws {
        let invite = try DaemonClient.invitation(fromInviteReply: Data(#"{"Invite":"abc.def"}"#.utf8))
        #expect(invite == "abc.def")
        #expect(throws: DaemonError.refused("no")) {
            try DaemonClient.invitation(fromInviteReply: Data(#"{"Error":"no"}"#.utf8))
        }
    }
}

@Suite struct PeerPage {
    func peer(_ name: String?, key: String = "abcdefgh1234", at: String = "127.0.0.1:52311") -> Peer {
        Peer(key: key, name: name, online: true, ports: [8080], ip: "127.0.0.1", boundAt: [8080: at])
    }

    @Test func aNameBecomesOneDnsLabel() {
        #expect(peer("mac").hostLabel == "mac")
        #expect(peer("Andy's MacBook Pro").hostLabel == "andy-s-macbook-pro")
        #expect(peer("  --rust_dev--  ").hostLabel == "rust-dev")
        #expect(peer("Caf\u{E9}").hostLabel == "cafe")
        #expect(peer(String(repeating: "a", count: 70)).hostLabel.count == 63)
    }

    @Test func aPeerWithNoUsableNameIsNamedByItsKey() {
        #expect(peer(nil).hostLabel == "abcdefgh")
        #expect(peer("").hostLabel == "abcdefgh")
        #expect(peer("\u{1F600}!").hostLabel == "abcdefgh")
    }

    @Test func twoPeersWithOneNameGetTwoSites() {
        let first = peer("mac", key: "aaaaaaaa1111")
        let second = peer("Mac", key: "bbbbbbbb2222")
        let other = peer("linux", key: "cccccccc3333")
        let peers = [first, second, other]
        #expect(first.hostLabel(among: peers) == "mac-aaaaaaaa")
        #expect(second.hostLabel(among: peers) == "mac-bbbbbbbb")
        #expect(other.hostLabel(among: peers) == "linux")
    }

    @Test func aPortAtLocalhostOpensAtTheLabel() {
        let mac = peer("mac")
        #expect(mac.pageURL(port: 8080, byName: false)?.absoluteString == "http://mac.localhost:52311/")
        #expect(mac.pageURL(port: 8080, byName: false, label: "mac-abcdefgh")?.absoluteString
            == "http://mac-abcdefgh.localhost:52311/")
        // A Mac opens by name, through the daemon's resolver.
        #expect(mac.pageURL(port: 8080, byName: true)?.absoluteString == "http://mac.pai-sho:8080/")
    }

    @Test func aPortAtASurfaceAddressOpensThere() {
        // *.localhost reaches only 127.0.0.1, so a surface address stays as is.
        let mac = peer("mac", at: "127.0.1.2:8080")
        #expect(mac.pageURL(port: 8080, byName: false)?.absoluteString == "http://127.0.1.2:8080/")
    }
}

@Suite struct CertificateTrust {
    let opened = URL(string: "http://mac.localhost:52311/")!
    let serverTrust = NSURLAuthenticationMethodServerTrust

    @Test func theAddressTheAppOpenedIsTrusted() {
        #expect(Peer.trustsCertificate(method: serverTrust, host: "mac.localhost", port: 52311, opened: opened))
        #expect(Peer.trustsCertificate(method: serverTrust, host: "MAC.localhost", port: 52311, opened: opened))
    }

    @Test func anotherHostIsNotTrusted() {
        #expect(!Peer.trustsCertificate(method: serverTrust, host: "linux.localhost", port: 52311, opened: opened))
        #expect(!Peer.trustsCertificate(method: serverTrust, host: "127.0.0.1", port: 52311, opened: opened))
        #expect(!Peer.trustsCertificate(method: serverTrust, host: "localhost", port: 52311, opened: opened))
    }

    @Test func anotherPortIsNotTrusted() {
        #expect(!Peer.trustsCertificate(method: serverTrust, host: "mac.localhost", port: 52312, opened: opened))
        #expect(!Peer.trustsCertificate(method: serverTrust, host: "mac.localhost", port: 443, opened: opened))
    }

    @Test func aSubresourceOnAnotherHostIsNotTrusted() {
        #expect(!Peer.trustsCertificate(method: serverTrust, host: "cdn.example.com", port: 443, opened: opened))
    }

    @Test func aPageOpenedByNameIsNotTrusted() throws {
        // A Mac reaches mac.pai-sho through DNS, so its certificate is checked.
        let byName = try #require(URL(string: "http://mac.pai-sho:3042/"))
        #expect(!Peer.trustsCertificate(method: serverTrust, host: "mac.pai-sho", port: 3042, opened: byName))
    }

    @Test func onlyServerTrustIsAnswered() {
        #expect(!Peer.trustsCertificate(
            method: NSURLAuthenticationMethodHTTPBasic, host: "mac.localhost", port: 52311, opened: opened
        ))
    }
}

@Suite struct PageTitles {
    @Test func aPortKeyRoundTrips() throws {
        let id = PortID(peer: "abc123", port: 3042)
        #expect(id.storageKey == "abc123:3042")
        #expect(PortID(storageKey: id.storageKey) == id)
        #expect(PortID(storageKey: "nope") == nil)
        #expect(PortID(storageKey: ":3042") == nil)
    }

    @MainActor @Test func aTitleIsRememberedAcrossLaunches() throws {
        let defaults = try #require(UserDefaults(suiteName: "PageTitles-\(UUID())"))
        let client = DaemonClient(socketPath: "/nonexistent")
        let id = PortID(peer: "abc123", port: 3042)

        let first = PeerStore(client: client, opensByName: false, defaults: defaults)
        first.remember(title: "n2 board", for: id)
        #expect(first.pageTitles[id] == "n2 board")

        let next = PeerStore(client: client, opensByName: false, defaults: defaults)
        #expect(next.pageTitles == [id: "n2 board"])
    }

    /// On launch the app's pai-sho takes a moment to start. Until it answers,
    /// the peers it listed last time are shown, as starting.
    @MainActor @Test func knownPeersShowWhilePaiShoStarts() async throws {
        let defaults = try #require(UserDefaults(suiteName: "KnownPeers-\(UUID())"))
        defaults.set([["key": "abc123", "name": "mac", "ports": [3042]]], forKey: PeerStore.knownKey)
        let store = PeerStore(client: DaemonClient(socketPath: "/nonexistent"), opensByName: false, defaults: defaults)
        let mac = try #require(store.peers.first)
        #expect(mac.title == "mac" && mac.ports == [3042] && !mac.online)
        #expect(store.status(of: mac) == .starting)

        await store.refresh()
        #expect(store.peers.map(\.key) == ["abc123"])
        #expect(store.problem != nil)
        store.processRunning = false
        #expect(store.status(of: mac) == .stopped)
    }

    /// A peer that hasn't connected yet keeps the ports it had, greyed out,
    /// instead of showing none and then snapping them in.
    @Test func aPeerKeepsItsPortsUntilItConnects() {
        let known = [Peer(key: "a", ports: [3042, 3043]), Peer(key: "b", ports: [80])]
        let listed = [
            Peer(key: "a", dialing: true),
            Peer(key: "b", online: true, ports: [8080]),
            Peer(key: "c"),
        ]
        let shown = PeerStore.keepingPorts(of: known, in: listed)
        #expect(shown.map(\.ports) == [[3042, 3043], [8080], []])
        #expect(shown[0].address(port: 3042) == nil)
    }

    /// A link that opens a new tab opens a peer's page in place, and
    /// anything else in the system browser.
    @Test func aNewTabLinkToAPeerOpensHere() {
        let board = URL(string: "http://chunker.localhost:3042/#t-1793")
        #expect(WebView.Coordinator.opensHere(URL(string: "http://chunker.localhost:3042/local/web-push/")!, from: board))
        #expect(WebView.Coordinator.opensHere(URL(string: "http://hermes.localhost:3043/")!, from: board))
        #expect(WebView.Coordinator.opensHere(URL(string: "https://chunker.pai-sho:3042/")!, from: nil))
        #expect(!WebView.Coordinator.opensHere(URL(string: "https://github.com/cablehead")!, from: board))
    }

    /// A PDF, a picture or an attachment opens in Quick Look; HTML is a page.
    @MainActor @Test func aFileIsAnythingButAPage() {
        let url = URL(string: "https://peer.localhost:3042/uploads/x/letter.pdf")!
        func response(_ headers: [String: String]) -> URLResponse {
            HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!
        }
        #expect(WebView.Coordinator.isFile(response(["Content-Type": "application/pdf"])))
        #expect(WebView.Coordinator.isFile(response(["Content-Type": "image/png"])))
        #expect(WebView.Coordinator.isFile(response([
            "Content-Type": "text/html", "Content-Disposition": "attachment; filename=a.html",
        ])))
        #expect(!WebView.Coordinator.isFile(response(["Content-Type": "text/html; charset=utf-8"])))
    }

    /// A load that fails while pai-sho restarts is retried at its own
    /// address, not the port's front page.
    @Test func aFailedLoadIsRetriedWhereItWas() {
        let page = URL(string: "http://chunker.localhost:3042/local/web-push/")!
        let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost,
                            userInfo: [NSURLErrorFailingURLErrorKey: page])
        #expect(WebView.Coordinator.failedURL(error) == page)
        #expect(WebView.Coordinator.failedURL(NSError(domain: NSURLErrorDomain, code: -1)) == nil)
    }
}

@Suite struct LocalhostProxyRoutes {
    @Test func aPeerNameGoesToLoopback() {
        #expect(LocalhostProxy.target("chunker.localhost") == "127.0.0.1")
        #expect(LocalhostProxy.target("Mac-Abcdefgh.LOCALHOST") == "127.0.0.1")
        #expect(LocalhostProxy.target("localhost") == "127.0.0.1")
        #expect(LocalhostProxy.target("chunker.localhost.") == "127.0.0.1")
    }

    @Test func anyOtherNameGoesWhereItSays() {
        #expect(LocalhostProxy.target("example.com") == "example.com")
        #expect(LocalhostProxy.target("localhost.example.com") == "localhost.example.com")
        #expect(LocalhostProxy.target("notlocalhost") == "notlocalhost")
    }

    @Test func connectTargetsParse() {
        #expect(LocalhostProxy.hostPort("chunker.localhost:3042", defaultPort: 443).map { "\($0.0) \($0.1)" } == "chunker.localhost 3042")
        #expect(LocalhostProxy.hostPort("example.com", defaultPort: 443).map { "\($0.0) \($0.1)" } == "example.com 443")
        #expect(LocalhostProxy.hostPort("[::1]:8080", defaultPort: 443).map { "\($0.0) \($0.1)" } == "::1 8080")
        #expect(LocalhostProxy.hostPort(":80", defaultPort: 443) == nil)
        #expect(LocalhostProxy.hostPort("host:notaport", defaultPort: 443) == nil)
    }
}

@Suite struct ShareTargets {
    let page = URL(string: "https://127.0.0.1:55327/requests/")!

    @Test func aPageNamesItsManifest() {
        let html = #"<head><link rel="icon" href="/i.svg"><link rel="manifest" href="/manifest.webmanifest"></head>"#
        #expect(ShareTarget.manifestURL(html: html, page: page)?.absoluteString == "https://127.0.0.1:55327/manifest.webmanifest")
        #expect(ShareTarget.manifestURL(html: "<link rel=icon href=x>", page: page) == nil)
    }

    @Test func aManifestWithAShareTarget() throws {
        let manifest = Data(#"""
        {"name":"n2","share_target":{"action":"/share","method":"POST","enctype":"multipart/form-data",
         "params":{"title":"title","text":"text","files":[{"name":"files","accept":["image/*"]}]}}}
        """#.utf8)
        let url = URL(string: "https://127.0.0.1:55327/manifest.webmanifest")!
        let t = try #require(ShareTarget.from(manifest: manifest, at: url))
        #expect(t.action.absoluteString == "https://127.0.0.1:55327/share")
        #expect(t.files == "files")
        #expect(t.text == "text")
    }

    @Test func aManifestThatCannotTakeFiles() {
        let url = URL(string: "https://example.com/m.json")!
        #expect(ShareTarget.from(manifest: Data(#"{"name":"x"}"#.utf8), at: url) == nil)
        #expect(ShareTarget.from(manifest: Data(#"{"share_target":{"action":"/s","method":"GET","params":{"text":"t"}}}"#.utf8), at: url) == nil)
    }

    @Test func theFormHoldsTheFilesAndTheWords() throws {
        let t = ShareTarget(action: URL(string: "https://h/share")!, files: "files", text: "text")
        let (body, type) = t.form(files: [(name: "IMG_1.PNG", type: "image/png", data: Data([1, 2, 3]))], text: "hi", boundary: "B")
        #expect(type == "multipart/form-data; boundary=B")
        let s = String(decoding: body, as: UTF8.self)
        #expect(s.contains("name=\"text\"\r\n\r\nhi\r\n"))
        #expect(s.contains("name=\"files\"; filename=\"IMG_1.PNG\"\r\nContent-Type: image/png\r\n\r\n\u{1}\u{2}\u{3}\r\n--B--\r\n"))
    }
}

@Suite struct AcceptReply {
    @Test func joinedNamesThePorts() throws {
        let reply = #"{"Accepted":{"Joined":{"name":"demo","ports":[47831]}}}"#
        #expect(try DaemonClient.outcome(fromAcceptReply: Data(reply.utf8)) == .joined(name: "demo", ports: [47831]))
    }

    @Test func aDeadCodeIsRefused() throws {
        let reply = #"{"Accepted":{"Refused":{"reason":"not authorized"}}}"#
        #expect(try DaemonClient.outcome(fromAcceptReply: Data(reply.utf8)) == .refused(reason: "not authorized"))
    }

    @Test func noAnswerInTimeIsPending() throws {
        let reply = #"{"Accepted":{"Pending":{"turned_away":null}}}"#
        #expect(try DaemonClient.outcome(fromAcceptReply: Data(reply.utf8)) == .pending(turnedAway: nil))
    }

    @Test func anOlderPaiShoSaysOnlyOk() throws {
        #expect(try DaemonClient.outcome(fromAcceptReply: Data(#""Ok""#.utf8)) == .sent)
    }

    @Test func anErrorIsStillAnError() {
        let reply = #"{"Error":"invalid key"}"#
        #expect(throws: DaemonError.refused("invalid key")) {
            try DaemonClient.outcome(fromAcceptReply: Data(reply.utf8))
        }
    }
}

@Suite struct RefusedReply {
    @Test func theKeysTurnedAwayAreListed() throws {
        let reply = """
        {"List":{"me":"m","peers":[],"i_expose":[],"grants":[],\
        "refused":[{"key":"3fa2c1d0abcdef","reason":"not authorized","count":4,"last":1795020000}]}}
        """
        let refused = try DaemonClient.refused(fromListReply: Data(reply.utf8))
        let first = try #require(refused.first)
        #expect(first.key == "3fa2c1d0abcdef")
        #expect(first.count == 4)
        #expect(first.why == "expired or used invitation")
        #expect(first.last == Date(timeIntervalSince1970: 1795020000))
    }

    @Test func anOlderPaiShoListsNone() throws {
        let reply = #"{"List":{"me":"m","peers":[],"i_expose":[],"grants":[]}}"#
        #expect(try DaemonClient.refused(fromListReply: Data(reply.utf8)).isEmpty)
    }
}

#if os(macOS)
@Suite struct ExposingAPort {
    @Test func thePortFieldKeepsDigits() {
        #expect(ExposeSheet.digits("80a 80") == "8080")
        #expect(ExposeSheet.digits("-1.5") == "15")
        #expect(ExposeSheet.digits("8080808") == "80808")
        #expect(ExposeSheet.digits("\u{0668}\u{0660}") == "")
    }

    @Test func aPortIsOneTo65535() {
        #expect(ExposeSheet.port("1") == 1)
        #expect(ExposeSheet.port("65535") == 65535)
        #expect(ExposeSheet.port("65536") == nil)
        #expect(ExposeSheet.port("0") == nil)
        #expect(ExposeSheet.port("") == nil)
    }
}
#endif

@Suite struct AddingAPeer {
    @Test func anInvitationBrokenOverLinesIsPutBack() {
        #expect(DaemonClient.handle(fromPasted: "  abc.\ndef\r\n\n") == "abc.def")
        #expect(DaemonClient.handle(fromPasted: " \n ").isEmpty)
    }

    #if os(macOS)
    @Test func theCountdownEndsWithTheInvitation() {
        let now = Date(timeIntervalSince1970: 0)
        #expect(timeLeft(until: now.addingTimeInterval(300), at: now) == "5:00")
        #expect(timeLeft(until: now.addingTimeInterval(8.2), at: now) == "0:09")
        #expect(timeLeft(until: now, at: now) == nil)
        #expect(timeLeft(until: now, at: now.addingTimeInterval(5)) == nil)
    }
    #endif
}
