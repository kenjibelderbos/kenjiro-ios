import MapKit
import SwiftUI

/// The route being planned. Points and mode survive closing the app; saved routes live on the server.
@MainActor
final class Planner: ObservableObject {
    enum Mode: String, CaseIterable {
        case road, gravel, run, hike
        var label: String { rawValue.capitalized }
        var icon: String { self == .run ? "run" : self == .hike ? "hike" : "ride" }
        var popular: String { self == .road ? "ride" : rawValue }
        var mine: Set<String> { self == .run ? ["run"] : self == .hike ? ["hike", "walk"] : ["ride"] }
        var flat: Double { switch self { case .road: return 25; case .gravel: return 20; case .run: return 10; case .hike: return 4.5 } }        // km/h
        /// Seconds extra per metre climbed
        var climb: Double { switch self { case .hike: return 6; case .run: return 3; default: return 6 } }
    }

    struct Track {
        let line: [CLLocationCoordinate2D], coords: [[Double?]]
        let ascent: Int, length: Int, surface: RouteAnswer.Surface
        let meters: Double, profile: Profile?

        init(coords: [[Double?]], ascent: Int, length: Int, surface: RouteAnswer.Surface) {
            let good = coords.filter { $0.count > 1 && $0[0] != nil && $0[1] != nil }
            self.coords = good; self.ascent = ascent; self.length = length; self.surface = surface
            line = good.map { CLLocationCoordinate2D(latitude: $0[1] ?? 0, longitude: $0[0] ?? 0) }
            var d = 0.0, points: [Profile.Point] = [], height = good.lazy.compactMap { $0.count > 2 ? $0[2] : nil }.first ?? 0
            for (i, c) in line.enumerated() {
                if i > 0 { d += MKMapPoint(line[i - 1]).distance(to: MKMapPoint(c)) }
                if good[i].count > 2, let h = good[i][2] { height = h }
                points.append(Profile.Point(d: d, e: height, lat: c.latitude, lng: c.longitude))
            }
            meters = d; profile = Profile(points)
        }
    }

    @Published private(set) var points: [CLLocationCoordinate2D] = []
    @Published private(set) var mode = Mode.road
    @Published private(set) var track: Track?
    @Published private(set) var status: String?
    @Published private(set) var busy = false
    @Published private(set) var dirty = false
    @Published private(set) var id: Int?
    @Published private(set) var saved: [SavedRoutes.Item] = []
    @Published private(set) var savedOffline = false
    @Published private(set) var fit: MapFit?
    @Published var name = "" { didSet { if name != oldValue && id != nil && !opening { dirty = true } } }
    private var undoStack: [[CLLocationCoordinate2D]] = []
    private var routing: Task<Void, Never>?, ticket = 0, opening = false
    static let maxPoints = 40

    var canUndo: Bool { !undoStack.isEmpty }
    var canSave: Bool { (track?.line.count ?? 0) > 1 && !busy && (dirty || id == nil) }
    /// Flat speed plus time for climbing
    var seconds: Int { track.map { Int($0.meters / 1000 / mode.flat * 3600 + Double($0.ascent) * mode.climb) } ?? 0 }
    var title: String {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty ? "\(mode.label) \(Int(((track?.meters ?? 0) / 1000).rounded())) km" : typed
    }

    // MARK: start and draft

    private struct Draft: Codable { var points: [[Double]]; var mode: String; var id: Int?; var name: String; var dirty: Bool }
    private var started = false

    func start() async {
        guard !started else { return }
        started = true
        if Cloud.demo {
            if let r: SavedRoute = Cloud.shared.saved("/routes/1") { show(r) }
        } else if let d = UserDefaults.standard.data(forKey: "plan.draft"), let draft = try? JSONDecoder().decode(Draft.self, from: d) {
            opening = true; name = draft.name; opening = false
            points = draft.points.compactMap { $0.count == 2 ? CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1]) : nil }
            mode = Mode(rawValue: draft.mode) ?? .road; id = draft.id; dirty = draft.dirty
            zoom(); compute()
        }
        await loadSaved()
    }

    private func keep() {
        let d = Draft(points: points.map { [$0.latitude, $0.longitude] }, mode: mode.rawValue, id: id, name: name, dirty: dirty)
        if let data = try? JSONEncoder().encode(d) { UserDefaults.standard.set(data, forKey: "plan.draft") }
    }

    private func zoom() {
        guard let r = HeatRoute(track?.line.isEmpty == false ? track!.line : points) else { return }
        ticket += 1
        fit = MapFit(r.rect, insets: UIEdgeInsets(top: 130, left: 40, bottom: 210, right: 40), ticket: ticket)
    }

    // MARK: editing

    private func change(_ edit: () -> Void) {
        undoStack.append(points); if undoStack.count > 100 { undoStack.removeFirst() }
        edit()
        dirty = true; keep(); compute()
    }

    func tap(_ c: CLLocationCoordinate2D, onLine: Bool) {
        guard points.count < Self.maxPoints else { status = "A route can have \(Self.maxPoints) points."; return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        change { if onLine && points.count > 1 { points.insert(c, at: best(c)) } else { points.append(c) } }
    }

    /// Between the two points where it adds the least detour
    private func best(_ c: CLLocationCoordinate2D) -> Int {
        let p = points.map { MKMapPoint($0) }, q = MKMapPoint(c)
        let costs = (0..<p.count - 1).map { p[$0].distance(to: q) + q.distance(to: p[$0 + 1]) - p[$0].distance(to: p[$0 + 1]) }
        return (costs.indices.min { costs[$0] < costs[$1] } ?? 0) + 1
    }

    func remove(_ i: Int) { if points.indices.contains(i) { change { points.remove(at: i) } } }
    func move(_ i: Int, to c: CLLocationCoordinate2D) { if points.indices.contains(i) { change { points[i] = c } } }
    func reverse() { if points.count > 1 { change { points.reverse() } } }
    func thereAndBack() {
        guard points.count > 1 else { return }
        guard points.count * 2 - 1 <= Self.maxPoints else { status = "Too many points for a way back."; return }
        change { points += points.dropLast().reversed() }
    }
    func loop() { if points.count > 1, points.count < Self.maxPoints { change { points.append(points[0]) } } }
    func clear() { if !points.isEmpty { change { points = [] } } }
    func undo() {
        guard let last = undoStack.popLast() else { return }
        points = last; dirty = true; keep(); compute()
    }
    func set(_ m: Mode) {
        guard m != mode else { return }
        mode = m
        if !points.isEmpty { dirty = true }
        keep(); compute()
    }

    // MARK: routing

    private func compute() {
        routing?.cancel()
        guard points.count > 1 else { track = nil; status = nil; busy = false; return }
        busy = true; status = "Routing…"
        let body: [String: Any] = ["mode": mode.rawValue, "points": points.map { [$0.latitude, $0.longitude] }]
        routing = Task {
            do {
                try await Task.sleep(nanoseconds: 250_000_000)            // two quick taps = one question
                let answer = try JSONDecoder().decode(RouteAnswer.self, from: try await Cloud.shared.send("POST", "/route", body))
                guard !Task.isCancelled else { return }
                track = Track(coords: answer.coords, ascent: answer.ascent_m, length: answer.length_m, surface: answer.surface)
                status = nil; busy = false
            } catch {
                guard !Task.isCancelled else { return }                    // a newer question is on its way
                track = nil; busy = false                                  // the old line no longer fits the points
                status = error.localizedDescription
            }
        }
    }

    // MARK: saved routes

    func loadSaved() async {
        if saved.isEmpty, let old: SavedRoutes = Cloud.shared.saved("/routes") { saved = old.routes }
        do { let r: SavedRoutes = try await Cloud.shared.get("/routes"); saved = r.routes; savedOffline = false } catch { savedOffline = true }
        // the routes themselves too, so one can be opened or shared on the road
        for r in saved.prefix(30) where (Cloud.shared.saved("/routes/\(r.id)") as SavedRoute?) == nil { let _: SavedRoute? = try? await Cloud.shared.get("/routes/\(r.id)") }
    }

    func save() async {
        guard let t = track, canSave else { return }
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { name = title }
        let body: [String: Any] = ["name": title, "mode": mode.rawValue, "points": points.map { [$0.latitude, $0.longitude] },
                                   "track": t.coords.map { c in [c[0] ?? 0, c[1] ?? 0, (c.count > 2 ? c[2] : nil).map { $0 as Any } ?? NSNull()] as [Any] },
                                   "distance_m": t.length, "ascent_m": t.ascent, "unpaved_m": t.surface.unpaved]
        busy = true; defer { busy = false }
        do {
            let data = try await Cloud.shared.send(id == nil ? "POST" : "PUT", id.map { "/routes/\($0)" } ?? "/routes", body)
            struct Answer: Decodable { var id: Int }
            id = try JSONDecoder().decode(Answer.self, from: data).id
            dirty = false; status = nil; keep()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            let _: SavedRoute? = try? await Cloud.shared.get("/routes/\(id ?? 0)")        // refresh the copy on the phone
            await loadSaved()
        } catch { status = "Not saved. \(error.localizedDescription)" }
    }

    private func fetch(_ rid: Int) async throws -> SavedRoute {
        do { return try await Cloud.shared.get("/routes/\(rid)") } catch {
            if let old: SavedRoute = Cloud.shared.saved("/routes/\(rid)") { return old }
            throw error
        }
    }

    func open(_ rid: Int) async {
        do { show(try await fetch(rid)) } catch { status = error.localizedDescription }
    }

    private func show(_ r: SavedRoute) {
        routing?.cancel(); undoStack = []; busy = false; status = nil
        opening = true; name = r.name; opening = false
        id = r.id; mode = Mode(rawValue: r.mode) ?? .road
        points = r.points.compactMap { $0.count == 2 ? CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1]) : nil }
        track = Self.track(r)
        dirty = false; keep(); zoom()
    }

    private static func track(_ r: SavedRoute) -> Track {
        Track(coords: r.track, ascent: r.ascent_m, length: r.distance_m, surface: .init(paved: max(0, r.distance_m - r.unpaved_m), unpaved: r.unpaved_m, unknown: 0))
    }

    func new() {
        routing?.cancel(); undoStack = []; points = []; track = nil; id = nil; status = nil; busy = false
        opening = true; name = ""; opening = false
        dirty = false; keep()
    }

    func delete(_ r: SavedRoutes.Item) async {
        do {
            try await Cloud.shared.send("DELETE", "/routes/\(r.id)")
            saved.removeAll { $0.id == r.id }
            if id == r.id { id = nil; dirty = true; keep() }
        } catch { status = "Not deleted. \(error.localizedDescription)" }
    }

    // MARK: GPX

    func gpx() -> URL? { track.flatMap { Self.file(title, mode, $0) } }
    func gpx(_ item: SavedRoutes.Item) async -> URL? {
        guard let r = try? await fetch(item.id) else { status = "Could not load the route."; return nil }
        return Self.file(r.name, Mode(rawValue: r.mode) ?? .road, Self.track(r))
    }

    /// GPX 1.1 track with heights: what OneLapFit, Garmin Connect and other planners import
    private static func file(_ name: String, _ mode: Mode, _ t: Track) -> URL? {
        var safe = name
        for (a, b) in [("&", "&amp;"), ("<", "&lt;"), (">", "&gt;")] { safe = safe.replacingOccurrences(of: a, with: b) }
        let points = zip(t.line, t.coords).map { c, raw in
            String(format: "      <trkpt lat=\"%.6f\" lon=\"%.6f\">", locale: Locale(identifier: "en_US_POSIX"), c.latitude, c.longitude)
                + ((raw.count > 2 ? raw[2] : nil).map { "<ele>\($0)</ele>" } ?? "") + "</trkpt>"
        }.joined(separator: "\n")
        let kind = mode == .run ? "running" : mode == .hike ? "hiking" : "cycling"
        let text = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="kenjiro" xmlns="http://www.topografix.com/GPX/1/1">
          <metadata><name>\(safe)</name></metadata>
          <trk>
            <name>\(safe)</name>
            <type>\(kind)</type>
            <trkseg>
        \(points)
            </trkseg>
          </trk>
        </gpx>

        """
        let letters = name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
        let stem = String(letters).split(separator: "-").joined(separator: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent((stem.isEmpty ? "route" : stem) + ".gpx")
        do { try Data(text.utf8).write(to: url, options: .atomic); return url } catch { return nil }
    }
}
