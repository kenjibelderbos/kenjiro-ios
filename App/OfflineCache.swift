import CryptoKit
import Foundation
import WebKit

/// Offline safety net (docs/plan/07 A-11, simplified 2 Dec 2026). The web view loads the real site
/// (https://app.kenjiro.eu) so login, cookies and forms behave exactly as in Safari. While online, this class
/// fetches the pages you use (with the web view's own cookies) plus their CSS/JS and keeps them on disk.
/// When a page can't load, the shell shows the saved copy under the same address (loadHTMLString with the
/// page's URL as base), so the page keeps its origin: localStorage, the queued gym ops and the bridge all work.
/// Knows nothing about the gym.
final class OfflineCache {
    static let site = URL(string: "https://app.kenjiro.eu")!
    /// Pages kept ready even if not opened recently (the gym must open at the gym)
    static let always = ["/", "/gym/", "/gym/history", "/gym/exercises"]

    private let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("offline", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral        // cookies come from the web view, not from here
        cfg.timeoutIntervalForRequest = 20
        cfg.httpShouldSetCookies = false
        return URLSession(configuration: cfg)
    }()
    private var lastFetch: [String: Date] = [:]

    // MARK: saving (online)

    /// Called after a page of the site loaded: refresh it, the always-ready pages and their assets
    func pageLoaded(_ url: URL, cookies: WKHTTPCookieStore) {
        guard url.host == Self.site.host else { return }
        cookies.getAllCookies { all in
            let mine = all.filter { Self.site.host!.hasSuffix($0.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))) }
            let header = HTTPCookie.requestHeaderFields(with: mine)
            var paths = Self.always
            let here = Self.key(url)
            if !paths.contains(here) { paths.append(here) }
            for p in paths { self.fetch(p, header: header, page: true) }
        }
    }

    private func fetch(_ path: String, header: [String: String], page: Bool) {
        if let t = lastFetch[path], Date().timeIntervalSince(t) < (page ? 120 : 600) { return }
        lastFetch[path] = Date()
        guard let url = URL(string: path, relativeTo: Self.site)?.absoluteURL else { return }
        var req = URLRequest(url: url)
        header.forEach { req.setValue($1, forHTTPHeaderField: $0) }
        session.dataTask(with: req) { data, response, _ in
            guard let http = response as? HTTPURLResponse, http.statusCode == 200, let data = data,
                  http.url?.path == url.path else { return }        // redirected (e.g. to login): don't keep
            self.write(path, data)
            guard page, let html = String(data: data, encoding: .utf8) else { return }
            DispatchQueue.main.async {
                for asset in Self.assets(in: html) { self.fetch(asset, header: header, page: false) }
            }
        }.resume()
    }

    // MARK: showing (offline)

    /// The saved copy of a page with its own CSS/JS written inline, ready for loadHTMLString(baseURL: url)
    func offlinePage(for url: URL) -> String? {
        guard url.host == Self.site.host, var html = read(Self.key(url)).flatMap({ String(data: $0, encoding: .utf8) })
        else { return nil }
        for asset in Self.assets(in: html) {
            guard let body = read(asset).flatMap({ String(data: $0, encoding: .utf8) }) else { continue }
            let safe = body.replacingOccurrences(of: "</script", with: "<\\/script")
            html = Self.replaceTag(in: html, asset: asset, css: "<style>\n\(body)\n</style>", js: "<script>\n\(safe)\n</script>")
        }
        // tell the page it is a saved copy (the gym shows its offline dot anyway when the API fails)
        return html.replacingOccurrences(of: "<head>", with: "<head><script>window.KENJIRO_OFFLINE_COPY=true</script>", options: [], range: html.range(of: "<head>"))
    }

    // MARK: helpers

    static func key(_ url: URL) -> String {
        // URL.path drops a trailing slash ("/gym/" -> "/gym"); keep it, Flask routes differ on it
        let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? url.path
        return (raw.isEmpty ? "/" : raw) + (url.query.map { "?" + $0 } ?? "")
    }

    /// Same-site stylesheets and scripts referenced by a page (`/static/...`)
    static func assets(in html: String) -> [String] {
        let pattern = ##"(?:href|src)="(/static/[^"#?]+(?:\?[^"#]*)?)""##
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = html as NSString
        var out: [String] = []
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let a = ns.substring(with: m.range(at: 1))
            if (a.hasSuffix(".css") || a.hasSuffix(".js") || a.contains(".css?") || a.contains(".js?")) && !out.contains(a) { out.append(a) }
        }
        return out
    }

    private static func replaceTag(in html: String, asset: String, css: String, js: String) -> String {
        let esc = NSRegularExpression.escapedPattern(for: asset)
        var s = html
        if let re = try? NSRegularExpression(pattern: #"<link[^>]*href=""# + esc + #""[^>]*>"#) {
            s = re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length),
                                            withTemplate: NSRegularExpression.escapedTemplate(for: css))
        }
        if let re = try? NSRegularExpression(pattern: #"<script[^>]*src=""# + esc + #""[^>]*>\s*</script>"#) {
            s = re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length),
                                            withTemplate: NSRegularExpression.escapedTemplate(for: js))
        }
        return s
    }

    private func file(_ key: String) -> URL {
        dir.appendingPathComponent(SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined())
    }
    private func write(_ key: String, _ data: Data) { try? data.write(to: file(key), options: .atomic) }
    private func read(_ key: String) -> Data? { try? Data(contentsOf: file(key)) }
}
