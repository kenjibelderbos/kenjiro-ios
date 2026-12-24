import SwiftUI

// History and records of the gym (the Gym tab's other two sections; also opened from the week's body map)

struct HistoryList: View {
    @StateObject private var first = Loader<GymHistory>()
    @State private var older: [GymHistory.Item] = []
    @State private var page = 1
    @State private var more: Bool?
    @State private var busy = false

    private var items: [GymHistory.Item] {
        let new = first.value?.items ?? [], known = Set(new.map(\.id))
        return new + older.filter { !known.contains($0.id) }           // a workout finished meanwhile shifts the pages
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            if let h = first.value {
                if first.offline { OfflineNote() }
                Text("\(h.total) workouts").font(.subheadline).foregroundStyle(Ink.muted)
                let shown = items
                ForEach(Array(shown.enumerated()), id: \.element.id) { i, w in
                    if i == 0 || shown[i - 1].start.prefix(7) != w.start.prefix(7) {
                        Text(Day.month(w.start)).font(Typo.serif(20)).foregroundStyle(Ink.navy).padding(.top, i == 0 ? 0 : 10)
                    }
                    NavigationLink(value: Screen.workout(w.id)) { row(w) }.buttonStyle(.plain)
                }
                if more ?? h.more {
                    Button { Task { await next() } } label: { Text(busy ? "Loading…" : "Older workouts") }
                        .buttonStyle(QuietButtonStyle(wide: true)).disabled(busy)
                }
            } else { Waiting(error: first.error) { await load() } }
        }
        .task { await load() }
    }

    private func load() async { await first.load("/gym/history?page=1") }

    private func next() async {
        busy = true
        if let h: GymHistory = try? await Cloud.shared.get("/gym/history?page=\(page + 1)") { page += 1; older += h.items; more = h.more }
        busy = false
    }

    private func row(_ w: GymHistory.Item) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline) {
                    Text(w.name).font(Typo.serif(19)).foregroundStyle(Ink.navy).lineLimit(1)
                    Spacer()
                    Text("\(w.weekday.prefix(3)) \(Day.short(w.start))").font(.footnote).foregroundStyle(Ink.muted)
                }
                Text("\(w.duration) · \(grouped(w.volume)) kg · \(w.exercises.count) exercises").font(.footnote).foregroundStyle(Ink.muted)
                ForEach(Array(w.exercises.enumerated()), id: \.offset) { _, e in
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(e.sets) × \(e.name)").lineLimit(1)
                        Spacer(minLength: 10)
                        Text(e.best).foregroundStyle(Ink.muted).monospacedDigit().fixedSize()
                    }
                    .font(.subheadline).foregroundStyle(Ink.navy.opacity(0.9))
                }
            }
        }
    }
}

struct ExercisesList: View {
    @StateObject private var data = Loader<ExerciseList>()
    @State private var query = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let d = data.value {
                if data.offline { OfflineNote() }
                VStack(spacing: 4) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(Ink.muted)
                        TextField("Search exercises or muscles", text: $query).autocorrectionDisabled().textInputAutocapitalization(.never).foregroundStyle(Ink.navy)
                    }
                    .padding(.vertical, 6)
                    Rectangle().fill(Ink.navy.opacity(0.5)).frame(height: 1)
                }
                let found = d.items.filter { query.isEmpty || ($0.name + " " + $0.muscles.joined(separator: " ")).localizedCaseInsensitiveContains(query) }
                Card(padding: 0) {
                    LazyVStack(spacing: 0) {
                        ForEach(found) { e in
                            NavigationLink(value: Screen.exercise(e.name)) {
                                HStack(alignment: .firstTextBaseline, spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(e.name).font(.system(size: 16, weight: .semibold)).foregroundStyle(Ink.navy).multilineTextAlignment(.leading)
                                        if !e.muscles.isEmpty { Text(e.muscles.joined(separator: ", ")).font(.caption).foregroundStyle(Ink.muted) }
                                    }
                                    Spacer(minLength: 0)
                                    Text("\(e.sessions)× · \(Day.short(e.last))").font(.footnote).foregroundStyle(Ink.muted).fixedSize()
                                }
                                .padding(.horizontal, 14).padding(.vertical, 12).contentShape(Rectangle())
                                .overlay(alignment: .bottom) { Rectangle().fill(Ink.rule).frame(height: 1) }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if found.isEmpty { Text("Nothing found.").foregroundStyle(Ink.muted) }
            } else { Waiting(error: data.error) { await data.load("/gym/exercises") } }
        }
        .task { await data.load("/gym/exercises") }
    }
}

/// Records and every session of one exercise; in a sheet during a workout, as a page elsewhere
struct ExerciseHistoryView: View {
    let name: String
    var links = true
    @StateObject private var data = Loader<ExerciseHistory>()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let h = data.value {
                if data.offline { OfflineNote() }
                Text((h.muscles + ["\(h.count) sessions"]).joined(separator: " · ")).font(.subheadline).foregroundStyle(Ink.muted)
                Card {
                    HStack(alignment: .top) {
                        record("Heaviest", h.records.heaviest?.weight, h.records.heaviest?.reps.map { "kg × \(fmt($0))" })
                        record("1RM (est.)", h.records.e1rm?.value?.rounded(), "kg")
                        record("Set volume", h.records.set_volume?.value?.rounded(), "kg")
                    }
                }
                ForEach(Array(h.sessions.enumerated()), id: \.offset) { _, s in
                    if links { NavigationLink(value: Screen.workout(s.workout_id)) { session(s) }.buttonStyle(.plain) } else { session(s) }
                }
                if h.sessions.isEmpty { Text("No finished sets yet.").foregroundStyle(Ink.muted) }
            } else { Waiting(error: data.error) { await load() } }
        }
        .task { await load() }
    }

    private func load() async {
        var allowed = CharacterSet.urlQueryAllowed; allowed.remove(charactersIn: "&+=?")
        await data.load("/gym/exercise?name=" + (name.addingPercentEncoding(withAllowedCharacters: allowed) ?? name))
    }

    private func record(_ label: String, _ value: Double?, _ unit: String?) -> some View {
        StatCell(label: label, value: value.map { fmt($0) } ?? "–", unit: value == nil ? "" : unit ?? "", size: 22).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func session(_ s: ExerciseHistory.Session) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(Day.full(s.date)).font(Typo.serif(17)).foregroundStyle(Ink.navy)
                    Spacer()
                    Text(s.workout).font(.footnote).foregroundStyle(Ink.muted).lineLimit(1)
                }
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 5) {
                    ForEach(Array(s.sets.enumerated()), id: \.offset) { i, e in
                        let n = s.sets.prefix(i + 1).filter { $0.kind == "N" }.count
                        (Text(e.kind == "N" ? "\(n)  " : "\(e.kind)  ").bold().foregroundColor(e.kind == "N" ? Ink.muted : Ink.gold)
                            + Text("\(fmt(e.weight ?? 0)) kg × \(fmt(e.reps ?? 0))"))
                            .font(.subheadline).monospacedDigit().foregroundColor(Ink.navy)
                    }
                }
                if let m = s.e1rm, m > 0 { Text("Est. 1RM \(m) kg").font(.caption).foregroundStyle(Ink.muted) }
            }
        }
    }
}
