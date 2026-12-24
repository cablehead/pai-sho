#if os(macOS)
import AppKit
import Testing
@testable import PaiShoKit

@MainActor
final class FakeSwitch: RunningSwitch {
    var running = true
    var problem: String?
    func turn(on: Bool) async { running = on }
}

@MainActor
@Suite struct TheMenuBarMenu {
    let process = FakeSwitch()
    let store: PeerStore

    init() throws {
        let name = "menu-bar-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.set(["a:1": "Board", "a:2": "Board", "a:3": "Docs", "b:1": "Notes"], forKey: PeerStore.titlesKey)
        store = PeerStore(client: DaemonClient(socketPath: "none"), opensByName: false, defaults: defaults)
        store.readTitle = { _ in .unknown }
        defaults.removePersistentDomain(forName: name)
    }

    func list(exposed: [ExposedPort] = []) {
        let at: [UInt16: String] = [1: "127.0.0.1:1", 2: "127.0.0.1:2", 3: "127.0.0.1:3", 4: "127.0.0.1:4"]
        store.show(Listing(peers: [
            Peer(key: "a", name: "studio-mac", online: true, ports: [1, 2, 3, 4], ip: "127.0.0.1", boundAt: at),
            Peer(key: "b", name: "env-a", ports: [1]),
        ], exposed: exposed))
    }

    /// The menu as text: `+` before a machine that is up, `x` before what
    /// cannot be picked.
    func menu(turning: Bool? = nil) -> [String] {
        MenuRow.all(store: store, process: process, turning: turning).map { row in
            switch row.kind {
            case .top(let state, let on, let failed, _): return "\(on ? "on" : "off")\(failed ? " failed" : ""): \(state)"
            case .machine(let up, let state): return "\(up ? "+" : "-") \(row.title)\(state.map { ", \($0)" } ?? "")"
            case .item(let detail, let pick, _): return "\(pick == nil ? "x " : "")\(row.title)\(detail.map { " \($0)" } ?? "")"
            case .line: return "---"
            case .shortcut(let key, _): return "(\(key))"
            }
        }
    }

    let end = ["---", "Open Pai Sho", "Settings\u{2026} \u{2318} ,", "(,)", "Quit Pai Sho \u{2318} Q", "(q)"]

    @Test func eachMachineIsListedWithWhatItExposes() {
        list(exposed: [ExposedPort(port: 3000, to: ["a"])])
        #expect(menu() == [
            "on: 1 of 2 peers online", "---",
            "+ studio-mac", "Board (1)", "Board (2)", "Docs", "4", "---",
            "- env-a, offline", "x Notes", "---",
            "+ This Mac", "Port 3000 to studio-mac", "Expose Port\u{2026}",
        ] + end)
    }

    @Test func withNoPeersThereIsThisMac() {
        store.show(Listing(peers: [], exposed: []))
        #expect(menu() == ["on: No peers", "---", "+ This Mac", "Expose Port\u{2026}"] + end)
    }

    @Test func turnedOffNothingCanBeOpened() {
        list(exposed: [ExposedPort(port: 3000, to: ["a"])])
        let off = [
            "---", "- studio-mac", "x Board (1)", "x Board (2)", "x Docs", "x 4", "---",
            "- env-a", "x Notes", "---",
            "- This Mac", "x Port 3000 to studio-mac", "x Expose Port\u{2026}",
        ] + end
        #expect(menu(turning: false) == ["off: Turning off..."] + off)
        process.running = false
        #expect(menu() == ["off: Off"] + off)
        process.problem = "Could not start"
        #expect(menu() == ["off failed: Could not start"] + off)
    }

    @Test func untilPaiShoAnswersItIsStarting() {
        #expect(menu().first == "on: Starting...")
        process.running = false
        #expect(menu(turning: true).first == "on: Starting...")
    }

    @Test func manyPeersAreCounted() {
        #expect(MenuRow.names(["studio-mac", "env-a"]) == "to env-a, studio-mac")
        #expect(MenuRow.names(["studio-mac", "env-a", "learn-stardust"]) == "to 3 peers")
    }

    @Test func aLongTitleIsCutToFit() {
        let title = String(repeating: "Garden notes ", count: 12)
        let rows = [MenuRow(id: "a", title: title, kind: .item(detail: nil, pick: nil, under: true))]
        #expect(MenuWidth.fitting(rows) == MenuWidth.range.upperBound)
        let cut = MenuWidth.cut(title, detail: "to studio-mac", to: 350)
        #expect(cut.hasPrefix("Garden notes") && cut.hasSuffix("\u{2026}") && cut.count < 60)
        #expect(MenuWidth.cut("Docs", detail: nil, to: 290) == "Docs")
    }

    @Test func aRequestIsForOneWindow() {
        let windows = MainWindows()
        windows.activate = {}
        let window = NSWindow()
        // No window is open, so one is opened, and it takes the request once.
        var opened = 0
        windows.show(.expose) { opened += 1 }
        #expect(opened == 1)
        #expect(windows.take(for: window) == .expose)
        #expect(windows.take(for: window) == nil)
    }
}
#endif
