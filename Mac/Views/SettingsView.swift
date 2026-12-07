import AppKit
import CoreImage
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var state: MacState
    @State private var showLog = false
    @State private var confirmUninstall = false

    var body: some View {
        Form {
            SyncSection()

            Section("Маршрутизация") {
                Toggle("Российские сайты напрямую", isOn: $state.settings.bypassRussia)
                    .help("В умном режиме .ru, .рф и российские сервисы идут мимо VPN")
                Toggle("Блокировать рекламу", isOn: $state.settings.blockAds)
                Toggle("IPv6", isOn: $state.settings.enableIPv6)
            }

            Section {
                Picker("DNS через VPN", selection: $state.settings.dns) {
                    ForEach(DNSPreset.allCases) { preset in
                        Text("\(preset.title) · \(preset.server)").tag(preset)
                    }
                }
                Toggle("Перехватывать системный DNS", isOn: $state.mac.takeOverDNS)
            } header: {
                Text("DNS")
            } footer: {
                Text("Пока VPN включён, DNS всех сетевых служб указывает в туннель (172.19.0.2), иначе macOS спрашивает роутер мимо VPN и провайдер может подменить ответ. После отключения прежние настройки возвращаются.")
            }

            Section("Проверка задержки") {
                Picker("Способ", selection: $state.settings.pingMethod) {
                    ForEach(PingMethod.allCases) { Text($0.title).tag($0) }
                }
                Picker("Адрес проверки", selection: $state.settings.urlTestURL) {
                    ForEach(AppSettings.urlTestPresets, id: \.url) { preset in
                        Text(preset.title).tag(preset.url)
                    }
                    if !AppSettings.urlTestPresets.contains(where: { $0.url == state.settings.urlTestURL }) {
                        Text(state.settings.urlTestURL).tag(state.settings.urlTestURL)
                    }
                }
                Stepper("Таймаут: \(state.settings.pingTimeout) мс", value: $state.settings.pingTimeout, in: 1000 ... 15000, step: 500)
                Stepper("Одновременно: \(state.settings.pingConcurrency)", value: $state.settings.pingConcurrency, in: 4 ... 128, step: 4)
                Toggle("Проверять при открытии «Серверов»", isOn: $state.settings.pingOnOpen)
            }

            Section("Подписки") {
                Toggle("Обновлять автоматически", isOn: $state.settings.autoUpdateSubscriptions)
                TextField("User-Agent", text: $state.settings.subscriptionUserAgent)
            }

            Section("Журнал доменов") {
                Toggle("Записывать домены", isOn: $state.settings.domainJournal)
            }

            Section("Приложение") {
                Toggle("Запускать при входе в систему", isOn: Binding(get: { state.launchAtLogin }, set: { state.launchAtLogin = $0 }))
                Toggle("Подключать VPN при запуске", isOn: $state.mac.connectOnLaunch)
                Toggle("Отключать VPN при выходе из Breeze", isOn: $state.mac.disconnectOnQuit)
            }

            Section {
                LabeledContent("Помощник", value: state.core.helper.title)
                LabeledContent("Ядро", value: "sing-box \(Bundle.main.object(forInfoDictionaryKey: "BreezeCoreVersion") as? String ?? "?")")
                Picker("Уровень журнала ядра", selection: $state.settings.logLevel) {
                    ForEach(["error", "warn", "info", "debug"], id: \.self) { Text($0).tag($0) }
                }
                HStack {
                    Button("Журнал ядра") { showLog = true }
                    Button("Переустановить помощника") {
                        Task { _ = await state.core.installHelper() }
                    }
                    .disabled(state.core.installing)
                    Spacer()
                    Button("Удалить помощника", role: .destructive) { confirmUninstall = true }
                        .disabled(state.core.installing || state.core.helper == .missing)
                }
            } header: {
                Text("Ядро")
            } footer: {
                Text("Breeze \(appVersion). Туннель поднимает служба /Library/PrivilegedHelperTools/space.fuckmmw.breeze.helper с правами root: на macOS без платного аккаунта разработчика Apple не даёт сторонним VPN системное расширение.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Настройки")
        .sheet(isPresented: $showLog) { CoreLogSheet() }
        .confirmationDialog("Удалить помощника? VPN перестанет работать, пока его не установить снова.", isPresented: $confirmUninstall) {
            Button("Удалить", role: .destructive) {
                Task { await state.core.uninstallHelper() }
            }
        }
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }
}

/// iPhone ⇄ Mac sync: create, join by key, QR for the iPhone camera.
struct SyncSection: View {
    @EnvironmentObject private var state: MacState
    @ObservedObject private var sync = MacState.shared.sync
    @State private var keyInput = ""
    @State private var working = false
    @State private var confirmLeave = false

    var body: some View {
        Section {
            if sync.enabled {
                HStack(alignment: .top, spacing: 18) {
                    if let link = sync.link, let image = QRCode.image(link) {
                        Image(nsImage: image)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 150, height: 150)
                            .padding(6)
                            .background(RoundedRectangle(cornerRadius: 10).fill(.white))
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Label(sync.lastError == nil ? "Синхронизация включена" : "Ошибка синхронизации",
                              systemImage: sync.lastError == nil ? "checkmark.icloud.fill" : "exclamationmark.icloud.fill")
                            .foregroundStyle(sync.lastError == nil ? Theme.good : Theme.bad)
                            .font(.headline)
                        Text(statusLine).font(.callout).foregroundStyle(.secondary)
                        Text("Наведите камеру iPhone на код или скопируйте ключ и вставьте его в Breeze на iPhone: Настройки → Синхронизация с Mac.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(sync.key ?? "")
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                        HStack {
                            Button("Скопировать ключ") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(sync.key ?? "", forType: .string)
                                state.show("Ключ скопирован")
                            }
                            Button {
                                Task { await sync.sync() }
                            } label: {
                                if sync.syncing { ProgressView().controlSize(.small) } else { Text("Синхронизировать") }
                            }
                            .disabled(sync.syncing)
                            Spacer()
                            Button("Отключить", role: .destructive) { confirmLeave = true }
                        }
                    }
                }
                .padding(.vertical, 4)
            } else {
                Text("Подписки, списки «Маршрутов», РФ-серверы и режим будут одинаковыми на iPhone и Mac. Хранятся на сервере fuckmmw.space под секретным ключом. Выбранный сервер у каждого устройства свой.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    TextField("Ключ с iPhone", text: $keyInput)
                        .font(.body.monospaced())
                    Button("Вставить") {
                        keyInput = NSPasteboard.general.string(forType: .string) ?? ""
                    }
                    Button("Подключиться") {
                        Task {
                            working = true
                            if await sync.join(keyInput) { state.show("Синхронизация подключена") }
                            working = false
                        }
                    }
                    .disabled(working || SyncEngine.normalize(keyInput) == nil)
                }
                HStack {
                    Button("Начать с этого Mac") {
                        Task {
                            working = true
                            await sync.create()
                            working = false
                        }
                    }
                    .disabled(working)
                    if working { ProgressView().controlSize(.small) }
                    Spacer()
                }
                if let error = sync.lastError {
                    Text(error).font(.caption).foregroundStyle(Theme.bad)
                }
            }
        } header: {
            Text("Синхронизация с iPhone")
        } footer: {
            if !sync.enabled {
                Text("Если на iPhone синхронизация уже включена, скопируйте там ключ и подключитесь — данные с сервера заменят подписки и списки на этом Mac.")
            }
        }
        .confirmationDialog("Отключить синхронизацию на этом Mac?", isPresented: $confirmLeave) {
            Button("Отключить", role: .destructive) { sync.leave() }
        }
    }

    private var statusLine: String {
        if let error = sync.lastError { return error }
        var parts: [String] = []
        if let date = sync.lastSync { parts.append("последний раз \(Format.relative(date))") }
        if let device = sync.lastRemoteDevice { parts.append("изменения от: \(device)") }
        return parts.isEmpty ? "ещё не синхронизировано" : parts.joined(separator: " · ")
    }
}

enum QRCode {
    static func image(_ text: String) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let rep = NSCIImageRep(ciImage: output)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}
