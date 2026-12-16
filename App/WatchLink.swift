import Foundation
import UIKit

/// The phone is the hub for the watch (docs/plan/07 IOS-6, protocol in watch/source/PhoneLink.mc).
/// The watch shows the phone's workout and sends its changes here over Bluetooth; we apply them as if they were
/// made on the phone (so they reach the server through the normal offline-first queue). No internet needed.
/// Every state we send carries `ack` = the last watch op applied; the watch keeps its ops until they are acked
/// and resends them, we skip what we have seen. The watch numbers sets with small integers: the map between
/// those and our set ids (cids) is kept on disk, so a restart of this app never points an op at the wrong set.
extension GymStore {

    // MARK: phone -> watch

    /// Bring the watch up to date. One tap changes several things here (set, rest): they go together, 30 ms later.
    /// `answer`: the watch waits for a reply, send one even when nothing changed.
    func sendWatchState(answer: Bool = false) {
        if answer { watchAnswerDue = true }
        guard Garmin.shared.device != nil else { return }
        watchStateTask?.cancel()
        watchStateTask = Task { [weak self] in
            if !answer { try? await Task.sleep(nanoseconds: 30_000_000) }
            guard let self = self, !Task.isCancelled else { return }
            Garmin.shared.postState { [weak self] in self?.nextWatchMessage() }
        }
    }

    /// The smallest message that brings the watch from what it has (`watchHas`) to what we have:
    /// "hb" nothing new · "d" only the changed sets · "s" the whole workout. nil = nothing to say.
    private func nextWatchMessage() -> (msg: [String: Any], delivered: (Bool) -> Void)? {
        let now = watchView()
        if now != watchNow { watchRev += 1; watchNow = now }
        let rev = watchRev, ack = watchAck
        var msg: [String: Any]
        if watchProtocol >= 4, let has = watchHas, has.view.wid == now.wid, has.view.shape == now.shape {
            if has.rev == rev {
                if !watchAnswerDue && ack == watchAckSent { return nil }
                msg = ["t": "hb"]
            } else {
                let changed: [NSDictionary] = now.sets.keys.sorted().compactMap { id in
                    has.view.sets[id] == now.sets[id] ? nil : now.sets[id]
                }
                msg = ["t": "d", "base": has.rev, "sets": changed]
                if let w = now.wid { msg["wid"] = w }
            }
        } else {
            msg = ["t": "s", "s": NSNull()]
            if let snap = watchSnapshot(rev: rev) { msg["s"] = snap }
        }
        msg["rev"] = now.wid == nil ? 0 : rev
        msg["r"] = NSNull()
        if let end = restEnd, end > Date() { msg["r"] = ["e": watchClock(end), "total": restTotal] }
        if let i = watchInst { msg["i"] = i; msg["ack"] = ack }
        if let e = watchEcho { msg["c"] = e.c; msg["rc"] = e.rc; watchEcho = nil }
        msg["pn"] = watchClock(Date())                        // last: as close to the sending as we can get
        watchAnswerDue = false
        let delivered: (Bool) -> Void = { [weak self] ok in
            guard let self = self else { return }
            if ok { self.watchHas = (view: now, rev: rev); self.watchAckSent = ack } else { self.watchAnswerDue = true }
        }
        return (msg: msg, delivered: delivered)
    }

    /// Our clock as the watch counts it: ms modulo 1 000 000 000 (fits its 32-bit numbers). The rest goes over as a
    /// moment on this clock, never as "seconds left": Bluetooth's delay would be added to it.
    func watchClock(_ d: Date) -> Int { Int(d.timeIntervalSince1970 * 1000) % Self.watchClockMod }
    static var watchClockMod: Int { 1_000_000_000 }

    /// A moment the watch reports on our clock (nil = not known: now). Never in the future, at most an hour old.
    private func fromWatchClock(_ any: Any?) -> Date {
        guard let t = (any as? NSNumber)?.intValue else { return Date() }
        var ago = (watchClock(Date()) - t) % Self.watchClockMod
        if ago < -Self.watchClockMod / 2 { ago += Self.watchClockMod }
        guard ago > 0, ago < 3_600_000 else { return Date() }
        return Date().addingTimeInterval(-Double(ago) / 1000)
    }

    /// What the watch shows of our workout, for comparing: the structure, and each set on its own
    struct WatchView: Equatable {
        var wid: String?
        var shape: NSArray
        var sets: [Int: NSDictionary]
        var restEnd: Int
        var restTotal: Int
    }

    private func watchView() -> WatchView {
        guard let s = session else { return WatchView(wid: nil, shape: NSArray(), sets: [:], restEnd: 0, restTotal: 0) }
        prepareWatchIds()
        var shape: [[String: Any]] = [], sets: [Int: NSDictionary] = [:]
        for e in s.exercises {
            let ids: [Int] = e.sets.map { watchId(for: $0.id) }
            let prev: [Double] = e.sets.flatMap { [$0.prev?.weight ?? -1, $0.prev?.reps ?? -1] }
            shape.append(["pos": e.pos, "name": e.name, "rest_s": e.rest_s ?? 90, "sides": e.sides ?? 1,
                          "superset": e.superset ?? 0, "sets": ids, "prev": prev])
            for set in e.sets { sets[watchId(for: set.id)] = watchSet(set) as NSDictionary }
        }
        let resting = restEnd.map { $0 > Date() } ?? false
        return WatchView(wid: s.wid ?? "-", shape: shape as NSArray, sets: sets,
                         restEnd: resting ? Int(restEnd!.timeIntervalSince1970 * 10) : 0, restTotal: resting ? restTotal : 0)
    }

    private func watchSet(_ set: GymSet) -> [String: Any] {
        ["id": watchId(for: set.id), "kind": set.kind, "done": set.done, "half": set.half == true && !set.done,
         "weight": set.weight.map { $0 as Any } ?? NSNull(), "reps": set.reps.map { $0 as Any } ?? NSNull()]
    }

    private func prepareWatchIds() {
        guard let s = session, watchMapWid != s.wid else { return }
        watchIds = [:]; watchCids = [:]; nextWatchId = 1; watchMapWid = s.wid; saveWatchLink()
    }

    private func watchSnapshot(rev: Int) -> [String: Any]? {
        guard let s = session else { return nil }
        prepareWatchIds()
        let groups = s.exercises.compactMap(\.superset)
        var ex: [[String: Any]] = []
        for e in s.exercises {
            let sets: [[String: Any]] = e.sets.map { set in
                var d = watchSet(set)
                d["prev"] = set.prev.map { ["weight": $0.weight.map { $0 as Any } ?? NSNull(), "reps": $0.reps.map { $0 as Any } ?? NSNull()] as [String: Any] } ?? NSNull()
                return d
            }
            let alone = e.superset.map { g in groups.filter { $0 == g }.count < 2 } ?? true
            ex.append(["pos": e.pos, "name": e.name, "rest_s": e.rest_s ?? 90, "sides": e.sides ?? 1,
                       "superset": alone ? NSNull() : e.superset! as Any, "sets": sets])
        }
        let now = Date().timeIntervalSince1970 * 1000
        var out: [String: Any] = ["name": s.name, "status": "active", "rev": rev, "now": now,
                                  "wid": s.wid.map { $0 as Any } ?? NSNull(),
                                  "elapsed_s": Int(Date().timeIntervalSince(startedAt)), "exercises": ex]
        if let end = restEnd, end > Date() {
            out["rest"] = ["until": end.timeIntervalSince1970 * 1000, "total": restTotal, "left_s": Int(end.timeIntervalSinceNow.rounded(.up))]
        } else { out["rest"] = NSNull() }
        return out
    }

    private func watchId(for setId: String) -> Int {
        if let n = watchIds[setId] { return n }
        let n = nextWatchId; nextWatchId += 1
        watchIds[setId] = n; watchCids[n] = setId
        saveWatchLink()
        return n
    }

    // MARK: persistence of the link (set number map + ack)

    func loadWatchLink() {
        guard let d = UserDefaults.standard.dictionary(forKey: "watch.link.v1") else { return }
        watchMapWid = d["wid"] as? String
        nextWatchId = d["next"] as? Int ?? 1
        watchIds = d["ids"] as? [String: Int] ?? [:]
        watchCids = Dictionary(watchIds.map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        watchInst = d["inst"] as? Int
        watchAck = d["ack"] as? Int ?? 0
    }

    func saveWatchLink() {
        var d: [String: Any] = ["next": nextWatchId, "ids": watchIds, "ack": watchAck]
        if let w = watchMapWid { d["wid"] = w }
        if let i = watchInst { d["inst"] = i }
        UserDefaults.standard.set(d, forKey: "watch.link.v1")
    }

    // MARK: watch -> phone

    func watchMessage(_ any: Any?) {
        guard let d = any as? [String: Any], let t = d["t"] as? String else { return }
        watchSeen = Date()
        if let i = d["i"] as? Int, i != watchInst {               // another install of the watch app: fresh count
            watchInst = i; watchAck = 0; watchHas = nil; saveWatchLink()
        }
        if t == "hi" || t == "ops", let c = (d["c"] as? NSNumber)?.intValue { watchEcho = (c, watchClock(Date())) }
        switch t {
        case "hi":
            watchProtocol = d["v"] as? Int ?? 3
            if watchProtocol < 4 || d["rev"] as? Int != watchHas?.rev { watchHas = nil }   // it shows something else: send all
            sendWatchState(answer: true)
        case "ops":
            let wid = d["wid"] as? String
            applyWatchOps(d["ops"], skip: wid != nil && wid != session?.wid)   // for a workout that is gone: ack only
            sendWatchState(answer: true)                       // carries the ack the watch waits for
        case "cmd":
            switch d["c"] as? String {
            case "start":
                let id = d["template"] as? Int
                start(template: id.flatMap { tid in pack.templates.first { $0.id == tid } })
            case "finish", "discard":
                // ended on the watch (maybe a while ago, out of range): its last ops, then end the same workout
                let wid = d["wid"] as? String
                if session != nil && (wid == nil || wid == session?.wid) {
                    applyWatchOps(d["ops"])
                    if d["c"] as? String == "finish" { finish() } else { discard() }
                } else {
                    Garmin.shared.post(["t": d["c"] as? String == "finish" ? "saved" : "discarded", "wid": wid.map { $0 as Any } ?? NSNull()])
                }
            case "templates":
                Garmin.shared.post(["t": "tpl", "list": pack.templates.prefix(8).map { ["id": $0.id, "name": $0.name, "exercises": $0.exercises.count] }])
            case "library":
                Garmin.shared.post(["t": "lib", "names": Array(pack.library.prefix(40).map(\.name))])
            default: break
            }
            sendWatchState(answer: true)
        default:
            break                                              // pong / tick: the link test page shows those
        }
    }

    private func applyWatchOps(_ any: Any?, skip: Bool = false) {
        var changed = false
        for op in any as? [[String: Any]] ?? [] {
            let seq = (op["op_id"] as? String).flatMap { Int($0.dropFirst(2)) } ?? 0
            if seq > 0 && seq <= watchAck { continue }         // resent: applied before
            if !skip { applyFromWatch(op) }
            if seq > watchAck { watchAck = seq; changed = true }
        }
        if changed { saveWatchLink() }
    }

    /// A watch op uses the watch's small set numbers; turn it into ours and apply it like a phone change
    private func applyFromWatch(_ raw: [String: Any]) {
        var op = raw
        op.removeValue(forKey: "op_id")
        let at = fromWatchClock(op.removeValue(forKey: "at"))     // when it happened on the wrist
        if let n = op["id"] as? Int {
            op.removeValue(forKey: "id")
            guard let setId = watchCids[n], let (ex, set) = findSet(setId) else { return }
            if let c = set.cid { op["cid"] = c } else { op["id"] = set.sid ?? 0 }
            let ticked = op["done"] as? Bool == true, firstLeg = op["done"] == nil && op["half"] as? Bool == true && set.half != true
            if op["op"] as? String == "set.update", !set.done, ticked || firstLeg {
                watchStartRest(ex.rest_s ?? 90, at: at)        // a tick on the wrist starts the rest here too, from that moment
            }
        }
        let tmp = op.removeValue(forKey: "tmp")              // the watch already shows the new set(s) under these numbers
        switch op["op"] as? String {
        case "set.add":
            let c = newSetCid(); op["cid"] = c
            if let t = tmp as? Int { adoptWatchId(t, for: c) }
        case "ex.add":
            op["pos"] = (session?.exercises.map(\.pos).max() ?? -1) + 1
            let ts = tmp as? [Int] ?? []
            let n = ts.isEmpty ? max(1, min(10, op["sets"] as? Int ?? 3)) : ts.count
            let cids = (0..<n).map { _ in newSetCid() }
            op["cids"] = cids; op["sets"] = n
            for (t, c) in zip(ts, cids) { adoptWatchId(t, for: c) }
        case "rest.skip": watchRest(skip: true, delta: 0)     // otherwise our next state would bring it back
        case "rest.adjust": watchRest(skip: false, delta: op["delta_s"] as? Int ?? 0)
        default: break
        }
        pushFromWatch(op, at: at)
    }

    private func adoptWatchId(_ n: Int, for cid: String) {
        watchIds[cid] = n; watchCids[n] = cid; saveWatchLink()
    }

    private func findSet(_ setId: String) -> (GymExercise, GymSet)? {
        for e in session?.exercises ?? [] { if let s = e.sets.first(where: { $0.id == setId }) { return (e, s) } }
        return nil
    }
}
