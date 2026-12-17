import Foundation

public enum LinkState: String, Codable, Sendable {
    case disconnected, connecting, qr, connected

    // An unknown value from a newer server must not break decoding of the whole status.
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = LinkState(rawValue: raw) ?? .disconnected
    }
}

public struct Me: Codable, Equatable, Sendable {
    public let id: String?
    public let name: String?
    public init(id: String?, name: String?) { self.id = id; self.name = name }
}

public struct BridgeStatus: Codable, Equatable, Sendable {
    public let mode: String          // "demo" or "live"
    public let state: LinkState
    public let hasQr: Bool
    public let me: Me?
    public init(mode: String, state: LinkState, hasQr: Bool = false, me: Me? = nil) {
        self.mode = mode; self.state = state; self.hasQr = hasQr; self.me = me
    }
    public var isDemo: Bool { mode == "demo" }
}

public struct Chat: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let lastText: String
    public let lastTs: Int
    public let unread: Int
    public let isGroup: Bool
    public var date: Date { Date(timeIntervalSince1970: TimeInterval(lastTs)) }
}

public struct Message: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let fromMe: Bool
    public let text: String
    public let type: String          // text | voice | media
    public let ts: Int
    public var date: Date { Date(timeIntervalSince1970: TimeInterval(ts)) }
    public init(id: String, fromMe: Bool, text: String, type: String, ts: Int) {
        self.id = id; self.fromMe = fromMe; self.text = text; self.type = type; self.ts = ts
    }
}

public struct Contact: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let phone: String?
}

/// Where the bridge lives and the secret that opens it.
public struct BridgeConfig: Codable, Equatable, Sendable {
    public var baseURL: URL
    public var token: String
    public init(baseURL: URL, token: String) { self.baseURL = baseURL; self.token = token }

    /// Accepts what a person types: trims spaces, adds https:// when missing, drops a trailing slash.
    public static func make(url: String, token: String) -> BridgeConfig? {
        var s = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !t.isEmpty else { return nil }
        if !s.contains("://") { s = "https://" + s }
        while s.hasSuffix("/") { s.removeLast() }
        guard let u = URL(string: s), let scheme = u.scheme, ["http", "https"].contains(scheme),
              let host = u.host, !host.isEmpty else { return nil }
        return BridgeConfig(baseURL: u, token: t)
    }
}

public enum BridgeEvent: Equatable, Sendable {
    case status(BridgeStatus)
    case message(chatID: String, Message)
    case online            // websocket opened
    case offline           // websocket lost, reconnecting
}
