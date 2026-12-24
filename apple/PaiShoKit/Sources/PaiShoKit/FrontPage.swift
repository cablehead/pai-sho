import Foundation

/// The front page of what a peer exposes at a port. Its title is what the app
/// calls that thing.
enum FrontPage {
    enum Answer: Equatable, Sendable {
        case title(String)
        /// Something answered, and it has no title to go by: a page without
        /// one, an error page, or no page at all.
        case untitled
        /// Nothing answered in time, or what did was not speaking HTTP. That
        /// may only be a server still starting, so it says nothing about what
        /// is there.
        case unknown
    }

    /// Longest title kept, in characters.
    static let longest = 80
    /// How much of a page is read to find its title.
    static let most = 64 * 1024

    /// Read the title at `url`, over http, then https when that fails, as the
    /// app opens a page. It asks once, gives up after a few seconds, and stops
    /// reading at the title.
    @Sendable static func read(_ url: URL) async -> Answer {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 10
        configuration.proxyConfigurations = await LocalhostProxy.shared.proxies()
        let session = URLSession(configuration: configuration, delegate: Visitor(opened: url), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            return try await ask(url, session)
        } catch {
            // Whatever took the request and said nothing is not a TLS server,
            // which would have refused it. Don't send it a second one.
            guard (error as? URLError)?.code != .timedOut, let secure = Peer.secureRetry(for: url) else { return .unknown }
            return (try? await ask(secure, session)) ?? .unknown
        }
    }

    private static func ask(_ url: URL, _ session: URLSession) async throws -> Answer {
        var request = URLRequest(url: url)
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, !http.allHeaderFields.isEmpty else {
            throw URLError(.badServerResponse)
        }
        // A server in trouble may be back in a moment, under its own name.
        if http.statusCode >= 500 { return .unknown }
        guard (200..<300).contains(http.statusCode),
              ["text/html", "application/xhtml+xml"].contains(http.mimeType?.lowercased() ?? "")
        else { return .untitled }
        var page = Data()
        let end = Data("</title".utf8)
        for try await byte in bytes {
            page.append(byte)
            if page.count >= most { break }
            if byte == UInt8(ascii: "e") || byte == UInt8(ascii: "E"),
               page.suffix(end.count).elementsEqual(end, by: { $0 | 0x20 == $1 | 0x20 }) { break }
        }
        return title(in: text(page, encoding: http.textEncodingName)).map(Answer.title) ?? .untitled
    }

    private static func text(_ page: Data, encoding: String?) -> String {
        if let encoding {
            let found = CFStringConvertIANACharSetNameToEncoding(encoding as CFString)
            if found != kCFStringEncodingInvalidId, found != CFStringBuiltInEncodings.UTF8.rawValue,
               let text = String(data: page, encoding: .init(rawValue: CFStringConvertEncodingToNSStringEncoding(found))) {
                return text
            }
        }
        return String(decoding: page, as: UTF8.self)
    }

    /// The title in a page's HTML, as a browser tab would show it, on one line
    /// and cut to `longest`. Nil when it has none, or a blank one.
    static func title(in html: String) -> String? {
        let page = html.replacing(#/<!--.*?-->/#.dotMatchesNewlines(), with: "")
        guard let match = page.firstMatch(of: #/<title(?:\s[^>]*)?>(.*?)(?:</title|$)/#.ignoresCase().dotMatchesNewlines())
        else { return nil }
        let words = decoded(String(match.1)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !words.isEmpty else { return nil }
        return words.count > longest ? words.prefix(longest - 1).trimmingCharacters(in: .whitespaces) + "\u{2026}" : words
    }

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
        "middot": "\u{B7}", "bull": "\u{2022}", "ndash": "\u{2013}", "mdash": "\u{2014}", "hellip": "\u{2026}",
        "lsquo": "\u{2018}", "rsquo": "\u{2019}", "ldquo": "\u{201C}", "rdquo": "\u{201D}",
        "laquo": "\u{AB}", "raquo": "\u{BB}", "lsaquo": "\u{2039}", "rsaquo": "\u{203A}",
        "copy": "\u{A9}", "reg": "\u{AE}", "trade": "\u{2122}", "rarr": "\u{2192}", "larr": "\u{2190}",
    ]

    /// `text` with its HTML entities read: numbered ones, and the named ones
    /// titles use. Any other stays as written.
    static func decoded(_ text: String) -> String {
        text.replacing(#/&(?:#[xX]([0-9a-fA-F]{1,6})|#([0-9]{1,7})|([a-zA-Z]+));/#) { match -> String in
            if let name = match.3 { return named[String(name)] ?? String(match.0) }
            let number = match.1.flatMap { UInt32($0, radix: 16) } ?? match.2.flatMap { UInt32($0) }
            return number.flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? String(match.0)
        }
    }

    /// Whether to follow the front page to `next`: only within the same site.
    /// A thing whose front page is a login page goes by the login page's title.
    static func follows(_ next: URL, from opened: URL) -> Bool {
        next.host?.lowercased() == opened.host?.lowercased() && next.port == opened.port
    }

    /// Trusts a certificate, and follows a redirect, at the address opened and
    /// nowhere else.
    private final class Visitor: NSObject, URLSessionTaskDelegate {
        let opened: URL
        init(opened: URL) { self.opened = opened }

        func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge)
            async -> (URLSession.AuthChallengeDisposition, URLCredential?)
        {
            let space = challenge.protectionSpace
            guard Peer.trustsCertificate(
                method: space.authenticationMethod, host: space.host, port: space.port, opened: opened
            ), let trust = space.serverTrust
            else { return (.performDefaultHandling, nil) }
            return (.useCredential, URLCredential(trust: trust))
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? {
            request.url.map { FrontPage.follows($0, from: opened) } == true ? request : nil
        }
    }
}
