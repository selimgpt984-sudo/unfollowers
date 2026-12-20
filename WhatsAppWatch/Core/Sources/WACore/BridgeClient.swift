import Foundation

public enum BridgeError: Error, Equatable, LocalizedError {
    case unauthorized
    case notConnected
    case server(String)
    case network(String)
    case badResponse

    public var errorDescription: String? {
        switch self {
        case .unauthorized: "Неверный токен доступа."
        case .notConnected: "WhatsApp не подключён."
        case .server(let s): "Сервер: \(s)"
        case .network(let s): "Нет связи с сервером: \(s)"
        case .badResponse: "Сервер вернул непонятный ответ."
        }
    }
}

/// REST client for the bridge. Small and stateless, so the phone and the watch share it.
public struct BridgeClient: Sendable {
    public let config: BridgeConfig
    let session: URLSession

    public init(config: BridgeConfig, session: URLSession = .shared) {
        self.config = config; self.session = session
    }

    // MARK: building

    func url(_ path: String, query: [URLQueryItem] = []) -> URL {
        var c = URLComponents(url: config.baseURL, resolvingAgainstBaseURL: false)!
        c.percentEncodedPath = (c.percentEncodedPath.hasSuffix("/") ? String(c.percentEncodedPath.dropLast()) : c.percentEncodedPath) + path
        if !query.isEmpty { c.queryItems = query }
        return c.url!
    }

    static func encode(chatID: String) -> String {
        // Chat ids look like 7900…@s.whatsapp.net; keep them one path segment.
        chatID.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "@.-_:"))) ?? chatID
    }

    func request(_ path: String, method: String = "GET", query: [URLQueryItem] = [],
                 body: Data? = nil, contentType: String? = nil) -> URLRequest {
        var r = URLRequest(url: url(path, query: query))
        r.httpMethod = method
        r.timeoutInterval = 20
        r.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        if let contentType { r.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        r.httpBody = body
        return r
    }

    /// Maps the HTTP result to an error the screens can show.
    static func check(status: Int, data: Data) throws {
        if (200..<300).contains(status) { return }
        if status == 401 { throw BridgeError.unauthorized }
        if status == 409 { throw BridgeError.notConnected }
        let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
        throw BridgeError.server(msg ?? "HTTP \(status)")
    }

    func send(_ r: URLRequest) async throws -> Data {
        do {
            let (data, resp) = try await session.data(for: r)
            guard let http = resp as? HTTPURLResponse else { throw BridgeError.badResponse }
            try Self.check(status: http.statusCode, data: data)
            return data
        } catch let e as BridgeError { throw e }
        catch { throw BridgeError.network((error as? URLError)?.localizedDescription ?? error.localizedDescription) }
    }

    func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw BridgeError.badResponse }
    }

    // MARK: calls

    public func status() async throws -> BridgeStatus {
        try decode(BridgeStatus.self, try await send(request("/api/status")))
    }
    public func login() async throws -> BridgeStatus {
        try decode(BridgeStatus.self, try await send(request("/api/login", method: "POST")))
    }
    public func logout() async throws { _ = try await send(request("/api/logout", method: "POST")) }
    public func demoConfirm() async throws { _ = try await send(request("/api/demo/confirm", method: "POST")) }

    public func qrPNG() async throws -> Data { try await send(request("/api/qr.png")) }

    public func chats() async throws -> [Chat] {
        struct R: Decodable { let chats: [Chat] }
        return try decode(R.self, try await send(request("/api/chats"))).chats
    }
    public func contacts() async throws -> [Contact] {
        struct R: Decodable { let contacts: [Contact] }
        return try decode(R.self, try await send(request("/api/contacts"))).contacts
    }
    public func messages(chatID: String, limit: Int = 50) async throws -> [Message] {
        struct R: Decodable { let messages: [Message] }
        let r = request("/api/chats/\(Self.encode(chatID: chatID))/messages", query: [URLQueryItem(name: "limit", value: "\(limit)")])
        return try decode(R.self, try await send(r)).messages
    }
    public func markRead(chatID: String) async throws {
        _ = try await send(request("/api/chats/\(Self.encode(chatID: chatID))/read", method: "POST"))
    }
    @discardableResult
    public func sendText(chatID: String, _ text: String) async throws -> Message {
        struct R: Decodable { let message: Message }
        let body = try JSONEncoder().encode(["text": text])
        let r = request("/api/chats/\(Self.encode(chatID: chatID))/text", method: "POST", body: body, contentType: "application/json")
        return try decode(R.self, try await send(r)).message
    }
    /// `audio` is whatever the watch recorded (m4a); the bridge converts it to the WhatsApp format.
    @discardableResult
    public func sendVoice(chatID: String, audio: Data) async throws -> Message {
        struct R: Decodable { let message: Message }
        let r = request("/api/chats/\(Self.encode(chatID: chatID))/voice", method: "POST", body: audio, contentType: "audio/mp4")
        return try decode(R.self, try await send(r)).message
    }

    // MARK: realtime

    /// The token travels in a header: an address with a token would end up in server logs.
    public var webSocketRequest: URLRequest {
        var r = URLRequest(url: webSocketURL)
        r.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        return r
    }

    var webSocketURL: URL {
        var c = URLComponents(url: config.baseURL, resolvingAgainstBaseURL: false)!
        c.scheme = (c.scheme == "https") ? "wss" : "ws"
        c.percentEncodedPath = (c.percentEncodedPath.hasSuffix("/") ? String(c.percentEncodedPath.dropLast()) : c.percentEncodedPath) + "/ws"
        return c.url!
    }
}
