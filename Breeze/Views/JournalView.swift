import BreezeKit
import SwiftUI
import UIKit

/// Every domain the tunnel has seen, folded by registrable name, ready to be sorted into lists.
struct JournalView: View {
    enum Filter: String, CaseIterable, Identifiable {
        case fresh, russia, vpn, all
        var id: String { rawValue }
    }

    @EnvironmentObject private var state: AppState
    @ObservedObject private var journal = DomainJournalModel.shared
    @State private var filter: Filter = .fresh
    @State private var query = ""
    @State private var detail: JournalDomain?
    @State private var confirmClear = false

    var body: some View {
        let domains = journal.domains(routes: state.settings.routes)
        let visible = filtered(domains)
        let suggestions = filter == .fresh && query.isEmpty ? visible.filter { $0.suggestion != nil } : []
        let rest = suggestions.isEmpty ? visible : visible.filter { $0.suggestion == nil }
        List {
            Section {
                Picker("Фильтр", selection: $filter) {
                    ForEach(Filter.allCases) { item in
                        Text(title(item, domains: domains)).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            }

            if !journal.available {
                Section {
                    Text("Нет общей папки между приложением и туннелем: подпись без App Group. Журнал работать не будет.")
                        .foregroundStyle(Theme.secondaryLabel)
                }
                .listRowBackground(Theme.card)
            } else if domains.isEmpty {
                Section {
                    Text(state.tunnel.isConnected
                        ? "Пока пусто. Пользуйся телефоном как обычно — домены появятся здесь. Потяни вниз, чтобы обновить."
                        : "Пока пусто. Включи VPN — журнал ведёт туннель.")
                        .foregroundStyle(Theme.secondaryLabel)
                }
                .listRowBackground(Theme.card)
            }

            if !suggestions.isEmpty {
                Section {
                    ForEach(suggestions) { domain in
                        row(domain)
                    }
                } header: {
                    HStack {
                        Text("Похоже на РФ")
                        Spacer()
                        Button("Все в РФ (\(suggestions.count))") {
                            state.route(suggestions.map(\.base), to: .russia)
                        }
                        .font(.footnote.weight(.semibold))
                        .textCase(nil)
                    }
                } footer: {
                    Text("Российские зоны и сервисы, трекеры и проверки IP, через которые приложения замечают VPN.")
                }
                .listRowBackground(Theme.card)
            }

            if !rest.isEmpty {
                Section {
                    ForEach(rest) { domain in
                        row(domain)
                    }
                } header: {
                    Text(suggestions.isEmpty ? sectionTitle : "Не распределены")
                } footer: {
                    Text(filter == .fresh
                        ? "Свайп влево — в группу, вправо — «всегда через VPN». Тап — все адреса домена. Системные домены Apple — во вкладке «Все»."
                        : "Свайп влево — в группу, вправо — «всегда через VPN» или убрать из списков.")
                }
                .listRowBackground(Theme.card)
            }
        }
        .listStyle(.insetGrouped)
        .breezeList()
        .searchable(text: $query, prompt: "Поиск домена")
        .navigationTitle("Журнал")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        Task { await journal.refresh() }
                    } label: {
                        Label("Обновить", systemImage: "arrow.clockwise")
                    }
                    Button(role: .destructive) {
                        confirmClear = true
                    } label: {
                        Label("Очистить журнал", systemImage: "trash")
                    }
                } label: {
                    if journal.refreshing {
                        ProgressView()
                    } else {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
        .confirmationDialog("Очистить журнал? Списки останутся.", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Очистить", role: .destructive) {
                Task { await journal.clear() }
            }
        }
        .sheet(item: $detail) { domain in
            JournalDomainDetail(base: domain.base)
                .environmentObject(state)
        }
        .refreshable { await journal.refresh() }
        .task { await journal.refresh() }
        .animation(.snappy, value: state.settings.routes)
    }

    private var sectionTitle: String {
        switch filter {
        case .fresh: return "Не распределены"
        case .russia: return "В группе РФ"
        case .vpn: return "Последний раз ушли через VPN"
        case .all: return "Все домены"
        }
    }

    private func title(_ item: Filter, domains: [JournalDomain]) -> String {
        switch item {
        case .fresh:
            let count = domains.filter { $0.group == nil && !$0.isSystem }.count
            return count > 0 ? "Новые · \(count)" : "Новые"
        case .russia: return "РФ"
        case .vpn: return "VPN"
        case .all: return "Все"
        }
    }

    private func filtered(_ domains: [JournalDomain]) -> [JournalDomain] {
        var result: [JournalDomain]
        switch filter {
        case .fresh: result = domains.filter { $0.group == nil && !$0.isSystem }
        case .russia: result = domains.filter { $0.group == .russia }
        case .vpn: result = domains.filter { $0.via == .vpn }
        case .all: result = domains
        }
        if !query.isEmpty {
            let needle = query.lowercased()
            result = result.filter { domain in domain.base.contains(needle) || domain.hosts.contains { $0.host.contains(needle) } }
        }
        return result
    }

    private func row(_ domain: JournalDomain) -> some View {
        Button {
            detail = domain
        } label: {
            JournalDomainRow(domain: domain)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button {
                state.route([domain.base], to: .russia)
            } label: {
                Label("РФ", systemImage: RouteGroup.russia.symbol)
            }
            .tint(RouteGroup.russia.color)
            Button {
                state.route([domain.base], to: .direct)
            } label: {
                Label("Прямо", systemImage: RouteGroup.direct.symbol)
            }
            .tint(RouteGroup.direct.color)
            Button {
                state.route([domain.base], to: .block)
            } label: {
                Label("Блок", systemImage: RouteGroup.block.symbol)
            }
            .tint(RouteGroup.block.color)
        }
        .swipeActions(edge: .leading) {
            Button {
                state.route([domain.base], to: .vpn)
            } label: {
                Label("VPN", systemImage: RouteGroup.vpn.symbol)
            }
            .tint(RouteGroup.vpn.color)
            if domain.group != nil {
                Button {
                    state.route([domain.base] + domain.hosts.map(\.host), to: nil)
                } label: {
                    Label("Убрать", systemImage: "arrow.uturn.backward")
                }
                .tint(.gray)
            }
        }
        .contextMenu {
            ForEach(RouteGroup.allCases) { group in
                Button {
                    state.route([domain.base], to: group)
                } label: {
                    Label(group.title, systemImage: group.symbol)
                }
            }
            if domain.group != nil {
                Button {
                    state.route([domain.base] + domain.hosts.map(\.host), to: nil)
                } label: {
                    Label("Убрать из списков", systemImage: "arrow.uturn.backward")
                }
            }
            Button {
                UIPasteboard.general.string = domain.base
            } label: {
                Label("Скопировать", systemImage: "doc.on.doc")
            }
        }
    }
}

struct JournalDomainRow: View {
    let domain: JournalDomain

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(domain.base)
                    .font(.system(.subheadline, design: .monospaced).weight(.medium))
                    .foregroundStyle(Theme.label)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryLabel)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            if let group = domain.group {
                RoutePill(group: group)
            } else if domain.suggestion != nil {
                RoutePill(group: .russia, prefix: "→ ")
            } else {
                RoutePill(group: domain.via)
                    .opacity(0.75)
            }
        }
        .contentShape(Rectangle())
    }

    private var subtitle: String {
        var parts: [String] = []
        if let reason = domain.suggestion, domain.group == nil {
            parts.append(reason.title)
        }
        if domain.hosts.count > 1 {
            parts.append("\(domain.hosts.count) \(Plural.hosts(domain.hosts.count))")
        }
        parts.append("\(domain.count) соед.")
        if domain.group != nil, domain.group != domain.via, domain.group != .block {
            parts.append("ушёл: \(domain.via.shortTitle)")
        }
        parts.append(Format.relative(domain.lastSeen))
        return parts.joined(separator: " · ")
    }
}

/// All hosts of one domain; each can be sorted on its own.
private struct JournalDomainDetail: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject private var journal = DomainJournalModel.shared
    @Environment(\.dismiss) private var dismiss
    let base: String

    var body: some View {
        let domain = journal.domains(routes: state.settings.routes).first { $0.base == base }
        NavigationStack {
            List {
                if let domain {
                    Section {
                        ForEach(RouteGroup.allCases) { group in
                            Button {
                                state.route([domain.base], to: group)
                                dismiss()
                            } label: {
                                HStack(spacing: 14) {
                                    RouteGroupIcon(group: group, size: 28)
                                    Text(group.title).foregroundStyle(Theme.label)
                                    Spacer()
                                    if domain.group == group {
                                        Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                                    }
                                }
                            }
                        }
                        if domain.group != nil {
                            Button("Убрать из списков", role: .destructive) {
                                state.route([domain.base] + domain.hosts.map(\.host), to: nil)
                                dismiss()
                            }
                        }
                    } header: {
                        Text("Весь \(domain.base)")
                    } footer: {
                        if let reason = domain.suggestion {
                            Text("Подсказка: \(reason.title).")
                        }
                    }
                    .listRowBackground(Theme.card)

                    Section {
                        ForEach(domain.hosts, id: \.host) { entry in
                            let group = state.settings.routes.group(of: entry.host)
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(entry.host)
                                        .font(.system(.footnote, design: .monospaced).weight(.medium))
                                        .foregroundStyle(Theme.label)
                                        .lineLimit(2)
                                    Text("\(entry.count) соед. · \(Format.relative(Date(timeIntervalSince1970: entry.lastSeen))) · ушёл: \(entry.route.shortTitle)")
                                        .font(.caption)
                                        .foregroundStyle(Theme.secondaryLabel)
                                }
                                Spacer(minLength: 6)
                                Menu {
                                    ForEach(RouteGroup.allCases) { target in
                                        Button {
                                            state.route([entry.host], to: target)
                                        } label: {
                                            Label("Только этот → \(target.shortTitle)", systemImage: target.symbol)
                                        }
                                    }
                                    Button {
                                        UIPasteboard.general.string = entry.host
                                    } label: {
                                        Label("Скопировать", systemImage: "doc.on.doc")
                                    }
                                } label: {
                                    if let group {
                                        RoutePill(group: group)
                                    } else {
                                        Image(systemName: "ellipsis.circle").foregroundStyle(Theme.accent)
                                    }
                                }
                            }
                        }
                    } header: {
                        Text("Адреса")
                    }
                    .listRowBackground(Theme.card)
                } else {
                    Text("Домен пропал из журнала").foregroundStyle(Theme.secondaryLabel)
                }
            }
            .listStyle(.insetGrouped)
            .breezeList()
            .navigationTitle(base)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Готово") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
