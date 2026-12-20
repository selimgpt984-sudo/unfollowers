import XCTest
@testable import TrackerCore

final class LinkTests: XCTestCase {
    let day = { (n: Double) in Date(timeIntervalSince1970: n * 86400) }

    func testArchiveThenDirectDownloadKeepsHistory() throws {
        var t = Tracker()
        try t.apply([Follower(id: "anna", username: "Anna", since: day(1)),
                     Follower(id: "boris", username: "boris", since: day(2))], at: day(10))
        try t.apply([], emptyConfirmed: true, at: day(11))           // both left
        try t.apply([Follower(id: "anna", username: "Anna", since: day(12))], at: day(13)) // Anna back
        // Direct download: numeric ids, same usernames.
        try t.apply([Follower(id: "111", username: "anna"), Follower(id: "333", username: "vera")], at: day(20))
        XCTAssertNil(t.people["anna"])
        XCTAssertEqual(t.people["111"]?.periods.count, 2)
        XCTAssertEqual(t.people["111"]?.periods.first?.start, day(1))
        XCTAssertTrue(t.events.filter { $0.kind == .returned }.allSatisfy { $0.personID == "111" })
        XCTAssertEqual(t.count(.returned), 1)          // no false "returned" for Anna
        XCTAssertEqual(t.count(.followed), 1)          // only Vera is new
        XCTAssertEqual(t.people["boris"]?.isFollowing, false)
    }

    func testDirectThenArchiveUsesKnownIDs() throws {
        var t = Tracker()
        try t.apply([Follower(id: "111", username: "anna")], at: day(10))
        try t.apply([Follower(id: "anna", username: "Anna", since: day(1))], at: day(11))
        XCTAssertEqual(Array(t.people.keys), ["111"])
        XCTAssertTrue(t.events.isEmpty)
    }

    func testRefusedListDoesNotRelink() throws {
        var t = Tracker()
        try t.apply((0..<100).map { Follower(id: "u\($0)", username: "u\($0)") }, at: day(10))
        XCTAssertThrowsError(try t.apply([Follower(id: "1", username: "u1")], at: day(11)))
        XCTAssertNotNil(t.people["u1"])
        XCTAssertNil(t.people["1"])
    }

    func testNewestAddsFollowersButNoUnfollows() throws {
        var t = Tracker()
        try t.apply([Follower(id: "1", username: "a"), Follower(id: "2", username: "b")], at: day(10))
        let added = t.addNewest([Follower(id: "3", username: "c"), Follower(id: "1", username: "a")], at: day(11))
        XCTAssertEqual(added, 1)
        XCTAssertEqual(t.count(.followed), 1)
        XCTAssertEqual(t.count(.unfollowed), 0)
        XCTAssertEqual(t.people["2"]?.isFollowing, true)
        // The full check later must not report the same person again.
        try t.apply([Follower(id: "1", username: "a"), Follower(id: "3", username: "c")], at: day(12))
        XCTAssertEqual(t.count(.followed), 1)
        XCTAssertEqual(t.count(.unfollowed), 1)
    }

    func testLoadFirstStopsAtPageLimitAndAtEnd() async throws {
        var calls = 0
        let many = try await Instagram.loadFirst(pages: 2) { _ in
            calls += 1
            return .init(users: [Follower(id: "\(calls)", username: "u")], next: "c\(calls)")
        }
        XCTAssertEqual(many.map(\.id), ["1", "2"])
        let one = try await Instagram.loadFirst(pages: 5) { _ in .init(users: [Follower(id: "x", username: "x")], next: nil) }
        XCTAssertEqual(one.count, 1)
    }
}
