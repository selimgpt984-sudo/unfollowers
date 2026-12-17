import SwiftUI
import WACore

struct StatusView: View {
    @EnvironmentObject var m: AppModel
    @State private var url = UserDefaults.standard.string(forKey: "bridgeURL") ?? ""
    @State private var token = ""

    var body: some View {
        NavigationStack {
            List {
                if m.status?.isDemo == true {
                    Section { Label("Демо-режим: чаты выдуманные, настоящий WhatsApp не подключён", systemImage: "exclamationmark.triangle") }
                }
                serverSection
                if m.config != nil { accountSection; watchSection; actionsSection }
                if let q = m.qr, let img = UIImage(data: q) {
                    Section("Отсканируйте в WhatsApp") {
                        Image(uiImage: img).resizable().interpolation(.none).scaledToFit().frame(maxWidth: .infinity)
                        Text("WhatsApp → Настройки → Связанные устройства → Привязка устройства").font(.footnote)
                    }
                }
                if let e = m.error { Section { Text(e).foregroundStyle(.red) } }
                if !m.feed.isEmpty { Section("События") { ForEach(m.feed, id: \.self) { Text($0).font(.caption.monospaced()) } } }
            }
            .navigationTitle("WhatsApp для часов")
        }
    }

    var serverSection: some View {
        Section("Сервер") {
            TextField("Адрес, например wa.example.com", text: $url)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
            SecureField(m.config == nil ? "Токен доступа" : "Токен сохранён, введите новый для замены", text: $token)
            Button("Сохранить и подключиться") { m.save(url: url, token: token); token = "" }
                .disabled(url.isEmpty || token.isEmpty)
            if m.config != nil { Button("Забыть сервер", role: .destructive) { m.forget(); url = "" } }
        }
    }

    var accountSection: some View {
        Section("Аккаунт WhatsApp") {
            HStack {
                Circle().fill(color).frame(width: 12, height: 12)
                Text(title).bold()
            }
            if let me = m.status?.me?.name { LabeledContent("Аккаунт", value: me) }
            LabeledContent("Связь с сервером", value: m.live ? "в реальном времени" : "переподключение…")
            if let t = m.lastUpdate { LabeledContent("Обновлено", value: t.formatted(date: .omitted, time: .standard)) }
        }
    }

    var watchSection: some View {
        Section("Apple Watch") {
            LabeledContent("Часы", value: m.link.paired ? "спарены" : "не найдены")
            LabeledContent("Приложение на часах", value: m.link.watchAppInstalled ? "установлено" : "не установлено")
            LabeledContent("Связь", value: m.link.reachable ? "на связи" : "нет")
            if let t = m.link.lastSent { LabeledContent("Состояние отправлено", value: t.formatted(date: .omitted, time: .standard)) }
        }
    }

    var actionsSection: some View {
        Section {
            switch m.status?.state {
            case .connected:
                Button("Отключить WhatsApp", role: .destructive) { m.act { try await $0.logout() } }
            case .qr, .connecting:
                Button("Подключить заново") { m.act { _ = try await $0.login() } }
                if m.status?.isDemo == true && m.status?.state == .qr {
                    Button("Демо: «отсканировал»") { m.act { try await $0.demoConfirm() } }
                }
            default:
                Button("Подключить WhatsApp") { m.act { _ = try await $0.login() } }
            }
            Button("Обновить статус") { Task { await m.refresh() } }
        }.disabled(m.busy)
    }

    var title: String {
        switch m.status?.state {
        case .connected: "Подключён"
        case .qr: "Ждёт сканирования QR"
        case .connecting: "Подключается…"
        case .disconnected: "Отключён"
        case nil: "Нет данных"
        }
    }
    var color: Color {
        switch m.status?.state {
        case .connected: .green
        case .qr, .connecting: .orange
        default: .red
        }
    }
}
