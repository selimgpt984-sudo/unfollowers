import SwiftUI
import WatchConnectivity
import WACore

/// Sends the bridge config and the current account state to the watch app.
final class PhoneLink: NSObject, ObservableObject, WCSessionDelegate {
    @Published var paired = false
    @Published var watchAppInstalled = false
    @Published var reachable = false
    @Published var lastSent: Date?
    private var pending: [String: Any]?

    override init() {
        super.init()
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func push(config: BridgeConfig?, status: BridgeStatus?) {
        var ctx: [String: Any] = ["ts": Date().timeIntervalSince1970]
        if let config { ctx["url"] = config.baseURL.absoluteString; ctx["token"] = config.token }
        if let status {
            ctx["state"] = status.state.rawValue; ctx["mode"] = status.mode; ctx["me"] = status.me?.name ?? ""
        }
        pending = ctx
        flush()
    }

    private func flush() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated, let ctx = pending else { return }
        do {
            try WCSession.default.updateApplicationContext(ctx)
            DispatchQueue.main.async { self.lastSent = .now }
        } catch { /* no paired watch: nothing to do, status line shows it */ }
    }

    private func refresh() {
        let s = WCSession.default
        DispatchQueue.main.async {
            self.paired = s.isPaired; self.watchAppInstalled = s.isWatchAppInstalled; self.reachable = s.isReachable
        }
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) { refresh(); flush() }
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    func sessionWatchStateDidChange(_ session: WCSession) { refresh(); flush() }
    func sessionReachabilityDidChange(_ session: WCSession) { refresh() }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var config: BridgeConfig?
    @Published var status: BridgeStatus?
    @Published var live = false
    @Published var lastUpdate: Date?
    @Published var qr: Data?
    @Published var error: String?
    @Published var feed: [String] = []
    @Published var busy = false
    let link = PhoneLink()
    private var listener: Task<Void, Never>?

    init() {
        // Launch arguments (-WA_URL x -WA_TOKEN y) let automated runs start already configured.
        let d = UserDefaults.standard
        if let u = d.string(forKey: "WA_URL"), let t = d.string(forKey: "WA_TOKEN"), let c = BridgeConfig.make(url: u, token: t) {
            config = c
        } else {
            config = TokenStore.loadConfig()
        }
        if config != nil { start() }
    }

    func save(url: String, token: String) {
        guard let c = BridgeConfig.make(url: url, token: token) else {
            error = "Проверьте адрес сервера и токен: оба поля обязательны."; return
        }
        error = nil
        TokenStore.saveConfig(c)
        config = c
        status = nil
        start()
    }

    func forget() {
        listener?.cancel(); listener = nil
        TokenStore.clear(); UserDefaults.standard.removeObject(forKey: "bridgeURL")
        config = nil; status = nil; live = false; qr = nil; feed = []
        link.push(config: nil, status: nil)
    }

    private func client() -> BridgeClient? { config.map { BridgeClient(config: $0) } }

    func start() {
        listener?.cancel()
        guard let client = client() else { return }
        link.push(config: config, status: status)
        listener = Task { [weak self] in
            await self?.refresh()
            for await e in BridgeEvents(client: client).stream() {
                guard let self else { return }
                switch e {
                case .online: self.live = true; await self.refresh()   // catch up on anything missed while offline
                case .offline: self.live = false
                case .status(let s): await self.apply(s)
                case .message(let chat, let m): self.log("Сообщение \(m.fromMe ? "→" : "←") \(chat.split(separator: "@").first ?? ""): \(m.text)")
                }
            }
        }
    }

    func refresh() async {
        guard let client = client() else { return }
        do { await apply(try await client.status()); error = nil }
        catch { self.error = error.localizedDescription }
    }

    private func apply(_ s: BridgeStatus) async {
        let changed = status?.state != s.state
        status = s; lastUpdate = .now
        if changed { log("Статус: \(s.state.rawValue)") }
        if s.state == .qr, let c = client() { qr = try? await c.qrPNG() } else { qr = nil }
        link.push(config: config, status: s)
    }

    private func log(_ t: String) {
        feed.insert("\(Date.now.formatted(date: .omitted, time: .standard))  \(t)", at: 0)
        if feed.count > 30 { feed.removeLast() }
    }

    func act(_ f: @escaping (BridgeClient) async throws -> Void) {
        guard let c = client(), !busy else { return }
        busy = true; error = nil
        Task { defer { busy = false }
            do { try await f(c) } catch { self.error = error.localizedDescription }
            await refresh()
        }
    }
}

@main
struct PhoneApp: App {
    @StateObject private var model = AppModel()
    var body: some Scene { WindowGroup { StatusView().environmentObject(model) } }
}
