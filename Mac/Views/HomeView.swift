import AppKit
import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var state: MacState
    @Binding var selection: SidebarItem
    @State private var showLog = false

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                if state.core.helper == .missing || isOutdated {
                    helperBanner
                }
                connectCard
                if let error = state.core.lastError {
                    errorBanner(error)
                }
                HStack(alignment: .top, spacing: 18) {
                    serverCard
                    modeCard
                }
                if state.core.isConnected {
                    statsRow
                }
            }
            .padding(24)
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity)
        }
        .background(PageBackground())
        .navigationTitle("Подключение")
        .sheet(isPresented: $showLog) { CoreLogSheet() }
    }

    private var isOutdated: Bool {
        if case .outdated = state.core.helper { return true }
        return false
    }

    // MARK: - Connect

    private var connectCard: some View {
        let core = state.core
        return VStack(spacing: 16) {
            Button {
                Task { await state.toggle() }
            } label: {
                ZStack {
                    Circle()
                        .fill(core.isConnected ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.tint))
                        .frame(width: 128, height: 128)
                        .shadow(color: Theme.accent.opacity(core.isConnected ? 0.45 : 0), radius: 22, y: 8)
                    if core.isBusy {
                        ProgressView()
                            .controlSize(.large)
                            .tint(core.isConnected ? .white : Theme.accent)
                    } else {
                        Image(systemName: "power")
                            .font(.system(size: 46, weight: .semibold))
                            .foregroundStyle(core.isConnected ? Color.white : Theme.accent)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(core.isBusy || (state.servers.isEmpty && !core.isConnected))
            .animation(.easeInOut(duration: 0.25), value: core.status)

            VStack(spacing: 4) {
                Text(core.status.title)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Theme.label)
                if core.isConnected, let since = core.connectedDate {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(Format.duration(Date().timeIntervalSince(since)))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(Theme.secondaryLabel)
                    }
                } else if state.servers.isEmpty {
                    Button("Добавить подписку") { selection = .subscriptions }
                        .buttonStyle(.link)
                } else {
                    Text("⌘K — подключить")
                        .font(.callout)
                        .foregroundStyle(Theme.secondaryLabel)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .card(padding: 24)
    }

    // MARK: - Server & mode

    private var serverCard: some View {
        let selection = state.currentSelection
        let node = state.effectiveServer
        return VStack(alignment: .leading, spacing: 12) {
            Text("Сервер").font(.headline).foregroundStyle(Theme.secondaryLabel)
            HStack(spacing: 12) {
                FlagBadge(flag: node?.flag, size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text(state.title(for: selection))
                        .font(.title3.weight(.semibold))
                        .lineLimit(1)
                    if selection == ConfigBuilder.autoTag, let node {
                        Text("сейчас: \(node.cleanName)")
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryLabel)
                            .lineLimit(1)
                    } else if let node {
                        Text([node.displayType, node.transportLabel].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryLabel)
                    }
                }
                Spacer()
                LatencyBadge(latency: state.latency(for: node?.name ?? selection), testing: state.pingPending.contains(node?.name ?? selection))
            }
            HStack {
                Button("Выбрать сервер") { self.selection = .servers }
                Spacer()
                if let russia = state.russiaCurrent {
                    Label(state.title(for: russia), systemImage: "flag.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.color(for: .russia))
                        .lineLimit(1)
                        .help("РФ-сервер для доменов из списка «Через РФ-сервер»")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private var modeCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Режим").font(.headline).foregroundStyle(Theme.secondaryLabel)
            Picker("", selection: Binding(get: { state.settings.routingMode }, set: { state.setMode($0) })) {
                ForEach(RoutingMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Text(state.settings.routingMode.subtitle)
                .font(.callout)
                .foregroundStyle(Theme.secondaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    // MARK: - Stats

    private var statsRow: some View {
        HStack(spacing: 18) {
            stat("arrow.down", "Загрузка", Format.speed(state.downloadSpeed), Format.bytes(state.downloadTotal))
            stat("arrow.up", "Отдача", Format.speed(state.uploadSpeed), Format.bytes(state.uploadTotal))
            stat("point.3.connected.trianglepath.dotted", "Соединения", "\(state.connectionCount)", "активных сейчас")
        }
    }

    private func stat(_ icon: String, _ title: String, _ value: String, _ footnote: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                IconTile(systemName: icon, size: 22)
                Text(title).font(.callout).foregroundStyle(Theme.secondaryLabel)
            }
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
                .foregroundStyle(Theme.label)
            Text(footnote)
                .font(.caption)
                .foregroundStyle(Theme.secondaryLabel)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 16)
    }

    // MARK: - Banners

    private var helperBanner: some View {
        HStack(spacing: 14) {
            IconTile(systemName: "lock.shield", color: Theme.fair, size: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(isOutdated ? "Помощника нужно обновить" : "Нужен помощник для VPN")
                    .font(.headline)
                Text("Туннель на macOS поднимает системная служба с правами администратора. Пароль спросят один раз.")
                    .font(.callout)
                    .foregroundStyle(Theme.secondaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button(isOutdated ? "Обновить" : "Установить") {
                Task { _ = await state.core.installHelper() }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(state.core.installing)
        }
        .card()
    }

    private func errorBanner(_ error: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.bad)
                .font(.title3)
            Text(error)
                .font(.callout)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(6)
            VStack(spacing: 6) {
                Button("Журнал ядра") { showLog = true }
                Button("Скрыть") { state.core.lastError = nil }
            }
            .controlSize(.small)
        }
        .card(padding: 14)
    }
}

/// sing-box output of the current (or last) run.
struct CoreLogSheet: View {
    @EnvironmentObject private var state: MacState
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Журнал ядра").font(.title3.weight(.semibold))
                Spacer()
                Button {
                    Task { text = await state.core.log() }
                } label: {
                    Label("Обновить", systemImage: "arrow.clockwise")
                }
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    state.show("Скопировано")
                } label: {
                    Label("Копировать", systemImage: "doc.on.doc")
                }
                Button("Готово") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            ScrollView {
                Text(text.isEmpty ? "Пусто" : text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
        }
        .padding(20)
        .frame(width: 720, height: 480)
        .task { text = await state.core.log() }
    }
}
