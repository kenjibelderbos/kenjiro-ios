import CryptoKit
import Foundation
import WebKit

/// The shell is its own offline cache (docs/plan/07 A-11). The web view loads the site as `kenjiro://app/…`;
/// every request comes here, goes to https://app.kenjiro.eu with URLSession (which also keeps the login cookie),
/// and successful GETs are saved to disk. Without a connection a saved page is served instead.
/// API calls (`/api/`) are never answered from the cache: the web app must see that it is offline and queue.
/// Knows nothing about the gym.
final class SiteProxy: NSObject, WKURLSchemeHandler, URLSessionTaskDelegate {
    static let scheme = "kenjiro"
    static let origin = URL(string: "kenjiro://app")!
    static let server = URL(string: "https://app.kenjiro.eu")!

    private lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.httpCookieStorage = .shared                  // remember-me cookie survives app restarts
        cfg.httpShouldSetCookies = true
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = 15
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg, delegate: self, delegateQueue: .main)
    }()
    private var stopped = Set<ObjectIdentifier>()       // tasks WebKit cancelled: never answer those
    private let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("site-cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    // MARK: address mapping

    static func toServer(_ url: URL) -> URL {
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        c.scheme = "https"; c.host = server.host
        return c.url!
    }

    static func toApp(_ url: URL) -> URL {
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        c.scheme = scheme; c.host = origin.host; c.port = nil
        return c.url!
    }

    // MARK: WKURLSchemeHandler

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let appURL = task.request.url else { return }
        var req = task.request
        req.url = Self.toServer(appURL)
        // Flask-WTF checks Referer/Origin on HTTPS: show the server's own address
        if let ref = req.value(forHTTPHeaderField: "Referer"), let r = URL(string: ref), r.scheme == Self.scheme {
            req.setValue(Self.toServer(r).absoluteString, forHTTPHeaderField: "Referer")
        }
        if req.value(forHTTPHeaderField: "Referer") == nil {   // forms are refused on HTTPS without one
            req.setValue(Self.toServer(task.request.mainDocumentURL ?? appURL).absoluteString, forHTTPHeaderField: "Referer")
        }
        if req.value(forHTTPHeaderField: "Origin") != nil {
            req.setValue(Self.server.absoluteString, forHTTPHeaderField: "Origin")
        }
        let isGet = (req.httpMethod ?? "GET") == "GET"
        let isApi = appURL.path.contains("/api/")
        let isPage = req.mainDocumentURL == appURL
        if isGet && !isApi { req.timeoutInterval = isPage ? 6 : 10 }   // bad signal at the gym: fall back soon

        let id = ObjectIdentifier(task)
        session.dataTask(with: req) { [weak self] data, response, error in
            guard let self = self, !self.stopped.contains(id) else { self?.stopped.remove(id); return }
            if let http = response as? HTTPURLResponse, let data = data {
                if (300..<400).contains(http.statusCode), let loc = http.value(forHTTPHeaderField: "Location") {
                    return self.redirect(task, to: loc, from: appURL)
                }
                if isGet && !isApi && http.statusCode == 200 { self.save(appURL, http, data) }
                self.answer(task, appURL, status: http.statusCode, headers: http.allHeaderFields, data: data)
            } else if isGet && !isApi, let (headers, body) = self.load(appURL) {
                var h = headers; h["X-Kenjiro-Offline"] = "1"
                self.answer(task, appURL, status: 200, headers: h, data: body)
            } else {
                task.didFailWithError(error ?? URLError(.notConnectedToInternet))
            }
        }.resume()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        stopped.insert(ObjectIdentifier(task))
    }

    // URLSession must not follow redirects itself: the web view has to land on the new address
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    /// Fetch the pages needed at the gym into the cache while there is signal (on every app start)
    func warm(_ paths: [String]) {
        for p in paths {
            guard let appURL = URL(string: p, relativeTo: Self.origin)?.absoluteURL else { continue }
            var req = URLRequest(url: Self.toServer(appURL)); req.timeoutInterval = 20
            session.dataTask(with: req) { [weak self] data, response, _ in
                guard let http = response as? HTTPURLResponse, http.statusCode == 200, let data = data else { return }
                self?.save(appURL, http, data)
            }.resume()
        }
    }

    // MARK: answers

    private func answer(_ task: WKURLSchemeTask, _ url: URL, status: Int, headers: [AnyHashable: Any], data: Data) {
        var h: [String: String] = [:]
        for (k, v) in headers {
            guard let k = k as? String else { continue }
            let low = k.lowercased()
            if ["set-cookie", "content-encoding", "content-length", "transfer-encoding", "strict-transport-security"].contains(low) { continue }
            h[k] = "\(v)"
        }
        h["Content-Length"] = String(data.count)
        let resp = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: h)!
        task.didReceive(resp)
        task.didReceive(data)
        task.didFinish()
    }

    /// WebKit can't follow a redirect from a scheme handler, so answer with a page that moves on at once
    private func redirect(_ task: WKURLSchemeTask, to location: String, from: URL) {
        let target = URL(string: location, relativeTo: Self.toServer(from)).map { Self.toApp($0.absoluteURL) } ?? Self.origin
        let js = target.absoluteString.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let html = "<!doctype html><meta charset=utf-8><style>body{background:#ebdfc4}</style><script>location.replace(\"\(js)\")</script>"
        answer(task, from, status: 200, headers: ["Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store"],
               data: Data(html.utf8))
    }

    // MARK: disk cache (one file per URL: a small JSON header + the body)

    private func key(_ url: URL) -> String {
        let s = (url.path.isEmpty ? "/" : url.path) + (url.query.map { "?" + $0 } ?? "")
        return SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func save(_ url: URL, _ http: HTTPURLResponse, _ data: Data) {
        let type = http.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream"
        guard data.count < 8_000_000 else { return }
        let meta = try? JSONSerialization.data(withJSONObject: ["type": type, "at": Date().timeIntervalSince1970])
        let k = key(url)
        try? meta?.write(to: dir.appendingPathComponent(k + ".json"), options: .atomic)
        try? data.write(to: dir.appendingPathComponent(k + ".body"), options: .atomic)
    }

    private func load(_ url: URL) -> ([String: String], Data)? {
        let k = key(url)
        guard let body = try? Data(contentsOf: dir.appendingPathComponent(k + ".body")),
              let metaData = try? Data(contentsOf: dir.appendingPathComponent(k + ".json")),
              let meta = try? JSONSerialization.jsonObject(with: metaData) as? [String: Any] else { return nil }
        return (["Content-Type": meta["type"] as? String ?? "text/html", "Cache-Control": "no-cache"], body)
    }
}
