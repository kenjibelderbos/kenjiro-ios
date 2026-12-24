import MapKit
import SwiftUI

struct RoutesTab: View {
    @StateObject private var plan = Planner()
    @ObservedObject private var book = RouteBook.shared
    @AppStorage("plan.style") private var style = MapStyle.night.rawValue
    @AppStorage("plan.mine") private var mine = false
    @AppStorage("plan.popular") private var popular = false
    @AppStorage("plan.3d") private var threeD = false
    @State private var open = ProcessInfo.processInfo.arguments.contains("-sheet")
    @State private var list = false
    @State private var cursor: CLLocationCoordinate2D?
    @State private var sharing: SharedFile?
    @State private var home: MapFit?
    @FocusState private var typing: Bool

    private var dots: [MapDot] {
        plan.points.enumerated().map { i, c in
            MapDot(coordinate: c, kind: i == 0 ? .start : i == plan.points.count - 1 ? .finish : .via, movable: true)
        }
    }

    var body: some View {
        ZStack {
            MapCanvas(style: MapStyle(rawValue: style) ?? .night, heat: mine ? book.routes.filter { plan.mode.mine.contains($0.group) } : [], heatAlpha: 0.6,
                      popular: popular && book.popular ? plan.mode.popular : nil, threeD: threeD, line: plan.track?.line ?? [], dots: dots, cursor: cursor,
                      fit: plan.fit ?? home, insets: UIEdgeInsets(top: 105, left: 8, bottom: 150, right: 8),
                      onTap: { c, onLine in typing = false; plan.tap(c, onLine: onLine) }, onDotTap: { plan.remove($0) }, onDotMove: { plan.move($0, to: $1) })
                .ignoresSafeArea(edges: .top)
            VStack(spacing: 8) {
                Segmented(options: Planner.Mode.allCases.map { ($0, $0.label) }, selection: Binding(get: { plan.mode }, set: { plan.set($0) }), wide: true)
                HStack(spacing: 8) {
                    Button { list = true } label: { MapChip(text: "Saved" + (plan.saved.isEmpty ? "" : " \(plan.saved.count)"), icon: "bookmark") }.buttonStyle(.plain)
                    Spacer()
                    LayersMenu(style: $style, threeD: $threeD) {
                        Toggle("My routes", isOn: $mine)
                        if book.popular { Toggle("Popular", isOn: $popular) }
                    }
                }
                if let s = plan.status { note(s) }
                else if plan.points.isEmpty { note("Tap the map to start, then tap for each next point. Drag a point to move it, tap it to remove it.") }
                Spacer(minLength: 0)
                tools
            }
            .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 8)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { panel }
        .task { await book.load(); if let r = book.home { home = MapFit(r, insets: UIEdgeInsets(top: 130, left: 24, bottom: 170, right: 24)) } }
        .task { await plan.start() }
        .sheet(isPresented: $list) { SavedRoutesSheet(plan: plan) }
        .sheet(item: $sharing) { ShareSheet(url: $0.url).presentationDetents([.medium, .large]) }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(Ink.navy).padding(.horizontal, 12).padding(.vertical, 9)
            .background(Ink.paperHi.opacity(0.95), in: RoundedRectangle(cornerRadius: 2)).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var tools: some View {
        HStack(spacing: 0) {
            tool("Undo", plan.canUndo) { plan.undo() }
            tool("Reverse", plan.points.count > 1) { plan.reverse() }
            tool("Back", plan.points.count > 1) { plan.thereAndBack() }
            tool("Loop", plan.points.count > 1) { plan.loop() }
            tool("Clear", !plan.points.isEmpty) { plan.clear() }
        }
        .background(Ink.paperHi, in: RoundedRectangle(cornerRadius: 2)).overlay(RoundedRectangle(cornerRadius: 2).stroke(Ink.rule, lineWidth: 1))
    }

    private func tool(_ label: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.navy).lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity).frame(height: 42).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!on).opacity(on ? 1 : 0.35)
    }

    // MARK: the panel: numbers, and pulled up also the profile, surface, name, save and share

    private var panel: some View {
        VStack(spacing: 14) {
            Button { withAnimation(.easeOut(duration: 0.25)) { open.toggle() } } label: {
                VStack(spacing: 10) {
                    Capsule().fill(Ink.navy.opacity(0.25)).frame(width: 38, height: 4)
                    HStack(alignment: .top) {
                        let t = plan.track
                        stat("Distance", t.map { String(format: "%.1f", $0.meters / 1000) }, "km")
                        stat("Climbing", t.map { "\($0.ascent)" }, "m")
                        stat("Time", t.map { _ in String(format: "%d:%02d", plan.seconds / 3600, plan.seconds / 60 % 60) }, "")
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityHint(open ? "Shows less" : "Shows the elevation profile and the save button")
            if open { details.transition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 12)
        .frame(maxWidth: .infinity).background(Ink.paperHi)
        .overlay(alignment: .top) { Rectangle().fill(Ink.rule).frame(height: 1) }
        .gesture(DragGesture(minimumDistance: 20).onEnded { d in
            if abs(d.translation.height) > abs(d.translation.width) { withAnimation(.easeOut(duration: 0.25)) { open = d.translation.height < 0 } }
        })
    }

    private func stat(_ label: String, _ value: String?, _ unit: String) -> some View {
        StatCell(label: label, value: value ?? "–", unit: value == nil ? "" : unit, size: 24).frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var details: some View {
        if let t = plan.track {
            if let p = t.profile { ElevationProfile(profile: p) { q in cursor = q.flatMap { q in q.lat.flatMap { a in q.lng.map { CLLocationCoordinate2D(latitude: a, longitude: $0) } } } } }
            surface(t.surface)
        } else { Text("The elevation profile appears here once the route has two points.").font(.footnote).foregroundStyle(Ink.muted).frame(maxWidth: .infinity, alignment: .leading) }
        VStack(spacing: 4) {
            TextField("Route name", text: $plan.name).focused($typing).submitLabel(.done).font(.system(size: 17)).foregroundStyle(Ink.navy)
            Rectangle().fill(Ink.navy.opacity(0.5)).frame(height: 1)
        }
        HStack(spacing: 10) {
            Button(plan.id == nil ? "Save" : plan.dirty ? "Save changes" : "Saved") { typing = false; Task { await plan.save() } }
                .buttonStyle(PrimaryButtonStyle()).disabled(!plan.canSave).opacity(plan.canSave ? 1 : 0.5)
            Button("Share GPX") { sharing = plan.gpx().map { SharedFile(url: $0) } }
                .buttonStyle(QuietButtonStyle(wide: true)).disabled(plan.track == nil).opacity(plan.track == nil ? 0.5 : 1)
        }
    }

    private func surface(_ s: RouteAnswer.Surface) -> some View {
        let all: [(String, Int, Color, Color)] = [("Paved", s.paved, Ink.navy, Ink.paperHi), ("Unpaved", s.unpaved, Color(hex: 0xa8834f), Ink.paperHi), ("Unknown", s.unknown, Ink.rule, Ink.muted)]
        let total = CGFloat(max(1, s.paved + s.unpaved + s.unknown))
        return GeometryReader { g in
            HStack(spacing: 0) {
                ForEach(all.filter { $0.1 > 0 }, id: \.0) { name, m, back, front in
                    let share = CGFloat(m) / total
                    Text(share > 0.28 ? "\(name) \(String(format: "%.1f", Double(m) / 1000)) km" : "").font(.system(size: 11, weight: .semibold)).lineLimit(1).foregroundStyle(front)
                        .frame(width: g.size.width * share, height: 24).background(back)
                }
            }
        }
        .frame(height: 24).clipShape(RoundedRectangle(cornerRadius: 2))
    }
}

struct SavedRoutesSheet: View {
    @ObservedObject var plan: Planner
    @Environment(\.dismiss) private var dismiss
    @State private var leave: (() -> Void)?            // waits for "discard the changes?"
    @State private var remove: SavedRoutes.Item?
    @State private var sharing: SharedFile?

    var body: some View {
        NavigationStack {
            List {
                if plan.savedOffline { OfflineNote().listRowBackground(Color.clear).listRowSeparator(.hidden) }
                Button { guarded { plan.new(); dismiss() } } label: { Text("+ New route").font(.system(size: 16, weight: .semibold)).foregroundStyle(Ink.vermilion) }
                    .listRowBackground(Ink.paperHi)
                ForEach(plan.saved) { r in row(r) }.listRowBackground(Ink.paperHi)
                if plan.saved.isEmpty { Text("No saved routes yet. Plan one and press Save.").foregroundStyle(Ink.muted).listRowBackground(Color.clear) }
            }
            .scrollContentBackground(.hidden).background(PaperBackground())
            .refreshable { await plan.loadSaved() }
            .navigationTitle("Saved routes").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .tint(Ink.vermilion)
        .confirmationDialog("Discard the unsaved changes?", isPresented: Binding(get: { leave != nil }, set: { if !$0 { leave = nil } }), titleVisibility: .visible) {
            let go = leave
            Button("Discard", role: .destructive) { go?() }
        }
        .confirmationDialog("Delete \(remove?.name ?? "")?", isPresented: Binding(get: { remove != nil }, set: { if !$0 { remove = nil } }), titleVisibility: .visible, presenting: remove) { r in
            Button("Delete", role: .destructive) { Task { await plan.delete(r) } }
        }
        .sheet(item: $sharing) { ShareSheet(url: $0.url) }
    }

    private func guarded(_ action: @escaping () -> Void) { if plan.dirty && plan.points.count > 1 { leave = action } else { action() } }

    private func row(_ r: SavedRoutes.Item) -> some View {
        let mode = Planner.Mode(rawValue: r.mode) ?? .road
        return HStack(spacing: 12) {
            Button { guarded { Task { await plan.open(r.id); dismiss() } } } label: {
                HStack(spacing: 12) {
                    SportBadge(group: mode.icon)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.name).font(.system(size: 16, weight: .semibold)).foregroundStyle(r.id == plan.id ? Ink.vermilion : Ink.navy)
                        Text("\(String(format: "%.1f", Double(r.distance_m) / 1000)) km · \(r.ascent_m) m · \(mode.label)").font(.footnote).foregroundStyle(Ink.muted)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button { Task { if let u = await plan.gpx(r) { sharing = SharedFile(url: u) } } } label: { Image(systemName: "square.and.arrow.up").frame(width: 40, height: 40) }
                .buttonStyle(.plain).foregroundStyle(Ink.navy).accessibilityLabel("Share \(r.name) as GPX")
        }
        .swipeActions { Button("Delete") { remove = r }.tint(Ink.vermilion) }
    }
}

struct SharedFile: Identifiable { let url: URL; var id: String { url.path } }

/// Save to Files, OneLapFit, Garmin Connect, AirDrop...
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
