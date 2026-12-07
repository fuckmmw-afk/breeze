import AppKit
import SwiftUI

struct ServersView: View {
    @EnvironmentObject private var state: MacState
    @State private var search = ""
    @AppStorage("sortByLatency") private var sortByLatency = false

    var body: some View {
        Group {
            if state.servers.isEmpty {
                ContentUnavailableView("Нет серверов", systemImage: "server.rack", description: Text("Добавьте подписку в разделе «Подписки»"))
            } else {
                list
            }
        }
        .navigationTitle("Серверы")
        .navigationSubtitle(state.activeSubscription?.name ?? "")
        .searchable(text: $search, placement: .toolbar, prompt: "Поиск сервера")
        .toolbar {
            ToolbarItemGroup {
                Toggle(isOn: $sortByLatency) {
                    Label("По задержке", systemImage: "arrow.up.arrow.down")
                }
                .help("Сортировать по задержке")
                Button {
                    Task { await state.testLatency() }
                } label: {
                    if state.testingLatency {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Проверить все", systemImage: "speedometer")
                    }
                }
                .help(state.core.isConnected ? "Проверка через работающее ядро" : state.settings.pingMethod.subtitle)
                .disabled(state.testingLatency || state.servers.isEmpty)
            }
        }
        .task {
            if state.settings.pingOnOpen, state.pingResults.isEmpty {
                await state.testLatency()
            }
        }
    }

    private var filtered: [ServerNode] {
        var nodes = state.servers
        let query = search.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty {
            nodes = nodes.filter { $0.name.localizedCaseInsensitiveContains(query) || $0.host.localizedCaseInsensitiveContains(query) }
        }
        return sortByLatency ? state.sortedByLatency(nodes) : nodes
    }

    private var list: some View {
        let selection = state.currentSelection
        let russia = Set(state.russiaMembers)
        return List {
            if state.servers.count > 1, search.isEmpty {
                Section {
                    autoRow(selected: selection == ConfigBuilder.autoTag)
                }
            }
            Section {
                ForEach(filtered) { node in
                    ServerRow(
                        node: node,
                        selected: selection == node.name,
                        isRussia: russia.contains(node.name),
                        latency: state.latency(for: node.name),
                        testing: state.pingPending.contains(node.name)
                    )
                    .contentShape(Rectangle())
                    .onTapGesture { state.select(node.name) }
                    .contextMenu { menu(for: node) }
                }
            } header: {
                Text("\(filtered.count) из \(state.servers.count)")
            }
        }
        .listStyle(.inset(alternatesRowBackgrounds: true))
    }

    private func autoRow(selected: Bool) -> some View {
        HStack(spacing: 12) {
            IconTile(systemName: "bolt.fill", size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text("Самый быстрый").font(.body.weight(.medium))
                Text(autoSubtitle)
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryLabel)
            }
            Spacer()
            if selected {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent).font(.title3)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture { state.select(ConfigBuilder.autoTag) }
    }

    private var autoSubtitle: String {
        if state.currentSelection == ConfigBuilder.autoTag, let node = state.effectiveServer {
            return "сейчас: \(node.cleanName)"
        }
        return "ядро само выбирает сервер с наименьшей задержкой"
    }

    @ViewBuilder
    private func menu(for node: ServerNode) -> some View {
        Button("Подключиться через этот сервер") { state.select(node.name) }
        Button("Проверить задержку") { Task { await state.ping(node.name) } }
        Divider()
        if state.settings.russiaServers.fixed == node.name {
            Button("Не закреплять как РФ-сервер") { state.settings.russiaServers.fixed = nil }
        } else {
            Button("Закрепить как РФ-сервер") { state.settings.russiaServers.fixed = node.name }
        }
        if state.russiaMembers.contains(node.name) {
            Button("Убрать из РФ-серверов") {
                state.settings.russiaServers.servers.removeAll { $0 == node.name }
                if !state.settings.russiaServers.excluded.contains(node.name) {
                    state.settings.russiaServers.excluded.append(node.name)
                }
            }
        } else {
            Button("Добавить в РФ-серверы") {
                state.settings.russiaServers.excluded.removeAll { $0 == node.name }
                if !state.settings.russiaServers.servers.contains(node.name) {
                    state.settings.russiaServers.servers.append(node.name)
                }
            }
        }
        Divider()
        Button("Скопировать адрес") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("\(node.host):\(node.port)", forType: .string)
        }
    }
}

struct ServerRow: View {
    let node: ServerNode
    let selected: Bool
    let isRussia: Bool
    let latency: Int?
    let testing: Bool

    var body: some View {
        HStack(spacing: 12) {
            FlagBadge(flag: node.flag, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(node.cleanName)
                        .font(.body.weight(selected ? .semibold : .regular))
                        .lineLimit(1)
                    if isRussia {
                        GroupChip(group: .russia)
                    }
                }
                Text([node.displayType, node.transportLabel, node.host].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryLabel)
                    .lineLimit(1)
            }
            Spacer()
            LatencyBadge(latency: latency, testing: testing)
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(selected ? Theme.accent : Color.secondary.opacity(0.4))
                .font(.title3)
        }
        .padding(.vertical, 3)
    }
}
