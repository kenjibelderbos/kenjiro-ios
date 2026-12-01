import Foundation

/// The phone is the hub for the watch (docs/plan/07 IOS-6, protocol in watch/source/PhoneLink.mc).
/// The watch shows the phone's workout and sends its changes here over Bluetooth; we apply them as if they were
/// made on the phone (so they reach the server through the normal offline-first queue). No internet needed.
/// The watch app numbers sets with small integers: we keep a map between those and our set ids (cids).
extension GymStore {

    // MARK: phone -> watch

    /// Send the current state (debounced). Same shape as the server's session JSON, minus what the watch ignores.
    func sendWatchState() {
        watchStateTask?.cancel()
        watchStateTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self = self, !Task.isCancelled else { return }
            let snap: Any = self.watchSnapshot() ?? NSNull()
            Garmin.shared.send(["t": "s", "s": snap]) { _ in }
        }
    }

    func watchSnapshot() -> [String: Any]? {
        guard let s = session else { return nil }
        if watchMapWid != s.wid { watchIds = [:]; watchCids = [:]; nextWatchId = 1; watchMapWid = s.wid }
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
        return n
    }

    // MARK: watch -> phone

    func watchMessage(_ any: Any?) {
        guard let d = any as? [String: Any], let t = d["t"] as? String else { return }
        watchSeen = Date()
        switch t {
        case "hi":
            sendWatchState()
        case "ops":
            for op in d["ops"] as? [[String: Any]] ?? [] { applyFromWatch(op) }
            sendWatchState()                                   // the watch waits for this to adopt
        case "cmd":
            switch d["c"] as? String {
            case "start":
                let id = d["template"] as? Int
                start(template: id.flatMap { tid in pack.templates.first { $0.id == tid } })
            case "finish":
                finish()                                       // also tells the watch "saved"
            case "discard":
                discard()
            case "templates":
                Garmin.shared.send(["t": "tpl", "list": pack.templates.prefix(8).map { ["id": $0.id, "name": $0.name, "exercises": $0.exercises.count] }]) { _ in }
            case "library":
                Garmin.shared.send(["t": "lib", "names": Array(pack.library.prefix(40).map(\.name))]) { _ in }
            default: break
            }
            sendWatchState()
        default:
            break                                              // pong / tick: the link test page shows those
        }
    }

    /// A watch op uses the watch's small set numbers; turn it into ours and apply it like a phone change
    private func applyFromWatch(_ raw: [String: Any]) {
        if let oid = raw["op_id"] as? String {
            if watchOpIds.contains(oid) { return }             // the watch resent a batch: apply once
            watchOpIds.append(oid); if watchOpIds.count > 300 { watchOpIds.removeFirst(100) }
        }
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
        switch op["op"] as? String {
        case "set.add": op["cid"] = newSetCid()
        case "ex.add":
            op["pos"] = (session?.exercises.map(\.pos).max() ?? -1) + 1
            let n = max(1, min(10, op["sets"] as? Int ?? 3))
            op["cids"] = (0..<n).map { _ in newSetCid() }
        default: break
        }
        pushFromWatch(op)
    }

    private func findSet(_ setId: String) -> (GymExercise, GymSet)? {
        for e in session?.exercises ?? [] { if let s = e.sets.first(where: { $0.id == setId }) { return (e, s) } }
        return nil
    }
}
