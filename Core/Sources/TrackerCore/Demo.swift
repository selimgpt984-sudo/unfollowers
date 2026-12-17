import Foundation

public enum Demo {
    /// Deterministic month of fake history, built through the same `apply` as real data.
    public static func make(now: Date) -> Tracker {
        var t = Tracker()
        var list = (1...120).map { Follower(id: "\($0)", username: "demo_user_\($0)") }
        var gone: [Follower] = []
        var next = 121
        for day in stride(from: 30, through: 0, by: -1) {
            if day < 30 {
                for _ in 0..<(2 + day % 4) {
                    list.append(Follower(id: "\(next)", username: "demo_user_\(next)")); next += 1
                }
                for _ in 0..<(1 + day % 3) { gone.append(list.remove(at: (day * 7) % list.count)) }
                if day % 5 == 0, !gone.isEmpty { list.append(gone.removeFirst()) }
            }
            try! t.apply(list, expected: list.count, at: now.addingTimeInterval(Double(-day) * 86400))
        }
        return t
    }
}
