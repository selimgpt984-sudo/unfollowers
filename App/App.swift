import SwiftUI
import TrackerCore

@MainActor
final class Store: ObservableObject {
    @Published private(set) var tracker = Tracker()
    @Published private(set) var isDemo = false
    @Published var error: String?

    private let url = URL.documentsDirectory.appending(path: "tracker.json")
    private var real = Tracker()

    init() {
        if FileManager.default.fileExists(atPath: url.path) {
            do { real = try JSONDecoder().decode(Tracker.self, from: Data(contentsOf: url)) }
            catch { self.error = "Не удалось прочитать сохранённую статистику: \(error.localizedDescription)" }
        }
        tracker = real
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
