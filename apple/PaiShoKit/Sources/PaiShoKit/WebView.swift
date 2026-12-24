import SwiftUI
import Combine
import WebKit

#if os(iOS)
import QuickLook
typealias PageRepresentable = PageViewRepresentable
#else
typealias PageRepresentable = PlatformViewRepresentable
#endif

/// A peer's page. Loads `url` once, and again only when it changes. If the
/// page fails over http it is tried over https; `shown` is the address that
/// is loading, and `failure` says why neither loaded.
struct WebView: PageRepresentable {
    var url: URL
    @Binding var shown: URL
    @Binding var failure: String?
    var onLoad: () -> Void = {}
    /// Back, forward and reload for the page's controls.
    var nav: PageNav

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var loaded: URL?
        var parent: WebView
        /// Retries left while nothing is listening yet: on iPhone, pai-sho
        /// is still binding its ports again after the app comes back.
        var retries = Coordinator.maxRetries
        static let maxRetries = 10

        init(_ parent: WebView) { self.parent = parent }

        func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
            parent.failure = nil
            #if os(iOS)
            // Clear only until the page paints (no white flash). Once it has,
            // let the page's own background fill the strip behind the clock.
            view.isOpaque = true
            view.backgroundColor = nil
            view.scrollView.backgroundColor = nil
            #endif
            retries = Coordinator.maxRetries
            parent.onLoad()
        }

        func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            failed(view, error)
        }

        func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            failed(view, error)
        }

        /// A peer's page served over https carries a certificate for some
        /// other name, or from a CA the phone does not trust. It is accepted at
        /// the one address this view opened, and nowhere else.
        func webView(_ view: WKWebView, respondTo challenge: URLAuthenticationChallenge) async
            -> (URLSession.AuthChallengeDisposition, URLCredential?)
        {
            let space = challenge.protectionSpace
            guard Peer.trustsCertificate(
                method: space.authenticationMethod,
                host: space.host,
                port: space.port,
                opened: parent.url
            ), let trust = space.serverTrust
            else { return (.performDefaultHandling, nil) }
            return (.useCredential, URLCredential(trust: trust))
        }

        /// A link off the peer's page goes to the system browser, as a new-tab
        /// link does: this view shows peers' pages, not the open web.
        func webView(
            _ view: WKWebView,
            decidePolicyFor action: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            guard action.navigationType == .linkActivated, action.targetFrame?.isMainFrame ?? false,
                  let url = action.request.url, !Coordinator.opensHere(url, from: view.url)
            else { return .allow }
            #if os(iOS)
            _ = await UIApplication.shared.open(url)
            #else
            NSWorkspace.shared.open(url)
            #endif
            return .cancel
        }

        #if os(iOS)
        /// A file rather than a page: a PDF, a picture, anything sent as an
        /// attachment. WebKit would show it in this view, where the phone
        /// offers no way to print it or save it. It comes down as a download
        /// instead, over the same connection, and opens in Quick Look, whose
        /// Share button has Print and Save to Files. The page stays as it was.
        func webView(
            _ view: WKWebView,
            decidePolicyFor response: WKNavigationResponse
        ) async -> WKNavigationResponsePolicy {
            guard response.isForMainFrame, Coordinator.isFile(response.response) else { return .allow }
            return .download
        }

        func webView(_ view: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
            download.delegate = self
        }

        /// Where the file goes while it is shown: a folder of its own in tmp,
        /// so it keeps the name it came with.
        private var file: URL?

        func download(
            _ download: WKDownload,
            decideDestinationUsing response: URLResponse,
            suggestedFilename: String
        ) async -> URL? {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            file = folder.appendingPathComponent(suggestedFilename)
            return file
        }

        func downloadDidFinish(_ download: WKDownload) {
            guard file != nil, let view = download.webView else { return }
            let preview = QLPreviewController()
            preview.dataSource = self
            preview.delegate = self
            preview.modalPresentationStyle = .fullScreen
            var top = view.window?.rootViewController
            while let next = top?.presentedViewController { top = next }
            top?.present(preview, animated: true)
        }

        func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
            file = nil
            parent.failure = error.localizedDescription
        }
        #endif

        /// A link that opens a new tab (`target="_blank"`, as n2's card links
        /// do). There are no tabs here: a peer's page opens in this view, and
        /// anything else in the system browser. Without this, WebKit asks for
        /// a new window, gets none, and the tap does nothing.
        func webView(
            _ view: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for action: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            guard let url = action.request.url else { return nil }
            if Coordinator.opensHere(url, from: view.url) {
                view.load(action.request)
            } else {
                #if os(iOS)
                UIApplication.shared.open(url)
                #else
                NSWorkspace.shared.open(url)
                #endif
            }
            return nil
        }

        /// A peer's page: the same site, or any port pai-sho binds locally
        /// (`.localhost`, 127.0.0.1, or a `.pai-sho` name). Outside the app
        /// those addresses lead nowhere.
        static func opensHere(_ url: URL, from current: URL?) -> Bool {
            guard let host = url.host?.lowercased() else { return false }
            if let current, current.host?.lowercased() == host { return true }
            return host == "localhost" || host.hasSuffix(".localhost") || host == "127.0.0.1"
                || host.hasSuffix(".pai-sho")
        }

        /// A file for Quick Look: anything but HTML, or anything the server says to save.
        static func isFile(_ response: URLResponse) -> Bool {
            let http = response as? HTTPURLResponse
            if let disposition = http?.value(forHTTPHeaderField: "Content-Disposition"),
               disposition.lowercased().hasPrefix("attachment") { return true }
            let type = response.mimeType?.lowercased() ?? "text/html"
            return type != "text/html" && type != "application/xhtml+xml"
        }

        /// The address a failed load was for.
        static func failedURL(_ error: NSError) -> URL? {
            (error.userInfo[NSURLErrorFailingURLErrorKey] as? URL)
                ?? (error.userInfo[NSURLErrorFailingURLStringErrorKey] as? String).flatMap(URL.init(string:))
        }

        /// The local port refused or dropped the connection: nothing is
        /// listening there right now.
        static func nothingListening(_ error: NSError) -> Bool {
            error.domain == NSURLErrorDomain
                && [NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost].contains(error.code)
        }

        private func failed(_ view: WKWebView, _ error: Error) {
            let error = error as NSError
            if error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled { return }
            // A file handed to Quick Look ends its load as "interrupted" (102),
            // and the page it was opened from is still there.
            if error.domain == "WebKitErrorDomain", error.code == 102 { return }
            if Coordinator.nothingListening(error), retries > 0 {
                retries -= 1
                // The page that failed, not the port's front page: coming
                // back to the app, a page reloading while pai-sho restarts
                // must come back as itself.
                let url = Coordinator.failedURL(error) ?? view.url ?? parent.url
                parent.shown = url
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak view] in
                    view?.load(URLRequest(url: url))
                }
                return
            }
            if parent.shown == parent.url, let secure = Peer.secureRetry(for: parent.url) {
                parent.shown = secure
                view.load(URLRequest(url: secure))
                return
            }
            parent.failure = error.localizedDescription
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }


    func makeView(context: Context) -> WKWebView {
        // A port's page is kept while the app runs, as a browser keeps a tab:
        // out to the main screen and back in finds it where you left it, not
        // reloaded at the port's front page.
        if let kept = Tabs.views[url] {
            context.coordinator.loaded = url
            nav.attach(kept)
            kept.navigationDelegate = context.coordinator
            kept.uiDelegate = context.coordinator
            return kept
        }
        let view = WKWebView()
        Tabs.views[url] = view
        #if os(macOS)
        view.allowsMagnification = true
        #else
        // Without this the view paints white before the page arrives, a
        // flash on a dark page. Clear, it shows the app's own background.
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        #endif
        // A browser's own swipes: back and forward through the page's history.
        view.allowsBackForwardNavigationGestures = true
        nav.attach(view)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        return view
    }

    func updateView(_ view: WKWebView, context: Context) {
        context.coordinator.parent = self
        guard context.coordinator.loaded != url else { return }
        context.coordinator.loaded = url
        context.coordinator.retries = Coordinator.maxRetries
        // Before iOS 26 the page goes through LocalhostProxy, so it waits
        // for the proxy to be listening.
        let url = url
        LocalhostProxy.shared.whenReady { view.load(URLRequest(url: url)) }
    }
}

#if os(iOS)
extension WebView.Coordinator: WKDownloadDelegate, QLPreviewControllerDataSource {
    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { file == nil ? 0 : 1 }

    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
        file! as NSURL
    }
}

extension WebView.Coordinator: @preconcurrency QLPreviewControllerDelegate {
    /// Done: back to the page, and the file is gone.
    func previewControllerDidDismiss(_ controller: QLPreviewController) {
        if let file { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        file = nil
    }
}
#endif

/// The chosen port's page, with its address above it. `address` turns the
/// URL that is loading into what to show; by default, the URL itself.
public struct PortPage: View {
    var title: String
    var url: URL
    var address: (URL) -> String
    var onLoad: () -> Void
    var onLeave: () -> Void
    @State private var shown: URL
    @State private var failure: String?
    @State private var nav = PageNav()
    @State private var covered: CGFloat = 0
    @State private var typing = false

    public init(
        title: String,
        url: URL,
        onLoad: @escaping () -> Void = {},
        onLeave: @escaping () -> Void = {},
        address: @escaping (URL) -> String = { $0.absoluteString }
    ) {
        self.title = title
        self.url = url
        self.onLoad = onLoad
        self.onLeave = onLeave
        self.address = address
        _shown = State(initialValue: url)
    }

    public var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            Text(address(shown))
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)
                .padding(.vertical, 6)
            Divider()
            #endif
            WebView(url: url, shown: $shown, failure: $failure, onLoad: onLoad, nav: nav)
                .id(url)
                .overlay {
                    if let failure {
                        ContentUnavailableView(
                            "The page did not load",
                            systemImage: "exclamationmark.triangle",
                            description: Text(failure)
                        )
                        .background(.background)
                    }
                }
                #if os(iOS)
                // On a phone the page is the point: it fills the screen, its
                // background running up behind the clock and down to the
                // bottom edge. The web view still insets the content itself,
                // so nothing sits under the status bar. The keyboard too is
                // the web view's to make room for, as in Safari: resized for
                // it, WebKit lost the room above the buttons once it closed.
                .ignoresSafeArea(edges: [.top, .bottom])
                // Behind the buttons, a frosted strip: the page shows through
                // it, but a tap there is the strip's, not the page's. Only
                // from iOS 26, where the buttons float over the page; before
                // that the bar of buttons has a background of its own, and
                // the strip showed as a grey band above it.
                .overlay(alignment: .bottom) {
                    if #available(iOS 26, *), covered > 0, !typing {
                        Rectangle()
                            .fill(.ultraThinMaterial)
                            .frame(height: covered)
                            .contentShape(Rectangle())
                            .onTapGesture {}
                            .accessibilityHidden(true)
                            .ignoresSafeArea(.container, edges: .bottom)
                    }
                }
                #endif
        }
        #if os(iOS)
        // The buttons' reach: the bottom of the safe area, which the bar of
        // buttons adds to. With the keyboard up that's the keyboard, which
        // the page makes room for by itself, so there's no strip then.
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { covered = $0 }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in typing = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in typing = false }
        #endif
        .onChange(of: url) {
            shown = url
            failure = nil
        }
        #if os(iOS)
        // No header on a phone: the clock, then the page, and a browser's
        // controls at the bottom. The page's back and forward go through its
        // own history, as in any browser; the main screen is a button of its
        // own, so getting out never means walking back through the history.
        .toolbar(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItemGroup(placement: .bottomBar) {
                Button(action: onLeave) {
                    Label("Pai Sho", systemImage: "house")
                }
                .accessibilityIdentifier("peers")
                Spacer()
                Button { nav.view?.goBack() } label: {
                    Label("Back", systemImage: "chevron.backward")
                }
                .disabled(!nav.canGoBack)
                .accessibilityIdentifier("back")
                Button { nav.view?.goForward() } label: {
                    Label("Forward", systemImage: "chevron.forward")
                }
                .disabled(!nav.canGoForward)
                .accessibilityIdentifier("forward")
                Spacer()
                Button { nav.view?.reload() } label: {
                    Label("Reload", systemImage: "arrow.clockwise")
                }
                .accessibilityIdentifier("reload")
            }
        }
        #else
        .navigationTitle(title)
        #endif
    }
}

/// What a page's controls need from its web view: whether it can go back or
/// forward, and the view to tell.
@MainActor
@Observable
final class PageNav {
    @ObservationIgnored weak var view: WKWebView?
    var canGoBack = false
    var canGoForward = false
    @ObservationIgnored private var watches: [NSKeyValueObservation] = []

    func attach(_ view: WKWebView) {
        self.view = view
        watches = [
            view.observe(\.canGoBack, options: [.initial, .new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.canGoBack = view.canGoBack }
            },
            view.observe(\.canGoForward, options: [.initial, .new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.canGoForward = view.canGoForward }
            },
        ]
    }
}

/// The page open at each port's address, kept for the app's life.
@MainActor
enum Tabs {
    static var views: [URL: WKWebView] = [:]

    #if os(macOS)
    /// Load the page in the front window again. One that has never loaded has
    /// no address of its own yet, so it starts from its port's front page.
    static func reloadFront() {
        guard let window = NSApp.keyWindow, let (home, view) = views.first(where: { $0.value.window === window }) else { return }
        if view.url == nil {
            view.load(URLRequest(url: home))
        } else {
            view.reload()
        }
    }
    #endif
}

#if os(macOS)
/// Reload Page, in the View menu.
public struct PageCommands: Commands {
    public init() {}

    public var body: some Commands {
        CommandGroup(before: .toolbar) {
            Button("Reload Page") { Tabs.reloadFront() }
                .keyboardShortcut("r")
        }
    }
}
#endif
