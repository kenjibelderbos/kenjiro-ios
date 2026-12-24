import Foundation
import SwiftUI
import UIKit

// MARK: - data (the server's session JSON, app/gym.py session_json; local workouts use the same shape)

struct GymSet: Codable, Identifiable, Equatable {
    var sid: Int?               // server id (nil until the server has seen the set)
    var cid: String?            // id made on this phone / the watch (offline-first)
    var kind: String            // "W" warm-up, "N" normal, "D" drop, "F" failure
    var weight: Double?
    var reps: Double?
    var done: Bool
    var half: Bool?             // one-leg lift: first leg done, the set is done after the second
    var prev: Prev?
    struct Prev: Codable, Equatable { var weight: Double?; var reps: Double? }
    var id: String { cid ?? "s\(sid ?? 0)" }
    enum CodingKeys: String, CodingKey { case sid = "id", cid, kind, weight, reps, done, half, prev }
}

struct GymExercise: Codable, Identifiable, Equatable {
    var pos: Int
    var name: String
    var rest_s: Int?
    var sides: Int?             // 2 = one leg at a time: tick twice, rest after each
    var superset: Int?
    var muscles: [String]?
    var sets: [GymSet]
    var id: Int { pos }
}

struct GymSession: Codable, Equatable {
    var id: Int?
    var wid: String?
    var name: String
    var status: String
    var rev: Int
    var elapsed_s: Int?
    var now: Double?
    var rest: Rest?
    var exercises: [GymExercise]
    struct Rest: Codable, Equatable { var until: Double; var total: Int; var left_s: Int? }
}

/// Offline pack (/api/gym/pack): routines with last time's values, and the exercise library
struct GymPack: Codable {
    var templates: [Template]
    var library: [LibraryItem]
    struct Template: Codable, Identifiable {
        var id: Int
        var name: String
        var last: String?
        var exercises: [Ex]
        struct Ex: Codable { var name: String; var rest_s: Int?; var sides: Int?; var superset: Int?; var muscles: [String]?; var sets: [S] }
        struct S: Codable { var kind: String; var prev: GymSet.Prev? }
    }
    struct LibraryItem: Codable { var name: String; var rest_s: Int?; var sides: Int?; var muscles: [String]?; var last: [GymSet.Prev] }
}

/// Number formatting as on the web: 12, 12.5, never 12.0
func fmt(_ v: Double?) -> String {
    guard let v = v else { return "" }
    return v.rounded() == v ? String(Int(v)) : String(format: "%g", v)
}

// MARK: - store

/// The workout lives on the phone (offline-first, docs/plan/07 IOS-4). Starting, ticking and finishing work with
/// no signal at all: every change is an op (unique op_id + the time it happened), applied here at once, kept in a
/// queue on disk, and sent to /api/gym/sync whenever there is a connection. The server builds the same workout
/// from those ops (addressed by this phone's workout id `wid`), so nothing is lost or doubled. The watch's own
/// changes reach us through the server for now (Bluetooth link next).
@MainActor
final class GymStore: ObservableObject {
    @Published private(set) var session: GymSession? { didSet { sendWatchState() } }
    @Published private(set) var pack = GymPack(templates: [], library: [])
    @Published private(set) var online = true
    @Published private(set) var restEnd: Date?
    @Published private(set) var restTotal = 90
    @Published private(set) var startedAt = Date()
    @Published private(set) var pendingCount = 0
    @Published var error: String?
    @Published var notice: String?

    private var queue: [[String: Any]] = [] { didSet { pendingCount = queue.count } }
    // watch link state (WatchLink.swift)
    var watchStateTask: Task<Void, Never>?
    var watchIds: [String: Int] = [:]
    var watchCids: [Int: String] = [:]
    var nextWatchId = 1
    var watchMapWid: String?
    var watchRev = Int.random(in: 1...1_000_000) * 1000      // never the same as before a restart of this app
    var watchNow: WatchView?                                 // what `watchRev` stands for
    var watchHas: (view: WatchView, rev: Int)?               // what the watch got last
    var watchAnswerDue = false
    var watchAckSent = -1
    var watchProtocol = 3                                    // the watch app says which one it speaks (hi "v")
    var watchEcho: (c: Int, rc: Int)?                        // its last time stamp + when we got it: goes back once
    var watchSeen: Date?
    var watchInst: Int?           // the watch app install that talks to us, and the last op of it we applied
    var watchAck = 0
    private var beat = 0
    private var sending = false
    private var restOverAt: Date?        // end of the rest that ran out last
    private var retryAt = Date.distantPast
    private var retryDelay: TimeInterval = 2
    private var pollTask: Task<Void, Never>?
    private let demo = ProcessInfo.processInfo.arguments.contains("-demo")
    private let device: String = {
        if let d = UserDefaults.standard.string(forKey: "gym.device") { return d }
        let d = "i" + String(UUID().uuidString.prefix(5)).lowercased()
        UserDefaults.standard.set(d, forKey: "gym.device"); return d
    }()
    private var seq = UserDefaults.standard.integer(forKey: "gym.opseq")

    private var api: GymAPI? { Account.shared.token.map { GymAPI(token: $0) } }
    private static let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("gym")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true); return d
    }()
    private static func file(_ n: String) -> URL { dir.appendingPathComponent(n) }

    init() {
        if demo { loadDemo(); return }
        loadWatchLink()
        if let d = try? Data(contentsOf: Self.file("session.json")), let s = try? JSONDecoder().decode(GymSession.self, from: d) {
            session = s
            if let t = UserDefaults.standard.object(forKey: "gym.startedAt") as? Date { startedAt = t }
        }
        if let d = try? Data(contentsOf: Self.file("queue.json")), let q = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] { queue = q }
        if let d = try? Data(contentsOf: Self.file("pack.json")), let p = try? JSONDecoder().decode(GymPack.self, from: d) { pack = p }
        if let end = UserDefaults.standard.object(forKey: "gym.restEnd") as? Date, end > Date() {
            restEnd = end; restTotal = UserDefaults.standard.integer(forKey: "gym.restTotal")
        }
        if session != nil { UIApplication.shared.isIdleTimerDisabled = true }
    }

    // MARK: lifecycle

    func appear() {
        guard !demo else { return }
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            await self?.refreshPack()
            var turn = 0
            while !Task.isCancelled {
                await self?.heartbeat()
                // every 2 s during a workout; without one every 10 s: only to see one started on the watch or the web
                if self?.idle == false || turn % 5 == 0 { await self?.tick() }
                turn += 1
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }
    private var idle: Bool { session == nil && queue.isEmpty }
    func disappear() { pollTask?.cancel(); pollTask = nil }

    func refreshPack() async {
        guard let api = api, let r = try? await api.get("/pack"),
              let d = try? JSONSerialization.data(withJSONObject: r), let p = try? JSONDecoder().decode(GymPack.self, from: d) else { return }
        pack = p
        try? d.write(to: Self.file("pack.json"), options: .atomic)
    }

    /// Every ~4 s while the app is open: tells the watch the phone is here (it then uses Bluetooth, not the internet)
    private func heartbeat() async {
        beat += 1
        guard beat % 2 == 0, Garmin.shared.device != nil else { return }
        if Garmin.shared.quiet { sendWatchState(answer: true) }
    }

    private func tick() async {
        if !queue.isEmpty { if Date() >= retryAt { await flush() } } else { await poll() }
    }

    /// Changes made elsewhere (the watch, the web) — only when nothing of ours is waiting
    private func poll() async {
        guard let api = api, queue.isEmpty, !sending else { return }
        let path = session?.id != nil ? "/session?rev=\(session!.rev)" : "/session"
        let before = seq, asked = Date()
        do {
            let r = try await api.get(path)
            online = true
            guard seq == before, queue.isEmpty, !sending else { return }    // something was tapped meanwhile: this answer is old
            if r["unchanged"] as? Bool == true { return }
            let server = decode(r["session"])
            if let mine = session, server?.wid != mine.wid {
                // ours is not on the server yet (made offline) and the server has none or another: keep ours
                if server == nil || mine.id == nil { return }
            }
            adopt(server, age: Date().timeIntervalSince(asked) / 2)
        } catch { online = false }
    }

    // MARK: actions — each one an op

    func start(template: GymPack.Template?) {
        guard session == nil else { return }
        let wid = "\(device)-\(UUID().uuidString.prefix(8).lowercased())"
        var exercises: [GymExercise] = []
        for (i, e) in (template?.exercises ?? []).enumerated() {
            exercises.append(GymExercise(pos: i, name: e.name, rest_s: e.rest_s ?? 90, sides: e.sides, superset: e.superset, muscles: e.muscles,
                                         sets: e.sets.map { GymSet(sid: nil, cid: newCid(), kind: $0.kind, weight: nil, reps: nil, done: false, prev: $0.prev) }))
        }
        session = GymSession(id: nil, wid: wid, name: template?.name ?? "Workout", status: "active", rev: 0,
                             elapsed_s: 0, now: nil, rest: nil, exercises: exercises)
        startedAt = Date(); UserDefaults.standard.set(startedAt, forKey: "gym.startedAt")
        UIApplication.shared.isIdleTimerDisabled = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        push(["op": "workout.start", "wid": wid, "name": session!.name,
              "exercises": exercises.map { e in ["pos": e.pos, "name": e.name, "rest_s": e.rest_s ?? 90, "superset": e.superset.map { $0 as Any } ?? NSNull(),
                                                 "sets": e.sets.map { ["cid": $0.cid!, "kind": $0.kind] }] }], apply: false)
    }

    func toggle(_ set: GymSet, in ex: GymExercise) {
        var op = ref(set); op["op"] = "set.update"
        if !set.done, ex.sides == 2, set.half != true { op["half"] = true } else { op["done"] = !set.done }   // one-leg lift: two ticks
        if !set.done {
            if set.weight == nil, let w = set.prev?.weight { op["weight"] = w }   // empty set takes last time's values
            if set.reps == nil, let r = set.prev?.reps { op["reps"] = r }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            startRest(seconds: ex.rest_s ?? 90)
        } else {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        push(op)
    }

    func setValue(_ set: GymSet, weight: Double?? = nil, reps: Double?? = nil) {
        var op = ref(set); op["op"] = "set.update"
        if let w = weight { op["weight"] = w.map { $0 as Any } ?? NSNull() }
        if let r = reps { op["reps"] = r.map { $0 as Any } ?? NSNull() }
        push(op)
    }

    func cycleKind(_ set: GymSet) {
        var op = ref(set); op["op"] = "set.update"
        op["kind"] = ["N": "W", "W": "D", "D": "F", "F": "N"][set.kind] ?? "N"
        UISelectionFeedbackGenerator().selectionChanged()
        push(op)
    }

    func addSet(to ex: GymExercise) { push(["op": "set.add", "pos": ex.pos, "cid": newCid()]) }
    func removeSet(_ set: GymSet) { var op = ref(set); op["op"] = "set.remove"; push(op) }
    func addExercise(_ name: String) {
        let pos = (session?.exercises.map(\.pos).max() ?? -1) + 1
        push(["op": "ex.add", "name": name, "pos": pos, "sets": 3, "cids": [newCid(), newCid(), newCid()]])
    }
    func removeExercise(_ ex: GymExercise) { push(["op": "ex.remove", "pos": ex.pos]) }
    func move(_ ex: GymExercise, _ dir: Int) { push(["op": "ex.move", "pos": ex.pos, "dir": dir]) }
    func superset(_ ex: GymExercise) { push(["op": "ex.superset", "pos": ex.pos]) }

    func adjustRest(_ delta: Int) {
        guard let end = restEnd else { return }
        setRest(end.addingTimeInterval(TimeInterval(delta)), total: max(1, restTotal + delta))
        push(["op": "rest.adjust", "delta_s": delta])
    }
    func skipRest() { stopRest(); push(["op": "rest.skip"]) }
    func restOver() { restOverAt = restEnd; stopRest() }

    /// Finish: works offline too. The workout leaves the screen at once; the finish op waits in the queue.
    func finish() {
        guard session != nil else { return }
        if doneSets == 0 { discard(); return }             // nothing done = nothing to keep (the server agrees)
        let wid = session?.wid
        push(["op": "workout.finish"], apply: false)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        notice = online ? "Workout saved." : "Workout saved on this iPhone. It uploads when you have a connection."
        Garmin.shared.post(["t": "saved", "wid": wid.map { $0 as Any } ?? NSNull()])   // the watch saves its Garmin recording
        clearLocal()
    }

    func discard() {
        guard session != nil else { return }
        let wid = session?.wid
        push(["op": "workout.discard"], apply: false)
        Garmin.shared.post(["t": "discarded", "wid": wid.map { $0 as Any } ?? NSNull()])
        clearLocal()
    }

    // MARK: ops + queue

    func newSetCid() -> String { newCid() }
    func watchStartRest(_ seconds: Int, at: Date) {
        let end = at.addingTimeInterval(TimeInterval(seconds))
        if end > Date() { setRest(end, total: seconds) }
    }
    func pushFromWatch(_ op: [String: Any], at: Date) { push(op, at: at) }
    func watchRest(skip: Bool, delta: Int) {
        if skip { stopRest(); return }
        guard let end = restEnd else { return }
        setRest(end.addingTimeInterval(TimeInterval(delta)), total: max(1, restTotal + delta))
    }

    private func newCid() -> String { seq += 1; UserDefaults.standard.set(seq, forKey: "gym.opseq"); return "\(device)-c\(seq)" }

    private func ref(_ set: GymSet) -> [String: Any] {
        if let c = set.cid { return ["cid": c] }
        return ["id": set.sid ?? 0]
    }

    private func push(_ op: [String: Any], apply: Bool = true, at: Date = Date()) {
        guard let wid = session?.wid else { return }
        var op = op
        seq += 1; UserDefaults.standard.set(seq, forKey: "gym.opseq")
        op["op_id"] = "\(device)-\(seq)"
        op["at"] = Int(at.timeIntervalSince1970 * 1000)
        op["_wid"] = wid
        if apply { applyLocal(op) }
        queue.append(op); saveQueue(); saveSession()
        Task { await flush() }
    }

    private func flush() async {
        guard !sending, !queue.isEmpty, let api = api, !demo else { return }
        sending = true
        defer { sending = false }
        let wid = queue[0]["_wid"] as? String ?? ""
        let batch = Array(queue.prefix { ($0["_wid"] as? String) == wid })     // one workout at a time, in order
        let send = batch.map { op -> [String: Any] in var o = op; o.removeValue(forKey: "_wid"); return o }
        let asked = Date()
        do {
            let r = try await api.post("/sync", ["wid": wid, "ops": send])
            queue.removeFirst(min(batch.count, queue.count)); saveQueue()
            online = true; retryDelay = 2; retryAt = .distantPast
            if let f = r["finished"] as? [String: Any], f["workout_id"] != nil, notice != nil { notice = "Workout saved." }
            guard session?.wid == wid else { return }               // finished / discarded locally meanwhile
            let server = decode(r["session"])
            let rejected = (r["rejected"] as? [Any])?.count ?? 0
            if queue.isEmpty || rejected > 0, let server = server {
                adopt(server, age: Date().timeIntervalSince(asked) / 2)
                for op in queue where (op["_wid"] as? String) == wid { applyLocal(op) }
            }
        } catch {
            online = false
            retryAt = Date().addingTimeInterval(retryDelay); retryDelay = min(30, retryDelay * 2)
        }
    }

    /// Same rules as app/gym.py _apply_one (the parts the phone shows at once)
    private func applyLocal(_ op: [String: Any]) {
        guard var s = session else { return }
        func find() -> (Int, Int)? {
            for (ei, e) in s.exercises.enumerated() {
                let cid = op["cid"] as? String, sid = op["id"] as? Int
                if let si = e.sets.firstIndex(where: { set in cid != nil ? set.cid == cid : set.sid == sid }) { return (ei, si) }
            }
            return nil
        }
        func num(_ k: String) -> Double? { op[k] as? Double ?? (op[k] as? Int).map(Double.init) }
        switch op["op"] as? String {
        case "set.update":
            guard let (ei, si) = find() else { break }
            if op.keys.contains("weight") { s.exercises[ei].sets[si].weight = num("weight") }
            if op.keys.contains("reps") { s.exercises[ei].sets[si].reps = num("reps") }
            if let h = op["half"] as? Bool { s.exercises[ei].sets[si].half = h }
            if let d = op["done"] as? Bool {
                s.exercises[ei].sets[si].done = d
                s.exercises[ei].sets[si].half = !d && op["half"] as? Bool == true
            }
            if let k = op["kind"] as? String { s.exercises[ei].sets[si].kind = k }
        case "set.add":
            guard let pos = op["pos"] as? Int, let ei = s.exercises.firstIndex(where: { $0.pos == pos }) else { break }
            let prev = s.exercises[ei].sets.last?.prev
            s.exercises[ei].sets.append(GymSet(sid: nil, cid: op["cid"] as? String, kind: "N", weight: nil, reps: nil, done: false, prev: prev))
        case "set.remove":
            guard let (ei, si) = find() else { break }
            s.exercises[ei].sets.remove(at: si)
            if s.exercises[ei].sets.isEmpty { s.exercises.remove(at: ei) }
        case "ex.add":
            let name = op["name"] as? String ?? "Exercise"
            let known = pack.library.first { $0.name == name }
            let last = known?.last ?? []
            let cids = op["cids"] as? [String] ?? []
            s.exercises.append(GymExercise(pos: op["pos"] as? Int ?? s.exercises.count, name: name, rest_s: known?.rest_s ?? 90, sides: known?.sides, superset: nil,
                                           muscles: known?.muscles,
                                           sets: cids.enumerated().map { i, c in GymSet(sid: nil, cid: c, kind: "N", weight: nil, reps: nil, done: false, prev: i < last.count ? last[i] : last.last) }))
        case "ex.remove":
            if let pos = op["pos"] as? Int { s.exercises.removeAll { $0.pos == pos } }
        case "ex.move":
            guard let pos = op["pos"] as? Int, let i = s.exercises.firstIndex(where: { $0.pos == pos }) else { break }
            let j = i + ((op["dir"] as? Int ?? 1) > 0 ? 1 : -1)
            guard s.exercises.indices.contains(j) else { break }
            let a = s.exercises[i].pos; s.exercises[i].pos = s.exercises[j].pos; s.exercises[j].pos = a
            s.exercises.swapAt(i, j)
        case "ex.superset":
            guard let pos = op["pos"] as? Int, let i = s.exercises.firstIndex(where: { $0.pos == pos }), i + 1 < s.exercises.count else { break }
            if let g = s.exercises[i].superset, g == s.exercises[i + 1].superset { s.exercises[i].superset = nil }
            else {
                let g = s.exercises[i].superset ?? s.exercises[i + 1].superset ?? ((s.exercises.compactMap(\.superset).max() ?? 0) + 1)
                s.exercises[i].superset = g; s.exercises[i + 1].superset = g
            }
        default: break
        }
        session = s
    }

    /// `age`: how old the answer is (half the round trip)
    private func adopt(_ s: GymSession?, age: TimeInterval = 0) {
        guard let s = s else {
            if session?.id != nil { clearLocal() }           // finished / discarded elsewhere (watch, web)
            return
        }
        session = s
        if let e = s.elapsed_s { startedAt = Date().addingTimeInterval(-TimeInterval(e)); UserDefaults.standard.set(startedAt, forKey: "gym.startedAt") }
        if let r = s.rest, let now = s.now, r.until > now {
            // The same rest as ours, measured over the network: keep ours. Taking it over on every sync moved the end
            // a little further each time. Nor may one that just ran out here start again.
            let end = Date().addingTimeInterval((r.until - now) / 1000 - age)
            let same = restEnd.map { restTotal == r.total && abs($0.timeIntervalSince(end)) < 3 } ?? false
            let over = restEnd == nil && (restOverAt.map { abs($0.timeIntervalSince(end)) < 4 } ?? false)
            if !same && !over && end > Date() { setRest(end, total: max(1, r.total)) }
        } else if restEnd != nil && s.rest == nil && queue.isEmpty {
            stopRest()
        }
        UIApplication.shared.isIdleTimerDisabled = true
        saveSession()
    }

    private func clearLocal() {
        session = nil; stopRest()
        UIApplication.shared.isIdleTimerDisabled = false
        saveSession()
    }

    // MARK: rest (also on the lock screen)

    private func startRest(seconds: Int) { setRest(Date().addingTimeInterval(TimeInterval(seconds)), total: seconds) }
    private func setRest(_ end: Date, total: Int) {
        restEnd = end; restTotal = total
        sendWatchState()
        UserDefaults.standard.set(end, forKey: "gym.restEnd"); UserDefaults.standard.set(total, forKey: "gym.restTotal")
        guard let s = session else { return }
        let next = s.exercises.lazy.flatMap { e in e.sets.map { (e, $0) } }.first { !$0.1.done }
        Rest.shared.update(["end": end.timeIntervalSince1970 * 1000, "total": total, "workout": s.name, "done": "",
                            "next": next.map { "\($0.0.name)  \(fmt($0.1.weight ?? $0.1.prev?.weight)) × \(fmt($0.1.reps ?? $0.1.prev?.reps))" } ?? "Last set done"])
    }
    private func stopRest() {
        restEnd = nil; UserDefaults.standard.removeObject(forKey: "gym.restEnd"); Rest.shared.stop()
        sendWatchState()
    }

    // MARK: persistence

    private func decode(_ any: Any?) -> GymSession? {
        guard let any = any, !(any is NSNull), let d = try? JSONSerialization.data(withJSONObject: any) else { return nil }
        return try? JSONDecoder().decode(GymSession.self, from: d)
    }
    private func saveSession() {
        if let s = session, let d = try? JSONEncoder().encode(s) { try? d.write(to: Self.file("session.json"), options: .atomic) }
        else { try? FileManager.default.removeItem(at: Self.file("session.json")) }
    }
    private func saveQueue() {
        if let d = try? JSONSerialization.data(withJSONObject: queue) { try? d.write(to: Self.file("queue.json"), options: .atomic) }
    }

    var doneSets: Int { session?.exercises.reduce(0) { $0 + $1.sets.filter(\.done).count } ?? 0 }
    var volume: Double {
        session?.exercises.reduce(0) { t, e in t + e.sets.filter { $0.done && $0.kind != "W" }.reduce(0) { $0 + ($1.weight ?? 0) * ($1.reps ?? 0) } } ?? 0
    }

    // MARK: demo data (simulator screenshots in CI: -demo)

    private func loadDemo() {
        let args = ProcessInfo.processInfo.arguments
        func ex(_ n: String, _ sets: Int, _ w: Double, _ r: Double) -> GymPack.Template.Ex {
            .init(name: n, rest_s: 90, superset: nil, muscles: nil, sets: (0..<sets).map { _ in .init(kind: "N", prev: .init(weight: w, reps: r)) })
        }
        pack = GymPack(templates: [
            .init(id: 1, name: "CT Día B", last: "2026-11-09", exercises: [ex("Seated Overhead Press (Dumbbell)", 3, 18, 9), ex("One Leg Deadlift", 3, 8, 12), ex("Bulgarian Split Squat", 3, 12, 12), ex("Pull Up (Assisted)", 3, 40, 8), ex("Chest Dip (Assisted)", 3, 40, 12)]),
            .init(id: 2, name: "CT Día A2", last: "2026-11-07", exercises: [ex("Bench Press (Dumbbell)", 3, 20, 9), ex("T Bar Row", 3, 22.5, 10), ex("Lateral Raise (Dumbbell)", 4, 6, 15), ex("Triceps Extension", 3, 17.5, 15)]),
        ], library: ["Bench Press (Dumbbell)", "Squat (Barbell)", "Lat Pulldown (Cable)", "Leg Press", "Bicep Curl (Cable)"].map { .init(name: $0, muscles: nil, last: []) })
        if args.contains("-offline") { online = false; queue = [["op": "x"], ["op": "y"], ["op": "z"]] }
        guard args.contains("-workout") else { return }
        func set(_ c: String, _ k: String, _ w: Double?, _ r: Double?, _ d: Bool, _ pw: Double, _ pr: Double) -> GymSet {
            GymSet(sid: nil, cid: c, kind: k, weight: w, reps: r, done: d, prev: .init(weight: pw, reps: pr))
        }
        session = GymSession(id: 9, wid: "demo", name: "CT Día B", status: "active", rev: 4, elapsed_s: 1260, now: nil, rest: nil, exercises: [
            GymExercise(pos: 0, name: "Seated Overhead Press (Dumbbell)", rest_s: 90, superset: nil, muscles: ["Shoulders", "Triceps"],
                        sets: [set("a", "W", 12, 8, true, 12, 8), set("b", "N", 18, 9, true, 18, 9), set("c", "N", 18, 8, true, 18, 9), set("d", "N", nil, nil, false, 18, 8)]),
            GymExercise(pos: 1, name: "Pull Up (Assisted)", rest_s: 90, superset: 1, muscles: ["Back", "Biceps"],
                        sets: [set("e", "N", 40, 8, true, 40, 8), set("f", "N", nil, nil, false, 40, 8), set("g", "N", nil, nil, false, 40, 7)]),
            GymExercise(pos: 2, name: "Chest Dip (Assisted)", rest_s: 90, superset: 1, muscles: ["Chest", "Triceps"],
                        sets: [set("h", "N", 40, 12, true, 40, 12), set("i", "N", nil, nil, false, 40, 11), set("j", "N", nil, nil, false, 40, 10)]),
        ])
        startedAt = Date().addingTimeInterval(-1260)
        if args.contains("-rest") { restTotal = 90; restEnd = Date().addingTimeInterval(64) }
    }
}
