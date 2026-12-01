import ActivityKit
import Foundation

/// Rest timer outside the web view: a Live Activity on the lock screen / Dynamic Island. The web app decides
/// everything; this only shows what it is told (rest.update / rest.stop).
/// No phone notification at the end on purpose: the watch buzzes (owner, 1 Dec 2026).
final class Rest {
    static let shared = Rest()

    func update(_ a: [String: Any]) {
        guard let endMs = a["end"] as? Double else { return }
        let end = Date(timeIntervalSince1970: endMs / 1000)
        guard end > Date() else { return stop() }
        let state = RestAttributes.ContentState(end: end, total: max(1, a["total"] as? Int ?? 90),
                                                done: a["done"] as? String ?? "", next: a["next"] as? String ?? "")
        guard #available(iOS 16.2, *), ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        // the system greys it out a little after the end; the web app or tidy() removes it
        let content = ActivityContent(state: state, staleDate: end.addingTimeInterval(30))
        if let act = Activity<RestAttributes>.activities.first {
            Task { await act.update(content) }
        } else {
            _ = try? Activity.request(attributes: RestAttributes(workout: a["workout"] as? String ?? "Workout"),
                                      content: content, pushType: nil)
        }
    }

    func stop() {
        guard #available(iOS 16.2, *) else { return }
        for act in Activity<RestAttributes>.activities {
            Task { await act.end(nil, dismissalPolicy: .immediate) }
        }
    }

    /// When the app comes back: drop activities whose rest is over (the web view was asleep at the end)
    func tidy() {
        guard #available(iOS 16.2, *) else { return }
        for act in Activity<RestAttributes>.activities where act.content.state.end < Date() {
            Task { await act.end(nil, dismissalPolicy: .immediate) }
        }
    }
}
