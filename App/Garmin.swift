import ConnectIQ
import Foundation

/// Thin pipe to Garmin's Connect IQ iOS SDK. No workout logic here (docs/plan/07: Swift is a dumb pipe).
/// Every SDK call stays on the main thread (crashes otherwise, see mawaqit/watch_connectivity#2).
protocol GarminEvents: AnyObject {
    func emit(_ name: String, _ data: [String: Any])
}

final class Garmin: NSObject, IQDeviceEventDelegate, IQAppMessageDelegate, IQUIOverrideDelegate {
    static let shared = Garmin()

    /// The watch app's id from watch/manifest.xml
    static let watchAppId = UUID(uuidString: "1018e660-b005-46a6-ab9a-73095c120dc0")!
    static let urlScheme = "kenjiro-ciq"
    private static let deviceKey = "garmin.device.v1"

    private weak var events: GarminEvents?
    private(set) var device: IQDevice?
    private var app: IQApp?
    private var ciq: ConnectIQ { ConnectIQ.sharedInstance() }

    // IQDeviceStatus / IQSendMessageResult by raw value, in header order (no guessing of Swift case names)
    private static let statusNames = ["invalid", "bluetooth_not_ready", "not_found", "not_connected", "connected"]
    private static let resultNames = ["success", "unknown", "internal_error", "device_not_available", "app_not_found",
                                      "device_busy", "unsupported_type", "insufficient_memory", "timeout",
                                      "max_retries", "prompt_not_displayed", "app_already_running"]

    func start(events: GarminEvents) {
        self.events = events
        ciq.initialize(withUrlScheme: Garmin.urlScheme, uiOverrideDelegate: self,
                       stateRestorationIdentifier: "eu.kenjiro.app.ciq")
        if let data = UserDefaults.standard.data(forKey: Garmin.deviceKey),
           let d = try? NSKeyedUnarchiver.unarchivedObject(ofClass: IQDevice.self, from: data) {
            use(d)
        }
    }

    /// Opens Garmin Connect to pick the watch; the answer comes back through handle(url:)
    func select() { ciq.showDeviceSelection() }

    func handle(url: URL) -> Bool {
        guard url.scheme == Garmin.urlScheme else { return false }
        let list = (ciq.parseDeviceSelectionResponse(from: url) as? [IQDevice]) ?? []
        events?.emit("garmin.devices", ["count": list.count,
                                         "names": list.map { $0.friendlyName ?? "?" }])
        if let d = list.first {
            if let data = try? NSKeyedArchiver.archivedData(withRootObject: d, requiringSecureCoding: true) {
                UserDefaults.standard.set(data, forKey: Garmin.deviceKey)
            }
            use(d)
        }
        return true
    }

    private func use(_ d: IQDevice) {
        if let old = device { ciq.unregister(forDeviceEvents: old, delegate: self) }
        ciq.unregister(forAllAppMessages: self)
        device = d
        // device events and app messages are registered separately: a cold start from Garmin Connect
        // can otherwise miss the message registration (TrailBuddy #665)
        ciq.register(forDeviceEvents: d, delegate: self)
        let a = IQApp(uuid: Garmin.watchAppId, store: Garmin.watchAppId, device: d)
        app = a
        ciq.register(forAppMessages: a, delegate: self)
        events?.emit("garmin.device", info())
    }

    func info() -> [String: Any] {
        guard let d = device else { return ["device": NSNull()] }
        let raw = ciq.getDeviceStatus(d).rawValue
        return ["device": ["name": d.friendlyName ?? "", "model": d.modelName ?? "", "id": d.uuid?.uuidString ?? ""],
                "status": Garmin.name(Garmin.statusNames, raw)]
    }

    func appStatus(_ done: @escaping ([String: Any]) -> Void) {
        guard let a = app else { return done(["installed": NSNull(), "reason": "no device"]) }
        ciq.getAppStatus(a) { st in
            guard let st = st else { return done(["installed": NSNull(), "reason": "no answer"]) }
            done(["installed": st.isInstalled, "version": Int(st.version)])
        }
    }

    func send(_ message: Any, _ done: @escaping ([String: Any]) -> Void) {
        guard let a = app else { return done(["result": "no_device"]) }
        let t0 = Date()
        ciq.sendMessage(message, to: a, progress: { _, _ in }, completion: { result in
            done(["result": Garmin.name(Garmin.resultNames, result.rawValue),
                  "ms": Int(Date().timeIntervalSince(t0) * 1000)])
        })
    }

    // MARK: outbox for the workout link — one message in flight (parallel sends pile up over Bluetooth and
    // arrive late, an old state after a new one). Control messages go in order and are retried; of the state
    // only the newest waits; the heartbeat only goes when the line has been quiet.

    private var inFlight = false
    private var controls: [(msg: [String: Any], tries: Int)] = []
    /// Builds the state message at the moment the line is free, so it always holds the newest workout and a fresh
    /// clock. Returns nil when the watch is up to date. `delivered` hears whether the watch got it.
    typealias StateMaker = () -> (msg: [String: Any], delivered: (Bool) -> Void)?
    private var pendingState: StateMaker?
    private var stateTries = 0
    private var lastSent = Date.distantPast
    private var flightId = 0

    func post(_ msg: [String: Any]) { onMain { self.controls.append((msg, 0)); self.pump() } }
    func postState(_ make: @escaping StateMaker) { onMain { self.pendingState = make; self.pump() } }
    var quiet: Bool { !inFlight && controls.isEmpty && pendingState == nil && Date().timeIntervalSince(lastSent) > 4 }

    private func onMain(_ f: @escaping () -> Void) { Thread.isMainThread ? f() : DispatchQueue.main.async(execute: f) }

    private func pump() {
        guard !inFlight, let a = app else { return }
        let msg: [String: Any], tries: Int
        var make: StateMaker?, delivered: ((Bool) -> Void)?
        if !controls.isEmpty { let c = controls.removeFirst(); msg = c.msg; tries = c.tries }
        else if let m = pendingState {
            pendingState = nil
            guard let s = m() else { return }
            msg = s.msg; tries = 0; make = m; delivered = s.delivered
        }
        else { return }
        inFlight = true; flightId += 1
        let id = flightId
        lastSent = Date()
        let done: (Bool) -> Void = { [weak self] ok in
            guard let self = self, self.inFlight, self.flightId == id else { return }
            self.inFlight = false
            delivered?(ok)
            if ok, make != nil { self.stateTries = 0 }
            if !ok {
                if let m = make {          // twice more with what is newest by then; after that the watch asks (hi every 5 s)
                    self.stateTries += 1
                    if self.stateTries < 3 { if self.pendingState == nil { self.pendingState = m } } else { self.stateTries = 0 }
                } else if tries < 2 { self.controls.insert((msg, tries + 1), at: 0) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.pump() }
            } else { self.pump() }
        }
        ciq.sendMessage(msg, to: a, progress: { _, _ in }, completion: { r in
            DispatchQueue.main.async { done(r.rawValue == 0) }
        })
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { done(false) }   // a lost callback never blocks the line
    }

    private static func name(_ names: [String], _ raw: Int) -> String {
        raw >= 0 && raw < names.count ? names[raw] : "code_\(raw)"
    }

    // MARK: delegates (explicit ObjC selectors: these protocol methods are @optional, a wrong Swift
    // name would compile fine and simply never be called)

    @objc(deviceStatusChanged:status:)
    func deviceStatusChanged(_ device: IQDevice!, status: IQDeviceStatus) {
        events?.emit("garmin.status", ["status": Garmin.name(Garmin.statusNames, status.rawValue)])
    }

    @objc(deviceCharacteristicsDiscovered:)
    func deviceCharacteristicsDiscovered(_ device: IQDevice!) {
        events?.emit("garmin.ready", [:])
    }

    @objc(receivedMessage:fromApp:)
    func receivedMessage(_ message: Any!, from app: IQApp!) {
        events?.emit("garmin.message", ["data": message ?? NSNull()])
    }

    @objc(needsToInstallConnectMobile)
    func needsToInstallConnectMobile() {
        events?.emit("garmin.error", ["reason": "Garmin Connect is not installed"])
    }
}
