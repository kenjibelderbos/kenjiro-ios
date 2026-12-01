import UIKit
import WebKit

/// The whole UI is web: the bundled pages (launch, offline, watch) and the site, loaded as kenjiro://app/…
/// through SiteProxy so it keeps working without a connection. This class only hosts the web view
/// and carries messages across the bridge:
///   JS  -> Swift: window.Native.call(cmd, args) returns a Promise
///   Swift -> JS : window.Native.on(name, fn) receives events (garmin.message, garmin.status, app.state, ...)
final class ShellViewController: UIViewController, WKScriptMessageHandler, WKNavigationDelegate, GarminEvents {
    static let site = SiteProxy.origin
    private let proxy = SiteProxy()
    private var web: WKWebView!
    private var queued: [String] = []          // events before the page was ready
    private var pageReady = false

    private static let bridgeJS = """
    (function () {
      if (window.Native) return;
      let seq = 0; const waits = {}; const subs = {};
      window.Native = {
        available: true,
        call(cmd, args) {
          const id = ++seq;
          return new Promise(res => { waits[id] = res;
            window.webkit.messageHandlers.native.postMessage({ id, cmd, args: args || {} }); });
        },
        on(name, fn) { (subs[name] = subs[name] || []).push(fn); },
        _reply(id, data) { const f = waits[id]; delete waits[id]; if (f) f(data); },
        _event(name, data) { (subs[name] || []).concat(subs["*"] || []).forEach(f => { try { f(data, name); } catch (e) {} }); },
      };
    })();
    """

    override func loadView() {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        cfg.allowsInlineMediaPlayback = true
        cfg.setURLSchemeHandler(proxy, forURLScheme: SiteProxy.scheme)
        let ucc = WKUserContentController()
        ucc.addUserScript(WKUserScript(source: Self.bridgeJS, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        ucc.add(self, name: "native")
        cfg.userContentController = ucc
        web = WKWebView(frame: .zero, configuration: cfg)
        web.navigationDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.scrollView.contentInsetAdjustmentBehavior = .automatic
        web.backgroundColor = UIColor(red: 0xeb / 255, green: 0xdf / 255, blue: 0xc4 / 255, alpha: 1)
        web.isOpaque = false
        if #available(iOS 16.4, *) { web.isInspectable = true }
        view = web
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        showPage("index")                                // launch screen with the print; it then opens the site
    }

    /// One of the bundled pages in www/ (index = launch, offline, watch)
    private func showPage(_ name: String, query: String? = nil) {
        guard let file = Bundle.main.url(forResource: name, withExtension: "html", subdirectory: "www") else { return }
        var url = file
        if let q = query, var c = URLComponents(url: file, resolvingAgainstBaseURL: false) {
            c.query = q
            url = c.url ?? file
        }
        web.loadFileURL(url, allowingReadAccessTo: file.deletingLastPathComponent())
    }

    // MARK: JS -> Swift

    private func trusted(_ frame: WKFrameInfo) -> Bool {
        let o = frame.securityOrigin
        return o.protocol == "file" || (o.protocol == SiteProxy.scheme && o.host == Self.site.host)
    }

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard trusted(message.frameInfo), let body = message.body as? [String: Any],
              let id = body["id"] as? Int, let cmd = body["cmd"] as? String else { return }
        let args = body["args"] as? [String: Any] ?? [:]
        let reply: ([String: Any]) -> Void = { [weak self] data in self?.js("Native._reply(\(id), \(Self.json(data)))") }
        switch cmd {
        case "garmin.select": Garmin.shared.select(); reply(["ok": true])
        case "garmin.info": reply(Garmin.shared.info())
        case "garmin.appStatus": Garmin.shared.appStatus(reply)
        case "garmin.send": Garmin.shared.send(args["data"] ?? NSNull(), reply)
        case "rest.update": Rest.shared.update(args); reply(["ok": true])
        case "rest.stop": Rest.shared.stop(); reply(["ok": true])
        case "app.info":
            reply(["version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") ?? "",
                   "build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") ?? "",
                   "state": UIApplication.shared.applicationState == .background ? "background" : "active"])
        case "open":                                     // go to a page on our site or back to the start page
            if let p = args["path"] as? String, let u = URL(string: p, relativeTo: Self.site) {
                web.load(URLRequest(url: u))
            } else {
                showPage("index")
            }
            reply(["ok": true])
        case "page":
            let name = args["name"] as? String ?? "index"
            if ["index", "offline", "watch"].contains(name) { showPage(name) }
            reply(["ok": true])
        default: reply(["error": "unknown command \(cmd)"])
        }
    }

    // MARK: Swift -> JS

    func emit(_ name: String, _ data: [String: Any]) {
        let line = "Native._event(\(Self.json(name)), \(Self.json(data)))"
        if pageReady { js(line) } else { queued.append(line) }
    }

    private func js(_ s: String) {
        DispatchQueue.main.async { self.web.evaluateJavaScript(s, completionHandler: nil) }
    }

    private static func json(_ v: Any) -> String {
        if let s = v as? String, let d = try? JSONSerialization.data(withJSONObject: [s]),
           let a = String(data: d, encoding: .utf8) { return String(a.dropFirst().dropLast()) }
        guard JSONSerialization.isValidJSONObject(v), let d = try? JSONSerialization.data(withJSONObject: v),
              let s = String(data: d, encoding: .utf8) else { return "null" }
        return s
    }

    // MARK: navigation: our site and the bundled pages stay inside, anything else opens in Safari

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { return decisionHandler(.cancel) }
        if url.isFileURL || url.scheme == SiteProxy.scheme || url.scheme == "about" { return decisionHandler(.allow) }
        if url.host == SiteProxy.server.host {           // an absolute link to our site: stay in the app
            web.load(URLRequest(url: SiteProxy.toApp(url)))
            return decisionHandler(.cancel)
        }
        if action.targetFrame?.isMainFrame ?? true { UIApplication.shared.open(url) ; return decisionHandler(.cancel) }
        decisionHandler(.allow)                          // map tiles, fonts etc. in sub-frames
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { pageReady = false }

    // The site did not load (no network, server down): show the bundled offline page with a retry
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let e = error as NSError
        if e.code == NSURLErrorCancelled { return }      // a newer navigation replaced this one
        let path = (e.userInfo[NSURLErrorFailingURLErrorKey] as? URL)
            .flatMap { $0.scheme == SiteProxy.scheme ? $0.path : nil } ?? "/"
        showPage("offline", query: "url=" + (path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "/"))
    }

    private var warmed = false

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pageReady = true
        // first page of the site loaded (so we are online and logged in): keep the gym ready for offline use
        if !warmed, webView.url?.scheme == SiteProxy.scheme {
            warmed = true
            proxy.warm(["/", "/gym/", "/gym/history", "/gym/exercises", "/static/style.css", "/static/gym.js",
                        "/gym/sw.js", "/static/gym.webmanifest"])
        }
        queued.forEach(js)
        queued.removeAll()
    }
}
