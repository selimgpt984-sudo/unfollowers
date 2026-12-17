import SwiftUI
import WatchConnectivity
import WatchKit
import AVFoundation
import WACore

@MainActor
final class WatchModel: NSObject, ObservableObject, WCSessionDelegate {
    @Published var config: BridgeConfig?
    @Published var status: BridgeStatus?
    @Published var live = false
    @Published var qr: Data?
    @Published var error: String?
    @Published var chats: [Chat] = []
    @Published var contacts: [Contact] = []
    @Published var incoming: (chat: String, msg: Message)?
    private var listener: Task<Void, Never>?

    override init() {
        super.init()
        let d = UserDefaults.standard
        if let u = d.string(forKey: "WA_URL"), let t = d.string(forKey: "WA_TOKEN"), let c = BridgeConfig.make(url: u, token: t) {
            config = c      // launch arguments, used by automated runs
        } else {
            config = TokenStore.loadConfig()
        }
        if WCSession.isSupported() { WCSession.default.delegate = self; WCSession.default.activate() }
        if config != nil { start() }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        let ctx = session.receivedApplicationContext
        if !ctx.isEmpty { Task { @MainActor in self.receive(ctx) } }
    }
    nonisolated func session(_ session: WCSession, didReceiveApplicationContext ctx: [String: Any]) {
        Task { @MainActor in self.receive(ctx) }
    }

    /// Config and account state pushed from the iPhone app.
    private func receive(_ ctx: [String: Any]) {
        if let u = ctx["url"] as? String, let t = ctx["token"] as? String, let c = BridgeConfig.make(url: u, token: t), c != config {
            TokenStore.saveConfig(c); config = c; start()
        }
        if ctx["url"] == nil, ctx["token"] == nil, config != nil, UserDefaults.standard.string(forKey: "WA_URL") == nil {
            // The phone forgot the server: forget it here too.
            TokenStore.clear(); config = nil; status = nil; listener?.cancel(); live = false
        }
    }

    var client: BridgeClient? { config.map { BridgeClient(config: $0) } }

    func start() {
        listener?.cancel()
        guard let client else { return }
        listener = Task { [weak self] in
            await self?.refresh()
            for await e in BridgeEvents(client: client).stream() {
                guard let self else { return }
                switch e {
                case .online: self.live = true; await self.refresh()
                case .offline: self.live = false
                case .status(let s): await self.apply(s)
                case .message(let chat, let m):
                    if !m.fromMe { self.incoming = (chat, m); WKInterfaceDevice.current().play(.notification) }
                    await self.loadChats()
                }
            }
        }
    }

    func refresh() async {
        guard let client else { return }
        do { await apply(try await client.status()); error = nil } catch { self.error = error.localizedDescription }
    }

    private func apply(_ s: BridgeStatus) async {
        let was = status?.state
        status = s
        if s.state == .qr, let c = client { qr = try? await c.qrPNG() } else { qr = nil }
        if s.state == .connected && was != .connected { await loadChats(); await loadContacts() }
        if s.state != .connected { chats = []; contacts = [] }
    }

    func loadChats() async {
        guard let client, status?.state == .connected else { return }
        do { chats = try await client.chats() } catch { self.error = error.localizedDescription }
    }
    func loadContacts() async {
        guard let client, status?.state == .connected else { return }
        do { contacts = try await client.contacts() } catch { self.error = error.localizedDescription }
    }

    func login() async {
        guard let client else { return }
        do { _ = try await client.login(); error = nil } catch { self.error = error.localizedDescription }
        await refresh()
    }
    func logout() async {
        guard let client else { return }
        do { try await client.logout() } catch { self.error = error.localizedDescription }
        await refresh()
    }
    func demoConfirm() async {
        try? await client?.demoConfirm(); await refresh()
    }
}

@main
struct WatchApp: App {
    @StateObject private var model = WatchModel()
    var body: some Scene { WindowGroup { RootView().environmentObject(model) } }
}
