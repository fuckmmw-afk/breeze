import AppKit
import SwiftUI

struct SubscriptionsView: View {
    @EnvironmentObject private var state: MacState
    @State private var showAdd = false
    @State private var renaming: ProxySubscription?
    @State private var renameText = ""
    @State private var deleting: ProxySubscription?

    var body: some View {
        Group {
            if state.subscriptions.isEmpty {
                ContentUnavailableView {
                    Label("Нет подписок", systemImage: "link")
                } description: {
                    Text("Добавьте ссылку на подписку или вставьте ссылки vless://, ss://, trojan://…")
                } actions: {
                    Button("Добавить подписку") { showAdd = true }
                        .buttonStyle(PrimaryButtonStyle())
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 14) {
                        ForEach(state.subscriptions) { subscription in
                            SubscriptionCard(
                                subscription: subscription,
                                active: subscription.id == state.activeSubscription?.id,
                                updating: state.updatingIDs.contains(subscription.id),
                                onRename: {
                                    renameText = subscription.name
                                    renaming = subscription
                                },
                                onDelete: { deleting = subscription }
                            )
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: 860)
                    .frame(maxWidth: .infinity)
                }
                .background(PageBackground())
            }
        }
        .navigationTitle("Подписки")
        .toolbar {
            ToolbarItemGroup {
                Button {
                    Task { await state.updateAll() }
                } label: {
                    Label("Обновить все", systemImage: "arrow.clockwise")
                }
                .disabled(state.subscriptions.allSatisfy { $0.kind == .local } || !state.updatingIDs.isEmpty)
                Button {
                    showAdd = true
                } label: {
                    Label("Добавить", systemImage: "plus")
                }
            }
        }
        .sheet(isPresented: $showAdd) { AddSubscriptionSheet() }
        .alert("Переименовать", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Название", text: $renameText)
            Button("Сохранить") {
                if let renaming { state.rename(renaming.id, to: renameText) }
                renaming = nil
            }
            Button("Отмена", role: .cancel) { renaming = nil }
        }
        .confirmationDialog(
            "Удалить «\(deleting?.name ?? "")»?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
        ) {
            Button("Удалить", role: .destructive) {
                if let deleting { state.delete(deleting.id) }
                deleting = nil
            }
        }
    }
}

struct SubscriptionCard: View {
    @EnvironmentObject private var state: MacState
    let subscription: ProxySubscription
    let active: Bool
    let updating: Bool
    var onRename: () -> Void
    var onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                IconTile(systemName: subscription.kind == .remote ? "link" : "doc.text", color: active ? Theme.accent : .gray, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(subscription.name).font(.headline)
                        if active {
                            Text("АКТИВНА")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Theme.accent)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Theme.tint))
                        }
                    }
                    Text(details)
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryLabel)
                }
                Spacer()
                if updating {
                    ProgressView().controlSize(.small)
                }
                if !active {
                    Button("Сделать активной") { state.activate(subscription.id) }
                }
                Menu {
                    if subscription.kind == .remote {
                        Button("Обновить") { Task { await state.update(subscription.id) } }
                        Button("Скопировать ссылку") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(subscription.url ?? "", forType: .string)
                        }
                    }
                    if let support = subscription.supportURL, let url = URL(string: support) {
                        Link("Поддержка", destination: url)
                    }
                    Button("Переименовать", action: onRename)
                    Divider()
                    Button("Удалить", role: .destructive, action: onDelete)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            if let traffic = subscription.traffic, traffic.total > 0 {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: traffic.fraction)
                        .tint(traffic.fraction > 0.9 ? Theme.bad : Theme.accent)
                    HStack {
                        Text("\(Format.bytes(traffic.used)) из \(Format.bytes(traffic.total))")
                        Spacer()
                        if let expire = traffic.expire {
                            Text("до \(Format.date(expire))")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryLabel)
                }
            } else if let expire = subscription.traffic?.expire {
                Text("Действует до \(Format.date(expire))")
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryLabel)
            }
        }
        .card()
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(active ? Theme.accent.opacity(0.5) : .clear, lineWidth: 1.5)
        )
    }

    private var details: String {
        var parts = ["\(subscription.servers.count) серверов"]
        if let updated = subscription.updatedAt {
            parts.append("обновлена \(Format.relative(updated))")
        } else if subscription.kind == .local {
            parts.append("свои ссылки")
        }
        return parts.joined(separator: " · ")
    }
}

struct AddSubscriptionSheet: View {
    enum Mode: String, CaseIterable, Identifiable {
        case link, manual
        var id: String { rawValue }
    }

    @EnvironmentObject private var state: MacState
    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode = .link
    @State private var url = ""
    @State private var name = ""
    @State private var text = ""
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Новая подписка").font(.title3.weight(.semibold))
            Picker("", selection: $mode) {
                Text("По ссылке").tag(Mode.link)
                Text("Свои серверы").tag(Mode.manual)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Form {
                TextField("Название (необязательно)", text: $name)
                if mode == .link {
                    TextField("https://…", text: $url)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Ссылки vless://, vmess://, ss://, trojan://, hy2://, tuic://… по одной в строке, либо Clash YAML / sing-box JSON")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextEditor(text: $text)
                            .font(.system(.caption, design: .monospaced))
                            .frame(minHeight: 160)
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.3)))
                    }
                }
            }
            .formStyle(.columns)

            HStack {
                Button("Вставить из буфера") { paste() }
                Spacer()
                Button("Отмена") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button {
                    Task { await add() }
                } label: {
                    if working { ProgressView().controlSize(.small) } else { Text("Добавить") }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(working || (mode == .link ? url.trimmingCharacters(in: .whitespaces).isEmpty : text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }
        .padding(22)
        .frame(width: 560)
        .onAppear { paste(onlyIfEmpty: true) }
    }

    private func paste(onlyIfEmpty: Bool = false) {
        guard let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !clip.isEmpty else { return }
        if clip.hasPrefix("http://") || clip.hasPrefix("https://"), !clip.contains("\n") {
            if onlyIfEmpty && !url.isEmpty { return }
            mode = .link
            url = clip
        } else if LinkParser.supportedSchemes.contains(where: { clip.lowercased().hasPrefix($0 + "://") }) {
            if onlyIfEmpty && !text.isEmpty { return }
            mode = .manual
            text = clip
        } else if !onlyIfEmpty {
            mode = .manual
            text = clip
        }
    }

    private func add() async {
        working = true
        defer { working = false }
        let ok: Bool
        if mode == .link {
            ok = await state.addSubscription(url: url.trimmingCharacters(in: .whitespacesAndNewlines), name: name)
        } else {
            ok = state.addLocal(text: text, name: name)
        }
        if ok { dismiss() }
    }
}
