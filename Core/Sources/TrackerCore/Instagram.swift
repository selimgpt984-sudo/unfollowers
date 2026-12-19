import Foundation

/// Pure parts of the Instagram integration: request building, response parsing, paging.
/// No network here, so all of it is covered by tests.
public enum Instagram {
    public static let appID = "936619743392459"

    public enum APIError: Error, Equatable, LocalizedError {
        case notLoggedIn          // 401/403 or login redirect: session expired
        case rateLimited          // 429
        case checkpoint           // Instagram asks to confirm identity
        case badResponse(String)  // JSON is not what we expect
        case tooManyPages

        public var errorDescription: String? {
            switch self {
            case .notLoggedIn: "Сессия Instagram закончилась, войдите заново."
            case .rateLimited: "Instagram временно ограничил запросы. Подождите около часа и попробуйте снова."
            case .checkpoint: "Instagram просит подтвердить вход. Откройте Instagram в приложении, подтвердите, и повторите."
            case .badResponse(let s): "Instagram вернул неожиданный ответ: \(s)"
            case .tooManyPages: "Список подписчиков слишком длинный для одной загрузки."
            }
        }
    }

    public struct Page: Equatable {
        public let users: [Follower]
        public let next: String?
    }

    public struct Profile: Equatable {
        public let id: String
        public let username: String
        public let followers: Int
    }

    public static func followersURL(userID: String, maxID: String?) -> URL {
        var c = URLComponents(string: "https://www.instagram.com/api/v1/friendships/\(userID)/followers/")!
        c.queryItems = [URLQueryItem(name: "count", value: "100")]
            + (maxID.map { [URLQueryItem(name: "max_id", value: $0)] } ?? [])
        return c.url!
    }

    public static func profileURL(userID: String) -> URL {
        URL(string: "https://www.instagram.com/api/v1/users/\(userID)/info/")!
    }

    /// Maps HTTP status and body to an error before any parsing.
    public static func check(status: Int, body: Data) throws {
        if status == 429 { throw APIError.rateLimited }
        if status == 401 || status == 403 { throw APIError.notLoggedIn }
        if let s = String(data: body.prefix(2000), encoding: .utf8) {
            if s.contains("checkpoint_required") || s.contains("challenge_required") { throw APIError.checkpoint }
            if s.contains("login_required") { throw APIError.notLoggedIn }
        }
        guard (200..<300).contains(status) else { throw APIError.badResponse("HTTP \(status)") }
    }

    public static func parseFollowersPage(_ data: Data) throws -> Page {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = root["users"] as? [[String: Any]] else {
            throw APIError.badResponse("нет поля users")
        }
        var users: [Follower] = []
        for u in raw {
            // `pk` is a string in some responses and a number in others.
            let id = (u["pk"] as? String) ?? (u["pk"] as? Int64).map(String.init) ?? (u["id"] as? String)
            guard let id, let name = u["username"] as? String else {
                throw APIError.badResponse("у подписчика нет id или имени")
            }
            users.append(Follower(id: id, username: name))
        }
        let next = (root["next_max_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return Page(users: users, next: next)
    }

    public static func parseProfile(_ data: Data) throws -> Profile {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let u = root["user"] as? [String: Any],
              let name = u["username"] as? String,
              let count = (u["follower_count"] as? Int) ?? (u["follower_count"] as? NSNumber)?.intValue else {
            throw APIError.badResponse("нет данных профиля")
        }
        let id = (u["pk"] as? String) ?? (u["pk"] as? Int64).map(String.init) ?? ""
        return Profile(id: id, username: name, followers: count)
    }

    /// Walks all pages. `fetch` returns one page for a cursor. Stops on a repeated cursor
    /// (would loop forever) and on an absurd page count.
    public static func loadAll(maxPages: Int = 500,
                               fetch: (String?) async throws -> Page) async throws -> [Follower] {
        var all: [Follower] = []
        var cursor: String? = nil
        var seen = Set<String>()
        for _ in 0..<maxPages {
            let page = try await fetch(cursor)
            all += page.users
            guard let n = page.next else { return all }
            guard seen.insert(n).inserted else { return all }
            cursor = n
        }
        throw APIError.tooManyPages
    }
}
