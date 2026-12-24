import SwiftUI

/// Screens that open on top of a tab, from anywhere
enum Screen: Hashable {
    case activity(Int), workout(Int), calendar(String), creatine, plan, history, exercises, exercise(String), watch
}

enum AppTab: Hashable { case week, gym, map, routes }

@MainActor
final class Nav: ObservableObject {
    @Published var tab: AppTab = .week
    @Published var weekPath: [Screen] = []
    @Published var week: String?                 // any day in the shown week; nil = this week

    init() {
        // CI screenshots: -tab map, -open creatine
        let args = ProcessInfo.processInfo.arguments
        func value(_ key: String) -> String? { args.firstIndex(of: key).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        guard Cloud.demo else { return }
        tab = ["gym": .gym, "map": .map, "routes": .routes][value("-tab") ?? ""] ?? .week
        let screens: [String: Screen] = ["activity": .activity(1), "strength": .activity(2), "calendar": .calendar("2026-12"), "creatine": .creatine,
                                         "plan": .plan, "history": .history, "exercises": .exercises, "exercise": .exercise("Bench Press (Dumbbell)"), "watch": .watch]
        if let s = screens[value("-open") ?? ""] { weekPath = [s] }
    }

    func show(week day: String) { week = day; weekPath = []; tab = .week }
}

extension View {
    /// Every navigation stack can open every screen
    func screens() -> some View {
        navigationDestination(for: Screen.self) { screen in
            switch screen {
            case .activity(let id): ActivityView(start: "/activity/\(id)")
            case .workout(let id): ActivityView(start: "/gym/workout/\(id)")
            case .calendar(let month): CalendarView(month: month)
            case .creatine: CreatineView()
            case .plan: PlanView()
            case .history: Page(title: "History") { HistoryList() }
            case .exercises: Page(title: "Exercises") { ExercisesList() }
            case .exercise(let name): Page(title: name) { ExerciseHistoryView(name: name) }
            case .watch: WatchView()
            }
        }
    }
}
