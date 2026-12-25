import SwiftUI

// MARK: - Week tab

struct WeekTab: View {
    @EnvironmentObject var nav: Nav
    var body: some View {
        NavigationStack(path: $nav.weekPath) {
            WeekView().screens().toolbar(.hidden, for: .navigationBar)
        }
        .tint(Ink.vermilion)
    }
}

struct WeekView: View {
    @EnvironmentObject var nav: Nav
    @ObservedObject private var habits = Habits.shared
    @StateObject private var data = Loader<WeekData>()
    @Environment(\.scenePhase) private var phase

    private var path: String { nav.week.map { "/week?week=\($0)" } ?? "/week" }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if let w = data.value {
                    if data.offline { OfflineNote().frame(maxWidth: .infinity, alignment: .leading) }
                    agenda(w)
                    Button { nav.tab = .map } label: { WeekMap(routes: w.routes) }.buttonStyle(.plain)
                    NavigationLink(value: Screen.history) { muscles(w) }.buttonStyle(.plain)
                } else { Waiting(error: data.error) { await reload() } }
            }
            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 28)
        }
        .demoBottom()
        .background(PaperBackground())
        .refreshable { await sync(force: true) }
        .task(id: path) { await reload() }
        .task { await sync() }                                                    // a Garmin workout shows up right away
        .onChange(of: phase) { p in if p == .active { Task { await reload(); await sync() } } }
        .onChange(of: nav.weekPath) { p in if p.isEmpty { Task { await reload() } } }      // back from creatine or plan
    }

    private func reload() async { if await data.load(path) { habits.caughtUp() } }

    private func sync(force: Bool = false) async {
        struct Result: Decodable { var new: Int? }
        let answer = try? await Cloud.shared.send("POST", "/sync", ["force": force])
        let new = answer.flatMap { try? JSONDecoder().decode(Result.self, from: $0) }?.new ?? 0
        if force || new > 0 { await reload() }
    }

    // MARK: the week

    private func agenda(_ w: WeekData) -> some View {
        Card(padding: 14) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    NavigationLink(value: Screen.calendar(String(w.monday.prefix(7)))) {
                        Image("calendar").resizable().foregroundStyle(Ink.navy).frame(width: 24, height: 24)
                            .frame(width: 42, height: 42).overlay(RoundedRectangle(cornerRadius: 2).stroke(Ink.rule))
                    }
                    .accessibilityLabel("Calendar")
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(Day.short(w.monday)) – \(Day.short(w.sunday))").font(Typo.serif(21)).foregroundStyle(Ink.navy)
                            .lineLimit(1).minimumScaleFactor(0.7)
                        if let s = w.synced { Text("Synced \(s)").font(.caption).foregroundStyle(Ink.muted) }
                    }
                    Spacer(minLength: 0)
                    arrow("chevron.left", w.prev, "Previous week")
                    arrow("chevron.right", w.next, "Next week")
                }
                HStack(alignment: .top, spacing: 0) {
                    let rows = w.days.map(\.badges).max() ?? 1               // room for the busiest day, so the jars stand in line
                    ForEach(w.days, id: \.date) { d in DayColumn(day: d, today: w.today, rows: rows).frame(maxWidth: .infinity) }
                }
                Rectangle().fill(Ink.rule).frame(height: 1)
                totals(w)
            }
        }
    }

    private func arrow(_ icon: String, _ to: String?, _ label: String) -> some View {
        Button { nav.week = to } label: {
            Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(Ink.navy)
                .frame(width: 36, height: 42).contentShape(Rectangle())
        }
        .disabled(to == nil).opacity(to == nil ? 0.25 : 1).accessibilityLabel(label)
    }

    private func totals(_ w: WeekData) -> some View {
        let t = w.totals
        func km(_ v: Double) -> String { String(format: "%.1f", v) }
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .topLeading), count: 3), alignment: .leading, spacing: 14) {
            StatCell(label: "Activities", value: "\(t.count)", size: 23)
            if t.run_km > 0 { StatCell(label: "Run", value: km(t.run_km), unit: "km", size: 23) }
            if t.ride_km > 0 { StatCell(label: "Cycling", value: km(t.ride_km), unit: "km", size: 23) }
            if t.gym_count > 0 { StatCell(label: "Gym", value: "\(t.gym_count)", size: 23) }
            if t.padel_count > 0 { StatCell(label: "Padel", value: "\(t.padel_count)", size: 23) }
            if let r = w.race {
                NavigationLink(value: Screen.plan) { StatCell(label: r.name, value: "\(r.days)", unit: r.days == 1 ? "day" : "days", size: 23) }.buttonStyle(.plain)
            }
            NavigationLink(value: Screen.creatine) {
                StatCell(label: "Creatine", value: w.creatine_label.first ?? "", unit: w.creatine_label.last ?? "", size: 23)
            }.buttonStyle(.plain)
        }
    }

    private func muscles(_ w: WeekData) -> some View {
        Card {
            VStack(spacing: 10) {
                HStack { Caps(w.muscles.isEmpty ? "No gym this week" : "Trained this week"); Spacer(); Caps("Gym history", color: Ink.vermilion) }
                BodyMap(muscles: w.muscles).frame(maxWidth: 330).frame(maxWidth: .infinity)
            }
        }
    }
}

private extension WeekData.Day {
    var badges: Int { min(3, max(1, Set(acts.map(\.group)).count + planned.count)) }
}

private struct DayColumn: View {
    @EnvironmentObject var nav: Nav
    @ObservedObject private var habits = Habits.shared
    let day: WeekData.Day
    let today: String
    let rows: Int

    /// One badge per sport, at most three, as on the site
    private var sports: [Badge] {
        var seen: [Badge] = []
        for a in day.acts where !seen.contains(where: { $0.group == a.group }) { seen.append(a) }
        return Array(seen.prefix(3))
    }

    var body: some View {
        let isToday = day.date == today
        VStack(spacing: 6) {
            Text(day.weekday.prefix(3)).font(.system(size: 11, weight: .semibold)).foregroundStyle(isToday ? Ink.vermilion : Ink.muted)
            Text("\(Day.number(day.date))").font(Typo.serif(19)).foregroundStyle(isToday ? Ink.vermilion : Ink.navy)
            VStack(spacing: 5) {
                ForEach(sports, id: \.id) { a in
                    NavigationLink(value: Screen.activity(a.id)) { SportBadge(group: a.group) }.accessibilityLabel(a.name)
                }
                ForEach(Array(day.planned.prefix(max(0, 3 - sports.count)).enumerated()), id: \.offset) { _, p in
                    NavigationLink(value: Screen.plan) { SportBadge(group: p.group, planned: true, race: p.race) }
                        .accessibilityLabel((p.race ? "Race: " : "Planned: ") + p.name)
                }
                if day.acts.isEmpty && day.planned.isEmpty { Circle().stroke(Ink.rule, lineWidth: 1).frame(width: 34, height: 34) }
            }
            .frame(minHeight: CGFloat(rows) * 39 - 5, alignment: .top)
            VStack(spacing: 0) {
                if day.km > 0 { Text(String(format: day.km >= 100 ? "%.0f km" : "%.1f km", day.km)) }
                if day.time_s > 0 { Text(hoursMinutes(day.time_s)) }
            }
            .font(.system(size: 10, weight: .medium)).foregroundStyle(Ink.navy.opacity(0.8)).lineLimit(1).minimumScaleFactor(0.7)
            .frame(minHeight: 13, alignment: .top)
            if day.date <= today { jar }
        }
    }

    /// Tap = taken or not, hold = the creatine page
    private var jar: some View {
        let taken = habits.taken(day.date, server: day.creatine)
        return JarIcon(taken: taken).frame(width: 44, height: 40).contentShape(Rectangle())
            .onTapGesture { Task { await habits.set(day.date, !taken) } }
            .onLongPressGesture(minimumDuration: 0.45) {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                nav.weekPath.append(.creatine)
            }
            .accessibilityLabel("Creatine \(day.weekday)").accessibilityValue(taken ? "Taken" : "Not taken").accessibilityAddTraits(.isButton)
    }
}

/// This week's routes as heat; tap = the big map
private struct WeekMap: View {
    let routes: [String]
    @ObservedObject private var lines = RouteBook.shared
    @State private var shown: [HeatRoute] = []

    var body: some View {
        MapCanvas(style: .night, heat: shown, heatWidth: 2.5, fit: fit, interactive: false)
            .frame(height: 230)
            .overlay(alignment: .center) {
                if routes.isEmpty { Text("No rides or runs this week").font(.subheadline).foregroundStyle(Ink.paperHi.opacity(0.85)) }
            }
            .overlay(alignment: .topTrailing) { Caps("Heatmap", color: Ink.paperHi).padding(12) }
            .clipShape(RoundedRectangle(cornerRadius: 2))
            .overlay(RoundedRectangle(cornerRadius: 2).stroke(Ink.rule, lineWidth: 1))
            .contentShape(Rectangle())
            .task(id: routes) { shown = routes.compactMap { HeatRoute($0) } }
    }

    private var fit: MapFit? {
        if let r = HeatRoute.home(shown) { return MapFit(r, padding: 26) }
        return lines.home.map { MapFit($0, padding: 16) }              // nothing this week: home
    }
}

// MARK: - calendar

struct CalendarView: View {
    @EnvironmentObject var nav: Nav
    @State var month: String
    @StateObject private var data = Loader<CalendarData>()

    var body: some View {
        Page(offline: data.offline) {
            if let c = data.value {
                HStack {
                    Text(c.title).font(Typo.serif(29)).foregroundStyle(Ink.navy)
                    Spacer()
                    arrow("chevron.left", c.prev, "Previous month")
                    arrow("chevron.right", c.next, "Next month")
                }
                Card(padding: 8) {
                    VStack(spacing: 6) {
                        HStack(spacing: 0) {
                            ForEach(["Lun", "Mar", "Mié", "Jue", "Vie", "Sáb", "Dom"], id: \.self) {
                                Text($0).font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.muted).frame(maxWidth: .infinity)
                            }
                        }
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 0) {
                            ForEach(c.days, id: \.date) { d in cell(d, today: c.today) }
                        }
                    }
                }
                HStack(spacing: 16) {
                    ForEach(c.totals, id: \.group) { t in
                        HStack(spacing: 6) { SportBadge(group: t.group, size: 26); Text("\(t.count)").font(Typo.serif(18)).foregroundStyle(Ink.navy) }
                            .accessibilityElement(children: .ignore).accessibilityLabel("\(t.label): \(t.count)")
                    }
                }
                Text("\(c.active_days) active days").font(.subheadline).foregroundStyle(Ink.muted)
            } else { Waiting(error: data.error) { await load() } }
        }
        .task(id: month) { await load() }
    }

    private func load() async { await data.load("/calendar?month=\(month)") }

    private func arrow(_ icon: String, _ to: String?, _ label: String) -> some View {
        Button { if let to = to { month = to } } label: {
            Image(systemName: icon).font(.system(size: 16, weight: .semibold)).foregroundStyle(Ink.navy).frame(width: 40, height: 42)
        }
        .disabled(to == nil).opacity(to == nil ? 0.25 : 1).accessibilityLabel(label)
    }

    private func cell(_ d: CalendarData.Day, today: String) -> some View {
        VStack(spacing: 4) {
            Button { nav.show(week: d.date) } label: {                      // the number opens that week
                HStack(spacing: 2) {
                    Text("\(Day.number(d.date))").font(.system(size: 13, weight: d.date == today ? .bold : .medium))
                        .foregroundStyle(d.date == today ? Ink.vermilion : Ink.navy)
                    if d.creatine { JarIcon(taken: true, size: 13) }
                }
                .frame(maxWidth: .infinity).frame(height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            ForEach(d.acts.prefix(3), id: \.id) { a in NavigationLink(value: Screen.activity(a.id)) { SportBadge(group: a.group, size: 28) } }
            ForEach(Array(d.planned.prefix(max(0, 3 - d.acts.count)).enumerated()), id: \.offset) { _, p in
                NavigationLink(value: Screen.plan) { SportBadge(group: p.group, size: 28, planned: true, race: p.race) }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4).frame(maxWidth: .infinity, minHeight: 66)
        .opacity(d.in_month ? 1 : 0.35)
        .overlay(alignment: .top) { Rectangle().fill(Ink.rule).frame(height: 1) }
    }
}

// MARK: - plan (races and workouts Claude or you put in)

struct PlanView: View {
    @StateObject private var data = Loader<PlanData>()
    @State private var asking: Target?
    @State private var problem: String?
    private struct Target { let kind: String; let id: Int; let name: String }

    var body: some View {
        Page(title: "Plan", offline: data.offline) {
            if let p = data.value {
                ForEach(p.races) { r in race(r) }
                ForEach(p.weeks, id: \.monday) { w in
                    Text("Week of \(Day.long(w.monday))").font(Typo.serif(20)).foregroundStyle(Ink.navy).padding(.top, 6)
                    Card { VStack(alignment: .leading, spacing: 18) { ForEach(w.items) { item($0) } } }
                }
                if p.races.isEmpty && p.weeks.isEmpty {
                    Text("Nothing planned yet. Ask Claude for a race, a running schedule or a gym workout; it shows up here, in your week and in the gym’s Start list.")
                        .foregroundStyle(Ink.muted)
                }
                if !p.claude { Text("Claude is not connected. Do that once on a computer, on the Plan page of the website.").font(.footnote).foregroundStyle(Ink.muted) }
            } else { Waiting(error: data.error) { await load() } }
        }
        .refreshable { await load() }
        .task { await load() }
        .confirmationDialog("Delete \(asking?.name ?? "")?", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }),
                            titleVisibility: .visible, presenting: asking) { t in
            Button("Delete", role: .destructive) { Task { await remove(t) } }
        }
        .alert("Not deleted", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button("OK") {} } message: { Text(problem ?? "") }
    }

    private func load() async { await data.load("/plan") }

    private func remove(_ t: Target) async {
        do { try await Cloud.shared.send("DELETE", "/plan/\(t.kind)/\(t.id)"); await load() } catch { problem = error.localizedDescription }
    }

    private func more(_ t: Target) -> some View {
        Menu { Button("Delete", role: .destructive) { asking = t } } label: {
            Image(systemName: "ellipsis").font(.system(size: 15, weight: .semibold)).foregroundStyle(Ink.muted).frame(width: 36, height: 32)
        }
        .accessibilityLabel("Options for \(t.name)")
    }

    private func race(_ r: PlanData.Race) -> some View {
        var facts = Day.full(r.day)
        if let km = r.distance_km { facts += ", \(fmt(km)) km" }
        if let goal = r.goal, !goal.isEmpty { facts += ". Goal: \(goal)" }
        return Card {
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 0) {
                    Text("\(r.days)").font(Typo.serif(36)).foregroundStyle(Ink.vermilion)
                    Text(r.days == 1 ? "day" : "days").font(.caption).foregroundStyle(Ink.muted)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(r.name).font(Typo.serif(20)).foregroundStyle(Ink.navy)
                    Text(facts).font(.subheadline).foregroundStyle(Ink.muted)
                    if let n = r.notes, !n.isEmpty { Text(n).font(.subheadline).foregroundStyle(Ink.navy) }
                }
                Spacer(minLength: 0)
                more(Target(kind: "race", id: r.id, name: r.name))
            }
        }
    }

    private func item(_ i: PlanData.Item) -> some View {
        HStack(alignment: .top, spacing: 12) {
            SportBadge(group: i.group, planned: !i.done)
            VStack(alignment: .leading, spacing: 3) {
                Text(i.name).font(Typo.serif(18)).foregroundStyle(Ink.navy)
                Text("\(i.weekday) \(Day.short(i.day))" + (i.done ? ", done" : i.on_garmin ? ", on your Garmin calendar" : "")).font(.footnote).foregroundStyle(Ink.muted)
                ForEach(Array(i.lines.enumerated()), id: \.offset) { _, l in Text(l).font(.subheadline).foregroundStyle(Ink.navy) }
                if let n = i.notes, !n.isEmpty { Text(n).font(.subheadline).foregroundStyle(Ink.muted).padding(.top, 2) }
            }
            Spacer(minLength: 0)
            more(Target(kind: "workout", id: i.id, name: i.name))
        }
        .opacity(i.done ? 0.6 : 1)
    }
}
