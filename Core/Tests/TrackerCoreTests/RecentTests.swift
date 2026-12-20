import XCTest
@testable import TrackerCore

final class RecentTests: XCTestCase {
    let day = { (n: Double) in Date(timeIntervalSince1970: n * 86400) }
    func f(_ id: String) -> Follower { Follower(id: id, username: "u" + id) }

    func testWindowFindsNewAndLeft() {
        // newest first; e and f followed, b left, the window lost d at the bottom
        let r = Tracker.recentChanges(previous: ["a", "b", "c", "d"], current: ["f", "e", "a", "c"])
        XCTAssertEqual(r.new, ["f", "e"])
        XCTAssertEqual(r.left, ["b"])
    }
    func testPeopleBelowTheWindowAreNotLeft() {
        let r = Tracker.recentChanges(previous: ["a", "b", "c"], current: ["x", "y", "a"])
        XCTAssertEqual(r.left, [])
        XCTAssertEqual(r.new, ["x", "y"])
    }
    func testNoOverlapGivesNoUnfollows() {
        let r = Tracker.recentChanges(previous: ["a", "b"], current: ["x", "y"])
        XCTAssertEqual(r.new, ["x", "y"])
        XCTAssertEqual(r.left, [])
    }
    func testTrackerFirstWindowIsSilentThenEvents() {
        var t = Tracker()
        t.applyRecent(previous: [], current: [f("1"), f("2"), f("3")], at: day(1))
        XCTAssertTrue(t.events.isEmpty)
        XCTAssertEqual(t.people.count, 3)
        let r = t.applyRecent(previous: [f("1"), f("2"), f("3")], current: [f("9"), f("1"), f("3")], at: day(2))
        XCTAssertEqual(r.added, 1); XCTAssertEqual(r.left, 1)
        XCTAssertEqual(t.people["2"]?.isFollowing, false)
        XCTAssertEqual(t.people["2"]?.periods.first?.start, nil)
        // came back: shows up at the top again
        let back = t.applyRecent(previous: [f("9"), f("1"), f("3")], current: [f("2"), f("9"), f("1")], at: day(3))
        XCTAssertEqual(back.added, 1)
        XCTAssertEqual(t.count(.returned), 1)
    }
    func testWindowLinksArchiveUsernames() throws {
        var t = Tracker()
        try t.apply([Follower(id: "anna", username: "anna"), Follower(id: "boris", username: "boris")], at: day(1))
        t.applyRecent(previous: [], current: [Follower(id: "11", username: "anna"), Follower(id: "22", username: "boris")], at: day(2))
        XCTAssertEqual(Set(t.people.keys), ["11", "22"])
        XCTAssertTrue(t.events.isEmpty)
        // After a base, the first window reports people missing from it as new.
        let r = t.applyRecent(previous: [], current: [Follower(id: "33", username: "vera"), Follower(id: "11", username: "anna")], at: day(3))
        XCTAssertEqual(r.added, 1)
        XCTAssertEqual(t.count(.followed), 1)
    }
}
