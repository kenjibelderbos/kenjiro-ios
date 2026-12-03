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

    /// Send the current state (debounced; the outbox in Garmin.swift sends only the newest one)
    func sendWatchState(now: Bool = false) {
        watchStateTask?.cancel()
        watchStateTask = Task { [weak self] in
            if !now { try? await Task.sleep(nanoseconds: 200_000_000) }
            guard let self = self, !Task.isCancelled else { return }
            let snap: Any = self.watchSnapshot() ?? NSNull()
            var msg: [String: Any] = ["t": "s", "s": snap]
            if let i = self.watchInst { msg["i"] = i; msg["ack"] = self.watchAck }
            Garmin.shared.postState(msg)
        }
    }

    func watchSnapshot() -> [String: Any]? {
        guard let s = session else { return nil }
        if watchMapWid != s.wid { watchIds = [:]; watchCids = [:]; nextWatchId = 1; watchMapWid = s.wid; saveWatchLink() }
        let groups = s.exercises.compactMap(\.superset)
        var ex: [[String: Any]] = []
        for e in s.exercises {
            let sets: [[String: Any]] = e.sets.map { set in
                var d: [String: Any] = ["id": watchId(for: set.id), "kind": set.kind, "done": set.done,
                                        "weight": set.weight.map { $0 as Any } ?? NSNull(), "reps": set.reps.map { $0 as Any } ?? NSNull()]
                d["prev"] = set.prev.map { ["weight": $0.weight.map { $0 as Any } ?? NSNull(), "reps": $0.reps.map { $0 as Any } ?? NSNull()] as [String: Any] } ?? NSNull()
                return d
            }
            let alone = e.superset.map { g in groups.filter { $0 == g }.count < 2 } ?? true
            ex.append(["pos": e.pos, "name": e.name, "rest_s": e.rest_s ?? 90,
                       "superset": alone ? NSNull() : e.superset! as Any, "sets": sets])
        }
        let now = Date().timeIntervalSince1970 * 1000
        var out: [String: Any] = ["name": s.name, "status": "active", "rev": watchRev, "now": now,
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
            watchInst = i; watchAck = 0; saveWatchLink()
        }
        switch t {
        case "hi":
            sendWatchState(now: true)
        case "ops":
            let wid = d["wid"] as? String
            applyWatchOps(d["ops"], skip: wid != nil && wid != session?.wid)   // for a workout that is gone: ack only
            sendWatchState(now: true)                          // carries the ack the watch waits for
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
            sendWatchState()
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
        if let n = op["id"] as? Int {
            op.removeValue(forKey: "id")
            guard let setId = watchCids[n], let (ex, set) = findSet(setId) else { return }
            if let c = set.cid { op["cid"] = c } else { op["id"] = set.sid ?? 0 }
            if op["op"] as? String == "set.update", op["done"] as? Bool == true, !set.done {
                watchStartRest(ex.rest_s ?? 90)                // a tick on the wrist starts the rest here too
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
        pushFromWatch(op)
    }

    private func adoptWatchId(_ n: Int, for cid: String) {
        watchIds[cid] = n; watchCids[n] = cid; saveWatchLink()
    }

    private func findSet(_ setId: String) -> (GymExercise, GymSet)? {
        for e in session?.exercises ?? [] { if let s = e.sets.first(where: { $0.id == setId }) { return (e, s) } }
        return nil
    }
}
