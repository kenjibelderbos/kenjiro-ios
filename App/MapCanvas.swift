import MapKit
import SwiftUI

/// What the map should show. A new `rect` moves the camera; the same one leaves the map where you put it.
struct MapFit: Equatable {
    let rect: MKMapRect
    let insets: UIEdgeInsets
    let ticket: Int                    // another ticket = go there again
    init(_ rect: MKMapRect, padding: CGFloat = 28, insets: UIEdgeInsets? = nil, ticket: Int = 0) {
        self.rect = rect; self.ticket = ticket
        self.insets = insets ?? UIEdgeInsets(top: padding, left: padding, bottom: padding, right: padding)
    }
    static func == (a: MapFit, b: MapFit) -> Bool { MKMapRectEqualToRect(a.rect, b.rect) && a.ticket == b.ticket }
}

/// A dot on the map: start, finish, a point of a planned route, or the place under your finger in a chart
struct MapDot: Equatable {
    enum Kind: Equatable { case start, finish, via }
    var coordinate: CLLocationCoordinate2D
    var kind: Kind
    var movable = false
    static func == (a: MapDot, b: MapDot) -> Bool {
        a.coordinate.latitude == b.coordinate.latitude && a.coordinate.longitude == b.coordinate.longitude && a.kind == b.kind && a.movable == b.movable
    }
}

/// Apple's map with our layers on it, for every screen that shows one
struct MapCanvas: UIViewRepresentable {
    var style: MapStyle = .night
    var heat: [HeatRoute] = []
    var heatWidth: CGFloat = 2
    var heatAlpha: CGFloat = 1
    var popular: String?
    var threeD = false
    var line: [CLLocationCoordinate2D] = []
    var dots: [MapDot] = []
    var cursor: CLLocationCoordinate2D?
    var fit: MapFit?
    var interactive = true
    var insets = UIEdgeInsets.zero                         // what our own controls cover: keeps Apple's logo and compass free
    var onTap: ((CLLocationCoordinate2D, Bool) -> Void)?   // place, and whether it was on the line
    var onDotTap: ((Int) -> Void)?
    var onDotMove: ((Int, CLLocationCoordinate2D) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> CanvasMapView {
        let map = CanvasMapView()
        map.delegate = context.coordinator
        map.isRotateEnabled = interactive; map.isScrollEnabled = interactive; map.isZoomEnabled = interactive; map.isPitchEnabled = interactive
        map.isUserInteractionEnabled = interactive
        map.showsCompass = interactive
        context.coordinator.map = map
        map.onTilt = { [weak c = context.coordinator] in c?.redrawDots() }
        if interactive && onTap != nil { context.coordinator.addTap() }
        return map
    }

    func updateUIView(_ map: CanvasMapView, context: Context) { context.coordinator.show(self) }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        weak var map: CanvasMapView?
        private var now: MapCanvas?
        private var heat: HeatOverlay?, veil: VeilOverlay?, popular: PopularTiles?
        private var casing: MKPolyline?, line: MKPolyline?
        private var dots: [DotAnnotation] = [], cursor: DotAnnotation?

        func show(_ new: MapCanvas) {
            guard let map = map else { return }
            let old = now
            now = new
            if map.layoutMargins != new.insets { map.layoutMargins = new.insets }
            if old?.style != new.style || old?.threeD != new.threeD { base(new, turned: old?.threeD ?? false != new.threeD, first: old == nil) }
            let restyled = old?.style != new.style
            if restyled || old?.popular != new.popular || !same(old?.heat, new.heat) || old?.heatWidth != new.heatWidth || old?.heatAlpha != new.heatAlpha { layers(new) }
            if restyled || !same(old?.line, new.line) { drawLine(new.line) }
            if old?.dots != new.dots { drawDots(new.dots) }
            moveCursor(new.cursor)
            if let f = new.fit, f != old?.fit { map.go(f, animated: old?.fit != nil) }
        }

        // cheap comparisons: these arrays only change as a whole
        private func same(_ a: [HeatRoute]?, _ b: [HeatRoute]) -> Bool {
            guard let a = a, a.count == b.count else { return false }
            guard let x = a.first, let y = b.first, let p = a.last, let q = b.last else { return true }
            return x.points.count == y.points.count && MKMapRectEqualToRect(x.rect, y.rect) && p.points.count == q.points.count && MKMapRectEqualToRect(p.rect, q.rect)
        }
        private func same(_ a: [CLLocationCoordinate2D]?, _ b: [CLLocationCoordinate2D]) -> Bool {
            guard let a = a, a.count == b.count else { return false }
            return zip(a, b).allSatisfy { $0.latitude == $1.latitude && $0.longitude == $1.longitude }
        }

        // MARK: Night / Map / Satellite, flat or 3D

        private func base(_ c: MapCanvas, turned: Bool, first: Bool) {
            guard let map = map else { return }
            let elevation: MKMapConfiguration.ElevationStyle = c.threeD ? .realistic : .flat
            map.overrideUserInterfaceStyle = c.style == .map ? .light : .dark
            if c.style == .satellite {
                map.preferredConfiguration = MKHybridMapConfiguration(elevationStyle: elevation)
            } else {
                let m = MKStandardMapConfiguration(elevationStyle: elevation, emphasisStyle: c.style == .night ? .muted : .default)
                m.pointOfInterestFilter = .excludingAll
                map.preferredConfiguration = m
            }
            map.tilted = c.threeD
            guard turned, !first else { return }          // the first view is set by `fit`, tilted when needed
            let cam = MKMapCamera(lookingAtCenter: map.centerCoordinate, fromDistance: c.threeD ? min(map.camera.centerCoordinateDistance, 24_000) : map.camera.centerCoordinateDistance,
                                  pitch: c.threeD ? 65 : 0, heading: c.threeD ? (map.camera.heading == 0 ? 340 : map.camera.heading) : 0)
            map.setCamera(cam, animated: true)
            if c.threeD { Task { [weak self] in try? await Task.sleep(nanoseconds: 800_000_000); self?.redrawDots() } }
        }

        // MARK: heat, popular (below it) and the veil (below both); Apple's labels stay on top

        private func layers(_ c: MapCanvas) {
            guard let map = map else { return }
            map.removeOverlays([heat, veil, popular].compactMap { $0 as MKOverlay? })
            heat = nil; veil = nil; popular = nil
            if c.style == .night || (c.style == .satellite && (!c.heat.isEmpty || c.popular != nil)) {
                let v = VeilOverlay(grey: c.style == .night); veil = v; map.insertOverlay(v, at: 0, level: .aboveRoads)
            }
            if let sport = c.popular { let p = PopularTiles.make(sport); popular = p; map.addOverlay(p, level: .aboveRoads) }
            if !c.heat.isEmpty { let h = HeatOverlay(routes: c.heat, style: c.style, width: c.heatWidth); heat = h; map.addOverlay(h, level: .aboveRoads) }
        }

        private func drawLine(_ points: [CLLocationCoordinate2D]) {
            guard let map = map else { return }
            map.removeOverlays([casing, line].compactMap { $0 as MKOverlay? })
            casing = nil; line = nil
            guard points.count > 1 else { return }
            let a = MKPolyline(coordinates: points, count: points.count), b = MKPolyline(coordinates: points, count: points.count)
            casing = a; line = b
            map.addOverlays([a, b], level: .aboveLabels)
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let h = overlay as? HeatOverlay { let r = HeatRenderer(h); r.alpha = now?.heatAlpha ?? 1; return r }
            if let v = overlay as? VeilOverlay { return VeilRenderer(v) }
            if let p = overlay as? PopularTiles { let r = MKTileOverlayRenderer(tileOverlay: p); r.alpha = 0.75; return r }
            if let l = overlay as? MKPolyline {
                let r = MKPolylineRenderer(polyline: l), top = l === line
                r.strokeColor = UIColor(top ? Ink.vermilion : Ink.paperHi)
                r.lineWidth = top ? 4.5 : 8
                r.lineCap = .round; r.lineJoin = .round
                return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        // MARK: dots

        private func drawDots(_ new: [MapDot]) {
            guard let map = map else { return }
            map.removeAnnotations(dots)
            dots = new.enumerated().map { DotAnnotation($0.element.coordinate, kind: $0.element.kind, index: $0.offset, movable: $0.element.movable) }
            map.addAnnotations(dots)
        }

        /// Tilting the camera can drop the dots from the map: put them back
        func redrawDots() { if let c = now, !c.dots.isEmpty { drawDots(c.dots) } }

        private func moveCursor(_ place: CLLocationCoordinate2D?) {
            guard let map = map else { return }
            guard let place = place else {
                if let c = cursor { map.removeAnnotation(c); cursor = nil }
                return
            }
            if let c = cursor { c.coordinate = place } else {
                let c = DotAnnotation(place, kind: nil, index: -1, movable: false)
                cursor = c; map.addAnnotation(c)
            }
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let dot = annotation as? DotAnnotation else { return nil }
            let view = DotView(annotation: dot, reuseIdentifier: nil)
            view.show(dot)
            if dot.movable {
                let press = UILongPressGestureRecognizer(target: self, action: #selector(pressed(_:)))
                press.minimumPressDuration = 0            // starts at once, so the map does not move along with the dot
                view.addGestureRecognizer(press)
            }
            return view
        }

        private var pressStart = CGPoint.zero, dragging = false

        /// One gesture for both: let go where you pressed = tap, move = drag
        @objc private func pressed(_ g: UILongPressGestureRecognizer) {
            guard let map = map, let view = g.view as? DotView, let dot = view.annotation as? DotAnnotation else { return }
            let at = g.location(in: map)
            switch g.state {
            case .began: pressStart = at; dragging = false
            case .changed:
                if !dragging && hypot(at.x - pressStart.x, at.y - pressStart.y) > 8 { dragging = true; UIImpactFeedbackGenerator(style: .light).impactOccurred() }
                if dragging { dot.coordinate = map.convert(at, toCoordinateFrom: map) }
            case .ended:
                if dragging { now?.onDotMove?(dot.index, dot.coordinate) } else { now?.onDotTap?(dot.index) }
            default:
                if let c = now?.dots, c.indices.contains(dot.index) { dot.coordinate = c[dot.index].coordinate }
            }
        }

        // MARK: tap on the map

        func addTap() {
            guard let map = map else { return }
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
            let double = UITapGestureRecognizer(target: nil, action: nil)       // a double tap zooms, it does not add a point
            double.numberOfTapsRequired = 2
            for g in [tap, double] { g.delegate = self; map.addGestureRecognizer(g) }
            tap.require(toFail: double)
        }

        @objc private func tapped(_ g: UITapGestureRecognizer) {
            guard let map = map, let c = now else { return }
            let at = g.location(in: map)
            c.onTap?(map.convert(at, toCoordinateFrom: map), onLine(at, c.line))
        }

        private func onLine(_ at: CGPoint, _ line: [CLLocationCoordinate2D]) -> Bool {
            guard let map = map, line.count > 1 else { return false }
            var a = map.convert(line[0], toPointTo: map)
            for c in line.dropFirst() {
                let b = map.convert(c, toPointTo: map)
                let dx = b.x - a.x, dy = b.y - a.y, len = dx * dx + dy * dy
                let t = len > 0 ? max(0, min(1, ((at.x - a.x) * dx + (at.y - a.y) * dy) / len)) : 0
                if hypot(at.x - a.x - t * dx, at.y - a.y - t * dy) < 14 { return true }
                a = b
            }
            return false
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var v = touch.view
            while let x = v { if x is MKAnnotationView { return false }; v = x.superview }       // dots handle their own touches
            return true
        }
    }
}

/// Moving the camera only works once the map has a size
final class CanvasMapView: MKMapView {
    private var waiting: MapFit?
    var onTilt: (() -> Void)?
    var tilted = false                     // 3D: fitting a rect always gives a flat camera, so tilt it again afterwards
    func go(_ f: MapFit, animated: Bool) {
        guard bounds.width > 1, bounds.height > 1 else { waiting = f; return }
        setVisibleMapRect(f.rect, edgePadding: f.insets, animated: animated && window != nil && !tilted)
        guard tilted else { return }
        DispatchQueue.main.async { [weak self] in               // after this layout pass, else the dots stay behind
            guard let self = self, self.tilted else { return }
            self.setCamera(MKMapCamera(lookingAtCenter: self.centerCoordinate, fromDistance: self.camera.centerCoordinateDistance, pitch: 60, heading: 340), animated: false)
            self.onTilt?()
        }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        if let f = waiting, bounds.width > 1, bounds.height > 1 { waiting = nil; go(f, animated: false) }
    }
}

final class DotAnnotation: NSObject, MKAnnotation {
    @objc dynamic var coordinate: CLLocationCoordinate2D
    let kind: MapDot.Kind?, index: Int, movable: Bool
    init(_ c: CLLocationCoordinate2D, kind: MapDot.Kind?, index: Int, movable: Bool) { coordinate = c; self.kind = kind; self.index = index; self.movable = movable }
}

final class DotView: MKAnnotationView {
    private let face = UILabel()

    func show(_ d: DotAnnotation) {
        let size: CGFloat = d.kind == nil ? 16 : d.movable ? (d.kind == .via ? 20 : 28) : 15
        let box: CGFloat = d.movable ? 44 : size               // big enough for a finger
        frame = CGRect(x: 0, y: 0, width: box, height: box)
        backgroundColor = .clear
        canShowCallout = false; displayPriority = .required; collisionMode = .none
        zPriority = d.kind == nil ? .max : .defaultUnselected
        face.frame = CGRect(x: (box - size) / 2, y: (box - size) / 2, width: size, height: size)
        face.layer.cornerRadius = size / 2; face.layer.masksToBounds = true; face.layer.borderWidth = 2
        face.textAlignment = .center; face.font = .systemFont(ofSize: 13, weight: .bold)
        let fill = d.kind == .start ? Ink.paperHi : d.kind == .finish ? Ink.vermilion : d.kind == .via ? Ink.paperHi : Ink.navy
        face.backgroundColor = UIColor(fill)
        face.layer.borderColor = UIColor(d.kind == .start || d.kind == .via ? Ink.navy : Ink.paperHi).cgColor
        face.textColor = UIColor(d.kind == .finish ? Ink.paperHi : Ink.navy)
        face.text = d.movable ? (d.kind == .start ? "S" : d.kind == .finish ? "F" : nil) : nil
        if face.superview == nil { addSubview(face) }
        isAccessibilityElement = d.kind != nil
        accessibilityLabel = d.kind == .start ? "Start" : d.kind == .finish ? "Finish" : "Point \(d.index + 1)"
    }
}
