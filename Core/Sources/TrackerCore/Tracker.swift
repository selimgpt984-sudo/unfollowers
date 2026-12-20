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
        // Work on a copy: linking ids changes state, and a refused list must change nothing.
        var next = self
        try next.applyLinked(next.link(list), expected: expected, emptyConfirmed: emptyConfirmed, at: date)
        self = next
    }

    /// Adds people from the start of the list (the newest followers) without a full list.
    /// Nobody is marked as unfollowed: that needs the whole list. Returns how many were added.
    @discardableResult
    public mutating func addNewest(_ list: [Follower], at date: Date) -> Int {
        var next = self
        var added = 0
        for f in next.link(list) where !(next.people[f.id]?.isFollowing ?? false) {
            next.add(f, at: date, isFirst: false)
            added += 1
        }
        self = next
        return added
    }

    /// Compares two windows from the start of the list (newest followers first).
    /// Everyone who followed after the deepest person present in both windows must be in the new one,
    /// so a person above that point who is missing has left. With no overlap only newcomers are known.
    /// Relies on Instagram ordering the list by follow time, which is observed, not documented.
    public static func recentChanges(previous: [String], current: [String]) -> (new: [String], left: [String]) {
        let now = Set(current), before = Set(previous)
        guard let deepest = previous.lastIndex(where: now.contains),
              let anchor = current.firstIndex(of: previous[deepest]) else {
            return (current.filter { !before.contains($0) }, [])
        }
        return (current[..<anchor].filter { !before.contains($0) }, previous[..<deepest].filter { !now.contains($0) })
    }

    /// Applies a window of the newest followers. The first window only records people, without events.
    /// Returns how many followed and how many left.
    @discardableResult
    public mutating func applyRecent(previous: [Follower], current: [Follower], at date: Date) -> (added: Int, left: Int) {
        var next = self
        let cur = next.link(current), prev = next.link(previous)
        guard !prev.isEmpty else {
            // With a full base (archive or full check) newcomers are real new followers.
            let silent = next.history.isEmpty
            var added = 0
            for f in cur where !(next.people[f.id]?.isFollowing ?? false) {
                next.add(f, at: date, isFirst: silent)
                if !silent { added += 1 }
            }
            self = next
            return (added, 0)
        }
        let change = Self.recentChanges(previous: prev.map(\.id), current: cur.map(\.id))
        let byID = Dictionary(cur.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var added = 0, left = 0
        for id in change.new {
            guard let f = byID[id], !(next.people[id]?.isFollowing ?? false) else { continue }
            next.add(f, at: date, isFirst: false); added += 1
        }
        for id in change.left {
            guard var p = next.people[id], p.isFollowing else { continue }
            p.periods[p.periods.count - 1].end = date
            next.people[id] = p
            next.events.append(Event(personID: id, kind: .unfollowed, date: date)); left += 1
        }
        self = next
        return (added, left)
    }

    private static func isNumeric(_ id: String) -> Bool { !id.isEmpty && id.allSatisfy(\.isASCII) && id.allSatisfy(\.isNumber) }

    /// The archive knows people by username, a direct download by numeric id. When a newcomer's
    /// username matches a known person, it is the same person: the record moves to the numeric id,
    /// or the newcomer takes the known id. A changed username is not recognised.
    private mutating func link(_ list: [Follower]) -> [Follower] {
        var byName: [String: String] = [:]
        for p in people.values { byName[p.username.lowercased()] = p.id }
        let incoming = Set(list.map(\.id))
        return list.map { f in
            guard people[f.id] == nil, let known = byName[f.username.lowercased()], known != f.id,
                  !incoming.contains(known) else { return f }
            if Self.isNumeric(f.id) && !Self.isNumeric(known) {
                if var p = people.removeValue(forKey: known) {
                    p = Person(id: f.id, username: p.username, periods: p.periods)
                    people[f.id] = p
                }
                events = events.map { $0.personID == known ? Event(id: $0.id, personID: f.id, kind: $0.kind, date: $0.date) : $0 }
                byName[f.username.lowercased()] = f.id
                return f
            }
            return Follower(id: known, username: f.username, since: f.since)
        }
    }

    private mutating func add(_ f: Follower, at date: Date, isFirst: Bool) {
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

    private mutating func applyLinked(_ list: [Follower], expected: Int?, emptyConfirmed: Bool, at date: Date) throws {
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
        for f in current.values.sorted(by: { $0.id < $1.id }) { add(f, at: date, isFirst: isFirst) }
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
