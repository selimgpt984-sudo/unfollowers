import Foundation

/// Pure parts of the Instagram integration: request building, response parsing, paging.
/// No network here, so all of it is covered by tests.
public enum Instagram {
    /// The id instagram.com's own mobile page uses; a fallback when the page does not state one.
    public static let appID = "1217981644879628"

    public enum APIError: Error, Equatable, LocalizedError {
        case notLoggedIn          // 401/403 or login redirect: session expired
        case rateLimited          // 429
        case checkpoint           // Instagram asks to confirm identity
        case badResponse(String)  // JSON is not what we expect
        case tooManyPages
        case largeAccount(Int)    // automatic full load stopped: use the archive

        public var errorDescription: String? {
            switch self {
            case .notLoggedIn: "Сессия Instagram закончилась, войдите заново."
            case .rateLimited: "Instagram временно ограничил запросы."
            case .checkpoint: "Instagram просит подтвердить вход. Откройте официальное приложение Instagram, подтвердите вход и повторите."
            case .badResponse(let s): "Instagram вернул неожиданный ответ: \(s)"
            case .tooManyPages: "Список подписчиков слишком длинный для одной загрузки."
            case .largeAccount(let n): "У аккаунта больше \(n) подписчиков. Для полной статистики загрузите архив Instagram. Пока приложение следит за последними подписчиками."
            }
        }
    }

    public struct Page: Equatable {
        public let users: [Follower]
        public let next: String?
    }

    public static func followersURL(userID: String, maxID: String?) -> URL {
        var c = URLComponents(string: "https://www.instagram.com/api/v1/friendships/\(userID)/followers/")!
        c.queryItems = [URLQueryItem(name: "count", value: "100")]
            + (maxID.map { [URLQueryItem(name: "max_id", value: $0)] } ?? [])
        return c.url!
    }

    /// Maps HTTP status and body to an error before any parsing.
    public static func check(status: Int, body: Data) throws {
        let text = String(decoding: body.prefix(2000), as: UTF8.self)
        // Only JSON is searched: ordinary HTML pages may mention any of these words.
        let json = text.hasPrefix("{") ? text : ""
        if json.contains("checkpoint_required") || json.contains("challenge_required") { throw APIError.checkpoint }
        // Instagram also reports throttling as 401 "Please wait a few minutes", which is not an expired session.
        if status == 429 || json.contains("Please wait a few minutes") { throw APIError.rateLimited }
        if status == 401 || json.contains("login_required") { throw APIError.notLoggedIn }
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
        // A cursor that is not text would otherwise look like the end of the list.
        let next = ((root["next_max_id"] as? String) ?? (root["next_max_id"] as? NSNumber)?.stringValue)
            .flatMap { $0.isEmpty ? nil : $0 }
        return Page(users: users, next: next)
    }

    /// Walks all pages. `fetch` returns one page for a cursor. Fails on a repeated cursor
    /// (the list is incomplete, and would loop forever) and on an absurd page count.
    public static func loadAll(maxPages: Int = 3000,
                               fetch: (String?) async throws -> Page) async throws -> [Follower] {
        var all: [Follower] = []
        var cursor: String? = nil
        var seen = Set<String>()
        for _ in 0..<maxPages {
            let page = try await fetch(cursor)
            all += page.users
            guard let n = page.next else { return all }
            guard seen.insert(n).inserted else { throw APIError.badResponse("список подписчиков оборвался") }
            cursor = n
        }
        throw APIError.tooManyPages
    }

    /// The first `pages` pages only, newest followers first. Stops early at the end of the list.
    public static func loadFirst(pages: Int, fetch: (String?) async throws -> Page) async throws -> [Follower] {
        var all: [Follower] = []
        var cursor: String? = nil
        for _ in 0..<pages {
            let page = try await fetch(cursor)
            all += page.users
            guard let n = page.next, n != cursor else { break }
            cursor = n
        }
        return all
    }
}
