import XCTest
@testable import TrackerCore

final class ArchiveTests: XCTestCase {
    func zip(_ s: String) -> Data { Data(base64Encoded: s)! }
    // Archives below were produced by Python's zipfile, not by the reader under test.
    let good = "UEsDBBQAAAAIAABQlF3iaSwqegAAABQBAAA0AAAAY29ubmVjdGlvbnMvZm9sbG93ZXJzX2FuZF9mb2xsb3dpbmcvZm9sbG93ZXJzXzEuanNvbrXOzQqDMAzA8VcpOYtlV297DimSzU4DTZUmWw/iu1sFB+6+6498/NsFlDR4aAxAZYB9T9gFEu16VCzcusKiieJw9QXG5F/74qg6S2NtzrmmKIpDQq6fE9t7jLif/WB4Hz9OUGJfBnkueFvdWpn/hjymRHIp+cpvitsAUEsDBBQAAAAIAABQlF2sYuG0aAAAAIkAAAA0AAAAY29ubmVjdGlvbnMvZm9sbG93ZXJzX2FuZF9mb2xsb3dpbmcvZm9sbG93ZXJzXzIuanNvblXNPQqEMBAF4KvI1IvB1qtIkGGd1YGMK8nTFOLdjYKF7cf76XaCIgi1FdGnIpNBuQ+a0A8MLtz5wglR5/HtO01RfldxApbUOpdzrnVO4DGy1d+/uU0iX7Mbh/X+eABqUoK2FGwOf/gTUEsDBBQAAAAIAABQlF0YNs9djQAAABABAAAyAAAAY29ubmVjdGlvbnMvZm9sbG93ZXJzX2FuZF9mb2xsb3dpbmcvZm9sbG93aW5nLmpzb26ljksOgzAMBa+CskZE3XKVCkWmBLDkfBSbZoFyd0KrVm233Vl+4zfeVbIEgsHzipHNHIhCRr+ovrnuSlDI1lEtZEfVNool1dAQspgJBJ7Ymux8UqtI5F7rnHOHngWWBK67BafNpl8Vgs7WyMV6cSlDaZsPzwk4OyF8K4Y/1GNIyGfvHWh7SN6b31eGcgBQSwMEFAAAAAgAAFCUXSm7TA0EAAAAAgAAAEAAAABjb25uZWN0aW9ucy9mb2xsb3dlcnNfYW5kX2ZvbGxvd2luZy9mb2xsb3dlcnNfeW91X25vX2xvbmdlci5qc29ui44FAFBLAQIUAxQAAAAIAABQlF3iaSwqegAAABQBAAA0AAAAAAAAAAAAAACAAQAAAABjb25uZWN0aW9ucy9mb2xsb3dlcnNfYW5kX2ZvbGxvd2luZy9mb2xsb3dlcnNfMS5qc29uUEsBAhQDFAAAAAgAAFCUXaxi4bRoAAAAiQAAADQAAAAAAAAAAAAAAIABzAAAAGNvbm5lY3Rpb25zL2ZvbGxvd2Vyc19hbmRfZm9sbG93aW5nL2ZvbGxvd2Vyc18yLmpzb25QSwECFAMUAAAACAAAUJRdGDbPXY0AAAAQAQAAMgAAAAAAAAAAAAAAgAGGAQAAY29ubmVjdGlvbnMvZm9sbG93ZXJzX2FuZF9mb2xsb3dpbmcvZm9sbG93aW5nLmpzb25QSwECFAMUAAAACAAAUJRdKbtMDQQAAAACAAAAQAAAAAAAAAAAAAAAgAFjAgAAY29ubmVjdGlvbnMvZm9sbG93ZXJzX2FuZF9mb2xsb3dpbmcvZm9sbG93ZXJzX3lvdV9ub19sb25nZXIuanNvblBLBQYAAAAABAAEAJIBAADFAgAAAAA="
    let stored = "UEsDBBQAAAAAAABQlF2JSx/YgwAAAIMAAAA0AAAAY29ubmVjdGlvbnMvZm9sbG93ZXJzX2FuZF9mb2xsb3dpbmcvZm9sbG93ZXJzXzEuanNvblt7InRpdGxlIjogIiIsICJtZWRpYV9saXN0X2RhdGEiOiBbXSwgInN0cmluZ19saXN0X2RhdGEiOiBbeyJocmVmIjogImh0dHBzOi8vd3d3Lmluc3RhZ3JhbS5jb20vYSIsICJ2YWx1ZSI6ICJhIiwgInRpbWVzdGFtcCI6IDF9XX1dUEsBAhQDFAAAAAAAAFCUXYlLH9iDAAAAgwAAADQAAAAAAAAAAAAAAIABAAAAAGNvbm5lY3Rpb25zL2ZvbGxvd2Vyc19hbmRfZm9sbG93aW5nL2ZvbGxvd2Vyc18xLmpzb25QSwUGAAAAAAEAAQBiAAAA1QAAAAAA"
    let html = "UEsDBBQAAAAIAABQlF0fhxtgCwAAAA0AAAA0AAAAY29ubmVjdGlvbnMvZm9sbG93ZXJzX2FuZF9mb2xsb3dpbmcvZm9sbG93ZXJzXzEuaHRtbLPJKMnNsbPRB1MAUEsBAhQDFAAAAAgAAFCUXR+HG2ALAAAADQAAADQAAAAAAAAAAAAAAIABAAAAAGNvbm5lY3Rpb25zL2ZvbGxvd2Vyc19hbmRfZm9sbG93aW5nL2ZvbGxvd2Vyc18xLmh0bWxQSwUGAAAAAAEAAQBiAAAAXQAAAAAA"
    let other = "UEsDBBQAAAAIAABQlF2DFtyMAwAAAAEAAAAKAAAAcmVhZG1lLnR4dKsAAFBLAQIUAxQAAAAIAABQlF2DFtyMAwAAAAEAAAAKAAAAAAAAAAAAAACAAQAAAAByZWFkbWUudHh0UEsFBgAAAAABAAEAOAAAACsAAAAAAA=="

    func testReadsDeflatedExport() throws {
        let s = try InstagramArchive.read(zip(good))
        XCTAssertEqual(s.followers.map(\.id), ["anna", "boris", "vera"])
        XCTAssertEqual(s.followers.first?.username, "Anna")
        XCTAssertEqual(s.following, ["boris", "gleb"])
        XCTAssertNotNil(s.date)
        XCTAssertEqual(s.followers.first?.since, Date(timeIntervalSince1970: 1))
    }
    func testFollowDateGivesTimeUntilUnfollow() throws {
        let day = { (n: Double) in Date(timeIntervalSince1970: n * 86400) }
        var t = Tracker()
        try t.apply([Follower(id: "a", username: "a", since: day(1)), Follower(id: "b", username: "b")], expected: 2, at: day(10))
        XCTAssertEqual(t.people["a"]?.periods.first?.start, day(1))
        XCTAssertNil(t.people["b"]?.periods.first?.start)
        try t.apply([], expected: 0, at: day(11))
        XCTAssertEqual(t.people["a"]?.periods.first?.duration, 10 * 86400)
        // The same old follow date after an unfollow must not produce overlapping periods.
        try t.apply([Follower(id: "a", username: "a", since: day(1))], expected: 1, at: day(12))
        XCTAssertEqual(t.people["a"]?.periods.last?.start, day(12))
    }
    func testPartialListsAreRefusedWithoutCounter() throws {
        let day = { (n: Double) in Date(timeIntervalSince1970: n * 86400) }
        let all = (0..<100).map { Follower(id: "\($0)", username: "u\($0)", since: day(Double($0) / 10)) }
        var t = Tracker()
        try t.apply(all, at: day(20))
        XCTAssertThrowsError(try t.apply(Array(all.prefix(50)), at: day(21))) {
            XCTAssertEqual($0 as? SyncError, .incomplete(got: 50, expected: 100))
        }
        XCTAssertEqual(t.followersCount, 100)
        XCTAssertNoThrow(try t.apply(Array(all.prefix(95)), at: day(22)))
        // A partial first list followed by the full one must not report old followers as new.
        var p = Tracker()
        try p.apply(Array(all.suffix(5)), at: day(20))
        XCTAssertThrowsError(try p.apply(all, at: day(21))) { XCTAssertEqual($0 as? SyncError, .previousIncomplete) }
        XCTAssertTrue(p.events.isEmpty)
    }
    func testReadsStoredEntries() throws {
        XCTAssertEqual(try InstagramArchive.read(zip(stored)).followers.map(\.id), ["a"])
    }
    func testRejectsWrongFiles() {
        func check(_ d: Data, _ expected: InstagramArchive.ArchiveError) {
            XCTAssertThrowsError(try InstagramArchive.read(d)) { XCTAssertEqual($0 as? InstagramArchive.ArchiveError, expected) }
        }
        check(Data("hello".utf8), .notZip)
        check(Data(), .notZip)
        check(zip(html), .htmlFormat)
        check(zip(other), .noFollowers)
    }
    func testTruncatedArchiveDoesNotCrash() {
        let d = zip(good)
        for n in stride(from: 0, to: d.count, by: 7) {
            XCTAssertThrowsError(try InstagramArchive.read(Data(d.prefix(n))))
        }
    }
}
