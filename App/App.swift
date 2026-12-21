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
            let snapshot = try InstagramArchive.read(Data(contentsOf: file, options: .mappedIfSafe))
            var next = real
            try next.apply(snapshot.followers, emptyConfirmed: emptySeen, at: min(snapshot.date ?? .now, .now))
            try JSONEncoder().encode(next).write(to: url, options: .atomic)
            real = next; tracker = next; following = snapshot.following
            UserDefaults.standard.set(snapshot.following, forKey: "igFollowing")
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
        for key in ["igAccount", "igUserID", "igFollowing", "igEmptySeen", "igRecent", "igLastQuick", "igLarge"] { UserDefaults.standard.removeObject(forKey: key) }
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

    /// Statistics start right after connecting, as the task asks. A short pause first:
    /// a request in the same second as the login looks automated to Instagram.
    func loggedIn() {
        connected = true; error = nil
        notice = "Вход выполнен. Первая загрузка подписчиков начнётся через несколько секунд, не закрывайте приложение."
        Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard connected, !syncing else { return }
            start(full: shouldCheckFully, auto: true)
        }
    }

    /// Accounts up to this size are fully checked automatically; bigger ones get the quick check.
    static let fullLimit = 3000
    private static let autoInterval: TimeInterval = 12 * 3600

    /// Called whenever the app comes to the screen: keeps the statistics going without a button.
    func autoCheck() async {
        guard connected, !syncing, !isDemo, !unreadable, blockedUntil == nil else { return }
        let lastQuick = UserDefaults.standard.double(forKey: "igLastQuick")
        let last = max(real.lastSync?.timeIntervalSince1970 ?? 0, lastQuick)
        guard Date.now.timeIntervalSince1970 - last > Self.autoInterval else { return }
        start(full: shouldCheckFully, auto: true)
    }

    /// The newest followers seen by the last check, newest first: the base for the next quick check.
    private var recentWindow: [Follower] {
        get { (UserDefaults.standard.data(forKey: "igRecent")).flatMap { try? JSONDecoder().decode([Follower].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "igRecent") }
    }
    private static let windowSize = 100

    /// Automatic checks: full for small accounts and for the very first load (its size is unknown yet);
    /// large accounts, and those already known to be large, get the quick check.
    private var shouldCheckFully: Bool {
        real.history.isEmpty ? !UserDefaults.standard.bool(forKey: "igLarge") : real.followersCount <= Self.fullLimit
    }

    private var running: Task<Void, Never>?

    /// Runs a check that `stop()` can interrupt between pages.
    func start(full: Bool, auto: Bool = false) {
        guard !syncing else { return }
        running = Task {
            // First connection: show the newest followers within seconds, then load the rest
            // while the app stays usable.
            if full && auto && real.history.isEmpty && recentWindow.isEmpty {
                await sync(full: false, auto: true)
                guard error == nil, !recentWindow.isEmpty, !Task.isCancelled else { return }
            }
            await sync(full: full, auto: auto)
        }
    }
    func stop() { progress = "Останавливаю…"; running?.cancel() }

    var knownFollowers: Int { tracker.people.values.lazy.filter(\.isFollowing).count }

    /// Large accounts without an archive are followed through their newest followers.
    var watchingRecentOnly: Bool { real.history.isEmpty && !recentWindow.isEmpty }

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
    /// A quick check reads only the newest followers: it finds new ones, not unfollows.
    /// `auto`: started by the app, not by a button. Such a full load stops on large accounts.
    func sync(full: Bool = true, auto: Bool = false) async {
        guard !syncing, !isDemo else { return }
        if unreadable { error = Self.unreadableText; return }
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
            let (userID, username, list) = try await InstagramSession.fetchFollowers(firstPages: full ? nil : 2,
                                                                                  stopAbove: full && auto && real.history.isEmpty ? Self.fullLimit : nil) { [weak self] got in
                self?.progress = "Загружено \(got). Не сворачивайте приложение"
            }
            if let old = UserDefaults.standard.string(forKey: "igUserID"), old != userID, !real.history.isEmpty {
                error = "Подключён другой аккаунт, а статистика ведётся для прежнего. Сначала сотрите статистику."
                return
            }
            var next = real
            let window = Array(list.prefix(Self.windowSize))
            if full {
                try next.apply(list, emptyConfirmed: emptySeen, at: .now)
                emptySeen = false
            } else {
                let first = recentWindow.isEmpty
                let r = next.applyRecent(previous: recentWindow, current: window, at: .now)
                UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: "igLastQuick")
                notice = first && real.history.isEmpty ? "Последние \(window.count) подписчиков сохранены. Изменения среди них будут видны со следующей проверки."
                    : "Среди последних подписчиков: подписались \(r.added), отписались \(r.left). Отписки давних подписчиков видны после полной проверки или нового архива."
            }
            try JSONEncoder().encode(next).write(to: url, options: .atomic)
            recentWindow = window
            real = next
            UserDefaults.standard.set(userID, forKey: "igUserID")
            UserDefaults.standard.set(username, forKey: "igAccount")
            account = username
            if !isDemo { tracker = real }
        } catch is CancellationError {
            notice = "Загрузка остановлена. Статистика не изменена."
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
            if case Instagram.APIError.largeAccount = cause {
                UserDefaults.standard.set(true, forKey: "igLarge")
                // Nothing was applied; the newest followers are already recorded by the first quick check.
                notice = error.localizedDescription
                return
            }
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
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            TabView(selection: $tab) {
                OverviewView().tabItem { Label("Обзор", systemImage: "chart.bar") }.tag(0)
                EventsView().tabItem { Label("События", systemImage: "clock") }.tag(1)
                PeopleView().tabItem { Label("Подписчики", systemImage: "person.2") }.tag(2)
            }
            .environmentObject(store)
            .onChange(of: phase) { _, now in
                if now == .active { Task { await store.autoCheck() } }
            }
        }
    }
}
