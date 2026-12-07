import AppKit
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var state: MacState
    @State private var showLog = false
    @State private var confirmUninstall = false

    var body: some View {
        Form {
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
