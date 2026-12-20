import XCTest
@testable import TrackerCore

final class InstagramTests: XCTestCase {
    func data(_ s: String) -> Data { Data(s.utf8) }

    func testParsesPageWithStringAndNumberIDs() throws {
        let p = try Instagram.parseFollowersPage(data(#"{"users":[{"pk":"11","username":"a"},{"pk":22,"username":"b"}],"next_max_id":"abc"}"#))
        XCTAssertEqual(p.users, [Follower(id: "11", username: "a"), Follower(id: "22", username: "b")])
        XCTAssertEqual(p.next, "abc")
    }
    func testLastPageHasNoCursor() throws {
        let p = try Instagram.parseFollowersPage(data(#"{"users":[],"next_max_id":""}"#))
        XCTAssertNil(p.next)
    }
    func testGarbageIsRejected() {
        XCTAssertThrowsError(try Instagram.parseFollowersPage(data("<html>")))
        XCTAssertThrowsError(try Instagram.parseFollowersPage(data(#"{"users":[{"username":"a"}]}"#)))
    }
    func testStatusMapping() {
        XCTAssertThrowsError(try Instagram.check(status: 429, body: Data())) { XCTAssertEqual($0 as? Instagram.APIError, .rateLimited) }
        XCTAssertThrowsError(try Instagram.check(status: 401, body: Data())) { XCTAssertEqual($0 as? Instagram.APIError, .notLoggedIn) }
        XCTAssertThrowsError(try Instagram.check(status: 400, body: data(#"{"message":"checkpoint_required"}"#))) { XCTAssertEqual($0 as? Instagram.APIError, .checkpoint) }
        XCTAssertThrowsError(try Instagram.check(status: 200, body: data(#"{"message":"login_required"}"#))) { XCTAssertEqual($0 as? Instagram.APIError, .notLoggedIn) }
        XCTAssertNoThrow(try Instagram.check(status: 200, body: data("{}")))
        // Real answer seen on 2026-12-20: throttling, not an expired session.
        let wait = data(#"{"message":"Please wait a few minutes before you try again.","require_login":true,"status":"fail"}"#)
        XCTAssertThrowsError(try Instagram.check(status: 401, body: wait)) { XCTAssertEqual($0 as? Instagram.APIError, .rateLimited) }
        XCTAssertThrowsError(try Instagram.check(status: 429, body: data(#"{"message":"checkpoint_required"}"#))) { XCTAssertEqual($0 as? Instagram.APIError, .checkpoint) }
        XCTAssertThrowsError(try Instagram.check(status: 403, body: Data())) { XCTAssertEqual($0 as? Instagram.APIError, .badResponse("HTTP 403")) }
    }
    func testNumericCursorIsNotTheEnd() throws {
        XCTAssertEqual(try Instagram.parseFollowersPage(data(#"{"users":[],"next_max_id":100}"#)).next, "100")
    }
    func testURLs() {
        XCTAssertEqual(Instagram.followersURL(userID: "7", maxID: nil).absoluteString,
                       "https://www.instagram.com/api/v1/friendships/7/followers/?count=100")
        XCTAssertTrue(Instagram.followersURL(userID: "7", maxID: "x").absoluteString.hasSuffix("&max_id=x"))
    }

    func testLoadAllFollowsCursors() async throws {
        let pages: [String?: Instagram.Page] = [
            nil: .init(users: [Follower(id: "1", username: "a")], next: "p2"),
            "p2": .init(users: [Follower(id: "2", username: "b")], next: nil),
        ]
        let all = try await Instagram.loadAll { pages[$0]! }
        XCTAssertEqual(all.map(\.id), ["1", "2"])
    }
    func testLoadAllFailsOnRepeatedCursor() async {
        var calls = 0
        do {
            _ = try await Instagram.loadAll { _ in
                calls += 1
                return .init(users: [Follower(id: "\(calls)", username: "u")], next: "same")
            }
            XCTFail("must throw")
        } catch { XCTAssertEqual(calls, 2) }
    }
    func testLoadAllPropagatesMidwayError() async {
        var calls = 0
        do {
            _ = try await Instagram.loadAll { _ in
                calls += 1
                if calls == 3 { throw Instagram.APIError.rateLimited }
                return .init(users: [], next: "c\(calls)")
            }
            XCTFail("must throw")
        } catch { XCTAssertEqual(error as? Instagram.APIError, .rateLimited) }
    }
    /// Partial download must not reach the tracker: it throws and leaves state untouched.
    func testPartialListDoesNotCorruptTracker() throws {
        var t = Tracker()
        let full = (1...100).map { Follower(id: "\($0)", username: "u\($0)") }
        try t.apply(full, expected: 100, at: Date(timeIntervalSince1970: 1000))
        XCTAssertThrowsError(try t.apply(Array(full.prefix(30)), expected: 100, at: Date(timeIntervalSince1970: 2000)))
        XCTAssertTrue(t.events.isEmpty)
        XCTAssertEqual(t.followersCount, 100)
    }
}
