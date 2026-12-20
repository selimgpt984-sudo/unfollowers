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
    /// The saved file exists but cannot be read; it must not be overwritten silently.
    @Published private(set) var unreadable = false
    private static let unreadableText = "Не удалось прочитать сохранённую статистику. Файл не тронут. Чтобы начать заново, нажмите «Стереть статистику»."
    /// Accounts the user follows; known only from the archive.
    @Published private(set) var following: [String] = UserDefaults.standard.stringArray(forKey: "igFollowing") ?? []
    @Published var notice: String?

    /// Statistics come either from syncing or from archives: their ids differ and must not be mixed.
    private var source: String? { UserDefaults.standard.string(forKey: "igSource") }

    /// The previous attempt gave an empty list; a second one in a row is believed.
    private var emptySeen: Bool {
        get { UserDefaults.standard.bool(forKey: "igEmptySeen") }
        set { UserDefaults.standard.set(newValue, forKey: "igEmptySeen") }
    }

    var notFollowingBack: [String] {
        let followers = Set(tracker.people.values.filter(\.isFollowing).map { $0.username.lowercased() })
        return isDemo ? [] : following.filter { !followers.contains($0.lowercased()) }
    }

    func importArchive(_ file: URL) {
        error = nil; notice = nil
        if isDemo { setDemo(false) }
        if unreadable { error = Self.unreadableText; return }
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        do {
            guard source != "sync" else {
                error = "Статистика уже ведётся через прямую загрузку. Сначала сотрите её."
                return
            }
            let snapshot = try InstagramArchive.read(Data(contentsOf: file, options: .mappedIfSafe))
            var next = real
            try next.apply(snapshot.followers, emptyConfirmed: emptySeen, at: min(snapshot.date ?? .now, .now))
            try JSONEncoder().encode(next).write(to: url, options: .atomic)
            real = next; tracker = next; following = snapshot.following
            UserDefaults.standard.set(snapshot.following, forKey: "igFollowing")
            UserDefaults.standard.set("archive", forKey: "igSource")
            emptySeen = false
            notice = "Архив загружен: подписчиков \(snapshot.followers.count)."
            if let first = snapshot.followers.compactMap(\.since).min() {
                notice! += " Самая ранняя подписка: \(first.formatted(date: .abbreviated, time: .omitted)). Если подписчиков меньше, чем в Instagram, в экспорте был выбран не весь период: сотрите статистику и запросите «Всё время»."
            }
        } catch SyncError.incomplete(let got, let before) {
            error = "В этом архиве только \(got) подписчиков, а в прошлом было \(before). Похоже, выбран не весь период. Статистика не изменена."
        } catch SyncError.previousIncomplete {
            error = "Прошлый архив был неполным: в новом много людей, которые подписались раньше. Нажмите «Стереть статистику» и загрузите этот архив снова."
        } catch SyncError.suddenlyEmpty {
            emptySeen = true
            error = "В архиве нет ни одного подписчика, а раньше они были. Статистика не изменена. Если это правда, загрузите архив ещё раз."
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
        for key in ["igAccount", "igUserID", "igFollowing", "igSource", "igEmptySeen"] { UserDefaults.standard.removeObject(forKey: key) }
        unreadable = false; real = Tracker(); tracker = real; following = []; account = nil; error = nil; notice = nil
    }

    init() {
        if FileManager.default.fileExists(atPath: url.path) {
            do { real = try JSONDecoder().decode(Tracker.self, from: Data(contentsOf: url)) }
            catch { unreadable = true; self.error = Self.unreadableText }
        }
        tracker = real
        // Launch arguments "-demo YES -tab 1" are used by the simulator run.
        if UserDefaults.standard.bool(forKey: "demo") { setDemo(true) }
        Task { await refreshConnection() }
    }

    /// Signing in does not start a download: a request right after login looks suspicious to Instagram.
    func loggedIn() { connected = true; error = nil; notice = "Вход выполнен. Нажмите «Обновить», чтобы загрузить подписчиков." }

    func refreshConnection() async { connected = await InstagramSession.userID() != nil }

    /// After a refusal no requests are sent until this time, even after a restart or a new login.
    var blockedUntil: Date? {
        let t = UserDefaults.standard.double(forKey: "igBlockedUntil")
        return t > Date.now.timeIntervalSince1970 ? Date(timeIntervalSince1970: t) : nil
    }
    private static let cooldown: TimeInterval = 12 * 3600

    func disconnect() async {
        await InstagramSession.logout()
        connected = false
    }

    /// Downloads the follower list and applies it. A failed or partial download changes nothing.
    func sync() async {
        guard !syncing, !isDemo else { return }
        if unreadable { error = Self.unreadableText; return }
        if source == "archive" {
            error = "Статистика ведётся по архивам. Чтобы перейти на прямую загрузку, сначала сотрите её."
            return
        }
        if let until = blockedUntil {
            error = "Instagram ограничил запросы. Следующая попытка после \(until.formatted(date: .abbreviated, time: .shortened))."
            return
        }
        syncing = true; error = nil; notice = nil; progress = "Загрузка… Не сворачивайте приложение"
        // iOS pauses apps in the background, so keep the screen on while the list loads,
        // and ask for a little extra time to finish the current page if the app is left.
        UIApplication.shared.isIdleTimerDisabled = true
        let extra = UIApplication.shared.beginBackgroundTask(withName: "followers")
        defer {
            syncing = false; progress = nil
            UIApplication.shared.isIdleTimerDisabled = false
            if extra != .invalid { UIApplication.shared.endBackgroundTask(extra) }
        }
        do {
            let (userID, username, list) = try await InstagramSession.fetchFollowers { [weak self] got in
                self?.progress = "Загружено \(got). Не сворачивайте приложение"
            }
            if let old = UserDefaults.standard.string(forKey: "igUserID"), old != userID, !real.history.isEmpty {
                error = "Подключён другой аккаунт, а статистика ведётся для прежнего. Сначала сотрите статистику."
                return
            }
            var next = real
            try next.apply(list, emptyConfirmed: emptySeen, at: .now)
            try JSONEncoder().encode(next).write(to: url, options: .atomic)
            real = next
            UserDefaults.standard.set(userID, forKey: "igUserID")
            UserDefaults.standard.set(username, forKey: "igAccount")
            UserDefaults.standard.set("sync", forKey: "igSource")
            emptySeen = false
            account = username
            if !isDemo { tracker = real }
        } catch let e as SyncError {
            switch e {
            case .incomplete(let got, let exp): error = "Список загрузился не полностью (\(got) из \(exp)). Статистика не изменена, попробуйте позже."
            case .previousIncomplete: error = "Прошлый список был неполным. Сотрите статистику и загрузите заново."
            case .suddenlyEmpty:
                emptySeen = true
                error = "Instagram вернул пустой список, хотя подписчики были. Статистика не изменена. Если это правда, обновите ещё раз через несколько минут."
            case .outOfOrder: error = "Слишком частая проверка, попробуйте через минуту."
            }
        } catch {
            let cause = (error as? InstagramSession.Failure)?.cause ?? error
            if case Instagram.APIError.notLoggedIn = cause { connected = false }
            if case Instagram.APIError.rateLimited = cause {
                let until = Date.now.addingTimeInterval(Self.cooldown)
                UserDefaults.standard.set(until.timeIntervalSince1970, forKey: "igBlockedUntil")
                self.error = "\(error.localizedDescription)\nСледующая попытка после \(until.formatted(date: .abbreviated, time: .shortened))."
                return
            }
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
    @State private var tab = UserDefaults.standard.integer(forKey: "tab")
    var body: some Scene {
        WindowGroup {
            TabView(selection: $tab) {
                OverviewView().tabItem { Label("Обзор", systemImage: "chart.bar") }.tag(0)
                EventsView().tabItem { Label("События", systemImage: "clock") }.tag(1)
                PeopleView().tabItem { Label("Подписчики", systemImage: "person.2") }.tag(2)
            }
            .environmentObject(store)
        }
    }
}
