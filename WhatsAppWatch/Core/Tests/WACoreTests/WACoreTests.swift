import XCTest
@testable import WACore

/// Answers every request from a closure so no network is needed.
final class StubProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, Data))?
    nonisolated(unsafe) static var seen: [URLRequest] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var req = request
        if let s = request.httpBodyStream {   // body arrives as a stream inside URLProtocol
            s.open(); var d = Data(); let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
            while s.hasBytesAvailable { let n = s.read(buf, maxLength: 4096); if n <= 0 { break }; d.append(buf, count: n) }
            buf.deallocate(); req.httpBody = d
        }
        Self.seen.append(req)
        let (code, data) = Self.handler?(req) ?? (500, Data())
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class WACoreTests: XCTestCase {
    func client(base: String = "https://wa.example.com") -> BridgeClient {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [StubProtocol.self]
        StubProtocol.seen = []
        return BridgeClient(config: BridgeConfig(baseURL: URL(string: base)!, token: "secret-token"), session: URLSession(configuration: c))
    }
    func json(_ s: String) -> Data { Data(s.utf8) }

    // MARK: config

    func testConfigCleansWhatPeopleType() {
        XCTAssertEqual(BridgeConfig.make(url: "  wa.example.com/ ", token: " tok ")?.baseURL.absoluteString, "https://wa.example.com")
        XCTAssertEqual(BridgeConfig.make(url: "http://192.168.1.5:8787", token: "t")?.baseURL.absoluteString, "http://192.168.1.5:8787")
        XCTAssertEqual(BridgeConfig.make(url: "x.com", token: " t ")?.token, "t")
    }
    func testConfigRejectsBadInput() {
        XCTAssertNil(BridgeConfig.make(url: "", token: "t"))
        XCTAssertNil(BridgeConfig.make(url: "x.com", token: "  "))
        XCTAssertNil(BridgeConfig.make(url: "ftp://x.com", token: "t"))
        XCTAssertNil(BridgeConfig.make(url: "https://", token: "t"))
    }

    // MARK: decoding

    func testStatusDecodesAndUnknownStateIsSafe() throws {
        let s = try JSONDecoder().decode(BridgeStatus.self, from: json(#"{"mode":"demo","state":"connected","hasQr":false,"me":{"id":"1@s.whatsapp.net","name":"Я"}}"#))
        XCTAssertEqual(s.state, .connected); XCTAssertTrue(s.isDemo); XCTAssertEqual(s.me?.name, "Я")
        let u = try JSONDecoder().decode(BridgeStatus.self, from: json(#"{"mode":"live","state":"something-new","hasQr":false,"me":null}"#))
        XCTAssertEqual(u.state, .disconnected); XCTAssertNil(u.me)
    }
    func testEventParsing() {
        let st = EventParser.parse(json(#"{"type":"status","mode":"live","state":"qr","hasQr":true,"me":null}"#))
        XCTAssertEqual(st, .status(BridgeStatus(mode: "live", state: .qr, hasQr: true)))
        let m = EventParser.parse(json(#"{"type":"message","chatId":"1@s.whatsapp.net","message":{"id":"a","fromMe":false,"text":"hi","type":"text","ts":5}}"#))
        XCTAssertEqual(m, .message(chatID: "1@s.whatsapp.net", Message(id: "a", fromMe: false, text: "hi", type: "text", ts: 5)))
        XCTAssertNil(EventParser.parse(json("garbage")))
        XCTAssertNil(EventParser.parse(json(#"{"type":"future-thing"}"#)))
        XCTAssertNil(EventParser.parse(json(#"{"type":"message","chatId":"x"}"#)))
    }
    func testWebSocketURL() {
        XCTAssertEqual(client().webSocketURL.absoluteString, "wss://wa.example.com/ws")
        XCTAssertEqual(client().webSocketRequest.value(forHTTPHeaderField: "Authorization"), "Bearer secret-token")
        XCTAssertEqual(client(base: "http://10.0.0.2:8787/").webSocketURL.absoluteString, "ws://10.0.0.2:8787/ws")
    }

    // MARK: requests

    func testChatsRequestHasTokenAndParses() async throws {
        let c = client()
        StubProtocol.handler = { _ in (200, self.json(#"{"chats":[{"id":"1@s.whatsapp.net","name":"Анна","lastText":"привет","lastTs":10,"unread":2,"isGroup":false}]}"#)) }
        let chats = try await c.chats()
        XCTAssertEqual(chats.first?.name, "Анна"); XCTAssertEqual(chats.first?.unread, 2)
        XCTAssertEqual(StubProtocol.seen.last?.value(forHTTPHeaderField: "Authorization"), "Bearer secret-token")
        XCTAssertEqual(StubProtocol.seen.last?.url?.path, "/api/chats")
    }
    func testChatIDStaysOnePathSegment() async throws {
        let c = client()
        StubProtocol.handler = { _ in (200, self.json(#"{"messages":[]}"#)) }
        _ = try await c.messages(chatID: "12/3@g.us")
        let u = StubProtocol.seen.last!.url!.absoluteString
        XCTAssertTrue(u.contains("/api/chats/12%2F3@g.us/messages?limit=50"), u)
    }
    func testSendTextBody() async throws {
        let c = client()
        StubProtocol.handler = { _ in (200, self.json(#"{"message":{"id":"m","fromMe":true,"text":"привет","type":"text","ts":1}}"#)) }
        let m = try await c.sendText(chatID: "1@s.whatsapp.net", "привет")
        XCTAssertTrue(m.fromMe)
        let req = StubProtocol.seen.last!
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: req.httpBody ?? Data()), ["text": "привет"])
    }
    func testVoiceSendsRawAudio() async throws {
        let c = client()
        StubProtocol.handler = { _ in (200, self.json(#"{"message":{"id":"v","fromMe":true,"text":"🎤","type":"voice","ts":1}}"#)) }
        let audio = Data(repeating: 9, count: 3000)
        _ = try await c.sendVoice(chatID: "1@s.whatsapp.net", audio: audio)
        XCTAssertEqual(StubProtocol.seen.last?.httpBody, audio)
    }

    // MARK: errors

    func testErrorMapping() async {
        let c = client()
        for (code, body, expected) in [(401, "{}", BridgeError.unauthorized), (409, "{}", .notConnected),
                                       (400, #"{"error":"empty text"}"#, .server("empty text")), (500, "x", .server("HTTP 500"))] {
            StubProtocol.handler = { _ in (code, self.json(body)) }
            do { _ = try await c.chats(); XCTFail("must throw \(code)") }
            catch { XCTAssertEqual(error as? BridgeError, expected) }
        }
    }
    func testGarbageSuccessBodyIsBadResponse() async {
        let c = client()
        StubProtocol.handler = { _ in (200, self.json("<html>")) }
        do { _ = try await c.status(); XCTFail() } catch { XCTAssertEqual(error as? BridgeError, .badResponse) }
    }
    func testBasePathIsKept() {
        XCTAssertEqual(client(base: "https://x.com/wa").url("/api/status").absoluteString, "https://x.com/wa/api/status")
    }
}
