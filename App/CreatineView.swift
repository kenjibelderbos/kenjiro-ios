import SwiftUI

struct CreatineView: View {
    @ObservedObject private var habits = Habits.shared
    @StateObject private var data = Loader<CreatineData>()
    @State private var reminder: [String: Any] = [:]
    @State private var testSent = false
    @State private var since = Date()
    @State private var longer = false
    @State private var confirm = false
    @State private var problem: String?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Page(title: "Creatine", offline: data.offline) {
            if let c = data.value {
                level(c)
                days(c)
                Text("An estimate, for one normal scoop (3–5 g) a day: about \(c.fill_days) scoops fill your muscles, and without creatine they are back to normal after about \(c.empty_days) days. So a missed day costs a bit less than one scoop.")
                    .font(.footnote).foregroundStyle(Ink.muted)
            } else { Waiting(error: data.error) { await load() } }
        }
        .task { await load() }
        .onChange(of: phase) { p in if p == .active { testSent = false; Task { await load() } } }        // back from the iOS settings
        .confirmationDialog("Mark every day from \(Day.long(Day.iso(since))) up to yesterday as taken?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Mark as taken") { Task { await fill() } }
        }
        .alert("Creatine", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button("OK") {} } message: { Text(problem ?? "") }
    }

    private func load() async {
        if await data.load("/creatine") { habits.caughtUp() }
        reminder = await habits.status()
    }

    private func toggle(_ day: String, _ taken: Bool) {
        Task { await habits.set(day, !taken); await load() }
    }

    private func fill() async {
        do { try await Cloud.shared.send("POST", "/creatine/since", ["day": Day.iso(since)]); longer = false; await load() }
        catch { problem = error.localizedDescription }
    }

    // MARK: how full

    private func level(_ c: CreatineData) -> some View {
        let taken = habits.taken(c.today, server: c.days.contains(c.today))
        return Card {
            VStack(spacing: 20) {
                HStack(spacing: 22) {
                    BigJar(percent: Double(c.percent)).frame(width: 118, height: 148)
                    VStack(alignment: .leading, spacing: 6) {
                        Caps(c.full ? "Maintenance" : "Loading phase")
                        (Text("\(c.percent)").font(Typo.serif(54)) + Text("%").font(Typo.serif(24))).foregroundColor(Ink.navy)
                        Text(note(c)).font(.subheadline).foregroundStyle(Ink.navy).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                Button { toggle(c.today, taken) } label: { Text(taken ? "Taken today" : "Take today’s scoop") }
                    .buttonStyle(ScoopButtonStyle(taken: taken))
                HStack(alignment: .top) {
                    StatCell(label: "In a row", value: "\(c.streak)", unit: c.streak == 1 ? "day" : "days").frame(maxWidth: .infinity, alignment: .leading)
                    StatCell(label: "Last 30", value: "\(c.last30)", unit: "days").frame(maxWidth: .infinity, alignment: .leading)
                    StatCell(label: "Scoops", value: "\(c.total)").frame(maxWidth: .infinity, alignment: .leading)
                }
                reminderRow
            }
        }
    }

    private func note(_ c: CreatineData) -> String {
        let scoops = c.scoops_left == 1 ? "scoop" : "scoops"
        if c.full && c.percent == 100 { return "Full. One scoop a day keeps it there." }
        if c.full { return "Almost full: \(c.scoops_left) more \(scoops) in a row." }
        if c.percent == 0 { return "One scoop a day fills it in about 4 weeks." }
        return "\(c.scoops_left) \(scoops) to go. Full around \(Day.long(c.full_on))."
    }

    /// Whether iOS lets the 21:00 reminder through: a blocked one must not look like a working one
    @ViewBuilder private var reminderRow: some View {
        if let state = reminder["state"] as? String {
            let on = state == "on"
            HStack(alignment: .top, spacing: 12) {
                Text(on ? "Reminder \(reminder["next"] as? String ?? "at 21:00"), unless you took it."
                     : state == "summary" ? "iOS holds the reminder back for your notification summary. Turn that off for Kenjiro."
                     : "Notifications are off for Kenjiro, so the 21:00 reminder can’t show.")
                    .font(.footnote).foregroundStyle(on ? Ink.muted : Ink.vermilion).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(on ? (testSent ? "Coming in 5 seconds" : "Send a test") : "Open settings") {
                    if on { habits.test(); testSent = true }
                    else if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                .font(.footnote.weight(.semibold)).foregroundStyle(Ink.vermilion)
            }
            .padding(.top, 14).overlay(alignment: .top) { Rectangle().fill(Ink.rule).frame(height: 1) }
        }
    }

    // MARK: six weeks

    private func days(_ c: CreatineData) -> some View {
        let weekday = (Calendar(identifier: .gregorian).component(.weekday, from: Day.date(c.today)) + 5) % 7      // Monday = 0
        let grid = (0..<42).map { Day.add($0 - 35 - weekday, to: c.today) }, done = Set(c.days)
        return Card {
            VStack(spacing: 10) {
                HStack(spacing: 0) {
                    ForEach(["Lun", "Mar", "Mié", "Jue", "Vie", "Sáb", "Dom"], id: \.self) {
                        Text($0).font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.muted).frame(maxWidth: .infinity)
                    }
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 7), spacing: 6) {
                    ForEach(grid, id: \.self) { d in
                        let taken = habits.taken(d, server: done.contains(d)), future = d > c.today
                        Button { toggle(d, taken) } label: {
                            Text("\(Day.number(d))").font(.system(size: 14, weight: .semibold)).foregroundStyle(taken ? Ink.paperHi : Ink.navy)
                                .frame(maxWidth: .infinity).frame(height: 38)
                                .background(taken ? Ink.indigo : Ink.rule.opacity(0.35), in: RoundedRectangle(cornerRadius: 2))
                                .overlay(RoundedRectangle(cornerRadius: 2).stroke(d == c.today ? Ink.vermilion : .clear, lineWidth: 2))
                        }
                        .buttonStyle(.plain).disabled(future).opacity(future ? 0.3 : 1)
                        .accessibilityLabel(Day.long(d)).accessibilityValue(taken ? "Taken" : "Not taken")
                    }
                }
                DisclosureGroup("Already taking it for longer?", isExpanded: $longer) {
                    HStack {
                        DatePicker("Since", selection: $since, in: ...Date(), displayedComponents: .date)
                        Button("Fill in") { confirm = true }.buttonStyle(QuietButtonStyle())
                    }
                    .padding(.top, 8)
                }
                .font(.subheadline).foregroundStyle(Ink.navy).tint(Ink.vermilion).padding(.top, 6)
            }
        }
    }
}

private struct ScoopButtonStyle: ButtonStyle {
    let taken: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold)).tracking(1.6).textCase(.uppercase).foregroundStyle(Ink.paperHi)
            .frame(maxWidth: .infinity).padding(.vertical, 15)
            .background((taken ? Ink.indigo : Ink.vermilion).opacity(configuration.isPressed ? 0.8 : 1), in: RoundedRectangle(cornerRadius: 2))
    }
}

/// The jar fills with the level: waves of the print's indigo on paper (120 x 150, as on the site)
struct BigJar: View {
    let percent: Double
    var body: some View {
        GeometryReader { g in
            let k = min(g.size.width / 120, g.size.height / 150)
            ZStack(alignment: .topLeading) {
                Glass().fill(Ink.paper)
                ZStack(alignment: .topLeading) {
                    Wave(top: 36, closed: true).fill(Ink.indigo)
                    ForEach(0..<6, id: \.self) { i in
                        Wave(top: 50 + CGFloat(i) * 16, shift: i % 2 == 0 ? 0 : -10, closed: false).stroke(Ink.paper.opacity(0.42), lineWidth: 1.6)
                    }
                }
                .offset(y: 112 - percent * 1.12)
                .animation(.easeInOut(duration: 0.8), value: percent)
                .mask(Glass())
                Glass().stroke(Ink.sumi, style: StrokeStyle(lineWidth: 3, lineJoin: .round))
                RoundedRectangle(cornerRadius: 2).fill(Ink.vermilion).frame(width: 78, height: 23).offset(x: 21, y: 8)
                RoundedRectangle(cornerRadius: 2).stroke(Ink.sumi, lineWidth: 3).frame(width: 78, height: 23).offset(x: 21, y: 8)
                ForEach([35, 47, 60, 73, 85], id: \.self) { x in
                    Rectangle().fill(Ink.sumi.opacity(0.45)).frame(width: 1.6, height: 11).offset(x: CGFloat(x), y: 14)
                }
            }
            .frame(width: 120, height: 150, alignment: .topLeading)
            .scaleEffect(k, anchor: .topLeading)
        }
        .accessibilityLabel("\(Int(percent)) percent full")
    }

    private struct Glass: Shape {
        func path(in rect: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: 25, y: 31)); p.addLine(to: CGPoint(x: 95, y: 31)); p.addLine(to: CGPoint(x: 105, y: 46))
            p.addArc(tangent1End: CGPoint(x: 105, y: 144), tangent2End: CGPoint(x: 60, y: 144), radius: 10)
            p.addArc(tangent1End: CGPoint(x: 15, y: 144), tangent2End: CGPoint(x: 15, y: 46), radius: 10)
            p.addLine(to: CGPoint(x: 15, y: 46)); p.closeSubpath()
            return p
        }
    }

    private struct Wave: Shape {
        let top: CGFloat
        var shift: CGFloat = 0
        let closed: Bool
        func path(in rect: CGRect) -> Path {
            var p = Path(), x: CGFloat = -10 + shift
            p.move(to: CGPoint(x: x, y: top))
            for i in 0..<8 {
                p.addQuadCurve(to: CGPoint(x: x + 20, y: top), control: CGPoint(x: x + 10, y: top + (i % 2 == 0 ? -7 : 7)))
                x += 20
            }
            if closed { p.addLine(to: CGPoint(x: x, y: top + 120)); p.addLine(to: CGPoint(x: -10 + shift, y: top + 120)); p.closeSubpath() }
            return p
        }
    }
}
