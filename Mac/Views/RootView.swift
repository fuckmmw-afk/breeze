import AppKit
import SwiftUI

enum SidebarItem: String, CaseIterable, Identifiable {
    case home, servers, subscriptions, routes, journal, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return "Подключение"
        case .servers: return "Серверы"
        case .subscriptions: return "Подписки"
        case .routes: return "Маршруты"
        case .journal: return "Журнал доменов"
        case .settings: return "Настройки"
        }
    }

    var icon: String {
        switch self {
        case .home: return "power"
        case .servers: return "server.rack"
        case .subscriptions: return "link"
        case .routes: return "arrow.triangle.branch"
        case .journal: return "list.bullet.rectangle"
        case .settings: return "gearshape"
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var state: MacState
    @SceneStorage("sidebar") private var selection: SidebarItem = .home

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { Optional(selection) }, set: { selection = $0 ?? .home })) {
                ForEach(SidebarItem.allCases) { item in
                    Label(item.title, systemImage: item.icon)
                        .badge(badge(for: item))
                        .tag(item)
                }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
            .safeAreaInset(edge: .bottom) { sidebarStatus }
        } detail: {
            ZStack {
                detail
                ToastOverlay()
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .home: HomeView(selection: $selection)
        case .servers: ServersView()
        case .subscriptions: SubscriptionsView()
        case .routes: RoutesView()
        case .journal: JournalView()
        case .settings: SettingsView()
        }
    }

    private func badge(for item: SidebarItem) -> Int {
        switch item {
        case .servers: return state.servers.count
        default: return 0
        }
    }

    private var sidebarStatus: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(state.core.isConnected ? Theme.good : (state.core.isBusy ? Theme.fair : Color.secondary.opacity(0.5)))
                .frame(width: 8, height: 8)
            Text(state.core.status.title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}
