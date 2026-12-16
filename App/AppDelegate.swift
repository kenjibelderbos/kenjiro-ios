import SwiftUI
import UIKit

@main
struct KenjiroApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var account = Account.shared
    @StateObject private var gym = GymStore()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(account)
                .environmentObject(gym)
                .onOpenURL { url in _ = Garmin.shared.handle(url: url) }   // Garmin Connect returns here
                .onAppear { EventHub.shared.gym = gym; gym.appear() }      // watch messages -> the workout
        }
        .onChange(of: phase) { p in
            if p == .active { Rest.shared.tidy(); gym.appear(); Task { await Habits.shared.appear() } }   // sync + watch heartbeat, whatever tab is open
            EventHub.shared.emit("app.state", ["state": p == .background ? "background" : "active"])
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        Garmin.shared.start(events: EventHub.shared)
        Habits.shared.start()
        // native chrome in the house colours
        let tab = UITabBarAppearance()
        tab.configureWithOpaqueBackground()
        tab.backgroundColor = UIColor(Ink.paperHi)
        tab.shadowColor = UIColor(Ink.rule)
        for item in [tab.stackedLayoutAppearance, tab.inlineLayoutAppearance, tab.compactInlineLayoutAppearance] {
            item.normal.iconColor = UIColor(Ink.muted)
            item.normal.titleTextAttributes = [.foregroundColor: UIColor(Ink.muted), .font: UIFont.systemFont(ofSize: 10, weight: .semibold)]
            item.selected.iconColor = UIColor(Ink.vermilion)
            item.selected.titleTextAttributes = [.foregroundColor: UIColor(Ink.vermilion), .font: UIFont.systemFont(ofSize: 10, weight: .semibold)]
        }
        UITabBar.appearance().standardAppearance = tab
        UITabBar.appearance().scrollEdgeAppearance = tab
        return true
    }
}

/// Garmin / app events go to every live web view (the watch page listens)
final class EventHub: GarminEvents {
    static let shared = EventHub()
    private var views = NSHashTable<ShellViewController>.weakObjects()
    weak var gym: GymStore?
    func add(_ v: ShellViewController) { views.add(v) }
    func emit(_ name: String, _ data: [String: Any]) {
        for v in views.allObjects { v.emit(name, data) }
        if name == "garmin.message" {
            let msg = data["data"]
            // the watch can wake us in the background (Bluetooth): finish answering it before iOS suspends us
            Task { @MainActor in
                let bg = BackgroundTime()
                self.gym?.watchMessage(msg)
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                bg.end()
            }
        } else if name == "garmin.status" || name == "garmin.device" {
            Task { @MainActor in self.gym?.sendWatchState() }
        }
    }
}

/// A few seconds of background time
@MainActor final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid
    init() { id = UIApplication.shared.beginBackgroundTask { [weak self] in Task { @MainActor in self?.end() } } }
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id); id = .invalid
    }
}
