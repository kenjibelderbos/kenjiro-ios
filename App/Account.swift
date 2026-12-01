import Foundation
import Security

/// The API token, kept in the Keychain (never in JavaScript, never in UserDefaults). One login gives the token;
/// the web tabs turn it into their own session via /auth/app.
final class Account: ObservableObject {
    static let shared = Account()
    static let server = URL(string: "https://app.kenjiro.eu")!
    private static let service = "eu.kenjiro.app.token"

    @Published private(set) var token: String?
    @Published private(set) var username: String?

    init() {
        token = Self.keychainRead()
        username = UserDefaults.standard.string(forKey: "username")
    }

    var isLoggedIn: Bool { token != nil }

    func logIn(username: String, password: String) async throws {
        var req = URLRequest(url: Self.server.appendingPathComponent("api/login"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["username": username, "password": password, "device": "iphone"])
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200, let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let t = json["token"] as? String else {
            throw code == 401 ? AppError.message("Wrong username or password.")
                : code == 429 ? AppError.message("Too many tries. Wait a minute.")
                : AppError.message("Can't reach the server (\(code)).")
        }
        Self.keychainWrite(t)
        UserDefaults.standard.set(username, forKey: "username")
        await MainActor.run { self.token = t; self.username = username }
    }

    func logOut() {
        Self.keychainDelete()
        token = nil
    }

    // MARK: Keychain

    private static func query() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "api"]
    }
    private static func keychainRead() -> String? {
        var q = query(); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    private static func keychainWrite(_ token: String) {
        keychainDelete()
        var q = query()
        q[kSecValueData as String] = Data(token.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock   // background sync can read it
        SecItemAdd(q as CFDictionary, nil)
    }
    private static func keychainDelete() { SecItemDelete(query() as CFDictionary) }
}

enum AppError: LocalizedError {
    case message(String)
    case offline
    case server(Int, String?)
    var errorDescription: String? {
        switch self {
        case .message(let m): return m
        case .offline: return "No connection."
        case .server(let c, let m): return m ?? "Server error \(c)."
        }
    }
}

/// /api/gym/* with the Keychain token
struct GymAPI {
    let token: String
    var base = Account.server.appendingPathComponent("api/gym")

    func get(_ path: String) async throws -> [String: Any] { try await call("GET", path, nil) }
    func post(_ path: String, _ body: [String: Any] = [:]) async throws -> [String: Any] { try await call("POST", path, body) }

    private func call(_ method: String, _ path: String, _ body: [String: Any]?) async throws -> [String: Any] {
        guard let url = URL(string: base.absoluteString + path) else { throw AppError.message("bad path") }
        var req = URLRequest(url: url, timeoutInterval: 12)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body = body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data: Data, resp: URLResponse
        do { (data, resp) = try await URLSession.shared.data(for: req) } catch { throw AppError.offline }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (200..<300).contains(code) else { throw AppError.server(code, json["error"] as? String) }
        return json
    }
}
