import MapKit
import SwiftUI

/// One activity: a route with its charts, or a gym session with every set. The arrows page through the same sport.
struct ActivityView: View {
    @State private var path: String
    @StateObject private var data = Loader<ActivityData>()
    @AppStorage("map.style") private var style = MapStyle.night.rawValue
    @State private var trace = Trace()
    @State private var selected: Int?
    @State private var cursor: CLLocationCoordinate2D?

    init(start: String) { _path = State(initialValue: start) }

    /// Everything the charts and the map need, worked out once per activity
    private struct Trace {
        var line: [CLLocationCoordinate2D] = []
        var places: [CLLocationCoordinate2D?] = []          // per recorded point
        var metrics: [Metric] = []
        var x: [Double] = []
        var unit = "km"
        var profile: Profile?

        init() {}
        init(polyline: String?, streams s: Streams?, onFoot: Bool) {
            if let lat = s?.lat, let lng = s?.lng {
                places = zip(lat, lng).map { a, b in a.flatMap { a in b.map { CLLocationCoordinate2D(latitude: a, longitude: $0) } } }
                line = places.compactMap { $0 }
            }
            if line.count < 2, let p = polyline { line = HeatRoute.decode(p) }
            guard let s = s else { return }
            metrics = Metric.all(s, onFoot: onFoot)
            let far = (s.d?.last ?? nil) ?? 0
            if far > 100, let d = s.d { x = Trace.steady(d).map { $0 / 1000 } } else if let t = s.t { x = Trace.steady(t).map { $0 / 60 }; unit = "min" }
            if let alt = s.alt, let d = s.d {
                profile = Profile(zip(alt, d).enumerated().compactMap { i, v in
                    guard let e = v.0, let d = v.1 else { return nil }
                    let c = places.indices.contains(i) ? places[i] : nil
                    return Profile.Point(d: d, e: e, lat: c?.latitude, lng: c?.longitude)
                })
            }
        }
        private static func steady(_ v: [Double?]) -> [Double] { var last = 0.0; return v.map { last = max(last, $0 ?? last); return last } }
    }

    var body: some View {
        Page(offline: data.offline) {
            if let a = data.value {
                header(a)
                if a.kind == "gym" { GymDetail(a: a) } else { route(a) }
            } else { Waiting(error: data.error) { await load() } }
        }
        .task(id: path) { await load() }
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                arrow("chevron.left", data.value?.prev, "Previous")
                arrow("chevron.right", data.value?.next, "Next")
            }
        }
    }

    private func arrow(_ icon: String, _ id: Int?, _ word: String) -> some View {
        Button { if let id = id { path = "/activity/\(id)" } } label: { Image(systemName: icon) }
            .disabled(id == nil).accessibilityLabel("\(word) \(data.value?.kind == "gym" ? "workout" : (data.value?.group ?? "activity"))")
    }

    private func load() async {
        let path = path
        selected = nil; cursor = nil
        if let old: ActivityData = Cloud.shared.saved(path) { trace = Trace(polyline: old.polyline, streams: old.streams, onFoot: old.on_foot ?? false) }
        await data.load(path)
        guard path == self.path, let a = data.value, a.kind != "gym" else { return }
        trace = Trace(polyline: a.polyline, streams: a.streams, onFoot: a.on_foot ?? false)
        guard a.streams?.t == nil, a.polyline != nil, let id = a.id else { return }
        // only a drawn line, no recording: heights along it from the terrain model
        let terrain: Streams? = try? await Cloud.shared.get("/activity/\(id)/profile")
        if path == self.path, let t = terrain, t.alt != nil {
            var new = Trace(polyline: nil, streams: t, onFoot: a.on_foot ?? false)
            if let p = a.polyline { new.line = HeatRoute.decode(p) }
            trace = new
        }
    }

    private func header(_ a: ActivityData) -> some View {
        HStack(alignment: .top, spacing: 14) {
            SportBadge(group: a.group, size: 46)
            VStack(alignment: .leading, spacing: 3) {
                Text(a.name).font(Typo.serif(25)).foregroundStyle(Ink.navy).fixedSize(horizontal: false, vertical: true)
                Text("\(a.weekday) \(Day.full(a.start)) · \(Day.time(a.start))" + (a.place.map { " · \($0)" } ?? "")).font(.subheadline).foregroundStyle(Ink.muted)
            }
        }
    }

    @ViewBuilder private func route(_ a: ActivityData) -> some View {
        Card { StatGrid(stats: a.headline) }
        if let first = trace.line.first, let last = trace.line.last, let whole = HeatRoute(trace.line) {
            MapCanvas(style: MapStyle(rawValue: style) ?? .night, line: trace.line,
                      dots: [MapDot(coordinate: first, kind: .start), MapDot(coordinate: last, kind: .finish)],
                      cursor: cursor ?? selected.flatMap { trace.places.indices.contains($0) ? trace.places[$0] : nil }, fit: MapFit(whole.rect, insets: UIEdgeInsets(top: 28, left: 28, bottom: 64, right: 28)))
                .frame(height: 330)
                .clipShape(RoundedRectangle(cornerRadius: 2))
                .overlay(RoundedRectangle(cornerRadius: 2).stroke(Ink.rule, lineWidth: 1))
                .overlay(alignment: .bottomTrailing) { Segmented(options: MapStyle.allCases.map { ($0.rawValue, $0.label) }, selection: $style).padding(10) }
        }
        if !trace.metrics.isEmpty { MetricCharts(metrics: trace.metrics, x: trace.x, unit: trace.unit, selected: $selected) }
        if let p = trace.profile {
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        Caps("Elevation"); Spacer()
                        Text("\(Int(p.lowest.rounded()))–\(Int(p.highest.rounded())) m").font(.system(size: 15, weight: .semibold)).foregroundStyle(Ink.navy)
                    }
                    ElevationProfile(profile: p) { q in cursor = q.flatMap { q in q.lat.flatMap { a in q.lng.map { CLLocationCoordinate2D(latitude: a, longitude: $0) } } } }
                }
            }
        }
        if trace.line.isEmpty && trace.metrics.isEmpty {
            Text("No recorded data for this activity (indoor or manual entry).").font(.subheadline).foregroundStyle(Ink.muted)
        }
    }
}

/// A finished gym workout: numbers, body map, every set
struct GymDetail: View {
    let a: ActivityData
    var body: some View {
        Card { StatGrid(stats: a.headline) }
        if let m = a.muscles, !m.isEmpty { Card { BodyMap(muscles: m).frame(maxWidth: 300).frame(maxWidth: .infinity) } }
        ForEach(Array((a.exercises ?? []).enumerated()), id: \.offset) { _, e in
            NavigationLink(value: Screen.exercise(e.name)) {
                Card {
                    VStack(alignment: .leading, spacing: 9) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(e.name).font(Typo.serif(19)).foregroundStyle(Ink.vermilion).multilineTextAlignment(.leading)
                            Text((e.muscles + (e.volume > 0 ? ["\(grouped(e.volume)) kg"] : [])).joined(separator: " · ")).font(.caption).foregroundStyle(Ink.muted)
                        }
                        ForEach(Array(e.sets.enumerated()), id: \.offset) { _, s in
                            HStack(spacing: 0) {
                                Text(s.label).font(.system(size: 14, weight: .bold)).foregroundStyle(s.kind == "W" ? Ink.gold : s.kind == "N" ? Ink.navy : Ink.vermilion).frame(width: 34, alignment: .leading)
                                Text(s.weight.map { "\(fmt($0)) kg" } ?? "–").frame(maxWidth: .infinity, alignment: .leading)
                                Text(s.reps.map { "\(fmt($0)) reps" } ?? "–").frame(maxWidth: .infinity, alignment: .leading)
                                if let x = s.extra { Text(x).foregroundStyle(Ink.muted) }
                            }
                            .font(.system(size: 15)).monospacedDigit().foregroundStyle(Ink.navy).opacity(s.kind == "W" ? 0.55 : 1)
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }
}
