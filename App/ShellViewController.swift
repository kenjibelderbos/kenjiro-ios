import SafariServices
import UIKit
import WebKit

/// The whole UI is web: the real site (https://app.kenjiro.eu, so login and forms behave as in Safari) plus three
/// bundled pages (launch, offline, watch). OfflineCache keeps copies so the app also opens without a connection.
/// This class hosts the web view, adds the native polish, and carries messages across the bridge:
///   JS  -> Swift: window.Native.call(cmd, args) returns a Promise
///   Swift -> JS : window.Native.on(name, fn) receives events (garmin.message, garmin.status, app.state, ...)
final class ShellViewController: UIViewController, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate, GarminEvents {
    enum Start { case site(String), bundled(String) }
    static let site = OfflineCache.site
    /// One cookie jar + process for all tabs: logging in once counts everywhere
    static let pool = WKProcessPool()
    private let cache = OfflineCache()
    private let start: Start

    init(start: Start) {
        self.start = start
        super.init(nibName: nil, bundle: nil)
        EventHub.shared.add(self)
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    private var web: WKWebView!
    private var queued: [String] = []          // events before the page was ready
    private var pageReady = false
    private let refresher = UIRefreshControl()
    private let haptic = UIImpactFeedbackGenerator(style: .light)
    private let success = UINotificationFeedbackGenerator()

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
      document.documentElement.classList.add("in-app", "native-tabs");   // the native tab bar replaces the web one
    })();
    """

    override func loadView() {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()                // persistent: the remember-me cookie survives restarts
        cfg.processPool = Self.pool
        cfg.allowsInlineMediaPlayback = true
        let ucc = WKUserContentController()
        ucc.addUserScript(WKUserScript(source: Self.bridgeJS, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        ucc.add(self, name: "native")
        cfg.userContentController = ucc
        web = WKWebView(frame: .zero, configuration: cfg)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true   // swipe from the edge = back, as in Safari
        web.allowsLinkPreview = false                    // no peek pop-ups on long press
        web.scrollView.contentInsetAdjustmentBehavior = .never   // the pages handle the notch (safe-area CSS)
        web.scrollView.keyboardDismissMode = .interactive
        let paper = UIColor(red: 0xeb / 255, green: 0xdf / 255, blue: 0xc4 / 255, alpha: 1)
        web.backgroundColor = paper
        web.scrollView.backgroundColor = paper
        web.isOpaque = false
        web.customUserAgent = nil
        if #available(iOS 16.4, *) { web.isInspectable = true }
        refresher.tintColor = UIColor(red: 0xb2 / 255, green: 0x3e / 255, blue: 0x28 / 255, alpha: 1)
        refresher.addTarget(self, action: #selector(pullToRefresh), for: .valueChanged)
        web.scrollView.refreshControl = refresher
        view = web
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { .darkContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        switch start {
        case .bundled(let name): showPage(name)
        case .site(let path): openWithLogin(path)
        }
    }

    /// First load of a tab: /auth/app turns the Keychain token into this web view's session (once), then
    /// redirects to the page. Offline it fails and the saved copy is shown instead.
    private func openWithLogin(_ path: String) {
        guard let token = Account.shared.token,
              var c = URLComponents(url: Self.site.appendingPathComponent("auth/app"), resolvingAgainstBaseURL: false) else { return open(path: path) }
        c.queryItems = [URLQueryItem(name: "next", value: path)]
        var req = URLRequest(url: c.url!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        pendingPath = path
        web.load(req)
    }
    private var pendingPath: String?

    @objc private func pullToRefresh() {
        if web.url?.isFileURL == true, let p = offlineTarget { open(path: p) } else { web.reload() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.refresher.endRefreshing() }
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

    private var offlineTarget: String?

    private func open(path: String) {
        guard let u = URL(string: path, relativeTo: Self.site)?.absoluteURL else { return }
        web.load(URLRequest(url: u))
    }

    // MARK: JS -> Swift

    private func trusted(_ frame: WKFrameInfo) -> Bool {
        let o = frame.securityOrigin
        return o.protocol == "file" || (o.protocol == "https" && o.host == Self.site.host)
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
        case "habit.set":                                // creatine on the Week page: saved here first, works offline
            guard let day = args["day"] as? String, let done = args["done"] as? Bool else { return reply(["error": "bad habit"]) }
            haptic.impactOccurred()
            Task { @MainActor in
                let r = await Habits.shared.set(day, done)
                var answer: [String: Any] = r ?? [:]         // days, streak, label (empty when offline)
                answer["ok"] = true
                reply(answer)
            }
        case "habit.status": Task { @MainActor in reply(await Habits.shared.status()) }
        case "habit.test": Habits.shared.test(); reply(["ok": true])
        case "settings.open":                            // Kenjiro's page in the iOS settings (notifications)
            if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
            reply(["ok": true])
        case "file.share":                               // a web view has no downloads: hand the file to the share sheet
            guard let name = args["name"] as? String, let text = args["text"] as? String else { return reply(["error": "bad file"]) }
            reply(share(name: name, text: text) ? ["ok": true] : ["error": "could not write the file"])
        case "haptic":                                   // light = a tap, success = set done
            if (args["kind"] as? String) == "success" { success.notificationOccurred(.success) } else { haptic.impactOccurred() }
            reply(["ok": true])
        case "awake":                                    // keep the screen on during a workout (reliable, unlike wake lock)
            UIApplication.shared.isIdleTimerDisabled = (args["on"] as? Bool) ?? false
            reply(["ok": true])
        case "app.info":
            reply(["version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") ?? "",
                   "build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") ?? "",
                   "state": UIApplication.shared.applicationState == .background ? "background" : "active"])
        case "open":                                     // go to a page on our site or back to the start page
            if let p = args["path"] as? String { open(path: p) } else { showPage("index") }
            reply(["ok": true])
        case "page":
            let name = args["name"] as? String ?? "index"
            if ["index", "offline", "watch"].contains(name) { showPage(name) }
            reply(["ok": true])
        default: reply(["error": "unknown command \(cmd)"])
        }
    }

    /// Save to Files, OneLapFit, Garmin Connect, AirDrop, ... The file keeps its name, so the receiving app sees a .gpx
    private func share(name: String, text: String) -> Bool {
        let safe = name.replacingOccurrences(of: "/", with: "-")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(safe.isEmpty ? "file.txt" : safe)
        do { try Data(text.utf8).write(to: file, options: .atomic) } catch { return false }
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = view
        present(sheet, animated: true)
        return true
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

    // MARK: navigation: our site and the bundled pages stay inside; other sites open in a Safari sheet

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { return decisionHandler(.cancel) }
        if url.isFileURL || url.scheme == "about" || url.host == Self.site.host { return decisionHandler(.allow) }
        guard action.targetFrame?.isMainFrame ?? true else { return decisionHandler(.allow) }   // map tiles etc.
        if url.scheme == "https" || url.scheme == "http" {
            present(SFSafariViewController(url: url), animated: true)
        } else {
            UIApplication.shared.open(url)                // mailto:, tel:, other apps
        }
        decisionHandler(.cancel)
    }

    // target="_blank" links: open in the same web view (our site) or the Safari sheet
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url {
            if url.host == Self.site.host { webView.load(action.request) } else { present(SFSafariViewController(url: url), animated: true) }
        }
        return nil
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        pageReady = false
        // map pages pan with one finger: pull-to-refresh would fight the map
        let path = webView.url?.path ?? ""
        web.scrollView.refreshControl = (path.hasPrefix("/map") || path.hasPrefix("/routes")) ? nil : refresher
    }

    // The page did not load (no network, server down): show the saved copy, else the offline page
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let e = error as NSError
        if e.code == NSURLErrorCancelled { return }      // a newer navigation replaced this one
        var failed = (e.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? Self.site
        if failed.path == "/auth/app", let p = pendingPath, let u = URL(string: p, relativeTo: Self.site)?.absoluteURL { failed = u }
        guard failed.host == Self.site.host else { return }
        if let html = cache.offlinePage(for: failed) {
            web.loadHTMLString(html, baseURL: failed)    // same address: localStorage + queued ops keep working
        } else {
            offlineTarget = OfflineCache.key(failed)
            showPage("offline", query: "url=" + (offlineTarget!.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "/"))
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pageReady = true
        refresher.endRefreshing()
        if let url = webView.url, url.host == Self.site.host, url.scheme == "https" {
            cache.pageLoaded(url, cookies: webView.configuration.websiteDataStore.httpCookieStore)
        }
        queued.forEach(js)
        queued.removeAll()
    }

    // JS alert()/confirm() as native dialogs (the gym asks "Discard workout?")
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        present(a, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(false) })
        a.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        present(a, animated: true)
    }
}
