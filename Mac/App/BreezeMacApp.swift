import AppKit
import SwiftUI

@main
struct BreezeMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var state = MacState.shared

    var body: some Scene {
        Window("Breeze", id: "main") {
            RootView()
                .environmentObject(state)
                .frame(minWidth: 820, minHeight: 560)
                .onOpenURL { url in
                    Task { await state.handle(url: url) }
                }
        }
        .defaultSize(width: 980, height: 660)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("VPN") {
                Button(state.core.isConnected ? "Отключить" : "Подключить") {
                    Task { await state.toggle() }
                }
                .keyboardShortcut("k", modifiers: [.command])
                Divider()
                ForEach(RoutingMode.allCases) { mode in
                    Button(mode.title) { state.setMode(mode) }
                }
                Divider()
                Button("Проверить задержку") {
                    Task { await state.testLatency() }
                }
                .keyboardShortcut("t", modifiers: [.command])
            }
        }

        MenuBarExtra {
            MenuBarContent()
                .environmentObject(state)
        } label: {
            Image(systemName: state.core.isConnected ? "wind.circle.fill" : "wind")
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        let state = MacState.shared
        guard state.mac.disconnectOnQuit, state.core.status != .disconnected else {
            state.journal.save(to: MacState.journalURL)
            return .terminateNow
        }
        Task { @MainActor in
            await state.disconnect()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows: Bool) -> Bool {
        true
    }
}

/// Status-bar menu: connect, server, mode, open the window.
struct MenuBarContent: View {
    @EnvironmentObject private var state: MacState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let core = state.core
        Text(statusLine)
        Button(core.isConnected || core.status == .connecting ? "Отключить" : "Подключить") {
            Task { await state.toggle() }
        }
        .disabled(core.isBusy || (state.servers.isEmpty && !core.isConnected))
        Divider()
        Menu("Сервер: \(state.title(for: state.currentSelection))") {
            if state.servers.count > 1 {
                serverButton(ConfigBuilder.autoTag, title: "⚡️ Самый быстрый")
                Divider()
            }
            ForEach(menuServers) { node in
                serverButton(node.name, title: "\(node.flag ?? "🌐") \(node.cleanName)\(latencySuffix(node.name))")
            }
            if state.servers.count > menuServers.count {
                Divider()
                Button("Все серверы…") { open() }
            }
        }
        Menu("Режим: \(state.settings.routingMode.title)") {
            ForEach(RoutingMode.allCases) { mode in
                Button {
                    state.setMode(mode)
                } label: {
                    if state.settings.routingMode == mode {
                        Label(mode.title, systemImage: "checkmark")
                    } else {
                        Text(mode.title)
                    }
                }
            }
        }
        Divider()
        Button("Открыть Breeze") { open() }
        Button("Выйти") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private var statusLine: String {
        let core = state.core
        if core.isConnected, let since = core.connectedDate {
            return "Подключено · \(Format.duration(Date().timeIntervalSince(since)))"
        }
        return core.status.title
    }

    /// The menu stays short: the selected server plus the fastest ones.
    private var menuServers: [ServerNode] {
        let servers = state.servers
        guard servers.count > 40 else { return servers }
        var picked = Array(state.sortedByLatency(servers).prefix(30))
        if let current = servers.first(where: { $0.name == state.currentSelection }), !picked.contains(current) {
            picked.insert(current, at: 0)
        }
        return picked
    }

    private func latencySuffix(_ tag: String) -> String {
        guard let value = state.latency(for: tag), value > 0 else { return "" }
        return "  · \(value) мс"
    }

    @ViewBuilder
    private func serverButton(_ tag: String, title: String) -> some View {
        Button {
            state.select(tag)
        } label: {
            if state.currentSelection == tag {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    private func open() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}
