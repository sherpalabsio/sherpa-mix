import Foundation

/// Settings live in UserDefaults; this is a personal app on one phone.
enum Prefs {
    static var server: String { UserDefaults.standard.string(forKey: "server") ?? "" }
    static var token: String { UserDefaults.standard.string(forKey: "token") ?? "" }
    static var configured: Bool { !server.isEmpty && !token.isEmpty }
    static var mobileData: Bool { UserDefaults.standard.bool(forKey: "mobileData") }
    /// Days after listening before the audio is removed: 0 right away, -1 never. Default 7.
    static var removeAfterDays: Int { UserDefaults.standard.object(forKey: "removeAfterDays") as? Int ?? 7 }

    /// "mix.example.com/" -> "https://mix.example.com"
    static var baseURL: URL? {
        var s = server.trimmingCharacters(in: .whitespaces)
        while s.hasSuffix("/") { s.removeLast() }
        if !s.hasPrefix("http://") && !s.hasPrefix("https://") { s = "https://" + s }
        return URL(string: s)
    }
}

struct APIError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum API {
    static func request(_ path: String, method: String = "GET", body: [String: String]? = nil) throws -> URLRequest {
        guard let base = Prefs.baseURL, let url = URL(string: base.absoluteString + path) else {
            throw APIError(message: "Check the server address in Settings.")
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(Prefs.token)", forHTTPHeaderField: "Authorization")
        req.allowsCellularAccess = true
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONEncoder().encode(body)
        }
        return req
    }

    static func send(_ path: String, method: String = "GET", body: [String: String]? = nil) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request(path, method: method, body: body))
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw APIError(message: "Wrong password. Check Settings.") }
        guard (200..<300).contains(code) else { throw APIError(message: "Server error \(code).") }
        return data
    }

    static func get<T: Decodable>(_ path: String) async throws -> T {
        try decoder.decode(T.self, from: await send(path))
    }

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()
}
