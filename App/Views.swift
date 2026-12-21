import SwiftUI
import Charts
import UniformTypeIdentifiers
import TrackerCore

extension EventKind {
    var title: String {
        switch self {
        case .followed: "Подписались"
        case .unfollowed: "Отписались"
        case .returned: "Вернулись"
        }
    }
    /// Fits a quarter of an iPhone screen.
    var short: String {
        switch self {
        case .followed: "Новые"
        case .unfollowed: "Ушли"
        case .returned: "Вернулись"
        }
    }
    var color: Color {
        switch self {
        case .followed: .green
        case .unfollowed: .red
        case .returned: .blue
        }
    }
}

struct Bar: Identifiable {
    let day: Date
    let kind: EventKind
    let count: Int
    var id: String { "\(day.timeIntervalSince1970)-\(kind.rawValue)" }
}

struct OverviewView: View {
    @EnvironmentObject var store: Store
    @State private var showLogin = false
    @State private var showExport = false
    @State private var showPicker = false
    @State private var confirmErase = false
    var body: some View {
        NavigationStack {
            List {
                if !store.isDemo {
                    Section("Instagram") {
                        if store.connected {
                            if let a = store.account { LabeledContent("Аккаунт", value: "@\(a)") }
                            if store.syncing {
                                Text(store.progress ?? "Загрузка…").foregroundStyle(.secondary)
                                Button("Остановить", role: .destructive) { store.stop() }
                            } else {
                                Button("Быстрая проверка: последние подписчики") { store.start(full: false) }
                                Button("Полная проверка: отписки") { store.start(full: true) }
                                if store.watchingRecentOnly {
                                    Text("Сейчас видны изменения только среди последних 100 подписчиков. Для полной статистики загрузите архив или сделайте полную проверку.")
                                        .font(.footnote).foregroundStyle(.orange)
                                }
                                Text("Статистика обновляется сама при открытии приложения, не чаще раза в 12 часов: до 3000 подписчиков полной проверкой, на больших аккаунтах проверяются последние подписчики. Полная проверка загружает весь список, держите приложение открытым. Для большого аккаунта сначала загрузите архив: проверки продолжат его статистику.")
                                    .font(.footnote)
                            }
                            if let until = store.blockedUntil {
                                Text("Instagram ограничил запросы. Пауза до \(until.formatted(date: .abbreviated, time: .shortened)).")
                                    .font(.footnote)
                            }
                            Button("Отключить", role: .destructive) { Task { await store.disconnect() } }
                                .disabled(store.syncing)
                        } else {
                            Button("Подключить Instagram") { showLogin = true }
                            Text("Вход проходит на сайте Instagram. Приложение не видит ваш пароль.").font(.footnote)
                            Text("Если Instagram просит код, введите его здесь. Рекомендуется также подтвердить вход: в официальном приложении Instagram, в уведомлении о новом входе, нажмите «Это я». Подтверждайте только свой вход.").font(.footnote)
                        }
                    }
                }
                if !store.isDemo {
                    Section("Архив Instagram (без ограничений)") {
                        Button("1. Получить архив") { showExport = true }
                        Button("2. Загрузить архив") { showPicker = true }
                            .disabled(store.syncing)
                        Text("В экспорте выберите только «Подписчики и подписки», формат JSON, период «всё время». Instagram готовит файл не сразу.")
                            .font(.footnote)
                    }
                }
                if let n = store.notice { Section { Text(n).foregroundStyle(.green) } }
                if store.isDemo {
                    Section { Label("Демо-данные, это не ваш аккаунт", systemImage: "exclamationmark.triangle") }
                }
                if let e = store.error { Section { Text(e).foregroundStyle(.red) } }
                if store.tracker.history.isEmpty && store.tracker.events.isEmpty && !store.watchingRecentOnly {
                    Section { Text("Данных пока нет. Загрузите архив или подключите Instagram и сделайте полную проверку. Можно включить демо-режим. Статистика начинается с первой загрузки.") }
                } else {
                    Section("Итого") {
                        if !store.tracker.history.isEmpty {
                            LabeledContent("Подписчиков сейчас", value: "\(store.tracker.followersCount)")
                        } else {
                            LabeledContent("Последние подписчики", value: "\(store.knownFollowers)")
                        }
                        ForEach(EventKind.allCases, id: \.self) {
                            LabeledContent($0.title, value: "\(store.tracker.count($0))")
                        }
                    }
                    Section("Число подписчиков") {
                        Chart(store.tracker.history, id: \.date) {
                            LineMark(x: .value("Дата", $0.date), y: .value("Подписчики", $0.count))
                        }
                        .chartYScale(domain: .automatic(includesZero: false))
                        .frame(height: 220)
                    }
                    Section("По дням") {
                        Chart(store.tracker.daily(calendar: .current).map { Bar(day: $0.day, kind: $0.kind, count: $0.count) }) {
                            BarMark(x: .value("День", $0.day, unit: .day), y: .value("Люди", $0.count))
                                .foregroundStyle(by: .value("Событие", $0.kind.title))
                        }
                        .chartForegroundStyleScale(domain: EventKind.allCases.map(\.title),
                                                   range: EventKind.allCases.map(\.color))
                        .frame(height: 220)
                    }
                }
                if !store.notFollowingBack.isEmpty {
                    Section {
                        NavigationLink("Не подписаны в ответ: \(store.notFollowingBack.count)") {
                            List(store.notFollowingBack, id: \.self) { Text("@\($0)") }
                                .navigationTitle("Не подписаны в ответ")
                        }
                        Text("Список верен, только если архив запрошен за всё время.").font(.footnote)
                    }
                }
                if !store.isDemo && (store.unreadable || !store.tracker.history.isEmpty) {
                    Section {
                        Button("Стереть статистику", role: .destructive) { confirmErase = true }
                            .disabled(store.syncing)
                    }
                }
                Section {
                    Toggle("Демо-режим", isOn: Binding(get: { store.isDemo }, set: { store.setDemo($0) }))
                }
            }
            .navigationTitle("Обзор")
            .fileImporter(isPresented: $showPicker, allowedContentTypes: [.zip]) { result in
                switch result {
                case .success(let file): store.importArchive(file)
                case .failure(let e): store.error = e.localizedDescription
                }
            }
            .confirmationDialog("Стереть всю статистику?", isPresented: $confirmErase, titleVisibility: .visible) {
                Button("Стереть", role: .destructive) { store.erase() }
            }
            .sheet(isPresented: $showExport) {
                NavigationStack {
                    ExportView { result in
                        showExport = false
                        switch result {
                        case .success(let file):
                            store.importArchive(file)
                            try? FileManager.default.removeItem(at: file)
                        case .failure(let e): store.error = "Архив не скачался: \(e.localizedDescription)"
                        }
                    }
                        .navigationTitle("Экспорт из Instagram").navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button("Закрыть") { showExport = false } }
                }
            }
            .sheet(isPresented: $showLogin) {
                NavigationStack {
                    LoginView { showLogin = false; store.loggedIn() }
                        .navigationTitle("Вход в Instagram").navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button("Закрыть") { showLogin = false; Task { await store.refreshConnection() } } }
                }
            }
        }
    }
}

struct EventsView: View {
    @EnvironmentObject var store: Store
    @State private var kind: EventKind?   // nil shows everything
    var body: some View {
        NavigationStack {
            List {
                Picker("Тип", selection: $kind) {
                    Text("Все").tag(EventKind?.none)
                    ForEach(EventKind.allCases, id: \.self) { Text($0.short).tag(EventKind?.some($0)) }
                }
                .pickerStyle(.segmented)
                let events = store.tracker.events.filter { kind == nil || $0.kind == kind }.reversed()
                if events.isEmpty { Text("Пока пусто").foregroundStyle(.secondary) }
                ForEach(Array(events)) { e in
                    if let p = store.tracker.people[e.personID] {
                        NavigationLink { PersonView(person: p) } label: {
                            VStack(alignment: .leading) {
                                Text("@\(p.username)")
                                Text(e.kind.title).font(.caption).foregroundStyle(e.kind.color)
                                Text(e.date, format: .dateTime.day().month().year().hour().minute())
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("События")
        }
    }
}

struct PeopleView: View {
    @EnvironmentObject var store: Store
    @State private var query = ""
    var body: some View {
        NavigationStack {
            List(people) { p in
                NavigationLink { PersonView(person: p) } label: {
                    HStack {
                        Text("@\(p.username)")
                        Spacer()
                        Text(p.isFollowing ? "подписан" : "отписан")
                            .font(.caption).foregroundStyle(p.isFollowing ? .green : .red)
                    }
                }
            }
            .searchable(text: $query)
            .navigationTitle("Подписчики")
        }
    }
    var people: [Person] {
        store.tracker.people.values
            .filter { query.isEmpty || $0.username.localizedCaseInsensitiveContains(query) }
            .sorted { $0.username.localizedStandardCompare($1.username) == .orderedAscending }
    }
}

struct PersonView: View {
    let person: Person
    var body: some View {
        List {
            ForEach(Array(person.periods.enumerated()), id: \.offset) { i, period in
                Section(i == 0 ? "Подписка" : "Возвращение \(i)") {
                    LabeledContent("Подписался", value: text(period.start) ?? "был до начала отслеживания")
                    LabeledContent("Отписка замечена", value: text(period.end) ?? "подписан до сих пор")
                    if let d = period.duration {
                        LabeledContent("Был подписан",
                                       value: Duration.seconds(d).formatted(.units(allowed: [.days, .hours, .minutes], width: .abbreviated)))
                    } else if period.end != nil {
                        LabeledContent("Был подписан", value: "неизвестно")
                    }
                }
            }
        }
        .navigationTitle("@\(person.username)")
    }
    func text(_ d: Date?) -> String? { d?.formatted(date: .abbreviated, time: .shortened) }
}
