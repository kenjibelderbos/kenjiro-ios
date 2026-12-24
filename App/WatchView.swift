import SwiftUI

/// What the Bluetooth link to the watch does, for the Watch screen
@MainActor
final class WatchMonitor: ObservableObject {
    static let shared = WatchMonitor()
    struct Line: Identifiable { let id = UUID(); let time = Date(); let text: String; let good: Bool?; let background: Bool }
    @Published private(set) var name: String?
    @Published private(set) var status = "not_connected"
    @Published private(set) var app = "–"
    @Published private(set) var lastMessage: Date?
    @Published private(set) var lines: [Line] = []
    @Published private(set) var sent = 0
    @Published private(set) var delivered = 0
    @Published private(set) var largest = 0
    @Published private(set) var trips: [Int] = []
    @Published private(set) var steady = false                 // a ping every 15 s, to test with the phone locked
    private var waiting: [Int: (at: Date, size: Int)] = [:], next = 0, timer: Task<Void, Never>?

    var connected: Bool { status == "connected" }
    var average: Int? { trips.isEmpty ? nil : trips.reduce(0, +) / trips.count }
    var log: String { lines.map { "\(Self.clock.string(from: $0.time)) \($0.background ? "background " : "")\($0.text)" }.joined(separator: "\n") }
    static let clock: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()

    func note(_ text: String, good: Bool? = nil) {
        lines.append(Line(text: text, good: good, background: UIApplication.shared.applicationState == .background))
        if lines.count > 200 { lines.removeFirst(lines.count - 200) }
    }

    func event(_ kind: String, _ data: [String: Any]) {
        switch kind {
        case "garmin.status":
            let s = data["status"] as? String ?? "unknown"
            guard s != status else { return }
            status = s; note("Link " + s.replacingOccurrences(of: "_", with: " "), good: s == "connected")
        case "garmin.device": info()
        case "garmin.devices": note("Garmin Connect returned \(data["count"] as? Int ?? 0) watch(es)")
        case "garmin.error": note(data["reason"] as? String ?? "Error", good: false)
        case "garmin.message": message(data["data"])
        default: break
        }
    }

    private func message(_ any: Any?) {
        lastMessage = Date()
        guard let m = any as? [String: Any], let t = m["t"] as? String else { return }
        if t == "pong", let n = m["n"] as? Int, let w = waiting.removeValue(forKey: n) {
            let ms = Int(Date().timeIntervalSince(w.at) * 1000)
            delivered += 1; trips.append(ms); if trips.count > 50 { trips.removeFirst() }
            largest = max(largest, w.size)
            note("Pong \(n): \(ms) ms" + (w.size > 0 ? " · \(w.size) B" : ""), good: true)
        } else if t == "tick" { note("From the watch: message \((m["i"] as? Int ?? 0) + 1)", good: true) }
    }

    func info() {
        let i = Garmin.shared.info()
        name = (i["device"] as? [String: Any])?["name"] as? String
        if let s = i["status"] as? String { status = s }
    }

    func refresh() {
        info()
        Garmin.shared.appStatus { a in
            Task { @MainActor in
                let on = a["installed"] as? Bool
                self.app = on == true ? "Installed" : on == false ? "Not installed" : "Unknown"
            }
        }
    }

    func ping(size: Int = 0) {
        next += 1
        let n = next
        waiting[n] = (Date(), size); sent += 1
        send(["t": "ping", "n": n, "p": String(repeating: "x", count: size)])
        Task {
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            if waiting.removeValue(forKey: n) != nil { note("Ping \(n): no answer within 15 s", good: false) }
        }
    }

    func pings() { note("Ping × 10"); Task { for _ in 0..<10 { ping(); try? await Task.sleep(nanoseconds: 300_000_000) } } }
    func sizes() { note("Size test, 100 B to 8 kB"); Task { for s in [100, 500, 1000, 2000, 4000, 8000] { ping(size: s); try? await Task.sleep(nanoseconds: 800_000_000) } } }
    func burst() { note("Asking the watch for 5 messages"); send(["t": "burst", "k": 5]) }
    func setSteady(_ on: Bool) {
        steady = on; timer?.cancel(); timer = nil
        note("Background test " + (on ? "on" : "off"))
        if on { timer = Task { while !Task.isCancelled { ping(); try? await Task.sleep(nanoseconds: 15_000_000_000) } } }
    }
    func clear() { lines = []; sent = 0; delivered = 0; largest = 0; trips = [] }

    private func send(_ m: [String: Any]) {
        Garmin.shared.send(m) { r in
            let result = r["result"] as? String ?? "unknown"
            if result != "success" { Task { @MainActor in self.note("Send failed: " + result.replacingOccurrences(of: "_", with: " "), good: false) } }
        }
    }
}

struct WatchView: View {
    @EnvironmentObject var account: Account
    @ObservedObject private var watch = WatchMonitor.shared
    @State private var testing = false
    @State private var leaving = false

    var body: some View {
        Page(title: "Watch") {
            Card {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 14) {
                        ZStack {
                            Circle().fill(Ink.sumi)
                            Circle().trim(from: 0, to: 0.72).stroke(watch.connected ? Ink.vermilion : Ink.muted, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                                .rotationEffect(.degrees(-90)).padding(8)
                        }
                        .frame(width: 54, height: 54)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(watch.name ?? "No watch chosen").font(Typo.serif(21)).foregroundStyle(Ink.navy)
                            HStack(spacing: 6) {
                                Circle().fill(watch.connected ? Ink.field : Ink.muted).frame(width: 8, height: 8)
                                Text(watch.connected ? "Connected" : watch.status.replacingOccurrences(of: "_", with: " ").capitalized).font(.subheadline).foregroundStyle(Ink.muted)
                            }
                        }
                    }
                    HStack(alignment: .top) {
                        StatCell(label: "Gym app on watch", value: watch.app, size: 17).frame(maxWidth: .infinity, alignment: .leading)
                        StatCell(label: "Last message", value: watch.lastMessage.map { WatchMonitor.clock.string(from: $0) } ?? "–", size: 17).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if watch.name == nil { Button("Choose watch") { Garmin.shared.select() }.buttonStyle(PrimaryButtonStyle()) }
                    else { Button("Change watch") { Garmin.shared.select() }.buttonStyle(QuietButtonStyle(wide: true)) }
                }
            }
            Card {
                DisclosureGroup(isExpanded: $testing) { tests.padding(.top, 14) } label: { Text("Test the link").font(Typo.serif(18)).foregroundStyle(Ink.navy) }
                    .tint(Ink.vermilion)
            }
            Button { leaving = true } label: { Caps("Log out\(account.username.map { " " + $0 } ?? "")", color: Ink.vermilion) }.padding(.vertical, 10)
        }
        .onAppear { if !Cloud.demo { watch.refresh() } }
        .confirmationDialog("Log out on this iPhone?", isPresented: $leaving, titleVisibility: .visible) {
            Button("Log out", role: .destructive) { Cloud.shared.wipe(); account.logOut() }
        } message: { Text("A workout that is not uploaded yet stays on this iPhone.") }
    }

    private var tests: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Open the gym app on the watch first.").font(.footnote).foregroundStyle(Ink.muted)
            HStack { Button("Ping × 10") { watch.pings() }; Button("Sizes") { watch.sizes() }; Button("From watch") { watch.burst() } }
                .buttonStyle(QuietButtonStyle()).lineLimit(1).minimumScaleFactor(0.7)
            Toggle(isOn: Binding(get: { watch.steady }, set: { watch.setSteady($0) })) {
                Text("Ping every 15 s: lock the phone and look later").font(.subheadline).foregroundStyle(Ink.navy)
            }
            .tint(Ink.vermilion)
            HStack(alignment: .top) {
                StatCell(label: "Delivered", value: watch.sent > 0 ? "\(watch.delivered)/\(watch.sent)" : "–", size: 18).frame(maxWidth: .infinity, alignment: .leading)
                StatCell(label: "Round trip", value: watch.average.map(String.init) ?? "–", unit: "ms", size: 18).frame(maxWidth: .infinity, alignment: .leading)
                StatCell(label: "Largest", value: watch.largest > 0 ? "\(watch.largest)" : "–", unit: "B", size: 18).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Caps("Log"); Spacer()
                Button("Copy") { UIPasteboard.general.string = watch.log }
                Button("Clear") { watch.clear() }.padding(.leading, 12)
            }
            .font(.footnote.weight(.semibold)).foregroundStyle(Ink.vermilion)
            ForEach(watch.lines.suffix(40).reversed()) { l in
                HStack(alignment: .top, spacing: 8) {
                    Text(WatchMonitor.clock.string(from: l.time)).foregroundStyle(Ink.muted)
                    Text(l.text + (l.background ? " (background)" : "")).foregroundStyle(l.good == true ? Ink.field : l.good == false ? Ink.vermilion : Ink.navy)
                }
                .font(.system(size: 12, design: .monospaced))
            }
        }
    }
}
