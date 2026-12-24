import Foundation

// The answers of /api/app/* (server: app/phone.py). Names are the server's.

struct Badge: Decodable, Hashable { var id: Int; var group: String; var name: String }
struct Planned: Decodable, Hashable { var group: String; var name: String; var race: Bool }

struct WeekData: Decodable {
    var today, monday, sunday, prev: String
    var next, synced: String?
    var days: [Day]
    var totals: Totals
    var race: NextRace?
    var creatine_label: [String]
    var muscles: [String: Int]
    var routes: [String]
    struct Day: Decodable {
        var date, weekday: String
        var acts: [Badge]
        var planned: [Planned]
        var km: Double
        var time_s: Int
        var creatine: Bool
    }
    struct Totals: Decodable { var count: Int; var run_km, ride_km: Double; var gym_count, padel_count: Int }
    struct NextRace: Decodable { var name: String; var days: Int }
}

struct CalendarData: Decodable {
    var month, title, today, prev: String
    var next: String?
    var totals: [Total]
    var active_days: Int
    var days: [Day]
    struct Total: Decodable { var group, label: String; var count: Int }
    struct Day: Decodable { var date: String; var in_month: Bool; var acts: [Badge]; var planned: [Planned]; var creatine: Bool }
}

struct Stat: Decodable, Hashable { var label, value, unit: String }

struct ActivityData: Decodable {
    var kind: String                    // "route" or "gym"
    var id: Int?
    var group, name, weekday, start: String
    var place: String?
    var headline: [Stat]
    var prev, next: Int?
    // route
    var on_foot: Bool?
    var polyline: String?
    var streams: Streams?
    // gym
    var muscles: [String: Int]?
    var exercises: [Exercise]?
    struct Exercise: Decodable { var name: String; var muscles: [String]; var volume: Int; var sets: [Entry] }
    struct Entry: Decodable { var label, kind: String; var weight, reps: Double?; var extra: String? }
}

/// Recorded values against time and distance, at most 900 points
struct Streams: Decodable {
    var t, d, lat, lng, alt, hr, speed, cad, power: [Double?]?
}

struct GymHistory: Decodable {
    var items: [Item]
    var more: Bool
    var total: Int
    struct Item: Decodable, Identifiable {
        var id: Int
        var name, weekday, start, duration: String
        var volume: Int
        var exercises: [Row]
    }
    struct Row: Decodable { var name: String; var sets: Int; var best: String }
}

struct ExerciseList: Decodable {
    var items: [Item]
    struct Item: Decodable, Identifiable { var name: String; var sessions: Int; var last: String; var muscles: [String]; var id: String { name } }
}

struct ExerciseHistory: Decodable {
    var name: String
    var muscles: [String]
    var count: Int
    var records: Records
    var sessions: [Session]
    struct Records: Decodable { var heaviest, e1rm, set_volume: Record? }
    struct Record: Decodable { var weight, reps, value: Double? }
    struct Session: Decodable { var date, workout: String; var workout_id: Int; var e1rm: Int?; var sets: [Entry] }
    struct Entry: Decodable { var kind: String; var weight, reps: Double? }
}

struct CreatineData: Decodable {
    var today: String
    var days: [String]
    var streak, total, last30, percent: Int
    var full: Bool
    var scoops_left: Int
    var full_on: String
    var fill_days, empty_days: Int
}

struct PlanData: Decodable {
    var races: [Race]
    var weeks: [Week]
    var claude: Bool
    struct Race: Decodable, Identifiable { var id: Int; var name, group, day: String; var days: Int; var distance_km: Double?; var goal, notes: String? }
    struct Week: Decodable { var monday: String; var items: [Item] }
    struct Item: Decodable, Identifiable { var id: Int; var group, name, weekday, day: String; var done, on_garmin: Bool; var lines: [String]; var notes: String? }
}

struct MapLines: Decodable {
    var lines: [Line]
    var popular: Bool
    struct Line: Decodable { var p, place, group: String }
}

struct RouteAnswer: Decodable {
    var coords: [[Double?]]             // lng, lat, height
    var length_m, ascent_m: Int
    var surface: Surface
    struct Surface: Codable { var paved, unpaved, unknown: Int }
}

struct SavedRoutes: Decodable {
    var routes: [Item]
    struct Item: Decodable, Identifiable { var id: Int; var name, mode: String; var distance_m, ascent_m: Int }
}

struct SavedRoute: Decodable {
    var id: Int
    var name, mode: String
    var distance_m, ascent_m, unpaved_m: Int
    var points: [[Double]]              // lat, lng
    var track: [[Double?]]
}
