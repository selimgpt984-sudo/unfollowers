import XCTest
@testable import TrackerCore

final class TrackerTests: XCTestCase {
    func list(_ ids: [Int]) -> [Follower] { ids.map { Follower(id: "\($0)", username: "u\($0)") } }
    func day(_ n: Int) -> Date { Date(timeIntervalSince1970: Double(n) * 86400) }
    func make(_ steps: [[Int]]) throws -> Tracker {
        var t = Tracker()
        for (i, s) in steps.enumerated() { try t.apply(list(s), expected: s.count, at: day(i)) }
        return t
    }

    func testFirstSyncIsBaselineNotNewFollowers() throws {
        let t = try make([[1, 2, 3]])
        XCTAssertTrue(t.events.isEmpty)
        XCTAssertNil(t.people["1"]!.periods[0].start)
    }
    func testFollow() throws {
        let t = try make([[1], [1, 2]])
        XCTAssertEqual(t.events.map(\.kind), [.followed])
        XCTAssertEqual(t.people["2"]!.periods[0].start, day(1))
    }
    func testUnfollowHasDateAndDuration() throws {
        let t = try make([[1], [1, 2], [1, 2], [1]])
        XCTAssertEqual(t.events.last?.kind, .unfollowed)
        XCTAssertEqual(t.people["2"]!.periods[0].duration, 2 * 86400)
    }
    func testBaselineUnfollowHasNoFakeDuration() throws {
        let t = try make([[1, 2], [1]])
        XCTAssertNil(t.people["2"]!.periods[0].duration)
    }
    func testReturn() throws {
        let t = try make([[1, 2], [1], [1, 2]])
        XCTAssertEqual(t.events.map(\.kind), [.unfollowed, .returned])
        XCTAssertEqual(t.people["2"]!.periods.count, 2)
    }
    func testSeveralCycles() throws {
        let t = try make([[1], [1, 2], [1], [1, 2], [1]])
        XCTAssertEqual(t.events.map(\.kind), [.followed, .unfollowed, .returned, .unfollowed])
    }
    func testRenameIsNotUnfollow() throws {
        var t = try make([[1]])
        try t.apply([Follower(id: "1", username: "new_name")], expected: 1, at: day(5))
        XCTAssertTrue(t.events.isEmpty)
        XCTAssertEqual(t.people["1"]!.username, "new_name")
    }
    func testHalfLoadedListIsRejectedAndChangesNothing() throws {
        var t = try make([Array(1...500)])
        XCTAssertThrowsError(try t.apply(list(Array(1...250)), expected: 500, at: day(1))) {
            XCTAssertEqual($0 as? SyncError, .incomplete(got: 250, expected: 500))
        }
        XCTAssertEqual(t.count(.unfollowed), 0)
        XCTAssertEqual(t.history.count, 1)
    }
    func testEmptyResponseIsRejected() throws {
        var t = try make([[1, 2, 3]])
        XCTAssertThrowsError(try t.apply([], expected: 3, at: day(1)))
    }
    func testReallyLostEveryone() throws {
        let t = try make([[1, 2], []])
        XCTAssertEqual(t.count(.unfollowed), 2)
    }
    func testDuplicatesDoNotHideMissingPeople() throws {
        var t = try make([[1, 2, 3]])
        XCTAssertThrowsError(try t.apply(list([1, 1, 1]), expected: 3, at: day(1)))
    }
    func testDoubleTapSameTime() throws {
        var t = try make([[1]])
        XCTAssertThrowsError(try t.apply(list([1]), expected: 1, at: day(0))) {
            XCTAssertEqual($0 as? SyncError, .outOfOrder)
        }
    }
    func testSurvivesRestart() throws {
        let t = try make([[1], [1, 2], [1]])
        var back = try JSONDecoder().decode(Tracker.self, from: JSONEncoder().encode(t))
        XCTAssertEqual(back.events, t.events)
        try back.apply(list([1, 2]), expected: 2, at: day(10))
        XCTAssertEqual(back.events.last?.kind, .returned)
    }
    func testDailyForCharts() throws {
        let t = try make([[1], [1, 2, 3]])
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!
        let d = t.daily(calendar: c)
        XCTAssertEqual(d.count, 1)
        XCTAssertEqual(d[0].count, 2)
    }
    func testDemoHasEverything() {
        let t = Demo.make(now: day(1000))
        for k in EventKind.allCases { XCTAssertGreaterThan(t.count(k), 0) }
        XCTAssertEqual(t.history.count, 31)
    }

    func testEmptyListNeedsConfirmation() throws {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        var t = Tracker()
        try t.apply([Follower(id: "1", username: "a"), Follower(id: "2", username: "b")], at: t0)
        XCTAssertThrowsError(try t.apply([], at: t0.addingTimeInterval(600))) {
            XCTAssertEqual($0 as? SyncError, .suddenlyEmpty)
        }
        XCTAssertEqual(t.followersCount, 2)
        XCTAssertTrue(t.events.isEmpty)
        try t.apply([], emptyConfirmed: true, at: t0.addingTimeInterval(1200))
        XCTAssertEqual(t.count(.unfollowed), 2)
        // An account that never had followers is fine.
        var none = Tracker()
        try none.apply([], at: t0)
        try none.apply([], at: t0.addingTimeInterval(600))
        XCTAssertEqual(none.followersCount, 0)
    }
}
