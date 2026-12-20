import Foundation

public enum EventParser {
    public static func parse(_ data: Data) -> BridgeEvent? {
        struct Head: Decodable { let type: String }
        struct Msg: Decodable { let chatId: String; let message: Message }
        let dec = JSONDecoder()
        guard let head = try? dec.decode(Head.self, from: data) else { return nil }
        switch head.type {
        case "status": return (try? dec.decode(BridgeStatus.self, from: data)).map(BridgeEvent.status)
        case "message": return (try? dec.decode(Msg.self, from: data)).map { .message(chatID: $0.chatId, $0.message) }
        default: return nil
        }
    }
}

/// Live event stream with automatic reconnect. The `.offline` / `.online` events let the UI say
/// honestly whether the status it shows is live.
public struct BridgeEvents: Sendable {
    let client: BridgeClient
    public init(client: BridgeClient) { self.client = client }

    public func stream() -> AsyncStream<BridgeEvent> {
        let request = client.webSocketRequest
        let session = client.session
        return AsyncStream { cont in
            let task = Task {
                var delay: UInt64 = 1
                while !Task.isCancelled {
                    let ws = session.webSocketTask(with: request)
                    ws.resume()
                    let pinger = Task {
                        while !Task.isCancelled {
                            try? await Task.sleep(nanoseconds: 20_000_000_000)
                            ws.sendPing { _ in }
                        }
                    }
                    var opened = false
                    do {
                        while !Task.isCancelled {
                            let m = try await ws.receive()
                            if !opened { opened = true; delay = 1; cont.yield(.online) }
                            let data: Data
                            switch m { case .string(let s): data = Data(s.utf8); case .data(let d): data = d; @unknown default: continue }
                            if let e = EventParser.parse(data) { cont.yield(e) }
                        }
                    } catch { /* connection lost or refused: fall through to reconnect */ }
                    pinger.cancel()
                    ws.cancel(with: .goingAway, reason: nil)
                    if Task.isCancelled { break }
                    cont.yield(.offline)
                    try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                    delay = min(delay * 2, 15)
                }
                cont.finish()
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }
}
