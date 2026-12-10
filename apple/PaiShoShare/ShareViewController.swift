import PaiShoKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Pai Sho in the share sheet. It lists the peers' ports whose site takes
/// shares, and posts what was shared to the one picked, through its site's
/// share target: the files, and a shared link or words as its text. While
/// the Pai Sho app is open, the app's pai-sho already listens on 127.0.0.1
/// for every peer's port, so the sheet sends through it. Otherwise the sheet
/// runs pai-sho itself, as this device, with the key and peers the app left
/// in the keychain (`SharedState`).
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        model.finish = { [weak self] in
            // Stop only a pai-sho this sheet started. A stop with none running
            // is kept, and would end the next one this process starts.
            if pai_sho_running() != 0 { pai_sho_stop() }
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
        let host = UIHostingController(rootView: ShareView(model: model))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        model.load(extensionContext?.inputItems as? [NSExtensionItem] ?? [])
        model.start()
    }
}

/// A file to send: its name and bytes.
struct Shared {
    var name: String
    var data: Data
}

/// A peer's port, as the sheet lists it.
struct Target: Identifiable, Hashable {
    var peer: String
    var port: UInt16
    /// Where it is bound here, `127.0.0.1:<n>`.
    var address: String
    var id: String { "\(peer):\(port)" }
}

/// Which pai-sho the sheet sends through.
enum Route {
    /// Still finding out whether the app's pai-sho answers.
    case looking
    /// The open app's, on the port numbers it keeps in `key.ports.json`.
    case app
    /// One the sheet started itself, as the app was not answering.
    case own
}

/// A row of pai-sho's `key.ports.json`: the number a peer's port listens on
/// at 127.0.0.1.
struct PortRecord: Decodable {
    var key: String
    var port: UInt16
    var local: UInt16
}

@MainActor
@Observable
final class ShareModel {
    var files: [Shared] = []
    /// A shared link, its title, or shared words, each a line of the text sent.
    var words: [String] = []
    var targets: [Target] = []
    /// The ids of the listed ports that can be reached now.
    var live: Set<String> = []
    var route = Route.looking
    /// The ports whose site takes shares, by target id: what its manifest's
    /// share_target says. Remembered between shares, so the sheet lists them
    /// at once and checks again behind.
    var found: [String: ShareTarget] = ShareModel.remembered()
    /// Ports checked since the sheet opened, taking shares or not, and those
    /// whose check hasn't come back yet.
    var checked: Set<String> = []
    var pending: Set<String> = []
    var problem: String?
    var sending: Target?
    var sent: Target?
    var finish: () -> Void = {}

    static let socket = "pai-sho.sock"

    /// Read every image, file, link or text that was shared. A web page, as
    /// a chat app shares a conversation, comes as its link, with its title
    /// as the item's text.
    func load(_ items: [NSExtensionItem]) {
        for item in items {
            if let title = item.attributedContentText?.string.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { add(title) }
            if let title = item.attributedTitle?.string.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { add(title) }
        }
        for provider in items.flatMap({ $0.attachments ?? [] }) {
            if !provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
               provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
               !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
            {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in self.add(url.absoluteString) }
                }
                continue
            }
            if !provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
               !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
               provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
            {
                _ = provider.loadObject(ofClass: String.self) { text, _ in
                    guard let text else { return }
                    Task { @MainActor in self.add(text) }
                }
                continue
            }
            let type = [UTType.image, .data].first { provider.hasItemConformingToTypeIdentifier($0.identifier) }
            guard let type else { continue }
            provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                guard let url, let data = try? Data(contentsOf: url) else { return }
                let (bytes, name) = Self.unwrap(data, name: url.lastPathComponent)
                Task { @MainActor in self.files.append(Shared(name: name, data: bytes)) }
            }
        }
    }

    /// Keeps a line of words once, as a link can come both as a link and as text.
    func add(_ line: String) {
        let line = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if !line.isEmpty, !words.contains(line) { words.append(line) }
    }

    /// A screenshot shared straight from its editor is handed over as an
    /// image object, and its file representation is that object archived
    /// (NSKeyedArchiver), not the picture. Send the PNG it holds instead.
    nonisolated static func unwrap(_ data: Data, name: String) -> (Data, String) {
        guard data.starts(with: Data("bplist00".utf8)),
              let image = try? NSKeyedUnarchiver.unarchivedObject(ofClass: UIImage.self, from: data),
              let png = image.pngData()
        else { return (data, name) }
        return (png, (name as NSString).deletingPathExtension + ".png")
    }

    /// List the remembered share targets at once, at the numbers the app's
    /// pai-sho keeps for them. Send through the app if they answer there,
    /// else start pai-sho here and list the ports peers share as they come
    /// online.
    func start() {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("pai-sho", isDirectory: true)
        guard SharedState.restore(to: base) else {
            problem = "Open Pai Sho once first, so this can use its peers."
            return
        }
        guard fm.changeCurrentDirectoryPath(base.path) else {
            problem = "Could not change to \(base.path)"
            return
        }
        let key = base.appendingPathComponent("key").path
        let table = Self.appPorts(base.appendingPathComponent("key.ports.json"))
        let early = Self.appTargets(found, table: table, keys: Self.rememberedKeys())
        targets = early
        let shares = found
        Task {
            let answered = await Self.answering(early, found: shares)
            if !answered.isEmpty {
                route = .app
                targets = early.filter { answered.contains($0.id) }
                live = answered
                for target in targets {
                    checked.insert(target.id)
                    pending.insert(target.id)
                    Task { await self.check(target) }
                }
                return
            }
            route = .own
            startOwn(key: key)
        }
    }

    /// Start pai-sho here with the app's key.
    func startOwn(key: String) {
        let code = "127.0.0.1".withCString { host in
            Self.socket.withCString { socket in
                key.withCString { pai_sho_start(host, socket, $0) }
            }
        }
        guard code == 0 || code == -2 else {
            problem = "pai_sho_start returned \(code)"
            return
        }
        Task { await watch() }
    }

    /// The numbers the app's pai-sho listens on, from the `key.ports.json`
    /// the app left in the keychain.
    nonisolated static func appPorts(_ file: URL) -> [PortRecord] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([PortRecord].self, from: data)) ?? []
    }

    /// Each remembered share target, at the number the app keeps for it. A
    /// target's peer key comes from `keys` when the sheet has seen it, and
    /// otherwise from the one row in the table for that port. With neither,
    /// the target keeps the number it was last reached at.
    nonisolated static func appTargets(_ found: [String: ShareTarget], table: [PortRecord], keys: [String: String]) -> [Target] {
        found.compactMap { id, share -> Target? in
            guard let colon = id.lastIndex(of: ":"), let port = UInt16(id[id.index(after: colon)...]) else { return nil }
            let rows = table.filter { $0.port == port && (keys[id] == nil || $0.key == keys[id]) }
            guard let local = rows.count == 1 ? Int(rows[0].local) : share.action.port else { return nil }
            return Target(peer: String(id[..<colon]), port: port, address: "127.0.0.1:\(local)")
        }
        .sorted { $0.id < $1.id }
    }

    /// The ids of `targets` whose site answers at its address, asked all at
    /// once. Nothing listens there unless the app's pai-sho is running, so a
    /// closed app answers at once with a refusal.
    nonisolated static func answering(_ targets: [Target], found: [String: ShareTarget]) async -> Set<String> {
        await withTaskGroup(of: String?.self) { group in
            for target in targets {
                guard let share = found[target.id], let action = at(share.action, target.address),
                      let page = URL(string: "/", relativeTo: action)?.absoluteURL
                else { continue }
                group.addTask {
                    let reply = try? await Uploader.session.data(for: URLRequest(url: page, timeoutInterval: 2))
                    return reply == nil ? nil : target.id
                }
            }
            var ids: Set<String> = []
            for await id in group {
                if let id { ids.insert(id) }
            }
            return ids
        }
    }

    /// `url` with its host and port moved to `address`, `ip:port`.
    nonisolated static func at(_ url: URL, _ address: String) -> URL? {
        guard let colon = address.lastIndex(of: ":"), let port = Int(address[address.index(after: colon)...]),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: true)
        else { return nil }
        parts.host = String(address[..<colon])
        parts.port = port
        return parts.url
    }

    /// Ask pai-sho for its peers until one is picked, and check each port
    /// once for a share target.
    func watch() async {
        let client = DaemonClient(socketPath: Self.socket)
        let early = targets
        while sent == nil {
            if let peers = try? await client.list() {
                var keys = Self.rememberedKeys()
                for peer in peers {
                    for port in peer.ports { keys["\(peer.title):\(port)"] = peer.key }
                }
                Self.rememberKeys(keys)
                let bound = peers.filter(\.online).flatMap { peer in
                    peer.ports.compactMap { port in
                        peer.address(port: port).map { Target(peer: peer.title, port: port, address: $0) }
                    }
                }
                live = Set(bound.map(\.id))
                // Remembered ports stay listed until pai-sho here binds them.
                targets = bound + early.filter { !live.contains($0.id) }
                for target in bound where !checked.contains(target.id) {
                    checked.insert(target.id)
                    pending.insert(target.id)
                    Task { await self.check(target) }
                }
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    /// The ports to offer: those whose site takes shares, and takes text when
    /// only a link or words were shared.
    var sharing: [Target] {
        targets.filter { target in
            guard let share = found[target.id] else { return false }
            return share.text != nil || !files.isEmpty || words.isEmpty
        }
    }

    /// What was shared, as the list's heading names it.
    var what: String {
        if files.count == 1 { return files[0].name }
        if files.isEmpty, !words.isEmpty { return words.contains { $0.hasPrefix("http") } ? "the link" : "the text" }
        return "\(files.count) files"
    }

    /// Read the port's page, the manifest it links to, and its share_target,
    /// over http first, then https, as the app opens a port's page. A port
    /// whose page can't be read keeps what was remembered for it: only a
    /// page that names no share target takes it off the list.
    func check(_ target: Target) async {
        var result: ShareTarget?
        var reached = false
        for scheme in ["http", "https"] {
            guard let page = URL(string: "\(scheme)://\(target.address)/"),
                  let (html, _) = try? await Uploader.session.data(from: page)
            else { continue }
            reached = true
            guard let manifest = ShareTarget.manifestURL(html: String(decoding: html, as: UTF8.self), page: page),
                  let (data, _) = try? await Uploader.session.data(from: manifest)
            else { continue }
            result = ShareTarget.from(manifest: data, at: manifest)
            break
        }
        if reached {
            found[target.id] = result
            Self.remember(found)
        }
        pending.remove(target.id)
    }

    private static let rememberKey = "shareTargets"
    static func remembered() -> [String: ShareTarget] {
        guard let data = UserDefaults.standard.data(forKey: rememberKey) else { return [:] }
        return (try? JSONDecoder().decode([String: ShareTarget].self, from: data)) ?? [:]
    }
    static func remember(_ found: [String: ShareTarget]) {
        if let data = try? JSONEncoder().encode(found) { UserDefaults.standard.set(data, forKey: rememberKey) }
    }

    /// Each listed port's peer key, by target id, so the sheet can find the
    /// number the app keeps for it.
    private static let keysKey = "shareTargetKeys"
    static func rememberedKeys() -> [String: String] {
        UserDefaults.standard.dictionary(forKey: keysKey) as? [String: String] ?? [:]
    }
    static func rememberKeys(_ keys: [String: String]) {
        UserDefaults.standard.set(keys, forKey: keysKey)
    }

    /// Send the files to `picked`'s share target, as one form. A remembered
    /// port can be listed before pai-sho here has bound it, so wait for that
    /// first, up to 15 seconds.
    func send(to picked: Target) async {
        guard found[picked.id] != nil else { return }
        sending = picked
        problem = nil
        defer { sending = nil }
        for _ in 0..<150 where !live.contains(picked.id) {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard live.contains(picked.id),
              let target = targets.first(where: { $0.id == picked.id }),
              let share = found[target.id],
              let action = Self.at(share.action, target.address)
        else {
            problem = "\(picked.peer) : \(picked.port) could not be reached."
            return
        }
        let shared = files.map { file in
            (name: file.name, type: UTType(filenameExtension: (file.name as NSString).pathExtension)?.preferredMIMEType ?? "application/octet-stream", data: file.data)
        }
        let (body, contentType) = share.form(files: shared, text: words.joined(separator: "\n"))
        var request = URLRequest(url: action)
        request.httpMethod = "POST"
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        guard let (_, response) = try? await Uploader.session.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode)
        else {
            problem = "\(target.peer) : \(target.port) did not take the share."
            return
        }
        sent = target
        try? await Task.sleep(for: .seconds(1))
        finish()
    }
}

/// The session uploads go through. It accepts any certificate from
/// 127.0.0.1 alone: that address is the local end of pai-sho's encrypted
/// link to a known peer key, so a certificate's name adds nothing there.
final class Uploader: NSObject, URLSessionDelegate {
    static let session = URLSession(configuration: .ephemeral, delegate: Uploader(), delegateQueue: nil)

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge)
        async -> (URLSession.AuthChallengeDisposition, URLCredential?)
    {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              space.host == "127.0.0.1", let trust = space.serverTrust
        else { return (.performDefaultHandling, nil) }
        return (.useCredential, URLCredential(trust: trust))
    }
}

struct ShareView: View {
    let model: ShareModel

    var body: some View {
        NavigationStack {
            List {
                if let problem = model.problem {
                    Text(problem).foregroundStyle(.red)
                }
                if let sent = model.sent {
                    Label("Sent to \(sent.peer) : " + String(sent.port), systemImage: "checkmark.circle.fill")
                } else if model.sharing.isEmpty, model.problem == nil {
                    if model.route == .looking || model.targets.isEmpty || !model.pending.isEmpty {
                        HStack {
                            ProgressView()
                            Text("Looking for ports that take shares...").foregroundStyle(.secondary)
                        }
                    } else {
                        Text("None of your peers' ports take shares. A site takes them by naming a share target in its web app manifest.")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section {
                        ForEach(model.sharing) { target in
                            Button {
                                Task { await model.send(to: target) }
                            } label: {
                                HStack {
                                    Text(target.peer)
                                    Spacer()
                                    if model.sending == target {
                                        ProgressView()
                                    } else {
                                        Text(":" + String(target.port)).monospacedDigit().foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .disabled(model.sending != nil || (model.files.isEmpty && model.words.isEmpty))
                        }
                    } header: {
                        Text("Send \(model.what) to")
                    }
                }
            }
            .navigationTitle("Pai Sho")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.finish() }
                }
            }
        }
    }
}
