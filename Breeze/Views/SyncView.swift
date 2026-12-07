import BreezeKit
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

/// iPhone ⇄ Mac sync settings.
struct SyncView: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject private var sync = AppState.shared.sync
    @State private var keyInput = ""
    @State private var working = false
    @State private var confirmLeave = false

    var body: some View {
        List {
            if sync.enabled {
                statusSection
                keySection
                leaveSection
            } else {
                introSection
                joinSection
            }
        }
        .listStyle(.insetGrouped)
        .breezeList()
        .navigationTitle("Синхронизация")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Отключить синхронизацию на этом iPhone?", isPresented: $confirmLeave, titleVisibility: .visible) {
            Button("Отключить", role: .destructive) { sync.leave() }
        } message: {
            Text("Подписки и списки останутся на месте, просто перестанут обновляться с других устройств.")
        }
    }

    // MARK: - Not paired

    private var introSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                IconTile(systemName: "arrow.triangle.2.circlepath", color: Theme.accent, size: 44)
                Text("iPhone и Mac с одними настройками")
                    .font(.headline)
                    .foregroundStyle(Theme.label)
                Text("Подписки, списки «Маршрутов», РФ-серверы и режим синхронизируются через сервер fuckmmw.space. Выбранный сервер у каждого устройства свой.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondaryLabel)
            }
            .padding(.vertical, 6)
            Button {
                Task {
                    working = true
                    await sync.create()
                    working = false
                }
            } label: {
                HStack {
                    Text("Начать с этого iPhone")
                    Spacer()
                    if working { ProgressView() }
                }
            }
            .disabled(working)
        } footer: {
            Text("Создаст ключ из данных этого iPhone. Потом откройте Breeze на Mac → Настройки → Синхронизация и вставьте ключ.")
        }
        .listRowBackground(Theme.card)
    }

    private var joinSection: some View {
        Section {
            TextField("Ключ с другого устройства", text: $keyInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.body.monospaced())
            Button("Вставить из буфера") {
                keyInput = UIPasteboard.general.string ?? ""
            }
            Button {
                Task {
                    working = true
                    if await sync.join(keyInput) {
                        state.show("Синхронизация подключена")
                    }
                    working = false
                }
            } label: {
                HStack {
                    Text("Подключиться")
                    Spacer()
                    if working { ProgressView() }
                }
            }
            .disabled(working || SyncEngine.normalize(keyInput) == nil)
            if let error = sync.lastError {
                Text(error).font(.footnote).foregroundStyle(Theme.bad)
            }
        } header: {
            Text("Уже есть на Mac")
        } footer: {
            Text("Или наведите камеру iPhone на QR-код в Breeze на Mac. Данные с сервера заменят подписки и списки на этом iPhone.")
        }
        .listRowBackground(Theme.card)
    }

    // MARK: - Paired

    private var statusSection: some View {
        Section {
            HStack(spacing: 14) {
                IconTile(systemName: sync.lastError == nil ? "checkmark.icloud.fill" : "exclamationmark.icloud.fill",
                         color: sync.lastError == nil ? Theme.good : Theme.bad)
                VStack(alignment: .leading, spacing: 2) {
                    Text(sync.lastError == nil ? "Синхронизация включена" : "Ошибка синхронизации")
                        .foregroundStyle(Theme.label)
                    Text(statusLine)
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryLabel)
                }
                Spacer()
                if sync.syncing { ProgressView() }
            }
            .padding(.vertical, 2)
            Button("Синхронизировать сейчас") {
                Task { await sync.sync() }
            }
            .disabled(sync.syncing)
        }
        .listRowBackground(Theme.card)
    }

    private var statusLine: String {
        if let error = sync.lastError { return error }
        var parts: [String] = []
        if let date = sync.lastSync { parts.append("последний раз \(Format.relative(date))") }
        if let device = sync.lastRemoteDevice { parts.append("изменения от: \(device)") }
        return parts.isEmpty ? "ещё не синхронизировано" : parts.joined(separator: " · ")
    }

    private var keySection: some View {
        Section {
            if let key = sync.key {
                Text(key)
                    .font(.footnote.monospaced())
                    .foregroundStyle(Theme.label)
                    .textSelection(.enabled)
                Button {
                    UIPasteboard.general.string = key
                    state.show("Ключ скопирован")
                } label: {
                    Label("Скопировать ключ", systemImage: "doc.on.doc")
                }
                if let link = sync.link, let image = QRCode.image(link) {
                    HStack {
                        Spacer()
                        Image(uiImage: image)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 180, height: 180)
                        Spacer()
                    }
                    .padding(.vertical, 6)
                }
            }
        } header: {
            Text("Ключ")
        } footer: {
            Text("Вставьте его на Mac: Настройки → Синхронизация. Через «Универсальный буфер обмена» достаточно скопировать здесь и вставить там. Ключ даёт доступ к вашим подпискам — не публикуйте его.")
        }
        .listRowBackground(Theme.card)
    }

    private var leaveSection: some View {
        Section {
            Button("Отключить на этом iPhone", role: .destructive) { confirmLeave = true }
        }
        .listRowBackground(Theme.card)
    }
}

enum QRCode {
    static func image(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(output, from: output.extent)
        else { return nil }
        return UIImage(cgImage: cg)
    }
}
