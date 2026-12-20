import Foundation

public struct Follower: Codable, Hashable, Sendable {
    public let id: String
    public let username: String
    /// When this person followed, if the source says so (the archive does, syncing does not).
    public let since: Date?
    public init(id: String, username: String, since: Date? = nil) {
        self.id = id; self.username = username; self.since = since
    }
}

/// One stretch of being a follower. `start == nil`: was already following when tracking began.
public struct Period: Codable, Hashable, Sendable {
    public var start: Date?
    public var end: Date?
    public var duration: TimeInterval? {
        guard let start, let end else { return nil }
        return end.timeIntervalSince(start)
    }
}

public struct Person: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public var username: String
    public var periods: [Period]
    public var isFollowing: Bool { periods.last.map { $0.end == nil } ?? false }
}

public enum EventKind: String, Codable, CaseIterable, Sendable {
    case followed, unfollowed, returned
}

public struct Event: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public let personID: String
    public let kind: EventKind
    public let date: Date
}

public struct CountPoint: Codable, Hashable, Sendable {
    public let date: Date
    public let count: Int
}

public enum SyncError: Error, Equatable {
    case incomplete(got: Int, expected: Int)
    case outOfOrder
    /// Many "new" people followed long before the previous list, so that list was partial.
    case previousIncomplete
    /// Nobody in the list although there were followers: more likely a glitch than everyone leaving.
    case suddenlyEmpty
}

public struct Tracker: Codable, Sendable {
    public private(set) var people: [String: Person] = [:]
    public private(set) var events: [Event] = []
    public private(set) var history: [CountPoint] = []
    public init() {}

    public var startedAt: Date? { history.first?.date }
    public var lastSync: Date? { history.last?.date }
    public var followersCount: Int { history.last?.count ?? 0 }

    /// Applies a full follower list. `expected` is the counter shown in the profile, if known;
    /// without it the list is compared with the previous one.
    /// Throws and changes nothing if the list looks partial.
    public mutating func apply(_ list: [Follower], expected: Int? = nil, emptyConfirmed: Bool = false, at date: Date) throws {
        if let last = lastSync, date <= last { throw SyncError.outOfOrder }
        let current = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        // The profile counter can lag or include deactivated accounts, so allow a small gap.
        if let expected {
            let tolerance = expected < 20 ? 0 : max(2, expected / 50)
            guard current.count >= expected - tolerance else {
                throw SyncError.incomplete(got: current.count, expected: expected)
            }
        } else if followersCount - current.count > max(10, followersCount / 5) {
            throw SyncError.incomplete(got: current.count, expected: followersCount)
        }
        if let last = lastSync {
            let stale = current.values.filter { f in
                people[f.id] == nil && (f.since.map { $0 < last.addingTimeInterval(-86400) } ?? false)
            }
            if stale.count > max(10, current.count / 5) { throw SyncError.previousIncomplete }
        }
        if current.isEmpty, expected == nil, followersCount > 0, !emptyConfirmed { throw SyncError.suddenlyEmpty }
        let isFirst = history.isEmpty
        for f in current.values.sorted(by: { $0.id < $1.id }) {
            if var p = people[f.id] {
                p.username = f.username
                if !p.isFollowing {
                    // A follow date older than the noticed unfollow cannot start a new period.
                    let start = f.since.flatMap { s in s <= date && s > (p.periods.last?.end ?? s) ? s : nil } ?? date
                    p.periods.append(Period(start: start, end: nil))
                    events.append(Event(personID: f.id, kind: .returned, date: start))
                }
                people[f.id] = p
            } else {
                let start = f.since.map { min($0, date) } ?? (isFirst ? nil : date)
                people[f.id] = Person(id: f.id, username: f.username, periods: [Period(start: start, end: nil)])
                if !isFirst { events.append(Event(personID: f.id, kind: .followed, date: start ?? date)) }
            }
        }
        for (id, var p) in people where p.isFollowing && current[id] == nil {
            p.periods[p.periods.count - 1].end = date
            people[id] = p
            events.append(Event(personID: id, kind: .unfollowed, date: date))
        }
        history.append(CountPoint(date: date, count: current.count))
    }

    public func count(_ kind: EventKind) -> Int { events.lazy.filter { $0.kind == kind }.count }

    public func daily(calendar: Calendar) -> [(day: Date, kind: EventKind, count: Int)] {
        var acc: [Date: [EventKind: Int]] = [:]
        for e in events { acc[calendar.startOfDay(for: e.date), default: [:]][e.kind, default: 0] += 1 }
        return acc.keys.sorted().flatMap { day in
            EventKind.allCases.compactMap { k in acc[day]![k].map { (day, k, $0) } }
        }
    }
}
