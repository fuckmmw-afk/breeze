import BreezeKit
import SwiftUI
import UIKit

/// "Маршруты": the user's own lists, the Russian servers and the domain journal.
struct RoutesView: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject private var journal = DomainJournalModel.shared
    @State private var importText = ""
    @State private var showImport = false

    var body: some View {
        NavigationStack {
            List {
                groupsSection
                russiaSection
                journalSection
            }
            .listStyle(.insetGrouped)
            .breezeList()
            .navigationTitle("Маршруты")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        ShareLink(item: exportText) {
                            Label("Экспорт списков", systemImage: "square.and.arrow.up")
                        }
                        Button {
                            importFromClipboard()
                        } label: {
                            Label("Импорт из буфера", systemImage: "doc.on.clipboard")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .task { await journal.refresh() }
            .refreshable { await journal.refresh() }
        }
    }

    // MARK: - Sections

    private var groupsSection: some View {
        Section {
            ForEach([RouteGroup.russia, .direct, .block, .vpn]) { group in
                NavigationLink {
                    RouteListView(group: group)
                } label: {
                    RouteGroupRow(group: group, subtitle: subtitle(for: group))
                }
            }
            HStack(spacing: 14) {
                IconTile(systemName: "globe", color: Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Всё остальное").foregroundStyle(Theme.label)
                    Text("как обычно: \(state.settings.routingMode.title.lowercased())")
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryLabel)
                }
            }
            .padding(.vertical, 2)
        } header: {
            Text("Группы")
        } footer: {
            Text("Списки важнее режима: домены из «Через РФ-сервер» идут через российский сервер и в режиме «Всё через VPN». Так РФ-приложения видят российский IP.")
        }
        .listRowBackground(Theme.card)
    }

    private var russiaSection: some View {
        Section {
            NavigationLink {
                RussiaServersView()
            } label: {
                HStack(spacing: 14) {
                    IconTile(systemName: "server.rack", color: .red)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.settings.russiaServers.fixed == nil ? "Самый быстрый из РФ" : "Фиксированный сервер")
                            .foregroundStyle(Theme.label)
                        Text(russiaSubtitle)
                            .font(.caption)
                            .foregroundStyle(state.russiaMembers.isEmpty ? Theme.bad : Theme.secondaryLabel)
                            .lineLimit(2)
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("РФ-серверы")
        }
        .listRowBackground(Theme.card)
    }

    private var journalSection: some View {
        Section {
            Toggle(isOn: $state.settings.domainJournal) {
                HStack(spacing: 14) {
                    IconTile(systemName: "list.bullet.rectangle", color: .gray)
                    Text("Вести журнал").foregroundStyle(Theme.label)
                }
                .padding(.vertical, 2)
            }
            .tint(Theme.accent)
            if state.settings.domainJournal {
                NavigationLink {
                    JournalView()
                } label: {
                    HStack(spacing: 14) {
                        IconTile(systemName: "text.magnifyingglass", color: .orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Журнал доменов").foregroundStyle(Theme.label)
                            Text(journalSubtitle)
                                .font(.caption)
                                .foregroundStyle(Theme.secondaryLabel)
                        }
                        Spacer()
                        let fresh = journal.newCount(routes: state.settings.routes)
                        if fresh > 0 {
                            Text("\(fresh)")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(Theme.fair)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(Theme.fair.opacity(0.15)))
                        }
                    }
                    .padding(.vertical, 2)
                }
                NavigationLink {
                    RecordView()
                } label: {
                    HStack(spacing: 14) {
                        IconTile(systemName: "record.circle", color: .red)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(journal.recordingStart == nil ? "Записать приложение" : "Идёт запись…").foregroundStyle(Theme.label)
                            Text("Собрать домены банка за пару минут")
                                .font(.caption)
                                .foregroundStyle(Theme.secondaryLabel)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: {
            Text("Журнал")
        } footer: {
            Text(state.settings.domainJournal
                ? "Туннель запоминает, к каким доменам ходит телефон и куда они ушли. Ничего не отправляется наружу — журнал лежит только на телефоне."
                : "Журнал выключен: туннель не запоминает домены.")
        }
        .listRowBackground(Theme.card)
    }

    // MARK: - Texts

    private func subtitle(for group: RouteGroup) -> String {
        let count = state.settings.routes[group].count
        let entries = count == 0 ? "пусто" : "\(count) \(Plural.entries(count))"
        switch group {
        case .russia:
            if let current = state.russiaCurrent {
                let name = state.servers.first { $0.name == current }?.cleanName ?? current
                return "\(entries) · \(name)"
            }
            return entries
        case .block:
            return state.settings.blockAds ? "\(entries) · + реклама" : entries
        default:
            return entries
        }
    }

    private var russiaSubtitle: String {
        let members = state.russiaMembers
        if members.isEmpty {
            return "Не найдено ни одного — РФ-список пойдёт напрямую"
        }
        let names = members.prefix(3).map { name in state.servers.first { $0.name == name }?.cleanName ?? name }
        let more = members.count > 3 ? " и ещё \(members.count - 3)" : ""
        return names.joined(separator: ", ") + more
    }

    private var journalSubtitle: String {
        guard journal.available else { return "Нет общей папки с туннелем" }
        let count = journal.entries.count
        return count == 0 ? "Пока пусто" : "\(count) \(Plural.hosts(count))"
    }

    // MARK: - Import / export

    private var exportText: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(state.settings.routes) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    private func importFromClipboard() {
        guard let text = UIPasteboard.general.string, let data = text.data(using: .utf8),
              let routes = try? JSONDecoder().decode(DomainRoutes.self, from: data), !routes.isEmpty
        else {
            state.show("В буфере нет списков Breeze")
            return
        }
        var merged = state.settings.routes
        for group in RouteGroup.allCases {
            merged.assign(routes[group], to: group)
        }
        state.settings.routes = merged
        state.show("Списки добавлены")
    }
}

struct RouteGroupRow: View {
    let group: RouteGroup
    let subtitle: String

    var body: some View {
        HStack(spacing: 14) {
            RouteGroupIcon(group: group)
            VStack(alignment: .leading, spacing: 2) {
                Text(group.title).foregroundStyle(Theme.label)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryLabel)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }
}

struct RouteGroupIcon: View {
    let group: RouteGroup
    var size: CGFloat = 30

    var body: some View {
        IconTile(systemName: group.symbol, color: group.color, size: size)
    }
}

/// Small colored capsule: "РФ", "Прямо", "Блок", "VPN".
struct RoutePill: View {
    let group: RouteGroup
    var prefix = ""

    var body: some View {
        Text(prefix + group.shortTitle)
            .font(.caption.weight(.semibold))
            .foregroundStyle(group.color)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Capsule().fill(group.color.opacity(0.13)))
    }
}

extension RouteGroup {
    var symbol: String {
        switch self {
        case .russia: return "flag.fill"
        case .direct: return "arrow.up.right"
        case .block: return "nosign"
        case .vpn: return "lock.shield.fill"
        }
    }

    var color: Color {
        switch self {
        case .russia: return Theme.bad
        case .direct: return Theme.good
        case .block: return Color(light: 0x8A94A6, dark: 0x8B95A7)
        case .vpn: return Theme.accent
        }
    }
}

enum Plural {
    static func word(_ count: Int, _ one: String, _ few: String, _ many: String) -> String {
        let mod10 = count % 10, mod100 = count % 100
        if mod10 == 1, mod100 != 11 { return one }
        if (2 ... 4).contains(mod10), !(12 ... 14).contains(mod100) { return few }
        return many
    }

    static func entries(_ count: Int) -> String { word(count, "запись", "записи", "записей") }
    static func hosts(_ count: Int) -> String { word(count, "адрес", "адреса", "адресов") }
    static func domains(_ count: Int) -> String { word(count, "домен", "домена", "доменов") }
    static func connections(_ count: Int) -> String { word(count, "соединение", "соединения", "соединений") }
}

// MARK: - One list

struct RouteListView: View {
    @EnvironmentObject private var state: AppState
    let group: RouteGroup
    @State private var newEntry = ""
    @State private var query = ""
    @FocusState private var focused: Bool

    private var list: [String] { state.settings.routes[group] }

    private var filtered: [String] {
        let items = list.reversed()
        guard !query.isEmpty else { return Array(items) }
        return items.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: "plus.circle.fill")
                        .foregroundStyle(group.color)
                        .font(.title3)
                    TextField("домен, слово или IP", text: $newEntry)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .submitLabel(.done)
                        .focused($focused)
                        .onSubmit(add)
                        .foregroundStyle(Theme.label)
                    if !newEntry.isEmpty {
                        Button("Добавить", action: add)
                            .font(.subheadline.weight(.semibold))
                    }
                }
            } footer: {
                Text("«sberbank.ru» — домен со всеми поддоменами, «sber» без точки — любое имя, где встречается это слово, «149.154.160.0/20» — адрес или подсеть.")
            }
            .listRowBackground(Theme.card)

            Section {
                if filtered.isEmpty {
                    Text(list.isEmpty ? "Пока пусто. Добавляй из журнала доменов или вручную." : "Ничего не найдено")
                        .foregroundStyle(Theme.secondaryLabel)
                }
                ForEach(filtered, id: \.self) { entry in
                    RouteEntryRow(entry: entry)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                state.route([entry], to: nil)
                            } label: {
                                Label("Удалить", systemImage: "trash")
                            }
                        }
                        .contextMenu {
                            ForEach(RouteGroup.allCases.filter { $0 != group }) { other in
                                Button {
                                    state.route([entry], to: other)
                                } label: {
                                    Label("В «\(other.title)»", systemImage: other.symbol)
                                }
                            }
                            Button {
                                UIPasteboard.general.string = entry
                            } label: {
                                Label("Скопировать", systemImage: "doc.on.doc")
                            }
                            Button(role: .destructive) {
                                state.route([entry], to: nil)
                            } label: {
                                Label("Удалить", systemImage: "trash")
                            }
                        }
                }
            } header: {
                Text(list.isEmpty ? "" : "\(list.count) \(Plural.entries(list.count))")
            } footer: {
                Text(footer)
            }
            .listRowBackground(Theme.card)
        }
        .listStyle(.insetGrouped)
        .breezeList()
        .searchable(text: $query, prompt: "Поиск")
        .navigationTitle(group.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        pasteLines()
                    } label: {
                        Label("Вставить из буфера", systemImage: "doc.on.clipboard")
                    }
                    Button {
                        UIPasteboard.general.string = list.joined(separator: "\n")
                        state.show("Скопировано: \(list.count)")
                    } label: {
                        Label("Скопировать список", systemImage: "doc.on.doc")
                    }
                    .disabled(list.isEmpty)
                    Button(role: .destructive) {
                        state.settings.routes[group] = []
                    } label: {
                        Label("Очистить", systemImage: "trash")
                    }
                    .disabled(list.isEmpty)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
    }

    private var footer: String {
        switch group {
        case .russia: return "Эти домены идут через российский сервер — даже в режиме «Всё через VPN»."
        case .direct: return "Эти домены идут мимо VPN, с твоего настоящего IP."
        case .block: return "Соединения с этими доменами обрываются."
        case .vpn: return "Эти домены всегда идут через VPN, даже если «Умный» режим отправил бы их напрямую."
        }
    }

    private func add() {
        let text = newEntry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard RouteEntry(text) != nil else {
            state.show("Не похоже на домен или IP")
            return
        }
        state.route([text], to: group)
        newEntry = ""
    }

    private func pasteLines() {
        let lines = (UIPasteboard.general.string ?? "")
            .components(separatedBy: CharacterSet(charactersIn: "\n,; "))
            .filter { RouteEntry($0) != nil }
        guard !lines.isEmpty else {
            state.show("В буфере нет доменов")
            return
        }
        state.route(lines, to: group)
        state.show("Добавлено: \(lines.count)")
    }
}

private struct RouteEntryRow: View {
    let entry: String

    var body: some View {
        let parsed = RouteEntry(entry)
        HStack {
            Text(entry)
                .font(.system(.subheadline, design: .monospaced).weight(.medium))
                .foregroundStyle(Theme.label)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            switch parsed {
            case .keyword?:
                tag("слово")
            case .ip?:
                tag("IP")
            default:
                EmptyView()
            }
        }
    }

    private func tag(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Theme.secondaryLabel)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(Theme.tint))
    }
}

// MARK: - Russian servers

struct RussiaServersView: View {
    @EnvironmentObject private var state: AppState
    @State private var keywords = ""
    @State private var query = ""

    private var settings: Binding<RussiaServers> { $state.settings.russiaServers }

    private var filtered: [ServerNode] {
        guard !query.isEmpty else { return state.servers }
        return state.servers.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        let members = Set(settings.wrappedValue.members(in: state.servers))
        List {
            Section {
                Toggle(isOn: settings.useFlag) {
                    Text("Серверы с флагом 🇷🇺").foregroundStyle(Theme.label)
                }
                .tint(Theme.accent)
                HStack(spacing: 12) {
                    Image(systemName: "text.magnifyingglass")
                        .foregroundStyle(Theme.accent)
                    TextField("Слова в названии, через запятую", text: $keywords)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit(commitKeywords)
                        .foregroundStyle(Theme.label)
                }
            } header: {
                Text("Какие серверы считать российскими")
            } footer: {
                Text("Найдено: \(members.count). Тап по серверу ниже — добавить или убрать вручную.")
            }
            .listRowBackground(Theme.card)

            Section {
                Picker("Использовать", selection: settings.fixed) {
                    Text("Самый быстрый").tag(String?.none)
                    ForEach(state.servers.filter { members.contains($0.name) }) { node in
                        Text(node.cleanName).tag(String?.some(node.name))
                    }
                }
                .foregroundStyle(Theme.label)
            } footer: {
                Text("«Самый быстрый» переключается редко (только если другой быстрее на 150 мс), чтобы банк не видел, как IP скачет.")
            }
            .listRowBackground(Theme.card)

            Section {
                ForEach(filtered) { node in
                    let auto = settings.wrappedValue.matchesAutomatically(node)
                    let included = members.contains(node.name)
                    Button {
                        toggle(node, auto: auto)
                    } label: {
                        HStack(spacing: 14) {
                            FlagBadge(flag: node.flag, size: 34)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(node.cleanName)
                                    .foregroundStyle(Theme.label)
                                    .lineLimit(2)
                                if auto {
                                    Text(included ? "по флагу или слову" : "убран вручную")
                                        .font(.caption)
                                        .foregroundStyle(Theme.secondaryLabel)
                                }
                            }
                            Spacer(minLength: 8)
                            LatencyBadge(latency: state.latency(for: node.name), testing: state.pingPending.contains(node.name))
                            Image(systemName: included ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(included ? Theme.accent : Theme.secondaryLabel.opacity(0.4))
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button {
                            Task { await state.ping(node.name) }
                        } label: {
                            Label("Пинг", systemImage: "bolt.horizontal.fill")
                        }
                        .tint(Theme.accent)
                    }
                }
            } header: {
                Text("Серверы подписки")
            }
            .listRowBackground(Theme.card)
        }
        .listStyle(.insetGrouped)
        .breezeList()
        .searchable(text: $query, prompt: "Поиск")
        .navigationTitle("РФ-серверы")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { keywords = settings.wrappedValue.keywords }
        .onDisappear(perform: commitKeywords)
    }

    private func commitKeywords() {
        let value = keywords.trimmingCharacters(in: .whitespaces)
        if settings.wrappedValue.keywords != value {
            settings.wrappedValue.keywords = value
        }
    }

    private func toggle(_ node: ServerNode, auto: Bool) {
        var value = settings.wrappedValue
        if auto {
            if let index = value.excluded.firstIndex(of: node.name) {
                value.excluded.remove(at: index)
            } else {
                value.excluded.append(node.name)
                if value.fixed == node.name { value.fixed = nil }
            }
        } else if let index = value.servers.firstIndex(of: node.name) {
            value.servers.remove(at: index)
            if value.fixed == node.name { value.fixed = nil }
        } else {
            value.servers.append(node.name)
        }
        settings.wrappedValue = value
    }
}
