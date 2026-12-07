import AppKit
import SwiftUI

struct RoutesView: View {
    enum Pane: Hashable {
        case group(RouteGroup)
        case russiaServers
    }

    @EnvironmentObject private var state: MacState
    @State private var pane: Pane? = .group(.russia)

    var body: some View {
        HStack(spacing: 0) {
            List(selection: $pane) {
                Section("Списки") {
                    ForEach([RouteGroup.russia, .direct, .block, .vpn]) { group in
                        HStack(spacing: 10) {
                            IconTile(systemName: Theme.icon(for: group), color: Theme.color(for: group), size: 24)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(group.title)
                                Text(subtitle(for: group))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                        .tag(Pane.group(group))
                    }
                }
                Section("Остальное") {
                    HStack(spacing: 10) {
                        IconTile(systemName: "server.rack", color: Theme.color(for: .russia), size: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("РФ-серверы")
                            Text("\(state.russiaMembers.count) в группе")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tag(Pane.russiaServers)
                    HStack(spacing: 10) {
                        IconTile(systemName: "globe", size: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Всё остальное")
                            Text("как обычно: \(state.settings.routingMode.title.lowercased())")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .selectionDisabled()
                }
            }
            .listStyle(.sidebar)
            .frame(width: 270)

            Divider()

            Group {
                switch pane {
                case let .group(group)?:
                    RouteListEditor(group: group)
                        .id(group)
                case .russiaServers?:
                    RussiaServersEditor()
                case nil:
                    ContentUnavailableView("Выберите список", systemImage: "arrow.triangle.branch")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Маршруты")
        .toolbar {
            ToolbarItemGroup {
                Menu {
                    Button("Скопировать все списки") { exportLists() }
                    Button("Импорт из буфера") { importLists() }
                } label: {
                    Label("Экспорт и импорт", systemImage: "square.and.arrow.up.on.square")
                }
            }
        }
    }

    private var selectedGroup: RouteGroup? {
        if case let .group(group)? = pane { return group }
        return nil
    }

    private func subtitle(for group: RouteGroup) -> String {
        let count = state.settings.routes[group].count
        if group == .russia, count > 0, state.russiaMembers.isEmpty {
            return "\(count) · нет РФ-серверов, идут напрямую"
        }
        return count == 0 ? "пусто" : "\(count) записей"
    }

    /// "# Через РФ-сервер\nsberbank.ru\n…" — the same format the iPhone app exports.
    private func exportLists() {
        var lines: [String] = []
        for group in [RouteGroup.russia, .direct, .block, .vpn] {
            lines.append("# \(group.title)")
            lines.append(contentsOf: state.settings.routes[group])
            lines.append("")
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        state.show("Списки скопированы")
    }

    private func importLists() {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        var current: RouteGroup?
        var routes = state.settings.routes
        var added = 0
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") {
                let title = line.dropFirst().trimmingCharacters(in: .whitespaces).lowercased()
                current = RouteGroup.allCases.first { $0.title.lowercased() == title || $0.shortTitle.lowercased() == title || $0.rawValue == title }
                continue
            }
            guard let group = current ?? selectedGroup,
                  RouteEntry(line) != nil
            else { continue }
            routes.assign([line], to: group)
            added += 1
        }
        state.settings.routes = routes
        state.show(added > 0 ? "Импортировано: \(added)" : "В буфере нет доменов")
    }
}

struct RouteListEditor: View {
    @EnvironmentObject private var state: MacState
    let group: RouteGroup
    @State private var input = ""
    @State private var selection = Set<String>()
    @State private var filter = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    IconTile(systemName: Theme.icon(for: group), color: Theme.color(for: group), size: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.title).font(.title3.weight(.semibold))
                        Text(explanation).font(.callout).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    TextField("sberbank.ru, gosuslugi.ru, sber — домены, ключевые слова или IP", text: $input)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(add)
                    Button("Добавить", action: add)
                        .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(18)

            Divider()

            List(selection: $selection) {
                ForEach(entries, id: \.self) { entry in
                    HStack {
                        Text(entry).font(.body.monospaced())
                        Spacer()
                        Text(kind(of: entry)).font(.caption).foregroundStyle(.secondary)
                    }
                    .tag(entry)
                    .contextMenu { moveMenu(for: selection.contains(entry) ? Array(selection) : [entry]) }
                }
            }
            .onDeleteCommand(perform: removeSelected)
            .overlay {
                if state.settings.routes[group].isEmpty {
                    ContentUnavailableView("Список пуст", systemImage: "tray", description: Text("Добавьте домены сверху или из «Журнала доменов»"))
                }
            }

            HStack {
                TextField("Фильтр", text: $filter)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 220)
                Spacer()
                Text("\(state.settings.routes[group].count)").foregroundStyle(.secondary).font(.caption)
                Menu("Перенести") { moveMenu(for: Array(selection)) }
                    .fixedSize()
                    .disabled(selection.isEmpty)
                Button("Удалить", role: .destructive, action: removeSelected)
                    .disabled(selection.isEmpty)
            }
            .padding(10)
        }
    }

    private var entries: [String] {
        let list = state.settings.routes[group]
        let query = filter.trimmingCharacters(in: .whitespaces).lowercased()
        return query.isEmpty ? list : list.filter { $0.contains(query) }
    }

    private var explanation: String {
        switch group {
        case .russia: return "Через сервер в России: российские сервисы видят российский IP и не видят VPN"
        case .direct: return "Мимо VPN, через ваш обычный интернет"
        case .block: return "Соединения запрещены (реклама, трекеры)"
        case .vpn: return "Всегда через основной VPN-сервер, даже в умном режиме"
        }
    }

    private func kind(of entry: String) -> String {
        switch RouteEntry(entry) {
        case .domain?: return "домен и поддомены"
        case .keyword?: return "слово в адресе"
        case .ip?: return "IP / подсеть"
        case nil: return ""
        }
    }

    @ViewBuilder
    private func moveMenu(for items: [String]) -> some View {
        ForEach(RouteGroup.allCases.filter { $0 != group }) { other in
            Button("В «\(other.title)»") {
                state.route(items, to: other)
                selection.subtract(items)
            }
        }
        Divider()
        Button("Убрать из списков", role: .destructive) {
            state.route(items, to: nil)
            selection.subtract(items)
        }
    }

    private func add() {
        let parts = input
            .split(whereSeparator: { $0 == "," || $0 == " " || $0.isNewline || $0 == ";" })
            .map(String.init)
            .filter { RouteEntry($0) != nil }
        guard !parts.isEmpty else { return }
        state.route(parts, to: group)
        input = ""
    }

    private func removeSelected() {
        guard !selection.isEmpty else { return }
        state.route(Array(selection), to: nil)
        selection = []
    }
}

struct RussiaServersEditor: View {
    @EnvironmentObject private var state: MacState

    var body: some View {
        Form {
            Section {
                Text("Домены из списка «Через РФ-сервер» идут через один из этих серверов. Ядро выбирает самый быстрый и старается не прыгать между ними: каждый переход меняет IP, который видит приложение.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Какие серверы считать российскими") {
                Toggle("С флагом 🇷🇺 в названии", isOn: $state.settings.russiaServers.useFlag)
                TextField("Слова в названии", text: $state.settings.russiaServers.keywords, prompt: Text("Москва, Moscow, SPB"))
                Picker("Сервер", selection: $state.settings.russiaServers.fixed) {
                    Text("Самый быстрый из группы").tag(String?.none)
                    ForEach(state.servers.filter { state.settings.russiaServers.matchesAutomatically($0) || state.settings.russiaServers.servers.contains($0.name) }) { node in
                        Text("\(node.flag ?? "🌐") \(node.cleanName)").tag(String?.some(node.name))
                    }
                }
            }
            Section("В группе сейчас: \(state.russiaMembers.count)") {
                if state.russiaMembers.isEmpty {
                    Text("Нет ни одного сервера. Домены из РФ-списка пойдут напрямую. Добавить сервер вручную можно в «Серверах» через правый клик.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(state.russiaMembers, id: \.self) { name in
                        HStack {
                            Text(state.title(for: name))
                            if state.russiaCurrent == name {
                                Text("сейчас").font(.caption).foregroundStyle(Theme.good)
                            }
                            Spacer()
                            LatencyBadge(latency: state.latency(for: name), testing: state.pingPending.contains(name))
                            Button {
                                state.settings.russiaServers.servers.removeAll { $0 == name }
                                state.settings.russiaServers.excluded.append(name)
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .help("Убрать из группы")
                        }
                    }
                }
                if !state.settings.russiaServers.excluded.isEmpty {
                    Button("Вернуть убранные вручную (\(state.settings.russiaServers.excluded.count))") {
                        state.settings.russiaServers.excluded = []
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}
