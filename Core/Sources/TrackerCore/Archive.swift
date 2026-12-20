import Foundation
import Compression

/// Reads the official Instagram data export (ZIP with JSON files). No network is involved.
public enum InstagramArchive {
    public enum ArchiveError: Error, Equatable, LocalizedError {
        case notZip, htmlFormat, noFollowers, damaged, tooLarge

        public var errorDescription: String? {
            switch self {
            case .notZip: "Это не ZIP-архив. Выберите файл, который прислал Instagram."
            case .htmlFormat: "Архив в формате HTML. Запросите экспорт заново и выберите формат JSON."
            case .noFollowers: "В архиве нет списка подписчиков. Выберите раздел «Подписчики и подписки»."
            case .damaged: "Архив повреждён или скачан не полностью."
            case .tooLarge: "Архив слишком большой. Запросите только «Подписчики и подписки»."
            }
        }
    }

    public struct Snapshot: Equatable {
        /// The export has no numeric ids, so the lowercased username is the id.
        public let followers: [Follower]
        public let following: [String]
        /// When the archive was made.
        public let date: Date?
    }

    public static func read(_ zip: Data) throws -> Snapshot {
        let entries = try ZipReader.entries(zip)
        var followers: [String: Follower] = [:]
        var following: Set<String> = []
        var date: Date?
        var found = false, html = false
        for e in entries {
            let file = e.name.split(separator: "/").last.map(String.init) ?? ""
            let isFollowers = file.range(of: #"^followers(_\d+)?\.(json|html)$"#, options: .regularExpression) != nil
            let isFollowing = file == "following.json"
            guard isFollowers || isFollowing else { continue }
            if file.hasSuffix(".html") { html = true; continue }
            let records = try records(try ZipReader.data(e, in: zip),
                                      key: isFollowers ? "relationships_followers" : "relationships_following")
            if isFollowers {
                found = true
                date = [date, e.date].compactMap { $0 }.max()
                for r in records {
                    followers[r.name.lowercased()] = Follower(id: r.name.lowercased(), username: r.name, since: r.since)
                }
            } else {
                following.formUnion(records.map(\.name))
            }
        }
        guard found else { throw html ? ArchiveError.htmlFormat : ArchiveError.noFollowers }
        return Snapshot(followers: followers.values.sorted { $0.id < $1.id }, following: following.sorted(), date: date)
    }

    static func records(_ json: Data, key: String) throws -> [(name: String, since: Date?)] {
        let root = try? JSONSerialization.jsonObject(with: json)
        guard let list = (root as? [[String: Any]]) ?? ((root as? [String: Any])?[key] as? [[String: Any]]) else {
            throw ArchiveError.damaged
        }
        return try list.map { item in
            let first = (item["string_list_data"] as? [[String: Any]])?.first
            let href = (first?["href"] as? String).flatMap { URL(string: $0)?.lastPathComponent }
            for candidate in [first?["value"] as? String, item["title"] as? String, href] {
                if let candidate, !candidate.isEmpty {
                    let seconds = (first?["timestamp"] as? NSNumber)?.doubleValue ?? 0
                    return (candidate, seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil)
                }
            }
            throw ArchiveError.damaged
        }
    }
}

/// The small part of the ZIP format that the export needs: stored and deflated entries.
enum ZipReader {
    struct Entry {
        let name: String
        let method: Int
        let packed: Int
        let size: Int
        let offset: Int
        let date: Date?
    }

    private static func number(_ d: Data, _ at: Int, _ bytes: Int) throws -> Int {
        guard at >= 0, at + bytes <= d.count else { throw InstagramArchive.ArchiveError.damaged }
        var v = 0
        for i in 0..<bytes { v |= Int(d[d.startIndex + at + i]) << (8 * i) }
        return v
    }

    static func entries(_ d: Data) throws -> [Entry] {
        // The end-of-directory record sits at the end, before an optional comment.
        var end = d.count - 22
        while end >= 0, try number(d, end, 4) != 0x0605_4b50 {
            end -= 1
            if d.count - end > 70_000 { break }
        }
        guard end >= 0, try number(d, end, 4) == 0x0605_4b50 else { throw InstagramArchive.ArchiveError.notZip }
        let count = try number(d, end + 10, 2)
        var at = try number(d, end + 16, 4)
        var result: [Entry] = []
        for _ in 0..<count {
            guard try number(d, at, 4) == 0x0201_4b50 else { throw InstagramArchive.ArchiveError.damaged }
            let nameLength = try number(d, at + 28, 2)
            let start = d.startIndex + at + 46
            guard at + 46 + nameLength <= d.count else { throw InstagramArchive.ArchiveError.damaged }
            let time = try number(d, at + 12, 2), day = try number(d, at + 14, 2)
            let parts = DateComponents(year: 1980 + (day >> 9), month: (day >> 5) & 15, day: day & 31,
                                       hour: time >> 11, minute: (time >> 5) & 63, second: (time & 31) * 2)
            result.append(Entry(name: String(decoding: d[start..<start + nameLength], as: UTF8.self),
                                method: try number(d, at + 10, 2),
                                packed: try number(d, at + 20, 4),
                                size: try number(d, at + 24, 4),
                                offset: try number(d, at + 42, 4),
                                // Tools without a clock write 1980, which is not a real date.
                                date: (day >> 9) < 30 ? nil : Calendar(identifier: .gregorian).date(from: parts)))
            at += 46 + nameLength + (try number(d, at + 30, 2)) + (try number(d, at + 32, 2))
        }
        return result
    }

    static func data(_ e: Entry, in d: Data) throws -> Data {
        guard e.size <= 50_000_000 else { throw InstagramArchive.ArchiveError.tooLarge }
        guard try number(d, e.offset, 4) == 0x0403_4b50 else { throw InstagramArchive.ArchiveError.damaged }
        let start = e.offset + 30 + (try number(d, e.offset + 26, 2)) + (try number(d, e.offset + 28, 2))
        guard start + e.packed <= d.count else { throw InstagramArchive.ArchiveError.damaged }
        let packed = Data(d[(d.startIndex + start)..<(d.startIndex + start + e.packed)])
        if e.method == 0 { return packed }
        guard e.method == 8, e.size > 0, !packed.isEmpty else { throw InstagramArchive.ArchiveError.damaged }
        var out = Data(count: e.size)
        let written = out.withUnsafeMutableBytes { o in
            packed.withUnsafeBytes { i in
                compression_decode_buffer(o.bindMemory(to: UInt8.self).baseAddress!, e.size,
                                          i.bindMemory(to: UInt8.self).baseAddress!, packed.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        guard written == e.size else { throw InstagramArchive.ArchiveError.damaged }
        return out
    }
}
