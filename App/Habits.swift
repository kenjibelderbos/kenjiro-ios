import Foundation
import UIKit
import UserNotifications

/// Creatine: which days it was taken, and a reminder at 21:00 on the days it was not.
/// The reminders are local notifications, one per day for the next 30 days: no push server and no internet needed.
/// Taking it removes that day's. Changes are kept in a queue until the server has them.
@MainActor
final class Habits: NSObject, ObservableObject {
    static let shared = Habits()
    @Published var openWeek = 0                    // goes up when a reminder is tapped: show the Week tab

    private static let hour = 21
    private static let category = "creatine", takenAction = "creatine.taken", prefix = "creatine-"
    private let store = UserDefaults.standard
    private var taken: Set<String> {
        get { Set(store.stringArray(forKey: "creatine.days") ?? []) }
        set { store.set(Array(newValue), forKey: "creatine.days") }
    }
    private var pending: [String: Bool] {          // day -> taken or not, still to be sent
        get { store.dictionary(forKey: "creatine.pending") as? [String: Bool] ?? [:] }
        set { store.set(newValue, forKey: "creatine.pending") }
    }
    /// Ticks made here that the shown page may not have yet: they win over the server's answer until the next one
    @Published private var changed: [String: Bool] = [:]
    func taken(_ day: String, server: Bool) -> Bool { changed[day] ?? server }
    func caughtUp() { changed = pending }

    private let off = ProcessInfo.processInfo.arguments.contains("-demo")     // CI screenshots: no permission dialog

    /// At launch, before anything else: a tap on "Taken" can be what starts the app
    func start() {
        changed = pending
        let c = UNUserNotificationCenter.current()
        c.delegate = self
        let done = UNNotificationAction(identifier: Self.takenAction, title: "Taken", options: [])
        c.setNotificationCategories([UNNotificationCategory(identifier: Self.category, actions: [done], intentIdentifiers: [], options: [])])
    }

    /// The app came to the front: ask permission (iOS asks once), plan the reminders, catch up with the server
    func appear() async {
        guard !off, Account.shared.token != nil else { return }
        plan()
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        plan()
        _ = await sync()
    }

    /// Returns the server's answer (days, streak); nil when offline: it is saved here and goes later
    @discardableResult
    func set(_ day: String, _ done: Bool) async -> [String: Any]? {
        if done { taken.insert(day) } else { taken.remove(day) }
        pending[day] = done
        changed[day] = done
        if done { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        plan()
        return await sync()
    }

    private func sync() async -> [String: Any]? {
        guard !off, let token = Account.shared.token else { return nil }
        let api = GymAPI(token: token, base: Account.server.appendingPathComponent("api/habits"))
        do {
            for (day, done) in pending {
                _ = try await api.post("/creatine", ["day": day, "done": done])
                if pending[day] == done { pending[day] = nil }        // not when it was changed again meanwhile
            }
            let r = try await api.get("/creatine")
            if let days = r["days"] as? [String] {
                var now = Set(days)
                for (day, done) in pending { if done { now.insert(day) } else { now.remove(day) } }
                taken = now
                plan()
            }
            return r
        } catch { return nil }
    }

    /// What the creatine page shows. Without this a blocked reminder looks the same as a working one.
    func status() async -> [String: Any] {
        if off { return ["state": "on", "next": "today at 21:00"] }
        let c = UNUserNotificationCenter.current(), s = await c.notificationSettings()
        guard s.authorizationStatus == .authorized, s.alertSetting == .enabled || s.lockScreenSetting == .enabled else { return ["state": "off"] }
        if s.scheduledDeliverySetting == .enabled { return ["state": "summary"] }
        plan()                                           // allowed in the iOS settings a moment ago: plan them now
        let waiting = await c.pendingNotificationRequests()
        let next = waiting.filter { $0.identifier.hasPrefix(Self.prefix) }
            .compactMap { ($0.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate() }.min()
        guard let next = next else { return ["state": "on"] }
        let time = DateFormatter(); time.dateFormat = "HH:mm"
        let day = DateFormatter(); day.dateFormat = "d MMMM"; day.locale = Locale(identifier: "en_GB")
        let cal = Calendar.current
        let when = cal.isDateInToday(next) ? "today" : cal.isDateInTomorrow(next) ? "tomorrow" : "on " + day.string(from: next)
        return ["state": "on", "next": "\(when) at \(time.string(from: next))"]
    }

    /// "Send a test": a notification five seconds from now (time to lock the phone)
    func test() {
        let n = UNMutableNotificationContent()           // no "Taken" button: a test must not count as a scoop
        n.title = "Creatine"
        n.body = "This is a test. The real one comes at \(Self.hour):00."
        n.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "test-creatine", content: n,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)))
    }

    private static func content(day: String) -> UNNotificationContent {
        let n = UNMutableNotificationContent()
        n.title = "Creatine"
        n.body = "Not taken yet today."
        n.sound = .default
        n.categoryIdentifier = category
        n.userInfo = ["day": day]
        return n
    }

    private func plan() {
        guard !off else { return }
        let c = UNUserNotificationCenter.current(), cal = Calendar(identifier: .gregorian), taken = self.taken
        for i in 0..<30 {
            guard let date = cal.date(byAdding: .day, value: i, to: Date()) else { continue }
            let day = Self.name(date), id = Self.prefix + day
            var at = cal.dateComponents([.year, .month, .day], from: date)
            at.hour = Self.hour; at.minute = 0
            if taken.contains(day) {
                c.removePendingNotificationRequests(withIdentifiers: [id])
                c.removeDeliveredNotifications(withIdentifiers: [id])
                continue
            }
            if let t = cal.date(from: at), t <= Date() { continue }           // 21:00 has passed
            c.add(UNNotificationRequest(identifier: id, content: Self.content(day: day),       // the same id replaces the earlier one
                                        trigger: UNCalendarNotificationTrigger(dateMatching: at, repeats: false)))
        }
    }

    private static func name(_ d: Date) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    fileprivate func answered(day: String?, action: String) async {
        if action == Self.takenAction, let day = day {
            let bg = BackgroundTime()
            _ = await set(day, true)                                          // an open Week screen fills the jar
            bg.end()
        } else if action == UNNotificationDefaultActionIdentifier {
            openWeek += 1
        }
    }
}

extension Habits: UNUserNotificationCenterDelegate {
    // also show it while the app is open
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let day = response.notification.request.content.userInfo["day"] as? String
        let action = response.actionIdentifier
        Task { @MainActor in
            await Habits.shared.answered(day: day, action: action)
            completionHandler()
        }
    }
}
