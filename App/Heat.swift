import MapKit

// Density heatmap on Apple's map, same method as the site's static/heat.js: every route is stroked additively, so a
// pixel's value = how many routes passed over it. That count picks the colour (log scale): once is faint, often glows.

/// One recorded route in map coordinates
struct HeatRoute {
    let points: [MKMapPoint]
    let rect: MKMapRect
    var place = ""
    var group = ""

    init?(_ polyline: String, place: String = "", group: String = "") {
        self.init(HeatRoute.decode(polyline), place: place, group: group)
    }

    init?(_ coordinates: [CLLocationCoordinate2D], place: String = "", group: String = "") {
        guard coordinates.count > 1 else { return nil }
        points = coordinates.map { MKMapPoint($0) }
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        for p in points { minX = min(minX, p.x); maxX = max(maxX, p.x); minY = min(minY, p.y); maxY = max(maxY, p.y) }
        rect = MKMapRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        self.place = place; self.group = group
    }

    /// Google's encoded polyline
    static func decode(_ text: String) -> [CLLocationCoordinate2D] {
        let bytes = Array(text.utf8)
        var out: [CLLocationCoordinate2D] = [], i = 0, lat = 0, lng = 0
        func next() -> Int? {
            var shift = 0, result = 0
            while i < bytes.count, shift < 60 {
                let b = Int(bytes[i]) - 63; i += 1
                result |= (b & 31) << shift; shift += 5
                if b < 32 { return result & 1 == 1 ? ~(result >> 1) : result >> 1 }
            }
            return nil
        }
        while i < bytes.count {
            guard let a = next(), let b = next() else { break }
            lat += a; lng += b
            out.append(CLLocationCoordinate2D(latitude: Double(lat) / 1e5, longitude: Double(lng) / 1e5))
        }
        return out
    }

    static func bounds(_ routes: [HeatRoute]) -> MKMapRect? {
        guard let first = routes.first else { return nil }
        return routes.dropFirst().reduce(first.rect) { $0.union($1.rect) }
    }

    /// The routes within 30 km of their median centre: one holiday must not zoom the map out
    static func home(_ routes: [HeatRoute]) -> MKMapRect? {
        guard !routes.isEmpty else { return nil }
        let centres = routes.map { MKMapPoint(x: $0.rect.midX, y: $0.rect.midY) }
        let mid = MKMapPoint(x: centres.map(\.x).sorted()[routes.count / 2], y: centres.map(\.y).sorted()[routes.count / 2])
        let near = zip(routes, centres).filter { $0.1.distance(to: mid) < 30_000 }.map(\.0)
        return bounds(near.isEmpty ? routes : near)
    }
}

enum MapStyle: String, CaseIterable {
    case night, map, satellite
    var label: String { rawValue.capitalized }
}

final class HeatOverlay: NSObject, MKOverlay {
    let routes: [HeatRoute], style: MapStyle, width: CGFloat
    let coordinate = CLLocationCoordinate2D(latitude: 0, longitude: 0)
    let boundingMapRect = MKMapRect.world
    init(routes: [HeatRoute], style: MapStyle, width: CGFloat) { self.routes = routes; self.style = style; self.width = width }
}

final class HeatRenderer: MKOverlayRenderer {
    private static let step = 24.0          // added per route per pixel
    private static let cap = 10.0           // this many passes = the hottest colour
    private let heat: HeatOverlay
    private let table: [UInt32]             // pass count (0...255) -> premultiplied colour

    init(_ heat: HeatOverlay) {
        self.heat = heat
        table = HeatRenderer.table(heat.style)
        super.init(overlay: heat)
    }

    // embers to white-hot on dark maps; indigo, purple, red, orange, yellow on the light one
    private static func stops(_ style: MapStyle) -> [(at: Double, r: Double, g: Double, b: Double, a: Double)] {
        style == .map
            ? [(0, 60, 80, 170, 0.45), (0.3, 120, 55, 165, 0.7), (0.55, 205, 40, 55, 0.9), (0.8, 240, 110, 20, 1), (1, 255, 190, 0, 1)]
            : [(0, 170, 35, 30, 0.55), (0.3, 225, 65, 30, 0.85), (0.6, 255, 135, 40, 0.95), (0.85, 255, 210, 90, 1), (1, 255, 255, 235, 1)]
    }

    private static func table(_ style: MapStyle) -> [UInt32] {
        let stops = stops(style)
        return (0..<256).map { value in
            guard value > 0 else { return 0 }
            let passes = Double(value) / step
            let at = min(1, log1p(max(1, passes)) / log1p(cap))
            let hi = stops.firstIndex { $0.at >= at } ?? stops.count - 1, lo = max(0, hi - 1)
            let a = stops[lo], b = stops[hi], span = b.at - a.at, f = span > 0 ? (at - a.at) / span : 0
            func mix(_ x: Double, _ y: Double) -> Double { x + (y - x) * f }
            let alpha = mix(a.a, b.a) * min(1, passes)               // the soft edge of a line only fades, it keeps its colour
            func byte(_ v: Double) -> UInt32 { UInt32(max(0, min(255, (v * alpha).rounded()))) }
            return byte(mix(a.r, b.r)) | byte(mix(a.g, b.g)) << 8 | byte(mix(a.b, b.b)) << 16 | UInt32((alpha * 255).rounded()) << 24
        }
    }

    // MapKit calls this per tile, on several background threads
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        let screen = max(1, contentScaleFactor), scale = Double(zoomScale * screen)          // pixels per map point
        let margin = 12 * Double(screen) / scale                                              // lines and glow from next door
        let area = mapRect.insetBy(dx: -margin, dy: -margin)
        let w = Int((area.width * scale).rounded(.up)), h = Int((area.height * scale).rounded(.up))
        guard w > 0, h > 0, w <= 4096, h <= 4096 else { return }

        let line = CGMutablePath()
        var paths: [CGPath] = []
        let gap = 1.5 * screen
        for route in heat.routes where route.rect.insetBy(dx: -1, dy: -1).intersects(area) {
            var pts: [CGPoint] = []
            for p in route.points {
                let q = CGPoint(x: (p.x - area.minX) * scale, y: (p.y - area.minY) * scale)
                if let last = pts.last, abs(q.x - last.x) + abs(q.y - last.y) < gap { continue }   // no GPS jitter
                pts.append(q)
            }
            guard pts.count > 1 else { continue }
            let path = CGMutablePath()
            path.move(to: pts[0])
            for i in 1..<max(1, pts.count - 1) {                                              // smooth, through the midpoints
                path.addQuadCurve(to: CGPoint(x: (pts[i].x + pts[i + 1].x) / 2, y: (pts[i].y + pts[i + 1].y) / 2), control: pts[i])
            }
            path.addLine(to: pts[pts.count - 1])
            paths.append(path); line.addPath(path)
        }
        guard !paths.isEmpty else { return }

        // 1. count
        guard let count = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                    bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
        count.setBlendMode(.plusLighter)
        count.setStrokeColor(gray: Self.step / 255, alpha: 1)
        count.setLineWidth(heat.width * screen); count.setLineCap(.round); count.setLineJoin(.round)
        for p in paths { count.addPath(p); count.strokePath() }

        // 2. colour
        guard let out = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let from = count.data?.assumingMemoryBound(to: UInt8.self), let to = out.data?.assumingMemoryBound(to: UInt32.self) else { return }
        table.withUnsafeBufferPointer { t in for i in 0..<(w * h) { to[i] = t[Int(from[i])] } }
        guard let image = out.makeImage() else { return }

        context.saveGState()
        context.clip(to: rect(for: mapRect))
        let place = rect(for: area)
        // 3. glow under the lines (a white halo on the light map)
        context.saveGState()
        context.translateBy(x: place.minX, y: place.minY)
        context.scaleBy(x: place.width / CGFloat(w), y: place.height / CGFloat(h))
        context.setLineCap(.round); context.setLineJoin(.round)
        let glow = heat.style == .map ? UIColor.white : UIColor(red: 1, green: 0.4, blue: 0.16, alpha: 1)
        for (extra, alpha) in [(9.0, 0.07), (5.0, 0.12)] as [(CGFloat, CGFloat)] {
            context.setStrokeColor(glow.withAlphaComponent(heat.style == .map ? alpha * 2.5 : alpha).cgColor)
            context.setLineWidth((heat.width + extra) * screen)
            context.addPath(line); context.strokePath()
        }
        context.restoreGState()
        context.draw(image, in: place)          // both have y pointing down the map, so nothing is upside down
        context.restoreGState()
    }
}

/// Between Apple's map and our layers. Satellite: a dark veil, the photo is too bright under glowing lines.
/// Night: takes the blue and green out of Apple's dark map, so it is the calm dark grey of the site.
final class VeilOverlay: NSObject, MKOverlay {
    let coordinate = CLLocationCoordinate2D(latitude: 0, longitude: 0)
    let boundingMapRect = MKMapRect.world
    let grey: Bool
    init(grey: Bool) { self.grey = grey }
}

final class VeilRenderer: MKOverlayRenderer {
    init(_ veil: VeilOverlay) {
        super.init(overlay: veil)
        if veil.grey { blendMode = .color }              // keeps light and dark, replaces the colour
    }
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        let grey = (overlay as? VeilOverlay)?.grey == true
        context.setFillColor(grey ? UIColor(white: 0.5, alpha: 1).cgColor : UIColor.black.withAlphaComponent(0.4).cgColor)
        context.fill(rect(for: mapRect))
    }
}

/// Where everybody goes: Strava's heat tiles, fetched one by one through our own server and kept for a month
final class PopularTiles: MKTileOverlay {
    private(set) var sport = "ride"
    private static let deepest = 15          // no tiles below this zoom: enlarge a piece of the last one

    static func make(_ sport: String) -> PopularTiles {
        let t = PopularTiles(urlTemplate: nil)
        t.sport = sport
        t.tileSize = CGSize(width: 512, height: 512)
        t.minimumZ = 1; t.maximumZ = 20
        t.canReplaceMapContent = false
        return t
    }

    override func loadTile(at path: MKTileOverlayPath, result: @escaping (Data?, Error?) -> Void) {
        let up = max(0, path.z - Self.deepest)
        let z = path.z - up, x = path.x >> up, y = path.y >> up
        fetch(z, x, y) { data in
            guard let data = data else { return result(nil, URLError(.resourceUnavailable)) }
            guard up > 0 else { return result(data, nil) }
            guard let image = UIImage(data: data)?.cgImage else { return result(nil, URLError(.cannotDecodeContentData)) }
            let parts = 1 << up, side = CGFloat(image.width) / CGFloat(parts)
            let piece = CGRect(x: CGFloat(path.x % parts) * side, y: CGFloat(path.y % parts) * side, width: max(1, side), height: max(1, side))
            guard let crop = image.cropping(to: piece) else { return result(nil, URLError(.cannotDecodeContentData)) }
            let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = false
            let big = UIGraphicsImageRenderer(size: CGSize(width: 512, height: 512), format: format).pngData { _ in
                UIImage(cgImage: crop).draw(in: CGRect(x: 0, y: 0, width: 512, height: 512))
            }
            result(big, nil)
        }
    }

    private func fetch(_ z: Int, _ x: Int, _ y: Int, _ done: @escaping (Data?) -> Void) {
        let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("popular/\(sport)/\(z)/\(x)-\(y).png")
        let age = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate.map { Date().timeIntervalSince($0) }
        if let age = age, age < 30 * 86400, let data = try? Data(contentsOf: file) { return done(data) }
        guard !Cloud.demo, let token = Account.shared.token,
              let url = URL(string: Account.server.absoluteString + "/api/app/tiles/popular/\(sport)/\(z)/\(x)/\(y).png") else { return done(nil) }
        var req = URLRequest(url: url, timeoutInterval: 25)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            guard let data = data, (resp as? HTTPURLResponse)?.statusCode == 200 else { return done(try? Data(contentsOf: file)) }   // an old tile beats none
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
            done(data)
        }.resume()
    }
}

/// All your routes, shared by the map, the week and the planner
@MainActor
final class RouteBook: ObservableObject {
    static let shared = RouteBook()
    @Published private(set) var routes: [HeatRoute] = []
    @Published private(set) var popular = false
    @Published private(set) var offline = false
    @Published private(set) var error: String?
    @Published private(set) var version = 0          // goes up when the routes change
    private var count = -1

    var home: MKMapRect? {
        // the country with most routes, then its centre
        let places = Dictionary(grouping: routes, by: \.place)
        return places.max { $0.value.count < $1.value.count }.flatMap { HeatRoute.home($0.value) }
    }

    func load() async {
        if routes.isEmpty, let old: MapLines = Cloud.shared.saved("/map/lines") { await take(old) }
        do {
            let new: MapLines = try await Cloud.shared.get("/map/lines")
            await take(new); offline = false; error = nil
        } catch is CancellationError {} catch {
            offline = true
            if routes.isEmpty { self.error = error.localizedDescription }
        }
    }

    private func take(_ m: MapLines) async {
        popular = m.popular
        guard m.lines.count != count else { return }
        count = m.lines.count
        routes = await Task.detached(priority: .userInitiated) { m.lines.compactMap { HeatRoute($0.p, place: $0.place, group: $0.group) } }.value
        version += 1
    }
}
