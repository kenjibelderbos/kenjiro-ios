import SwiftUI

// MARK: - Gym tab

struct GymTab: View {
    @EnvironmentObject var store: GymStore
    @State private var section = Section.workout
    enum Section: String, CaseIterable { case workout = "Workout", history = "History", exercises = "Exercises" }

    var body: some View {
        NavigationStack {
            ZStack {
                PaperBackground()
                if let s = store.session { WorkoutView(session: s) } else {
                    VStack(spacing: 0) {
                        sections
                        switch section {
                        case .workout: StartView()
                        case .history: ScrollView { HistoryList().padding(16) }
                        case .exercises: ScrollView { ExercisesList().padding(16) }
                        }
                    }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .screens()
        }
        .tint(Ink.vermilion)
        .onAppear { store.appear() }
        .alert("Gym", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(store.error ?? "") }
        .overlay(alignment: .top) {
            if let n = store.notice {
                Text(n).font(.subheadline.weight(.medium)).foregroundStyle(Ink.paperHi).multilineTextAlignment(.center)
                    .padding(.horizontal, 16).padding(.vertical, 11).background(Ink.navy, in: RoundedRectangle(cornerRadius: 2))
                    .padding(.horizontal, 20).padding(.top, 6)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task { try? await Task.sleep(nanoseconds: 3_500_000_000); withAnimation { store.notice = nil } }
            }
        }
        .animation(.easeOut(duration: 0.25), value: store.notice)
    }
}

extension GymTab {
    /// Underlined tabs, as on the site
    private var sections: some View {
        HStack(spacing: 0) {
            ForEach(Section.allCases, id: \.self) { s in
                Button { section = s } label: {
                    Text(s.rawValue).font(.system(size: 14, weight: .semibold)).foregroundStyle(section == s ? Ink.vermilion : Ink.muted)
                        .frame(maxWidth: .infinity).frame(height: 44)
                        .overlay(alignment: .bottom) { Rectangle().fill(section == s ? Ink.vermilion : .clear).frame(height: 2) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(section == s ? .isSelected : [])
            }
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Ink.rule).frame(height: 1) }
    }
}

// MARK: - start: templates from your history

struct StartView: View {
    @EnvironmentObject var store: GymStore
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Workout").font(Typo.serif(34)).foregroundStyle(Ink.navy)
                    Spacer()
                    NavigationLink(value: Screen.watch) { Caps("Watch", color: Ink.vermilion) }
                }
                .padding(.top, 8)
                Button { store.start(template: nil) } label: { Text("Start an empty workout") }
                    .buttonStyle(PrimaryButtonStyle())
                if store.pendingCount > 0 {
                    HStack(spacing: 8) {
                        Circle().fill(Ink.gold).frame(width: 7, height: 7)
                        Text("\(store.pendingCount) change(s) waiting to upload").font(.footnote).foregroundStyle(Ink.muted)
                    }
                }
                if !store.pack.templates.isEmpty {
                    Text("Templates").font(Typo.serif(20, bold: false)).foregroundStyle(Ink.navy).padding(.top, 8)
                    ForEach(store.pack.templates) { t in
                        Button { store.start(template: t) } label: { TemplateCard(t: t) }.buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 30)
        }
        .refreshable { await store.refreshPack() }
    }
}

struct TemplateCard: View {
    let t: GymPack.Template
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(t.name).font(Typo.serif(20)).foregroundStyle(Ink.navy)
                    Spacer()
                    if let last = t.last { Text(Self.when(last)).font(.footnote).foregroundStyle(Ink.muted) }
                }
                ForEach(Array(t.exercises.prefix(6).enumerated()), id: \.offset) { _, e in
                    Text("\(e.sets.filter { $0.kind != "W" }.count) × \(e.name)").font(.subheadline).foregroundStyle(Ink.navy.opacity(0.85))
                }
                if t.exercises.count > 6 { Text("+\(t.exercises.count - 6) more").font(.subheadline).foregroundStyle(Ink.muted) }
            }
        }
    }
    static func when(_ iso: String) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: String(iso.prefix(10))) else { return "" }
        let o = DateFormatter(); o.dateFormat = "d MMM"; return "Last: " + o.string(from: d)
    }
}

// MARK: - the live workout

struct WorkoutView: View {
    @EnvironmentObject var store: GymStore
    let session: GymSession
    @State private var adding = false
    @State private var confirmFinish = false
    @State private var confirmDiscard = false

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                LazyVStack(spacing: 14) {
                    ForEach(session.exercises) { ex in ExerciseCard(ex: ex, supersetIndex: supersetIndex(ex)) }
                    Button { adding = true } label: { Text("+ Add exercise") }.buttonStyle(QuietButtonStyle(wide: true)).padding(.top, 4)
                    Button(role: .destructive) { confirmDiscard = true } label: {
                        Caps("Discard workout", color: Ink.vermilion)
                    }.padding(.vertical, 14)
                }
                .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, store.restEnd != nil ? 150 : 40)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .overlay(alignment: .bottom) { if store.restEnd != nil { RestBar().transition(.move(edge: .bottom)) } }
        .animation(.easeOut(duration: 0.25), value: store.restEnd != nil)
        .sheet(isPresented: $adding) { AddExerciseSheet { store.addExercise($0) } }
        .confirmationDialog("Finish workout?", isPresented: $confirmFinish, titleVisibility: .visible) {
            Button("Finish") { store.finish() }
        } message: { Text(unfinished > 0 ? "\(unfinished) unfinished set(s) will be dropped." : "Nice work.") }
        .confirmationDialog("Discard this workout?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { store.discard() }
        } message: { Text("Nothing will be saved.") }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) } }
        }
    }

    private var unfinished: Int { session.exercises.reduce(0) { $0 + $1.sets.filter { !$0.done }.count } }

    private func supersetIndex(_ ex: GymExercise) -> Int? {
        guard let g = ex.superset else { return nil }
        var order: [Int] = []
        for e in session.exercises { if let x = e.superset, !order.contains(x) { order.append(x) } }
        return order.firstIndex(of: g)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(session.name).font(Typo.serif(24)).foregroundStyle(Ink.navy).lineLimit(1)
                HStack(spacing: 6) {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(elapsed).monospacedDigit()
                    }
                    Text("· \(store.doneSets) sets · \(fmt(store.volume)) kg")
                    Circle().fill(store.online ? Ink.field : Ink.gold).frame(width: 7, height: 7)
                        .accessibilityLabel(store.online ? "Online" : "Offline, \(store.pendingCount) waiting")
                }
                .font(.footnote).foregroundStyle(Ink.muted)
            }
            Spacer()
            Button { confirmFinish = true } label: { Text("Finish") }.buttonStyle(PrimaryButtonStyle(wide: false))
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .background(Ink.paper.opacity(0.96))
        .overlay(alignment: .bottom) { Rectangle().fill(Ink.rule).frame(height: 1) }
    }

    private var elapsed: String {
        let s = max(0, Int(Date().timeIntervalSince(store.startedAt)))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - one exercise: Set · Previous · kg · Reps · ✓

struct ExerciseCard: View {
    @EnvironmentObject var store: GymStore
    let ex: GymExercise
    let supersetIndex: Int?
    @State private var history = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    if let i = supersetIndex {
                        Text("SUPERSET").font(.system(size: 10, weight: .bold)).tracking(1.4).foregroundStyle(Ink.paperHi)
                            .padding(.horizontal, 6).padding(.vertical, 2).background(Ink.superset(i), in: RoundedRectangle(cornerRadius: 2))
                    }
                    Button { history = true } label: {                      // earlier sessions of this exercise
                        Text(ex.name).font(Typo.serif(19)).foregroundStyle(Ink.vermilion).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(.plain).accessibilityHint("Shows earlier sessions")
                    Text(([((ex.muscles ?? []).prefix(3).joined(separator: ", "))].filter { !$0.isEmpty } + [(ex.sides == 2 ? "each leg · " : "") + "rest \(mmss(ex.rest_s ?? 90))"]).joined(separator: " · "))
                        .font(.caption).foregroundStyle(Ink.muted)
                }
                Spacer()
                Menu {
                    Button("Superset with next") { store.superset(ex) }
                    Button("Move up") { store.move(ex, -1) }
                    Button("Move down") { store.move(ex, 1) }
                    Button("Remove exercise", role: .destructive) { store.removeExercise(ex) }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 15, weight: .semibold)).foregroundStyle(Ink.navy)
                        .frame(width: 36, height: 32).overlay(RoundedRectangle(cornerRadius: 2).stroke(Ink.rule))
                }
            }
            HStack(spacing: 0) {
                Caps("Set").frame(width: 40, alignment: .center)
                Caps("Previous").frame(maxWidth: .infinity, alignment: .leading)
                Caps("kg").frame(width: 66)
                Caps("Reps").frame(width: 66)
                Color.clear.frame(width: 44)
            }
            .padding(.top, 4)
            ForEach(Array(ex.sets.enumerated()), id: \.element.id) { i, set in
                SetRow(ex: ex, set: set, label: label(i, set))
            }
            Button { store.addSet(to: ex) } label: {
                Text("+ Add set").font(.subheadline.weight(.medium)).foregroundStyle(Ink.navy)
                    .frame(maxWidth: .infinity).padding(.vertical, 10)
                    .background(Ink.rule.opacity(0.5), in: RoundedRectangle(cornerRadius: 2))
            }
            .padding(.top, 2)
        }
        .padding(14)
        .background(Ink.paperHi, in: RoundedRectangle(cornerRadius: 2))
        .overlay(RoundedRectangle(cornerRadius: 2).stroke(Ink.rule, lineWidth: 1))
        .overlay(alignment: .leading) { if let i = supersetIndex { Rectangle().fill(Ink.superset(i)).frame(width: 3) } }
        .sheet(isPresented: $history) {
            Page(title: ex.name) { ExerciseHistoryView(name: ex.name, links: false) }.padding(.top, 18).background(PaperBackground())
                .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
    }

    private func label(_ i: Int, _ set: GymSet) -> String {
        if set.kind != "N" { return set.kind }
        return String(ex.sets.prefix(i + 1).filter { $0.kind == "N" }.count)
    }
}

func mmss(_ s: Int) -> String { String(format: "%d:%02d", max(0, s) / 60, max(0, s) % 60) }

struct SetRow: View {
    @EnvironmentObject var store: GymStore
    let ex: GymExercise
    let set: GymSet
    let label: String
    private var firstLeg: Bool { self.set.half == true && !self.set.done }

    var body: some View {
        HStack(spacing: 0) {
            Button { store.cycleKind(set) } label: {
                Text(label).font(.system(size: 15, weight: .bold))
                    .foregroundStyle(set.kind == "W" ? Ink.gold : set.kind == "N" ? Ink.navy : Ink.vermilion)
                    .frame(width: 32, height: 32).background(Ink.rule.opacity(0.45), in: RoundedRectangle(cornerRadius: 2))
            }
            .frame(width: 40)
            Text(set.prev.map { "\(fmt($0.weight)) × \(fmt($0.reps))" } ?? "–")
                .font(.subheadline).foregroundStyle(Ink.muted).frame(maxWidth: .infinity, alignment: .leading)
            NumberField(value: set.weight, placeholder: fmt(set.prev?.weight), decimal: true) { store.setValue(set, weight: .some($0)) }
                .frame(width: 60).padding(.horizontal, 3)
            NumberField(value: set.reps, placeholder: fmt(set.prev?.reps), decimal: false) { store.setValue(set, reps: .some($0)) }
                .frame(width: 60).padding(.horizontal, 3)
            Button { store.toggle(set, in: ex) } label: {
                Group {
                    if firstLeg { Text("1/2").font(.system(size: 13, weight: .bold)) }        // one-leg lift: the other leg is next
                    else { Image(systemName: "checkmark").font(.system(size: 15, weight: .bold)) }
                }
                .foregroundStyle(set.done ? Ink.paperHi : firstLeg ? Ink.field : Ink.navy.opacity(0.3))      // open = faint, so done stands out
                .frame(width: 38, height: 34)
                .background(set.done ? Ink.field : Ink.rule.opacity(0.45), in: RoundedRectangle(cornerRadius: 2))
                .overlay(RoundedRectangle(cornerRadius: 2).stroke(firstLeg ? Ink.field : .clear, lineWidth: 1.5))
            }
            .frame(width: 44)
        }
        .padding(.vertical, 4)
        .background(set.done ? Ink.fieldTint : .clear, in: RoundedRectangle(cornerRadius: 2))
        .swipeActions { Button("Delete", role: .destructive) { store.removeSet(set) } }
        .contextMenu { Button("Delete set", role: .destructive) { store.removeSet(set) } }
    }
}

/// kg / reps input: a quiet filled box, number pad, saves when you leave the field
struct NumberField: View {
    let value: Double?
    let placeholder: String
    let decimal: Bool
    let commit: (Double?) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: $text)
            .keyboardType(decimal ? .decimalPad : .numberPad)
            .multilineTextAlignment(.center)
            .font(.system(size: 17, weight: .medium).monospacedDigit())
            .foregroundStyle(Ink.navy)
            .padding(.vertical, 7)
            .background(Ink.rule.opacity(focused ? 0.7 : 0.4), in: RoundedRectangle(cornerRadius: 2))
            .overlay(RoundedRectangle(cornerRadius: 2).stroke(focused ? Ink.vermilion : .clear, lineWidth: 1))
            .focused($focused)
            .onAppear { text = fmt(value) }
            .onChange(of: value) { v in if !focused { text = fmt(v) } }
            .onChange(of: focused) { f in
                guard !f else { return }
                let v = Double(text.replacingOccurrences(of: ",", with: "."))
                if v != value { commit(v) }
            }
    }
}

// MARK: - rest bar (shared with the watch; also on the lock screen)

struct RestBar: View {
    @EnvironmentObject var store: GymStore
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let left = max(0, (store.restEnd ?? .now).timeIntervalSinceNow)
            VStack(spacing: 10) {
                GeometryReader { g in
                    Rectangle().fill(Ink.vermilion)
                        .frame(width: g.size.width * min(1, left / Double(max(1, store.restTotal))))
                }
                .frame(height: 3)
                HStack(spacing: 12) {
                    Button("−15") { store.adjustRest(-15) }.buttonStyle(RestButtonStyle())
                    VStack(spacing: 2) {
                        Caps("Rest", color: Ink.paperHi.opacity(0.7))
                        Text(mmss(Int(left.rounded(.up)))).font(Typo.serif(34)).monospacedDigit().foregroundStyle(Ink.paperHi)
                    }
                    .frame(maxWidth: .infinity)
                    Button("+15") { store.adjustRest(15) }.buttonStyle(RestButtonStyle())
                    Button("Skip") { store.skipRest() }
                        .font(.system(size: 13, weight: .semibold)).tracking(1.4).textCase(.uppercase)
                        .foregroundStyle(Ink.paperHi).padding(.horizontal, 16).padding(.vertical, 12)
                        .background(Ink.vermilion, in: RoundedRectangle(cornerRadius: 2))
                }
                .padding(.horizontal, 16).padding(.bottom, 12)
            }
            .background(Ink.navy)
            .onChange(of: left <= 0) { over in if over { store.restOver() } }
        }
    }
}

struct RestButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 15, weight: .semibold)).foregroundStyle(Ink.paperHi)
            .frame(width: 54, height: 44).overlay(RoundedRectangle(cornerRadius: 2).stroke(Ink.paperHi.opacity(0.5)))
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

// MARK: - add exercise

struct AddExerciseSheet: View {
    @EnvironmentObject var store: GymStore
    @Environment(\.dismiss) var dismiss
    let pick: (String) -> Void
    @State private var query = ""
    private var names: [String] { store.pack.library.map(\.name) }

    var body: some View {
        NavigationStack {
            List {
                if !query.isEmpty && !names.contains(where: { $0.caseInsensitiveCompare(query) == .orderedSame }) {
                    Button { pick(query); dismiss() } label: { Text("Add “\(query)”").foregroundStyle(Ink.vermilion) }
                }
                ForEach(names.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }, id: \.self) { name in
                    Button { pick(name); dismiss() } label: { Text(name).foregroundStyle(Ink.navy) }
                }
            }
            .scrollContentBackground(.hidden)
            .background(PaperBackground())
            .searchable(text: $query, prompt: "Search exercises")
            .navigationTitle("Add exercise").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .tint(Ink.vermilion)
    }
}
