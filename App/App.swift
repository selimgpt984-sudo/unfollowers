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
