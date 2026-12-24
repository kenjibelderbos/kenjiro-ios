import CryptoKit
import Foundation

/// Everything the screens read from the server (/api/app/*). Every answer is kept on the phone, so a screen that was
/// open once also opens without a connection. With its ETag the server can say "still the same" instead of sending it again.
@MainActor
final class Cloud {
    static let shared = Cloud()
    nonisolated static let demo = ProcessInfo.processInfo.arguments.contains("-demo")
    private static let base = Account.server.absoluteString + "/api/app"

    private let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("screens")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private func file(_ path: String) -> URL {
        let hash = SHA256.hash(data: Data(path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent(hash)
    }

    /// The copy on this phone, if there is one
    func saved<T: Decodable>(_ path: String) -> T? {
        guard let data = Cloud.demo ? Demo.answer(path) : try? Data(contentsOf: file(path)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    func get<T: Decodable>(_ path: String) async throws -> T {
        if Cloud.demo {
            guard let data = Demo.answer(path) else { throw AppError.offline }
            return try JSONDecoder().decode(T.self, from: data)
        }
        let file = file(path), tag = file.appendingPathExtension("etag")
        let known = FileManager.default.fileExists(atPath: file.path) ? try? String(contentsOf: tag, encoding: .utf8) : nil
        let (data, http) = try await call("GET", path, nil, etag: known)
        if http.statusCode == 304, let old = try? Data(contentsOf: file), let value = try? JSONDecoder().decode(T.self, from: old) { return value }
        let value: T
        do { value = try JSONDecoder().decode(T.self, from: data) } catch { throw AppError.message("The server sent something this version does not understand.") }
        try? data.write(to: file, options: .atomic)
        if let etag = http.value(forHTTPHeaderField: "ETag") { try? etag.write(to: tag, atomically: true, encoding: .utf8) }
        return value
    }

    /// A change: POST, PUT or DELETE. The answer's JSON comes back as data.
    @discardableResult
    func send(_ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> Data {
        if Cloud.demo { return Demo.answer(path) ?? Data("{}".utf8) }
        return try await call(method, path, body, etag: nil).0
    }

    private func call(_ method: String, _ path: String, _ body: [String: Any]?, etag: String?) async throws -> (Data, HTTPURLResponse) {
        guard let token = Account.shared.token, let url = URL(string: Cloud.base + path) else { throw AppError.message("Not logged in.") }
        // routing and syncing wait for other servers, so changes get longer than screens
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: method == "GET" ? 15 : 60)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let etag = etag { req.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        if let body = body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data: Data, resp: URLResponse
        do { (data, resp) = try await URLSession.shared.data(for: req) } catch {
            if Task.isCancelled { throw CancellationError() }
            throw AppError.offline
        }
        guard let http = resp as? HTTPURLResponse else { throw AppError.offline }
        guard (200..<300).contains(http.statusCode) || http.statusCode == 304 else {
            if http.statusCode == 401 { Account.shared.logOut() }
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            throw AppError.server(http.statusCode, json?["error"] as? String)
        }
        return (data, http)
    }

    /// Once per start: the screens you may want at the gym or on the road, ready for when there is no signal
    func prepareOffline() async {
        guard !Cloud.demo, Account.shared.token != nil else { return }
        let _: WeekData? = try? await get("/week")
        let _: MapLines? = try? await get("/map/lines")
        let _: GymHistory? = try? await get("/gym/history?page=1")
        let _: ExerciseList? = try? await get("/gym/exercises")
        let _: CreatineData? = try? await get("/creatine")
        let _: PlanData? = try? await get("/plan")
        let _: SavedRoutes? = try? await get("/routes")
        prune()
    }

    func wipe() {
        for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] { try? FileManager.default.removeItem(at: f) }
    }

    /// Screens not opened for three months go
    private func prune() {
        let old = Date().addingTimeInterval(-90 * 86400)
        for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            if let d = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, d < old { try? FileManager.default.removeItem(at: f) }
        }
    }
}

/// One screen's data: the saved copy at once, then the newest
@MainActor
final class Loader<T: Decodable>: ObservableObject {
    @Published private(set) var value: T?
    @Published private(set) var offline = false
    @Published private(set) var error: String?
    private var path = ""

    /// Returns true when the server answered
    @discardableResult
    func load(_ path: String) async -> Bool {
        if path != self.path {
            self.path = path
            error = nil
            if let old: T = Cloud.shared.saved(path) { value = old }      // else the previous page stays until the answer is there
        }
        do {
            let new: T = try await Cloud.shared.get(path)
            guard path == self.path else { return false }
            value = new; offline = false; error = nil
            return true
        } catch is CancellationError {
            return false
        } catch {
            guard path == self.path else { return false }
            if case AppError.offline = error { offline = true }
            let old: T? = Cloud.shared.saved(path)
            value = old
            if old == nil { self.error = error.localizedDescription }
            return false
        }
    }
}
