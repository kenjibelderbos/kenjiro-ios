import SwiftUI
import UIKit

// The lines under an activity and the elevation profile, drawn by hand: one crosshair runs through all of them.

/// Finger over a chart. Sideways = move the crosshair; up and down still scrolls the page.
struct Scrubber: UIViewRepresentable {
    let onMove: (CGFloat) -> Void          // x within the chart
    let onEnd: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .clear
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pan(_:)))
        pan.delegate = context.coordinator
        v.addGestureRecognizer(pan)
        v.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:))))
        return v
    }
    func updateUIView(_ v: UIView, context: Context) { context.coordinator.parent = self }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: Scrubber?
        @objc func pan(_ g: UIPanGestureRecognizer) {
            switch g.state {
            case .began, .changed: parent?.onMove(g.location(in: g.view).x)
            default: parent?.onEnd()
            }
        }
        @objc func tap(_ g: UITapGestureRecognizer) { parent?.onMove(g.location(in: g.view).x) }        // stays until the next touch
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer else { return true }
            let v = pan.velocity(in: g.view)
            return abs(v.x) > abs(v.y)
        }
    }
}

/// One measured value along the way
struct Metric: Identifiable {
    let id: String
    let unit: String
    let values: [Double?]
    let lowIsTop: Bool                     // pace: faster is higher
    let format: (Double) -> String
    let low: Double, high: Double, average: Double

    init?(_ id: String, unit: String, _ values: [Double?]?, lowIsTop: Bool = false, format: @escaping (Double) -> String) {
        let known = (values ?? []).compactMap { $0 }
        guard let values = values, let lo = known.min(), let hi = known.max() else { return nil }
        let pad = hi - lo < 1e-6 ? 1 : (hi - lo) * 0.08
        self.id = id; self.unit = unit; self.values = values; self.lowIsTop = lowIsTop; self.format = format
        low = lo - pad; high = hi + pad
        average = known.reduce(0, +) / Double(known.count)
    }

    /// 0 = top of the chart, 1 = bottom
    func height(_ v: Double) -> CGFloat { let f = CGFloat((v - low) / (high - low)); return lowIsTop ? f : 1 - f }

    /// The charts of an activity, in the order of the site
    static func all(_ s: Streams, onFoot: Bool) -> [Metric] {
        let whole: (Double) -> String = { String(Int($0.rounded())) }
        let speed = onFoot
            ? Metric("Pace", unit: "/km", s.speed?.map { v in v.flatMap { $0 > 0.5 ? min(15, 1000 / 60 / $0) : nil } }, lowIsTop: true) { mmss(Int(($0 * 60).rounded())) }
            : Metric("Speed", unit: "km/h", s.speed?.map { $0.map { $0 * 3.6 } }) { String(format: "%.1f", $0) }
        return [speed,
                Metric("Heart rate", unit: "bpm", s.hr, format: whole),
                Metric("Power", unit: "W", s.power, format: whole),
                Metric("Cadence", unit: onFoot ? "spm" : "rpm", s.cad?.map { $0.map { $0 * (onFoot ? 2 : 1) } }, format: whole)].compactMap { $0 }
    }
}

struct MetricCharts: View {
    let metrics: [Metric]
    let x: [Double]                        // km, or minutes when nothing was measured in distance
    let unit: String
    @Binding var selected: Int?
    private static let left: CGFloat = 40

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(metrics) { m in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline) { Caps(m.id); Spacer(); reading(m) }
                        ZStack {
                            MetricLine(metric: m, x: x, left: Self.left).equatable()
                            crosshair(m)
                            GeometryReader { g in
                                Scrubber(onMove: { px in selected = index(px, width: g.size.width) }, onEnd: { selected = nil })
                            }
                        }
                        .frame(height: 92)
                    }
                }
                axis
            }
        }
    }

    private func reading(_ m: Metric) -> some View {
        var value = m.format(m.average), after = " \(m.unit) avg"
        if let i = selected, x.indices.contains(i) {
            value = m.values.indices.contains(i) ? m.values[i].map(m.format) ?? "–" : "–"
            after = " \(m.unit) · \(String(format: "%.1f", x[i])) \(unit)"
        }
        return (Text(value).font(.system(size: 15, weight: .semibold)) + Text(after).font(.caption).foregroundColor(Ink.muted))
            .foregroundColor(Ink.navy).monospacedDigit()
    }

    private func index(_ px: CGFloat, width: CGFloat) -> Int? {
        guard let a = x.first, let b = x.last, b > a, width > Self.left else { return nil }
        let at = a + Double((px - Self.left) / (width - Self.left)) * (b - a)
        var lo = 0, hi = x.count - 1
        while hi - lo > 1 { let mid = (lo + hi) / 2; if x[mid] < at { lo = mid } else { hi = mid } }
        return abs(x[lo] - at) < abs(x[hi] - at) ? lo : hi
    }

    private func crosshair(_ m: Metric) -> some View {
        GeometryReader { g in
            if let i = selected, x.indices.contains(i), let a = x.first, let b = x.last, b > a {
                let px = Self.left + CGFloat((x[i] - a) / (b - a)) * (g.size.width - Self.left)
                Rectangle().fill(Ink.navy.opacity(0.5)).frame(width: 1).offset(x: px)
                if m.values.indices.contains(i), let v = m.values[i] {
                    Circle().fill(Ink.vermilion).overlay(Circle().stroke(Ink.paperHi, lineWidth: 2)).frame(width: 10, height: 10)
                        .position(x: px, y: m.height(v) * g.size.height)
                }
            }
        }
    }

    private var axis: some View {
        HStack(spacing: 0) {
            let a = x.first ?? 0, b = x.last ?? 0
            ForEach(0..<5, id: \.self) { k in
                Text(String(format: b - a < 10 ? "%.1f" : "%.0f", a + (b - a) * Double(k) / 4) + (k == 4 ? " \(unit)" : ""))
                if k < 4 { Spacer(minLength: 0) }
            }
        }
        .font(.system(size: 10)).foregroundStyle(Ink.muted).padding(.leading, Self.left).padding(.top, -12)
    }
}

/// The line itself: redrawn only for other data, not while the crosshair moves
private struct MetricLine: View, Equatable {
    let metric: Metric
    let x: [Double]
    let left: CGFloat
    static func == (a: MetricLine, b: MetricLine) -> Bool {
        a.metric.id == b.metric.id && a.x.count == b.x.count && a.metric.average == b.metric.average && a.metric.low == b.metric.low && a.metric.high == b.metric.high
    }
    var body: some View {
        Canvas { ctx, size in
            for f in [0.08, 0.5, 0.92] as [CGFloat] {
                let y = f * size.height
                var grid = Path(); grid.move(to: CGPoint(x: left, y: y)); grid.addLine(to: CGPoint(x: size.width, y: y))
                ctx.stroke(grid, with: .color(Ink.rule), lineWidth: 1)
                let v = metric.low + (metric.high - metric.low) * Double(metric.lowIsTop ? f : 1 - f)
                ctx.draw(Text(metric.format(v)).font(.system(size: 10)).foregroundColor(Ink.muted), at: CGPoint(x: left - 7, y: y), anchor: .trailing)
            }
            guard let a = x.first, let b = x.last, b > a else { return }
            var path = Path(), open = false
            for (i, v) in metric.values.enumerated() where i < x.count {
                guard let v = v else { open = false; continue }
                let p = CGPoint(x: left + CGFloat((x[i] - a) / (b - a)) * (size.width - left), y: metric.height(v) * size.height)
                if open { path.addLine(to: p) } else { path.move(to: p); open = true }
            }
            ctx.stroke(path, with: .color(Ink.vermilion), style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
        }
    }
}

// MARK: - elevation, coloured by gradient (same smoothing, sections and colours as static/profile.js)

struct Profile: Equatable {
    struct Point: Equatable { var d: Double; var e: Double; var lat: Double?; var lng: Double? }
    let points: [Point]                    // as recorded or routed
    let smooth: [Point]                    // every 50 m, noise taken out
    let low: Double, high: Double, total: Double
    let lowest: Double, highest: Double
    static let colors = [Color(hex: 0x8fa77a), Ink.gold, Color(hex: 0xd9822b), Ink.vermilion, Ink.sumi]
    static let names = ["< 3 %", "3–6 %", "6–9 %", "9–12 %", "12 %+"]
    static func color(_ gradient: Double) -> Color { colors[gradient < 3 ? 0 : gradient < 6 ? 1 : gradient < 9 ? 2 : gradient < 12 ? 3 : 4] }

    init?(_ raw: [Point]) {
        guard raw.count > 1, let last = raw.last, last.d >= 100 else { return nil }
        points = raw; total = last.d
        let step = total > 4000 ? 50.0 : 20.0
        var even: [Point] = [], j = 0, d = 0.0
        while d <= total {
            while j < raw.count - 2 && raw[j + 1].d < d { j += 1 }
            let a = raw[j], b = raw[j + 1], t = b.d > a.d ? min(1, max(0, (d - a.d) / (b.d - a.d))) : 0
            even.append(Point(d: d, e: a.e + (b.e - a.e) * t))
            d += step
        }
        smooth = even.indices.map { i in
            let w = even[max(0, i - 2)...min(even.count - 1, i + 2)]
            return Point(d: even[i].d, e: w.reduce(0) { $0 + $1.e } / Double(w.count))
        }
        var lo = smooth.map(\.e).min() ?? 0, hi = smooth.map(\.e).max() ?? 0
        if hi - lo < 40 { let mid = (hi + lo) / 2; lo = mid - 20; hi = mid + 20 }        // a flat ride must look flat
        low = (lo / 10).rounded(.down) * 10; high = (hi / 10).rounded(.up) * 10
        lowest = raw.map(\.e).min() ?? 0; highest = raw.map(\.e).max() ?? 0
    }

    /// The recorded point nearest to `d` metres, and the gradient over about 150 m either side
    func at(_ d: Double) -> (point: Point, gradient: Double) {
        let i = points.firstIndex { $0.d >= d } ?? points.count - 1
        var a = i, b = i
        while a > 0 && points[i].d - points[a].d < 150 { a -= 1 }
        while b < points.count - 1 && points[b].d - points[i].d < 150 { b += 1 }
        let run = points[b].d - points[a].d
        return (points[i], run > 0 ? 100 * (points[b].e - points[a].e) / run : 0)
    }
}

struct ElevationProfile: View {
    let profile: Profile
    var onMove: (Profile.Point?) -> Void = { _ in }
    @State private var finger: CGFloat?
    fileprivate static let left: CGFloat = 34, bottom: CGFloat = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                ProfileDrawing(profile: profile).equatable()
                GeometryReader { g in
                    let wide = g.size.width - Self.left
                    if let px = finger {
                        let r = profile.at(Double((px - Self.left) / wide) * profile.total)
                        Rectangle().fill(Ink.navy).frame(width: 1, height: g.size.height - Self.bottom).offset(x: px)
                        Text(String(format: "%.1f km · %.0f m · %.1f %%", r.point.d / 1000, r.point.e, r.gradient))
                            .font(.system(size: 12, weight: .semibold)).monospacedDigit().foregroundStyle(Ink.navy)
                            .padding(.horizontal, 7).padding(.vertical, 4).background(Ink.paperHi.opacity(0.92), in: RoundedRectangle(cornerRadius: 2))
                            .fixedSize().offset(x: min(max(Self.left, px - 75), g.size.width - 158), y: 0)
                    }
                    Scrubber(onMove: { x in
                        let px = min(max(Self.left, x), g.size.width)
                        finger = px
                        onMove(profile.at(Double((px - Self.left) / wide) * profile.total).point)
                    }, onEnd: { finger = nil; onMove(nil) })
                }
            }
            .frame(height: 160)
            HStack(spacing: 10) {
                ForEach(0..<5, id: \.self) { i in
                    HStack(spacing: 4) { Rectangle().fill(Profile.colors[i]).frame(width: 9, height: 9); Text(Profile.names[i]).font(.system(size: 10)).foregroundStyle(Ink.muted) }
                }
            }
            .lineLimit(1).minimumScaleFactor(0.7)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Elevation from \(Int(profile.lowest)) to \(Int(profile.highest)) metres")
    }
}

private struct ProfileDrawing: View, Equatable {
    let profile: Profile
    static func == (a: ProfileDrawing, b: ProfileDrawing) -> Bool { a.profile.total == b.profile.total && a.profile.points.count == b.profile.points.count && a.profile.smooth == b.profile.smooth }
    var body: some View {
        Canvas { ctx, size in
            let p = profile, s = p.smooth, left = ElevationProfile.left, floor = size.height - ElevationProfile.bottom, top: CGFloat = 8
            func x(_ d: Double) -> CGFloat { left + (size.width - left) * CGFloat(d / p.total) }
            func y(_ e: Double) -> CGFloat { top + (floor - top) * CGFloat(1 - (e - p.low) / (p.high - p.low)) }
            // sections of 250 m (short routes) to 1 km (long ones), coloured by their average gradient
            let length = p.total > 60_000 ? 1000.0 : p.total > 15_000 ? 500 : 250
            let step = s.count > 1 ? s[1].d - s[0].d : 50, n = max(1, Int((length / step).rounded()))
            var a = 0
            while a < s.count - 1 {
                let b = min(s.count - 1, a + n)
                let color = Profile.color(100 * (s[b].e - s[a].e) / max(1, s[b].d - s[a].d))
                var area = Path()
                area.move(to: CGPoint(x: x(s[a].d), y: floor))
                for i in a...b { area.addLine(to: CGPoint(x: x(s[i].d), y: y(s[i].e))) }
                area.addLine(to: CGPoint(x: x(s[b].d), y: floor)); area.closeSubpath()
                ctx.fill(area, with: .color(color)); ctx.stroke(area, with: .color(color), lineWidth: 0.8)
                a = b
            }
            var line = Path()
            for (i, q) in s.enumerated() { let pt = CGPoint(x: x(q.d), y: y(q.e)); if i == 0 { line.move(to: pt) } else { line.addLine(to: pt) } }
            ctx.stroke(line, with: .color(Ink.navy), lineWidth: 1.5)
            func tick(_ t: String, _ at: CGPoint, _ anchor: UnitPoint) { ctx.draw(Text(t).font(.system(size: 10)).foregroundColor(Ink.muted), at: at, anchor: anchor) }
            for e in [p.low, (p.low + p.high) / 2, p.high] { tick(String(Int(e.rounded())), CGPoint(x: left - 6, y: y(e)), .trailing) }
            let km = p.total / 1000, every = [1.0, 2, 5, 10, 20, 25, 50].first { km / $0 <= 7 } ?? 100
            var k = 0.0
            while k <= km { if x(k * 1000) < size.width - 26 { tick(String(Int(k)), CGPoint(x: x(k * 1000), y: size.height - 6), .center) }; k += every }
            tick("km", CGPoint(x: size.width, y: size.height - 6), .trailing)
        }
    }
}
