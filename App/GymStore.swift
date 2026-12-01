import Foundation
import SwiftUI
import UIKit

// MARK: - data (the server's session JSON, app/gym.py session_json)

struct GymSet: Codable, Identifiable, Equatable {
    var id: Int
    var kind: String            // "W" warm-up, "N" normal, "D" drop, "F" failure
    var weight: Double?
    var reps: Double?
    var done: Bool
    var prev: Prev?
    struct Prev: Codable, Equatable { var weight: Double?; var reps: Double? }
}

struct GymExercise: Codable, Identifiable, Equatable {
    var pos: Int
    var name: String
    var rest_s: Int?
    var superset: Int?
    var muscles: [String]?
    var sets: [GymSet]
    var id: Int { pos }
}

struct GymSession: Codable, Equatable {
    var id: Int
    var name: String
    var status: String
    var rev: Int
    var elapsed_s: Int?
    var now: Double?
    var rest: Rest?
    var exercises: [GymExercise]
    struct Rest: Codable, Equatable { var until: Double; var total: Int; var left_s: Int? }
}

struct GymTemplate: Codable, Identifiable {
    var id: Int
    var name: String
    var last: String?
    var exercises: [Item]
    struct Item: Codable { var name: String; var sets: Int }
}

/// Number formatting as on the web: 12, 12.5, never 12.0
func fmt(_ v: Double?) -> String {
    guard let v = v else { return "" }
    return v.rounded() == v ? String(Int(v)) : String(format: "%g", v)
}

// MARK: - store

/// The live workout on the phone. Mirrors static/gym.js: every change is an op (with a unique op_id, so retries
/// never double a set), applied locally at once, kept in a queue on disk and sent in order. The server applies
/// each op on its own and lists the ones it refused (`rejected`). The rest timer lives on the server, shared with
/// the watch. Offline the queue simply waits.
@MainActor
final class GymStore: ObservableObject {
    @Published private(set) var session: GymSession?
    @Published private(set) var templates: [GymTemplate] = []
    @Published private(set) var library: [String] = []
    @Published private(set) var online = true
    @Published private(set) var restEnd: Date?          // this phone's clock
    @Published private(set) var restTotal = 90
    @Published var error: String?
    @Published private(set) var startedAt = Date()

    private var queue: [[String: Any]] = []
    private var sending = false
    private var tempId = -1
    private var retryAt = Date.distantPast
    private var retryDelay: TimeInterval = 2
    private var pollTask: Task<Void, Never>?
    private let demo = ProcessInfo.processInfo.arguments.contains("-demo")
    private let device: String = {
        if let d = UserDefaults.standard.string(forKey: "gym.device") { return d }
        let d = "i" + String(UUID().uuidString.prefix(6)).lowercased()
        UserDefaults.standard.set(d, forKey: "gym.device"); return d
    }()
    private var opSeq = UserDefaults.standard.integer(forKey: "gym.opseq")

    private var api: GymAPI? { Account.shared.token.map { GymAPI(token: $0) } }
    private static let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("gym")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true); return d
    }()

    init() {
        if demo { loadDemo(); return }
        // the workout and the unsent ops survive an app kill or a dead battery
        if let d = try? Data(contentsOf: Self.dir.appendingPathComponent("session.json")),
           let s = try? JSONDecoder().decode(GymSession.self, from: d) { session = s; syncRest(s) }
        if let d = try? Data(contentsOf: Self.dir.appendingPathComponent("queue.json")),
           let q = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] { queue = q }
        if let d = try? Data(contentsOf: Self.dir.appendingPathComponent("templates.json")),
           let t = try? JSONDecoder().decode([GymTemplate].self, from: d) { templates = t }
        library = UserDefaults.standard.stringArray(forKey: "gym.library") ?? []
    }

    // MARK: lifecycle

    func appear() {
        guard !demo else { return }
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            await self?.refreshAll()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)      // 2 s, as the web app
                await self?.tick()
            }
        }
    }
    func disappear() { pollTask?.cancel(); pollTask = nil }

    private func refreshAll() async {
        await poll(force: true)
        guard let api = api else { return }
        if let r = try? await api.get("/templates?full=1"), let arr = r["templates"],
           let d = try? JSONSerialization.data(withJSONObject: arr), let t = try? JSONDecoder().decode([GymTemplate].self, from: d) {
            templates = t
            try? d.write(to: Self.dir.appendingPathComponent("templates.json"))
        }
        if let r = try? await api.get("/exercises"), let names = r["exercises"] as? [String] {
            library = names
            UserDefaults.standard.set(names, forKey: "gym.library")
        }
    }

    private func tick() async {
        if !queue.isEmpty { if Date() >= retryAt { await flush() } } else { await poll(force: false) }
    }

    private func poll(force: Bool) async {
        guard let api = api, queue.isEmpty, !sending else { return }
        let path = (!force && session != nil) ? "/session?rev=\(session!.rev)" : "/session"
        do {
            let r = try await api.get(path)
            online = true
            if r["unchanged"] as? Bool == true { return }
            if r["session"] is NSNull || r["session"] == nil { adopt(nil); return }
            if let s = decode(r["session"]) { adopt(s) }
        } catch { online = false }
    }

    // MARK: actions (each one an op)

    func start(template: GymTemplate?) async {
        if demo { return }
        guard let api = api else { return }
        do {
            let r = try await api.post("/start", template.map { ["template": $0.id] } ?? [:])
            if let s = decode(r["session"]) { adopt(s) }
            startedAt = Date()
        } catch { self.error = "Starting needs a connection for now."; online = false }
    }

    func toggle(_ set: GymSet, in ex: GymExercise) {
        var op: [String: Any] = ["op": "set.update", "id": set.id, "done": !set.done]
        if !set.done {
            // ticking an empty set takes last time's values, as in Strong
            if set.weight == nil, let w = set.prev?.weight { op["weight"] = w }
            if set.reps == nil, let r = set.prev?.reps { op["reps"] = r }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            startRest(seconds: ex.rest_s ?? 90)
        } else {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        push(op)
    }

    func setValue(_ set: GymSet, weight: Double?? = nil, reps: Double?? = nil) {
        var op: [String: Any] = ["op": "set.update", "id": set.id]
        if let w = weight { op["weight"] = w.map { $0 as Any } ?? NSNull() }
        if let r = reps { op["reps"] = r.map { $0 as Any } ?? NSNull() }
        push(op)
    }

    func cycleKind(_ set: GymSet) {
        let next = ["N": "W", "W": "D", "D": "F", "F": "N"][set.kind] ?? "N"
        UISelectionFeedbackGenerator().selectionChanged()
        push(["op": "set.update", "id": set.id, "kind": next])
    }

    func addSet(to ex: GymExercise) { push(["op": "set.add", "pos": ex.pos, "tmp": nextTemp()]) }
    func removeSet(_ set: GymSet) { push(["op": "set.remove", "id": set.id]) }
    func addExercise(_ name: String) { push(["op": "ex.add", "name": name, "sets": 3, "tmp": nextTemp()]) }
    func removeExercise(_ ex: GymExercise) { push(["op": "ex.remove", "pos": ex.pos]) }
    func move(_ ex: GymExercise, _ dir: Int) { push(["op": "ex.move", "pos": ex.pos, "dir": dir]) }
    func superset(_ ex: GymExercise) { push(["op": "ex.superset", "pos": ex.pos]) }

    func adjustRest(_ delta: Int) {
        guard let end = restEnd else { return }
        restEnd = end.addingTimeInterval(TimeInterval(delta)); restTotal = max(1, restTotal + delta)
        showRestActivity()
        push(["op": "rest.adjust", "delta_s": delta])
    }
    func skipRest() { stopRest(); push(["op": "rest.skip"]) }

    func finish() async -> Bool {
        if demo { return false }
        await flush()
        guard queue.isEmpty, let api = api else { error = "Finishing needs a connection. Your sets are safe on the phone."; return false }
        do { _ = try await api.post("/finish"); adopt(nil); return true }
        catch { self.error = (error as? AppError)?.errorDescription; return false }
    }

    func discard() async {
        if demo { return }
        queue.removeAll(); saveQueue()
        try? await api?.post("/discard")
        adopt(nil)
    }

    // MARK: ops

    private func nextTemp() -> Int { tempId -= 1; return tempId }

    private func push(_ op: [String: Any]) {
        guard session != nil else { return }
        var op = op
        opSeq += 1; UserDefaults.standard.set(opSeq, forKey: "gym.opseq")
        op["op_id"] = "\(device)-\(opSeq)"
        applyLocal(op)
        queue.append(op); saveQueue(); saveSession()
        Task { await flush() }
    }

    private func flush() async {
        guard !sending, !queue.isEmpty, let api = api, !demo else { return }
        sending = true
        defer { sending = false }
        let batch = queue
        let send = batch.map { op -> [String: Any] in var o = op; o.removeValue(forKey: "tmp"); return o }
        do {
            let r = try await api.post("/ops", ["ops": send])
            queue.removeFirst(min(batch.count, queue.count)); saveQueue()
            online = true; retryDelay = 2; retryAt = .distantPast
            guard let server = decode(r["session"]) else { return }
            remapTempIds(server)
            let rejected = (r["rejected"] as? [Any])?.count ?? 0
            if queue.isEmpty || rejected > 0 {
                adopt(server)
                for op in queue { applyLocal(op) }             // keep what is still unsent on top
            }
        } catch AppError.server(let code, _) where code == 404 {
            queue.removeAll(); saveQueue(); adopt(nil)          // finished or discarded elsewhere
        } catch {
            online = false
            retryAt = Date().addingTimeInterval(retryDelay); retryDelay = min(30, retryDelay * 2)
        }
    }

    /// Sets made on this phone have negative temporary ids until the server answers; match them by order
    private func remapTempIds(_ server: GymSession) {
        guard let local = session else { return }
        var map: [Int: Int] = [:]
        for se in server.exercises {
            guard let le = local.exercises.first(where: { $0.pos == se.pos }) else { continue }
            for (i, s) in le.sets.enumerated() where s.id < 0 && i < se.sets.count { map[s.id] = se.sets[i].id }
        }
        guard !map.isEmpty else { return }
        for i in queue.indices { if let id = queue[i]["id"] as? Int, let n = map[id] { queue[i]["id"] = n } }
        saveQueue()
    }

    /// The local reducer (same rules as app/gym.py apply_ops, the parts the phone needs at once)
    private func applyLocal(_ op: [String: Any]) {
        guard var s = session else { return }
        func findSet(_ id: Int) -> (Int, Int)? {
            for (ei, e) in s.exercises.enumerated() { if let si = e.sets.firstIndex(where: { $0.id == id }) { return (ei, si) } }
            return nil
        }
        switch op["op"] as? String {
        case "set.update":
            guard let id = op["id"] as? Int, let (ei, si) = findSet(id) else { break }
            if op.keys.contains("weight") { s.exercises[ei].sets[si].weight = op["weight"] as? Double ?? (op["weight"] as? Int).map(Double.init) }
            if op.keys.contains("reps") { s.exercises[ei].sets[si].reps = op["reps"] as? Double ?? (op["reps"] as? Int).map(Double.init) }
            if let d = op["done"] as? Bool { s.exercises[ei].sets[si].done = d }
            if let k = op["kind"] as? String { s.exercises[ei].sets[si].kind = k }
        case "set.add":
            guard let pos = op["pos"] as? Int, let ei = s.exercises.firstIndex(where: { $0.pos == pos }) else { break }
            s.exercises[ei].sets.append(GymSet(id: op["tmp"] as? Int ?? nextTemp(), kind: "N", weight: nil, reps: nil, done: false, prev: nil))
        case "set.remove":
            guard let id = op["id"] as? Int else { break }
            for ei in s.exercises.indices { s.exercises[ei].sets.removeAll { $0.id == id } }
            s.exercises.removeAll { $0.sets.isEmpty }
        case "ex.add":
            let pos = (s.exercises.map(\.pos).max() ?? -1) + 1
            let tmp = op["tmp"] as? Int ?? nextTemp()
            let n = op["sets"] as? Int ?? 3
            s.exercises.append(GymExercise(pos: pos, name: op["name"] as? String ?? "Exercise", rest_s: 90, superset: nil, muscles: [],
                                           sets: (0..<n).map { GymSet(id: tmp - $0 * 1000, kind: "N", weight: nil, reps: nil, done: false, prev: nil) }))
        case "ex.remove":
            if let pos = op["pos"] as? Int { s.exercises.removeAll { $0.pos == pos } }
        case "ex.move":
            guard let pos = op["pos"] as? Int, let i = s.exercises.firstIndex(where: { $0.pos == pos }) else { break }
            let j = i + ((op["dir"] as? Int ?? 1) > 0 ? 1 : -1)
            guard s.exercises.indices.contains(j) else { break }
            let a = s.exercises[i].pos; s.exercises[i].pos = s.exercises[j].pos; s.exercises[j].pos = a
            s.exercises.swapAt(i, j)
        default: break
        }
        session = s
    }

    private func adopt(_ s: GymSession?) {
        session = s
        if let s = s {
            if let e = s.elapsed_s { startedAt = Date().addingTimeInterval(-TimeInterval(e)) }
            syncRest(s)
            UIApplication.shared.isIdleTimerDisabled = true            // screen stays on during a workout
        } else {
            stopRest()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        saveSession()
    }

    // MARK: rest (server time -> this phone's clock; also on the lock screen)

    private func syncRest(_ s: GymSession) {
        if let r = s.rest, let now = s.now, r.until > now {
            restEnd = Date().addingTimeInterval((r.until - now) / 1000); restTotal = max(1, r.total)
            showRestActivity()
        } else if restEnd != nil, s.rest == nil {
            stopRest()
        }
    }
    private func startRest(seconds: Int) {
        restTotal = seconds; restEnd = Date().addingTimeInterval(TimeInterval(seconds)); showRestActivity()
    }
    private func stopRest() { restEnd = nil; Rest.shared.stop() }

    private func showRestActivity() {
        guard let end = restEnd, let s = session else { return }
        let next = s.exercises.lazy.flatMap { e in e.sets.map { (e, $0) } }.first { !$0.1.done }
        Rest.shared.update(["end": end.timeIntervalSince1970 * 1000, "total": restTotal, "workout": s.name,
                            "done": "", "next": next.map { "\($0.0.name)  \(fmt($0.1.weight ?? $0.1.prev?.weight)) × \(fmt($0.1.reps ?? $0.1.prev?.reps))" } ?? "Last set done"])
    }

    // MARK: persistence

    private func decode(_ any: Any?) -> GymSession? {
        guard let any = any, !(any is NSNull), let d = try? JSONSerialization.data(withJSONObject: any) else { return nil }
        return try? JSONDecoder().decode(GymSession.self, from: d)
    }
    private func saveSession() {
        let url = Self.dir.appendingPathComponent("session.json")
        if let s = session, let d = try? JSONEncoder().encode(s) { try? d.write(to: url, options: .atomic) }
        else { try? FileManager.default.removeItem(at: url) }
    }
    private func saveQueue() {
        if let d = try? JSONSerialization.data(withJSONObject: queue) { try? d.write(to: Self.dir.appendingPathComponent("queue.json"), options: .atomic) }
    }

    var pendingCount: Int { queue.count }
    var doneSets: Int { session?.exercises.reduce(0) { $0 + $1.sets.filter(\.done).count } ?? 0 }
    var volume: Double {
        session?.exercises.reduce(0) { t, e in t + e.sets.filter { $0.done && $0.kind != "W" }.reduce(0) { $0 + ($1.weight ?? 0) * ($1.reps ?? 0) } } ?? 0
    }

    // MARK: demo data (simulator screenshots in CI: -demo)

    private func loadDemo() {
        let args = ProcessInfo.processInfo.arguments
        templates = [
            GymTemplate(id: 1, name: "CT Día B", last: "2026-11-09", exercises: [.init(name: "Seated Overhead Press (Dumbbell)", sets: 3), .init(name: "One Leg Deadlift", sets: 3), .init(name: "Bulgarian Split Squat", sets: 3), .init(name: "Pull Up (Assisted)", sets: 3), .init(name: "Chest Dip (Assisted)", sets: 3)]),
            GymTemplate(id: 2, name: "CT Día A2", last: "2026-11-07", exercises: [.init(name: "Bench Press (Dumbbell)", sets: 3), .init(name: "T Bar Row", sets: 3), .init(name: "Lateral Raise (Dumbbell)", sets: 4), .init(name: "Triceps Extension", sets: 3)]),
        ]
        library = ["Bench Press (Dumbbell)", "Squat (Barbell)", "Lat Pulldown (Cable)", "Leg Press", "Bicep Curl (Cable)"]
        guard args.contains("-workout") else { return }
        func set(_ id: Int, _ k: String, _ w: Double?, _ r: Double?, _ d: Bool, _ pw: Double, _ pr: Double) -> GymSet {
            GymSet(id: id, kind: k, weight: w, reps: r, done: d, prev: .init(weight: pw, reps: pr))
        }
        session = GymSession(id: 9, name: "CT Día B", status: "active", rev: 4, elapsed_s: 1260, now: nil, rest: nil, exercises: [
            GymExercise(pos: 0, name: "Seated Overhead Press (Dumbbell)", rest_s: 90, superset: nil, muscles: ["Shoulders", "Triceps"],
                        sets: [set(1, "W", 12, 8, true, 12, 8), set(2, "N", 18, 9, true, 18, 9), set(3, "N", 18, 8, true, 18, 9), set(4, "N", nil, nil, false, 18, 8)]),
            GymExercise(pos: 1, name: "Pull Up (Assisted)", rest_s: 90, superset: 1, muscles: ["Back", "Biceps"],
                        sets: [set(5, "N", 40, 8, true, 40, 8), set(6, "N", nil, nil, false, 40, 8), set(7, "N", nil, nil, false, 40, 7)]),
            GymExercise(pos: 2, name: "Chest Dip (Assisted)", rest_s: 90, superset: 1, muscles: ["Chest", "Triceps"],
                        sets: [set(8, "N", 40, 12, true, 40, 12), set(9, "N", nil, nil, false, 40, 11), set(10, "N", nil, nil, false, 40, 10)]),
        ])
        startedAt = Date().addingTimeInterval(-1260)
        if args.contains("-rest") { restTotal = 90; restEnd = Date().addingTimeInterval(64) }
    }
}
