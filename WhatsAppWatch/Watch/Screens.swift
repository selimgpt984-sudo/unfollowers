import SwiftUI
import WACore

struct RootView: View {
    @EnvironmentObject var m: WatchModel
    var body: some View {
        NavigationStack {
            if m.config == nil {
                ScrollView { VStack(spacing: 8) {
                    Image(systemName: "iphone.and.arrow.forward").font(.largeTitle)
                    Text("Откройте приложение на iPhone и введите адрес сервера").multilineTextAlignment(.center)
                } }
            } else if m.status?.state == .connected {
                MainMenu()
            } else {
                ConnectView()
            }
        }
    }
}

struct ConnectView: View {
    @EnvironmentObject var m: WatchModel
    var body: some View {
        ScrollView { VStack(spacing: 8) {
            if m.status?.isDemo == true && m.qr == nil { Text("Демо-режим").font(.caption2).foregroundStyle(.orange) }
            if let q = m.qr, let img = UIImage(data: q) {
                // The whole code must be visible at once, or a phone cannot scan it.
                Image(uiImage: img).resizable().interpolation(.none).scaledToFit()
                    .accessibilityIdentifier("qr")
                    .containerRelativeFrame([.horizontal, .vertical])
                if m.status?.isDemo == true { Text("Демо-режим: код ненастоящий").font(.caption2).foregroundStyle(.orange) }
                Text("WhatsApp на телефоне → Связанные устройства → Привязка").font(.caption2).multilineTextAlignment(.center)
                if m.status?.isDemo == true { Button("Демо: отсканировал") { Task { await m.demoConfirm() } } }
            } else {
                Text(m.status?.state == .connecting ? "Подключение…" : "WhatsApp не подключён").font(.headline)
                Button("Показать QR") { Task { await m.login() } }
            }
            if let e = m.error { Text(e).font(.caption2).foregroundStyle(.red) }
        } }
        .navigationTitle(m.qr == nil ? "Вход" : "")
    }
}

struct MainMenu: View {
    @EnvironmentObject var m: WatchModel
    var body: some View {
        List {
            NavigationLink { ChatsView() } label: { Label("Чаты", systemImage: "bubble.left.and.bubble.right") }
            NavigationLink { ContactsView() } label: { Label("Контакты", systemImage: "person.2") }
            Section {
                Label(m.live ? "В сети" : "Переподключение…", systemImage: m.live ? "checkmark.circle" : "arrow.triangle.2.circlepath")
                    .font(.footnote).foregroundStyle(m.live ? .green : .orange)
                Button("Отключить", role: .destructive) { Task { await m.logout() } }
            }
        }
        .navigationTitle("WhatsApp")
    }
}

struct ChatsView: View {
    @EnvironmentObject var m: WatchModel
    var body: some View {
        List(m.chats) { c in
            NavigationLink { ChatView(chatID: c.id, title: c.name) } label: {
                VStack(alignment: .leading) {
                    HStack { Text(c.name).bold().lineLimit(1); if c.unread > 0 { Text("\(c.unread)").font(.caption2).padding(4).background(.green, in: Circle()) } }
                    Text(c.lastText).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .overlay { if m.chats.isEmpty { Text("Чатов нет") } }
        .navigationTitle("Чаты")
        .task { await m.loadChats() }
    }
}

struct ContactsView: View {
    @EnvironmentObject var m: WatchModel
    var body: some View {
        List(m.contacts) { c in
            NavigationLink { ChatView(chatID: c.id, title: c.name) } label: {
                VStack(alignment: .leading) {
                    Text(c.name).lineLimit(1)
                    if let p = c.phone { Text(p).font(.caption2).foregroundStyle(.secondary) }
                }
            }
        }
        .overlay { if m.contacts.isEmpty { Text("Контактов нет") } }
        .navigationTitle("Контакты")
        .task { await m.loadContacts() }
    }
}

struct ChatView: View {
    @EnvironmentObject var m: WatchModel
    @StateObject private var rec = VoiceRecorder()
    let chatID: String
    let title: String
    @State private var messages: [Message] = []
    @State private var draft = ""
    @State private var error: String?
    @State private var sending = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(messages) { msg in
                        HStack {
                            if msg.fromMe { Spacer(minLength: 20) }
                            Text(msg.text).font(.footnote).padding(8)
                                .background(msg.fromMe ? Color.green.opacity(0.5) : Color.gray.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
                            if !msg.fromMe { Spacer(minLength: 20) }
                        }.id(msg.id)
                    }
                    if let error { Text(error).font(.caption2).foregroundStyle(.red) }
                    TextField("Написать…", text: $draft).onSubmit(sendText).disabled(sending)
                    Button { Task { await toggleRecording() } } label: {
                        Label(rec.full ? "Отправить (предел 1 мин)" : rec.recording ? "Стоп и отправить (\(rec.seconds) с)" : "Голосовое", systemImage: rec.recording ? "stop.circle.fill" : "mic.fill")
                    }
                    .tint(rec.recording ? .red : .green).disabled(sending).id("bottom")
                }
            }
            .onChange(of: messages.count) { _, _ in withAnimation { proxy.scrollTo("bottom") } }
        }
        .navigationTitle(title)
        .task(id: m.incoming?.msg.id) { await load() }
        .onDisappear { _ = rec.stop() }   // leaving the chat cancels the recording
    }

    func load() async {
        guard let c = m.client else { return }
        do { messages = try await c.messages(chatID: chatID); try? await c.markRead(chatID: chatID) }
        catch { self.error = error.localizedDescription }
    }

    func sendText() {
        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let c = m.client else { return }
        sending = true; error = nil
        Task {
            defer { sending = false }
            do { try await c.sendText(chatID: chatID, t); draft = ""; await load() }
            catch { self.error = error.localizedDescription }   // draft stays so nothing typed is lost
        }
    }

    func toggleRecording() async {
        error = nil
        if !rec.recording {
            do { try await rec.start() } catch { self.error = error.localizedDescription }
            return
        }
        guard let audio = rec.stop() else { error = "Запись слишком короткая"; return }
        guard let c = m.client else { return }
        sending = true; defer { sending = false }
        do { try await c.sendVoice(chatID: chatID, audio: audio); await load() }
        catch { self.error = error.localizedDescription }
    }
}
