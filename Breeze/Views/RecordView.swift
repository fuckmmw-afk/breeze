import BreezeKit
import SwiftUI

/// "Записать приложение": a time window; everything the phone touched during it is offered
/// for the РФ group, with the new and Russian-looking domains ticked.
struct RecordView: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject private var journal = DomainJournalModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var review: [DomainJournalModel.Candidate]?
    @State private var picked: Set<String> = []
    @State private var stopping = false

    var body: some View {
        List {
            if let review {
                reviewSections(review)
            } else if let start = journal.recordingStart {
                recordingSection(start)
            } else {
                idleSection
            }
        }
        .listStyle(.insetGrouped)
        .breezeList()
        .navigationTitle("Запись")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { bottomButton }
        .animation(.snappy, value: review == nil)
        .animation(.snappy, value: journal.recordingStart)
    }

    // MARK: - States

    private var idleSection: some View {
        Section {
            VStack(spacing: 14) {
                Image(systemName: "record.circle")
                    .font(.system(size: 54, weight: .light))
                    .foregroundStyle(Theme.bad)
                Text("Записать приложение")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Theme.label)
                Text("1. Нажми «Начать».\n2. Открой банк (или любое РФ-приложение) и походи по нему минуту-две: вход, главный экран, платежи.\n3. Вернись сюда и нажми «Стоп».\n\nBreeze покажет все домены за это время — отметишь нужные, и они пойдут через РФ-сервер.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondaryLabel)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 10)
            if !state.tunnel.isConnected {
                Label("Сначала включи VPN — записывает туннель", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(Theme.fair)
            }
            if !state.settings.domainJournal {
                Label("Журнал выключен в «Маршрутах»", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(Theme.fair)
            }
        }
        .listRowBackground(Theme.card)
    }

    private func recordingSection(_ start: Date) -> some View {
        Section {
            VStack(spacing: 6) {
                HStack(spacing: 10) {
                    Circle()
                        .fill(Theme.bad)
                        .frame(width: 12, height: 12)
                        .shadow(color: Theme.bad.opacity(0.5), radius: 6)
                    Text("Идёт запись")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.label)
                }
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(Self.clock(context.date.timeIntervalSince(start)))
                        .font(.system(size: 52, weight: .light).monospacedDigit())
                        .foregroundStyle(Theme.label)
                }
                Text("Открой банк и походи по нему, потом вернись сюда")
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondaryLabel)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            if !state.tunnel.isConnected {
                Label("VPN выключен — сейчас ничего не записывается", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(Theme.fair)
            }
        } footer: {
            Text("Можно спокойно уходить в другие приложения: записывает туннель, а не Breeze. Фоновые домены Apple отметки не получат.")
        }
        .listRowBackground(Theme.card)
    }

    @ViewBuilder
    private func reviewSections(_ candidates: [DomainJournalModel.Candidate]) -> some View {
        let open = candidates.filter { $0.domain.group != .russia }
        let already = candidates.count - open.count
        if open.isEmpty {
            Section {
                Text(candidates.isEmpty
                    ? "За время записи туннель ничего не увидел. Проверь, что VPN был включён, и попробуй ещё раз."
                    : "Всё, что было за время записи, уже в группе РФ.")
                    .foregroundStyle(Theme.secondaryLabel)
            }
            .listRowBackground(Theme.card)
        } else {
            Section {
                ForEach(open) { candidate in
                    let domain = candidate.domain
                    Button {
                        if picked.contains(domain.base) { picked.remove(domain.base) } else { picked.insert(domain.base) }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: picked.contains(domain.base) ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(picked.contains(domain.base) ? Theme.accent : Theme.secondaryLabel.opacity(0.4))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(domain.base)
                                    .font(.system(.subheadline, design: .monospaced).weight(.medium))
                                    .foregroundStyle(Theme.label)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(note(candidate))
                                    .font(.caption)
                                    .foregroundStyle(Theme.secondaryLabel)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 6)
                            if let group = domain.group {
                                RoutePill(group: group)
                            } else {
                                Text("\(domain.count)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(Theme.secondaryLabel)
                            }
                        }
                    }
                }
            } header: {
                HStack {
                    Text("Пойманы · \(open.filter(\.isNew).count) новых")
                    Spacer()
                    Menu("Отметить") {
                        Button("Все, кроме системных") {
                            picked = Set(open.filter { !$0.domain.isSystem }.map(\.domain.base))
                        }
                        Button("Только новые") {
                            picked = Set(open.filter { $0.isNew && !$0.domain.isSystem }.map(\.domain.base))
                        }
                        Button("Снять все") { picked = [] }
                    }
                    .font(.footnote.weight(.semibold))
                    .textCase(nil)
                }
            } footer: {
                Text(already > 0
                    ? "Ещё \(already) \(Plural.domains(already)) уже в группе РФ. Не отмечены фоновые домены и то, что встречалось раньше записи без признаков РФ."
                    : "Не отмечены фоновые домены и то, что встречалось раньше записи без признаков РФ — проверь глазами.")
            }
            .listRowBackground(Theme.card)
        }
    }

    @ViewBuilder
    private var bottomButton: some View {
        Group {
            if review != nil {
                HStack(spacing: 12) {
                    Button("Отмена") {
                        review = nil
                        picked = []
                    }
                    .buttonStyle(SoftButtonStyle())
                    .frame(maxWidth: 120)
                    Button(picked.isEmpty ? "Готово" : "Добавить \(picked.count) в РФ") {
                        if !picked.isEmpty {
                            state.route(Array(picked), to: .russia)
                            state.show("В группу РФ: \(picked.count) \(Plural.domains(picked.count))")
                        }
                        review = nil
                        picked = []
                        dismiss()
                    }
                    .buttonStyle(PrimaryButtonStyle())
                }
            } else if journal.recordingStart != nil {
                Button {
                    Task { await stop() }
                } label: {
                    if stopping {
                        ProgressView().tint(.white)
                    } else {
                        Text("Стоп")
                    }
                }
                .buttonStyle(StopButtonStyle())
                .disabled(stopping)
            } else {
                Button("Начать") {
                    journal.recordingStart = .now
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(!state.tunnel.isConnected || !state.settings.domainJournal)
            }
        }
        .padding(.horizontal, Theme.pagePadding)
        .padding(.bottom, 8)
    }

    private func stop() async {
        guard let start = journal.recordingStart else { return }
        stopping = true
        await journal.refresh()
        let candidates = journal.candidates(since: start, routes: state.settings.routes)
        picked = Set(candidates.filter(DomainJournalModel.preselected).map(\.domain.base))
        journal.recordingStart = nil
        stopping = false
        review = candidates
    }

    private func note(_ candidate: DomainJournalModel.Candidate) -> String {
        let domain = candidate.domain
        var parts: [String] = []
        if domain.isSystem { parts.append("системный, не из приложения") }
        if let reason = domain.suggestion { parts.append(reason.title) }
        parts.append(candidate.isNew ? "новый" : "встречался раньше")
        if domain.hosts.count > 1 { parts.append("\(domain.hosts.count) \(Plural.hosts(domain.hosts.count))") }
        return parts.joined(separator: " · ")
    }

    static func clock(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

private struct StopButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.bad.gradient))
            .opacity(configuration.isPressed ? 0.85 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.snappy(duration: 0.2), value: configuration.isPressed)
    }
}
