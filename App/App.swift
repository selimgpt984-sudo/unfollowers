import SwiftUI
import TrackerCore

@MainActor
final class Store: ObservableObject {
    @Published private(set) var tracker = Tracker()
    @Published private(set) var isDemo = false
    @Published var error: String?
    @Published private(set) var connected = false
    @Published private(set) var account: String? = UserDefaults.standard.string(forKey: "igAccount")
    @Published private(set) var syncing = false
    @Published private(set) var progress: String?

    private let url = URL.documentsDirectory.appending(path: "tracker.json")
    private var real = Tracker()
    /// Accounts the user follows; known only from the archive.
    @Published private(set) var following: [String] = UserDefaults.standard.stringArray(forKey: "igFollowing") ?? []
    @Published var notice: String?

    /// Statistics come either from syncing or from archives: their ids differ and must not be mixed.
    private var source: String? { UserDefaults.standard.string(forKey: "igSource") }

    var notFollowingBack: [String] {
        let followers = Set(tracker.people.values.filter(\.isFollowing).map { $0.username.lowercased() })
        return isDemo ? [] : following.filter { !followers.contains($0.lowercased()) }
    }

    func importArchive(_ file: URL) {
        error = nil; notice = nil
        if isDemo { setDemo(false) }
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        do {
            guard source != "sync" else {
                error = "Статистика уже ведётся через прямую загрузку. Сначала сотрите её."
                return
            }
            let snapshot = try InstagramArchive.read(Data(contentsOf: file))
            var next = real
            try next.apply(snapshot.followers, expected: snapshot.followers.count, at: snapshot.date ?? .now)
            try JSONEncoder().encode(next).write(to: url, options: .atomic)
            real = next; tracker = next; following = snapshot.following
            UserDefaults.standard.set(snapshot.following, forKey: "igFollowing")
            UserDefaults.standard.set("archive", forKey: "igSource")
            notice = "Архив загружен: подписчиков \(snapshot.followers.count)."
        } catch SyncError.outOfOrder {
            error = "Этот архив уже загружен или он старее предыдущего."
        } catch {
            self.error = error.localizedDescription
        }
    }

    func erase() {
        do {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        } catch {
            self.error = error.localizedDescription
            return
        }
        for key in ["igAccount", "igFollowing", "igSource"] { UserDefaults.standard.removeObject(forKey: key) }
        real = Tracker(); tracker = real; following = []; account = nil; error = nil; notice = nil
    }

    init() {
        if FileManager.default.fileExists(atPath: url.path) {
            do { real = try JSONDecoder().decode(Tracker.self, from: Data(contentsOf: url)) }
            catch { self.error = "Не удалось прочитать сохранённую статистику: \(error.localizedDescription)" }
        }
        tracker = real
        Task { connected = await InstagramSession.credentials() != nil }
    }

    func loggedIn() { connected = true; error = nil; Task { await sync() } }

    func disconnect() async {
        await InstagramSession.logout()
        connected = false
    }

    /// Downloads the follower list and applies it. A failed or partial download changes nothing.
    func sync() async {
        guard !syncing, !isDemo else { return }
        if source == "archive" {
            error = "Статистика ведётся по архивам. Чтобы перейти на прямую загрузку, сначала сотрите её."
            return
        }
        syncing = true; error = nil; progress = "Загрузка…"
        defer { syncing = false; progress = nil }
        do {
            let (profile, list) = try await InstagramSession.fetchFollowers { [weak self] got, total in
                self?.progress = "Загружено \(got) из \(total)"
            }
            if let old = UserDefaults.standard.string(forKey: "igAccount"), old != profile.username, !real.history.isEmpty {
                error = "Подключён другой аккаунт (@\(profile.username)), а статистика ведётся для @\(old). Отключите и сотрите данные."
                return
            }
            var next = real
            try next.apply(list, expected: profile.followers, at: .now)
            real = next
            try JSONEncoder().encode(real).write(to: url, options: .atomic)
            UserDefaults.standard.set(profile.username, forKey: "igAccount")
            UserDefaults.standard.set("sync", forKey: "igSource")
            account = profile.username
            tracker = real
        } catch let e as SyncError {
            switch e {
            case .incomplete(let got, let exp): error = "Список загрузился не полностью (\(got) из \(exp)). Статистика не изменена, попробуйте позже."
            case .outOfOrder: error = "Слишком частая проверка, попробуйте через минуту."
            }
        } catch {
            let cause = (error as? InstagramSession.Failure)?.cause ?? error
            if case Instagram.APIError.notLoggedIn = cause { connected = false }
            self.error = error.localizedDescription
        }
    }

    // Demo data lives only in memory and never touches the saved statistics.
    func setDemo(_ on: Bool) {
        isDemo = on
        tracker = on ? Demo.make(now: .now) : real
    }
}

@main
struct UnfollowersApp: App {
    @StateObject private var store = Store()
    var body: some Scene {
        WindowGroup {
            TabView {
                OverviewView().tabItem { Label("Обзор", systemImage: "chart.bar") }
                EventsView().tabItem { Label("События", systemImage: "clock") }
                PeopleView().tabItem { Label("Подписчики", systemImage: "person.2") }
            }
            .environmentObject(store)
        }
    }
}
