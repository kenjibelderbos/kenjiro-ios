import MapKit
import SwiftUI

/// Everywhere you have been, over the whole screen
struct HeatmapTab: View {
    @ObservedObject private var book = RouteBook.shared
    @AppStorage("map.style") private var style = MapStyle.night.rawValue
    @AppStorage("map.popular") private var popular = false
    @AppStorage("map.popularSport") private var popularSport = "ride"
    @AppStorage("map.3d") private var threeD = false
    @State private var group = "all"
    @State private var place: String?                  // nil = home
    @State private var shown: [HeatRoute] = []
    @State private var fit: MapFit?
    @State private var ticket = 0

    private static let order = ["ride", "run", "hike", "walk", "swim"]
    private var groups: [(String, Int)] {
        let count = Dictionary(grouping: book.routes, by: \.group).mapValues(\.count)
        return Self.order.compactMap { g in count[g].map { (g, $0) } }
    }
    private var places: [(String, Int)] { Dictionary(grouping: shown, by: \.place).map { ($0.key, $0.value.count) }.sorted { $0.1 > $1.1 } }

    var body: some View {
        ZStack(alignment: .top) {
            MapCanvas(style: MapStyle(rawValue: style) ?? .night, heat: shown, popular: popular && book.popular ? popularSport : nil, threeD: threeD, fit: fit,
                      insets: UIEdgeInsets(top: 100, left: 8, bottom: 8, right: 8))
                .ignoresSafeArea()
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    if places.count > 1 { placeMenu }
                    Spacer()
                    layers
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    Segmented(options: [("all", "All \(book.routes.count)")] + groups.map { ($0.0, "\(Sport.label($0.0)) \($0.1)") }, selection: $group)
                }
                if popular && book.popular {
                    HStack(spacing: 8) {
                        Caps("Popular", color: Ink.navy).padding(.horizontal, 8).frame(height: 36).background(Ink.paperHi, in: RoundedRectangle(cornerRadius: 2))
                        Segmented(options: [("ride", "Cycling"), ("gravel", "Gravel"), ("run", "Run"), ("hike", "Hike")], selection: $popularSport)
                        Spacer(minLength: 0)
                    }
                }
                if let e = book.error, book.routes.isEmpty { Text(e).font(.subheadline).foregroundStyle(Ink.navy).padding(10).background(Ink.paperHi, in: RoundedRectangle(cornerRadius: 2)) }
            }
            .padding(.horizontal, 12).padding(.top, 6)
        }
        .task {
            await book.load()
            if Cloud.demo, ProcessInfo.processInfo.arguments.contains("-tilt") {       // CI screenshot: 3D switched on while looking
                try? await Task.sleep(nanoseconds: 2_000_000_000); threeD = true
            }
        }
        .onAppear { if shown.isEmpty { filter() } }
        .onChange(of: book.version) { _ in filter() }
        .onChange(of: group) { _ in filter() }
    }

    private func filter() {
        shown = group == "all" ? book.routes : book.routes.filter { $0.group == group }
        if let p = place, p != "World", !shown.contains(where: { $0.place == p }) { place = nil }
        go(place)
    }

    /// Home = the routes around the centre of your most visited country; a country or the world = all of it
    private func go(_ to: String?) {
        place = to
        let some = to == nil || to == "World" ? shown : shown.filter { $0.place == to }
        let first = places.first?.0
        guard let rect = to == nil ? HeatRoute.home(shown.filter { $0.place == first }) : HeatRoute.bounds(some) else { return }
        ticket += 1
        fit = MapFit(rect, insets: UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16), ticket: ticket)
    }

    private var placeMenu: some View {
        Menu {
            Button("Home") { go(nil) }
            Button("World · \(shown.count)") { go("World") }
            ForEach(places, id: \.0) { p in Button("\(p.0) · \(p.1)") { go(p.0) } }
        } label: { MapChip(text: place ?? "Home", icon: "mappin.and.ellipse") }
    }

    private var layers: some View {
        LayersMenu(style: $style, threeD: $threeD) { if book.popular { Toggle("Popular", isOn: $popular) } }
    }
}

struct MapChip: View {
    var text: String?
    let icon: String
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 14, weight: .semibold))
            if let t = text { Text(t).font(.system(size: 13, weight: .semibold)).lineLimit(1) }
        }
        .foregroundStyle(Ink.navy).padding(.horizontal, 12).frame(height: 40)
        .background(Ink.paperHi, in: RoundedRectangle(cornerRadius: 2)).overlay(RoundedRectangle(cornerRadius: 2).stroke(Ink.rule, lineWidth: 1))
        .contentShape(Rectangle())
    }
}

/// Night / Map / Satellite, 3D and what else this map can show
struct LayersMenu<Extra: View>: View {
    @Binding var style: String
    @Binding var threeD: Bool
    @ViewBuilder var extra: Extra
    var body: some View {
        Menu {
            Picker("Map", selection: $style) { ForEach(MapStyle.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) } }
            Toggle("3D", isOn: $threeD)
            extra
        } label: { MapChip(text: "Layers", icon: "square.3.layers.3d") }
    }
}
