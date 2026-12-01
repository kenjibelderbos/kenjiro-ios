import ActivityKit
import Foundation

/// The rest timer as a Live Activity (lock screen + Dynamic Island). Shared by the app and the widget.
struct RestAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var end: Date          // when the rest is over
        var total: Int         // seconds, for the progress bar (follows -15 / +15)
        var done: String       // the set just done, e.g. "Bench Press · 60 × 8"
        var next: String       // what comes next, e.g. "Bench Press 60 × 8" or "Next: Squat"
    }
    var workout: String
}
