import AppKit
import SwiftUI

struct JournalView: View {
    enum Filter: String, CaseIterable, Identifiable {
        case unsorted, suggested, all
        var id: String { rawValue }

        var title: String {
            switch self {
            case .unsorted: return "Без списка"
            case .suggested: return "Похоже на РФ"
            case .all: return "Все"
            }
        }
    }

    @EnvironmentObject private var state: MacState
    @State private var filter: Filter = .unsorted
    @State private var search = ""
    @State private var selection = Set<String>()
    @State private var showSystem = false
    @State private var confirmClear = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            table
        }
        .navigationTitle("Журнал доменов")
        .searchable(text: $search, placement: .toolbar, prompt: "Домен или приложение")
        .toolbar {
            ToolbarItemGroup {
                Menu {
                    assignMenu(Array(selection))
                } label: {
                    Label("В список", systemImage: "tray.and.arrow.down")
                }
                .disabled(selection.isEmpty)
                Button {
                    confirmClear = true
                } label: {
                    Label("Очистить", systemImage: "trash")
                }
            }
        }
        .confirmationDialog("Очистить журнал?", isPresented: $confirmClear) {
            Button("Очистить", role: .destructive) {
                state.journal.clear(at: MacState.journalURL)
                selection = []
            }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Picker("", selection: $filter) {
                ForEach(Filter.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 330)
            Toggle("Системные", isOn: $showSystem)
                .toggleStyle(.checkbox)
                .help("Показывать служебные домены Apple, Google и т.п.")
            Spacer()
            if !state.settings.domainJournal {
                Label("Запись выключена в настройках", systemImage: "pause.circle")
                    .font(.caption)
                    .foregroundStyle(Theme.fair)
            } else if !state.core.isConnected {
                Label("Пишется, пока VPN включён", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Label("Запись идёт", systemImage: "record.circle")
                    .font(.caption)
                    .foregroundStyle(Theme.bad)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var rows: [JournalDomain] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        return state.journal.domains(routes: state.settings.routes).filter { domain in
            if !showSystem, domain.isSystem, domain.group == nil { return false }
            switch filter {
            case .unsorted: if domain.group != nil { return false }
            case .suggested: if domain.suggestion == nil || domain.group != nil { return false }
            case .all: break
            }
            if query.isEmpty { return true }
            return domain.base.contains(query) || domain.apps.contains { $0.lowercased().contains(query) }
                || domain.hosts.contains { $0.host.contains(query) }
        }
    }

    private var table: some View {
        Table(rows, selection: $selection) {
            TableColumn("Домен") { domain in
                VStack(alignment: .leading, spacing: 1) {
                    Text(domain.base).font(.body.weight(.medium))
                    if domain.hosts.count > 1 || domain.hosts.first?.host != domain.base {
                        Text(domain.hosts.prefix(3).map(\.host).joined(separator: ", ") + (domain.hosts.count > 3 ? " +\(domain.hosts.count - 3)" : ""))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .width(min: 200, ideal: 300)
            TableColumn("Приложение") { domain in
                Text(domain.apps.joined(separator: ", "))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .width(min: 90, ideal: 140)
            TableColumn("Подсказка") { domain in
                Text(domain.suggestion?.title ?? "")
                    .font(.caption)
                    .foregroundStyle(Theme.color(for: .russia))
            }
            .width(min: 70, ideal: 120)
            TableColumn("Шёл") { domain in
                GroupChip(group: domain.via)
            }
            .width(60)
            TableColumn("Список") { domain in
                if let group = domain.group {
                    GroupChip(group: group)
                } else {
                    Text("—").foregroundStyle(.tertiary)
                }
            }
            .width(60)
            TableColumn("Раз") { domain in
                Text("\(domain.count)").monospacedDigit().foregroundStyle(.secondary)
            }
            .width(44)
            TableColumn("Последний") { domain in
                Text(Format.time(domain.lastSeen)).monospacedDigit().foregroundStyle(.secondary)
            }
            .width(min: 70, ideal: 90)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            assignMenu(Array(ids))
            Divider()
            Button("Скопировать") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(ids.sorted().joined(separator: "\n"), forType: .string)
            }
        }
        .overlay {
            if rows.isEmpty {
                ContentUnavailableView(
                    state.journal.hosts.isEmpty ? "Журнал пуст" : "Ничего не найдено",
                    systemImage: "list.bullet.rectangle",
                    description: Text(state.journal.hosts.isEmpty
                        ? "Включите VPN и пользуйтесь приложениями — сюда попадут домены, к которым они обращаются. Потом разложите их по спискам."
                        : "Попробуйте другой фильтр")
                )
            }
        }
    }

    @ViewBuilder
    private func assignMenu(_ ids: [String]) -> some View {
        ForEach([RouteGroup.russia, .direct, .block, .vpn]) { group in
            Button {
                state.route(ids, to: group)
                selection = []
            } label: {
                Label(group.title, systemImage: Theme.icon(for: group))
            }
        }
        Divider()
        Button("Убрать из списков") {
            state.route(ids, to: nil)
            selection = []
        }
    }
}
