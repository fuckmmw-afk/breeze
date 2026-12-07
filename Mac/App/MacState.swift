import AppKit
import Combine
import Foundation
import Network
import ServiceManagement
import SwiftUI

/// Mac-only preferences (the shared AppSettings keeps the routing ones).
struct MacSettings: Codable, Equatable {
    var takeOverDNS = true
    var disconnectOnQuit = true
    var connectOnLaunch = false

    init() {}

    init(from decoder: Decoder) throws {
        let defaults = MacSettings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        takeOverDNS = (try? c.decode(Bool.self, forKey: .takeOverDNS)) ?? defaults.takeOverDNS
        disconnectOnQuit = (try? c.decode(Bool.self, forKey: .disconnectOnQuit)) ?? defaults.disconnectOnQuit
        connectOnLaunch = (try? c.decode(Bool.self, forKey: .connectOnLaunch)) ?? defaults.connectOnLaunch
    }
}

private struct PersistedState: Codable {
    var subscriptions: [ProxySubscription] = []
    var activeSubscriptionID: UUID?
    var selectedServer: String?
    var settings = AppSettings()
    var mac = MacSettings()
}

@MainActor
final class MacState: ObservableObject, SyncHost {
    static let shared = MacState()

    @Published var subscriptions: [ProxySubscription] = [] { didSet { save() } }
    @Published var activeSubscriptionID: UUID? { didSet { save() } }
    @Published var selectedServer: String? { didSet { save() } }
    @Published var settings = AppSettings() {
        didSet {
            guard settings != oldValue else { return }
            save()
            if settings.needsReload(comparedTo: oldValue) {
                scheduleReload(delay: settings.onlyRoutesChanged(comparedTo: oldValue) ? 2000 : 600)
            }
        }
    }

    @Published var mac = MacSettings() {
        didSet {
            guard mac != oldValue else { return }
            save()
            if mac.takeOverDNS != oldValue.takeOverDNS { scheduleReload() }
        }
    }

    @Published var pingResults: [String: Int] = [:]
    @Published var pingPending: Set<String> = []
    @Published var testingLatency = false
    @Published var updatingIDs: Set<UUID> = []
    @Published var toast: String?

    /// Live selector state of the running core.
    @Published private(set) var groups: [String: ClashAPI.Group] = [:]
    @Published private(set) var downloadSpeed: Int64 = 0
    @Published private(set) var uploadSpeed: Int64 = 0
    @Published private(set) var downloadTotal: Int64 = 0
    @Published private(set) var uploadTotal: Int64 = 0
    @Published private(set) var connectionCount = 0

    let core: CoreController
    let journal = DomainJournal()
    /// iPhone ⇄ Mac sync through the owner's server.
    let sync = SyncEngine(device: "Mac")
    private var syncTimer: Task<Void, Never>?

    private var cancellables = Set<AnyCancellable>()
    private var reloadTask: Task<Void, Never>?
    private var liveTask: Task<Void, Never>?
    private var loading = true
    private var lastTotals: (down: Int64, up: Int64, at: Date)?
    private var api: ClashAPI

    private static var supportDirectory: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Breeze", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static var stateURL: URL { supportDirectory.appendingPathComponent("state.json") }
    static var journalURL: URL { supportDirectory.appendingPathComponent("domain-journal.json") }

    /// Loopback Clash API of the core: a per-install port and secret.
    static var controller: ConfigBuilder.Controller {
        let defaults = UserDefaults.standard
        var port = defaults.integer(forKey: "clashPort")
        if port == 0 {
            port = Int.random(in: 20000 ... 29999)
            defaults.set(port, forKey: "clashPort")
        }
        let secret = defaults.string(forKey: "clashSecret") ?? {
            let value = UUID().uuidString
            defaults.set(value, forKey: "clashSecret")
            return value
        }()
        return ConfigBuilder.Controller(port: port, secret: secret)
    }

    init() {
        let controller = Self.controller
        let api = ClashAPI(port: controller.port, secret: controller.secret)
        self.api = api
        core = CoreController(api: { api })
        if let data = try? Data(contentsOf: Self.stateURL),
           let state = try? JSONDecoder().decode(PersistedState.self, from: data)
        {
            subscriptions = state.subscriptions
            activeSubscriptionID = state.activeSubscriptionID
            selectedServer = state.selectedServer
            settings = state.settings
            mac = state.mac
        }
        loading = false
        journal.load(from: Self.journalURL)

        core.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        journal.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        sync.host = self
        sync.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in Task { await self?.sync.sync() } }
            .store(in: &cancellables)
        // the Mac stays open for days: pick up iPhone changes every few minutes too
        syncTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 180 * NSEC_PER_SEC)
                await self?.sync.sync()
            }
        }
        core.$status
            .removeDuplicates()
            .sink { [weak self] status in self?.statusChanged(status) }
            .store(in: &cancellables)
        core.startPolling()

        Task {
            await core.refresh()
            if mac.connectOnLaunch, !core.isConnected, !servers.isEmpty {
                await connect()
            }
            await autoUpdateIfNeeded()
            await sync.sync()
        }
    }

    private func save() {
        guard !loading else { return }
        let state = PersistedState(
            subscriptions: subscriptions,
            activeSubscriptionID: activeSubscriptionID,
            selectedServer: selectedServer,
            settings: settings,
            mac: mac
        )
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: Self.stateURL, options: .atomic)
        }
        sync.noteLocalChange()
    }

    // MARK: - Sync

    var syncSnapshot: SyncSnapshot {
        SyncSnapshot(subscriptions: subscriptions, active: activeSubscription?.id, settings: settings)
    }

    func applySync(_ incoming: SyncIncoming) {
        if let mode = incoming.preferences?.routingMode, mode != settings.routingMode {
            setMode(mode)
        }
        var updated = settings
        incoming.routes?.apply(to: &updated)
        incoming.preferences?.apply(to: &updated)
        if updated != settings { settings = updated }
        if let remote = incoming.subscriptions {
            let previousActive = activeSubscription?.id
            let merged = remote.merge(into: subscriptions)
            subscriptions = merged.subscriptions
            if let active = remote.active, subscriptions.contains(where: { $0.id == active }) {
                activeSubscriptionID = active
            } else {
                activeSubscriptionID = subscriptions.first?.id
            }
            let activeChanged = activeSubscription?.id != previousActive
            if activeChanged {
                selectedServer = nil
                pingResults = [:]
            }
            let fetch = merged.toFetch
            Task {
                for id in fetch { await update(id, silent: true) }
                if activeChanged || fetch.contains(where: { $0 == activeSubscription?.id }) {
                    scheduleReload()
                }
            }
        }
        show("Синхронизировано: изменения с \(sync.lastRemoteDevice ?? "другого устройства")")
    }

    // MARK: - Derived

    var activeSubscription: ProxySubscription? {
        subscriptions.first { $0.id == activeSubscriptionID } ?? subscriptions.first
    }

    var servers: [ServerNode] {
        activeSubscription?.servers ?? []
    }

    var proxyGroup: ClashAPI.Group? { groups[ConfigBuilder.selectorTag] }

    /// Tag currently selected in the selector (live from the core when connected).
    var currentSelection: String {
        if core.isConnected, let group = proxyGroup, !group.now.isEmpty {
            return group.now
        }
        if let selectedServer, selectedServer == ConfigBuilder.autoTag || servers.contains(where: { $0.name == selectedServer }) {
            return selectedServer
        }
        return servers.count > 1 ? ConfigBuilder.autoTag : (servers.first?.name ?? "")
    }

    /// Real server behind the selection ("auto" resolved by the core).
    var effectiveServer: ServerNode? {
        server(behind: currentSelection)
    }

    func server(behind tag: String) -> ServerNode? {
        var tag = tag
        for _ in 0 ..< 3 {
            if let node = servers.first(where: { $0.name == tag }) { return node }
            if let group = groups[tag], !group.now.isEmpty {
                tag = group.now
                continue
            }
            return nil
        }
        return nil
    }

    func title(for tag: String) -> String {
        if tag == ConfigBuilder.autoTag { return "Самый быстрый" }
        return servers.first { $0.name == tag }?.cleanName ?? tag
    }

    func latency(for tag: String) -> Int? {
        pingResults[tag]
    }

    var russiaMembers: [String] {
        ConfigBuilder.russiaMembers(servers: servers, settings: settings)
    }

    var russiaCurrent: String? {
        guard core.isConnected, let group = groups[ConfigBuilder.russiaTag], !group.now.isEmpty else { return nil }
        return group.now
    }

    // MARK: - Config

    private var ruleSetDirectory: URL? {
        let installed = URL(fileURLWithPath: HelperProtocol.rulesDirectory)
        if FileManager.default.fileExists(atPath: installed.path) { return installed }
        return Bundle.main.url(forResource: "rules", withExtension: nil)
    }

    func buildConfig() -> String {
        var settings = settings
        // Wi‑Fi / cellular rules are an iPhone thing
        settings.automation.enabled = false
        let text = ConfigBuilder.build(
            servers: servers,
            selected: selectedServer,
            settings: settings,
            controller: Self.controller,
            ruleSetDirectory: ruleSetDirectory
        )
        guard var config = try? JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8)),
              case var .object(route)? = config["route"]
        else { return text }
        // on macOS the core runs as root and can tell which app opened a connection: shown in the journal
        route["find_process"] = .bool(true)
        config["route"] = .object(route)
        return JSONOutput.string(.object(config), pretty: true)
    }

    // MARK: - Tunnel

    func toggle() async {
        switch core.status {
        case .connected, .connecting: await disconnect()
        case .disconnected: await connect()
        case .disconnecting: break
        }
    }

    func connect() async {
        guard !servers.isEmpty else {
            core.lastError = "Сначала добавьте подписку с серверами"
            return
        }
        let ok = await core.start(takeOverDNS: mac.takeOverDNS) { buildConfig() }
        if ok { show("Подключено: \(title(for: currentSelection))") }
    }

    func disconnect() async {
        await core.stop()
    }

    func scheduleReload(delay: UInt64 = 600) {
        guard !loading, core.isConnected else { return }
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay * NSEC_PER_MSEC)
            guard !Task.isCancelled, let self, self.core.isConnected else { return }
            _ = await self.core.start(takeOverDNS: self.mac.takeOverDNS) { self.buildConfig() }
        }
    }

    private func statusChanged(_ status: CoreStatus) {
        liveTask?.cancel()
        if status == .connected {
            pingResults = [:]
            lastTotals = nil
            liveTask = Task { [weak self] in await self?.liveLoop() }
        } else if status == .disconnected {
            groups = [:]
            downloadSpeed = 0
            uploadSpeed = 0
            connectionCount = 0
            journal.save(to: Self.journalURL)
        }
    }

    /// While connected: selector state every 2 s, traffic and the domain journal every second.
    private func liveLoop() async {
        var tick = 0
        while !Task.isCancelled, core.isConnected {
            if tick % 2 == 0 {
                var fresh: [String: ClashAPI.Group] = [:]
                for tag in [ConfigBuilder.selectorTag, ConfigBuilder.autoTag, ConfigBuilder.russiaTag] {
                    if let group = await api.group(tag) { fresh[tag] = group }
                }
                if fresh != groups { groups = fresh }
            }
            if let snapshot = await api.snapshot() {
                let now = Date()
                if let last = lastTotals {
                    let seconds = max(now.timeIntervalSince(last.at), 0.2)
                    downloadSpeed = max(0, Int64(Double(snapshot.downloadTotal - last.down) / seconds))
                    uploadSpeed = max(0, Int64(Double(snapshot.uploadTotal - last.up) / seconds))
                }
                lastTotals = (snapshot.downloadTotal, snapshot.uploadTotal, now)
                downloadTotal = snapshot.downloadTotal
                uploadTotal = snapshot.uploadTotal
                let connections = snapshot.connections ?? []
                if connectionCount != connections.count { connectionCount = connections.count }
                if settings.domainJournal {
                    journal.ingest(connections)
                }
            }
            if tick % 30 == 29 {
                journal.save(to: Self.journalURL)
            }
            tick += 1
            try? await Task.sleep(nanoseconds: NSEC_PER_SEC)
        }
    }

    // MARK: - Selection & mode

    func select(_ tag: String) {
        selectedServer = tag
        guard core.isConnected else { return }
        if proxyGroup?.all.contains(tag) == true {
            Task {
                if await api.select(group: ConfigBuilder.selectorTag, name: tag) {
                    if var group = groups[ConfigBuilder.selectorTag] {
                        group.now = tag
                        groups[ConfigBuilder.selectorTag] = group
                    }
                } else {
                    show("Не удалось переключить сервер")
                }
            }
        } else {
            // "auto" is only in the config while it is selected
            scheduleReload(delay: 100)
        }
    }

    func setMode(_ mode: RoutingMode) {
        guard settings.routingMode != mode else { return }
        loading = true
        settings.routingMode = mode
        loading = false
        save()
        if core.isConnected {
            Task {
                if await api.setMode(mode.rawValue) {
                    await api.closeAllConnections()
                }
            }
        }
    }

    func route(_ entries: [String], to group: RouteGroup?) {
        var routes = settings.routes
        routes.assign(entries, to: group)
        settings.routes = routes
    }

    // MARK: - Latency

    func testLatency() async {
        guard !testingLatency, !servers.isEmpty else { return }
        testingLatency = true
        let targets = servers
        pingResults = [:]
        pingPending = Set(targets.map(\.name))
        defer {
            testingLatency = false
            pingPending = []
        }
        await measure(targets)
    }

    func ping(_ tag: String) async {
        guard let node = servers.first(where: { $0.name == tag }), !pingPending.contains(tag) else { return }
        pingPending.insert(tag)
        pingResults[tag] = nil
        defer { pingPending.remove(tag) }
        await measure([node])
    }

    private func record(_ tag: String, _ value: Int) {
        pingResults[tag] = value
        pingPending.remove(tag)
    }

    private func measure(_ nodes: [ServerNode]) async {
        if core.isConnected {
            let controller = Self.controller
            let delay = ClashDelay(port: controller.port, secret: controller.secret, concurrency: settings.pingConcurrency, timeoutMs: settings.pingTimeout)
            defer { delay.invalidate() }
            if await delay.reachable() {
                let url = settings.urlTestURL
                await Concurrent.forEach(nodes.map(\.name), limit: settings.pingConcurrency) { name in
                    await delay.delay(name: name, url: url) ?? -1
                } onResult: { name, value in
                    record(name, value)
                }
                return
            }
        }
        switch settings.pingMethod {
        case .url:
            do {
                try await OfflineLatency.test(
                    servers: nodes,
                    url: settings.urlTestURL,
                    timeoutMs: settings.pingTimeout,
                    concurrency: settings.pingConcurrency
                ) { tag, value in
                    await MacState.shared.record(tag, value)
                }
            } catch {
                show("Тест задержки: \(error.localizedDescription)")
            }
        case .tcp:
            let timeout = TimeInterval(settings.pingTimeout) / 1000
            let endpoints = nodes.map { TCPPing.Endpoint(tag: $0.name, host: $0.host, port: $0.port) }
            await Concurrent.forEach(endpoints, limit: settings.pingConcurrency) { endpoint in
                await TCPPing.measure(host: endpoint.host, port: endpoint.port, timeout: timeout)
            } onResult: { endpoint, value in
                record(endpoint.tag, value)
            }
        }
    }

    func sortedByLatency(_ nodes: [ServerNode]) -> [ServerNode] {
        nodes.sorted { a, b in
            let la = latency(for: a.name).flatMap { $0 > 0 ? $0 : nil } ?? Int.max
            let lb = latency(for: b.name).flatMap { $0 > 0 ? $0 : nil } ?? Int.max
            return la < lb
        }
    }

    // MARK: - Subscriptions

    @discardableResult
    func addSubscription(url: String, name: String?) async -> Bool {
        do {
            let fetched = try await SubscriptionFetcher.fetch(url: url, userAgent: settings.subscriptionUserAgent)
            let host = URL(string: url)?.host ?? "Подписка"
            var subscription = ProxySubscription(
                name: (name?.isEmpty == false ? name! : nil) ?? fetched.title ?? host,
                kind: .remote,
                url: url.trimmingCharacters(in: .whitespacesAndNewlines),
                servers: fetched.servers
            )
            apply(fetched, to: &subscription)
            subscriptions.append(subscription)
            if subscriptions.count == 1 || activeSubscriptionID == nil {
                activeSubscriptionID = subscription.id
            }
            show("Добавлено серверов: \(fetched.servers.count)")
            return true
        } catch {
            show(error.localizedDescription)
            return false
        }
    }

    @discardableResult
    func addLocal(text: String, name: String?) -> Bool {
        let servers = SubscriptionParser.parse(text)
        guard !servers.isEmpty else {
            show("Не нашёл поддерживаемых ссылок или конфигурации")
            return false
        }
        let subscription = ProxySubscription(
            name: (name?.isEmpty == false ? name! : nil) ?? (servers.count == 1 ? servers[0].cleanName : "Мои серверы"),
            kind: .local,
            content: text,
            servers: servers
        )
        subscriptions.append(subscription)
        if subscriptions.count == 1 || activeSubscriptionID == nil {
            activeSubscriptionID = subscription.id
        }
        show("Добавлено серверов: \(servers.count)")
        return true
    }

    private func apply(_ fetched: FetchedSubscription, to subscription: inout ProxySubscription) {
        subscription.servers = fetched.servers
        subscription.traffic = fetched.traffic
        subscription.updatedAt = .now
        subscription.updateInterval = fetched.updateInterval
        subscription.supportURL = fetched.supportURL
    }

    func update(_ id: UUID, silent: Bool = false) async {
        guard let index = subscriptions.firstIndex(where: { $0.id == id }),
              subscriptions[index].kind == .remote, let url = subscriptions[index].url
        else { return }
        updatingIDs.insert(id)
        defer { updatingIDs.remove(id) }
        do {
            let fetched = try await SubscriptionFetcher.fetch(url: url, userAgent: settings.subscriptionUserAgent)
            guard let index = subscriptions.firstIndex(where: { $0.id == id }) else { return }
            var subscription = subscriptions[index]
            apply(fetched, to: &subscription)
            subscriptions[index] = subscription
            if !silent {
                show("Обновлено: \(fetched.servers.count) серверов")
                if id == activeSubscription?.id { scheduleReload() }
            }
        } catch {
            if !silent { show(error.localizedDescription) }
        }
    }

    func updateAll() async {
        for subscription in subscriptions where subscription.kind == .remote {
            await update(subscription.id)
        }
    }

    func autoUpdateIfNeeded() async {
        guard settings.autoUpdateSubscriptions else { return }
        for subscription in subscriptions where subscription.kind == .remote {
            let interval = subscription.updateInterval ?? 12 * 3600
            if let updatedAt = subscription.updatedAt, Date.now.timeIntervalSince(updatedAt) < interval {
                continue
            }
            await update(subscription.id, silent: true)
        }
    }

    func activate(_ id: UUID) {
        guard activeSubscriptionID != id else { return }
        activeSubscriptionID = id
        selectedServer = nil
        pingResults = [:]
        scheduleReload()
    }

    func delete(_ id: UUID) {
        subscriptions.removeAll { $0.id == id }
        if activeSubscriptionID == id {
            activeSubscriptionID = subscriptions.first?.id
            selectedServer = nil
            scheduleReload()
        }
    }

    func rename(_ id: UUID, to name: String) {
        guard let index = subscriptions.firstIndex(where: { $0.id == id }), !name.isEmpty else { return }
        subscriptions[index].name = name
    }

    func handle(url: URL) async {
        if url.scheme?.lowercased() == "breeze" {
            switch url.host?.lowercased() {
            case "sync":
                if await sync.join(url.absoluteString) {
                    show("Синхронизация подключена")
                } else {
                    show(sync.lastError ?? "Неверный ключ")
                }
                return
            case "connect", "on":
                if !core.isConnected { await connect() }
                return
            case "disconnect", "off":
                await disconnect()
                return
            case "toggle":
                await toggle()
                return
            default:
                break
            }
        }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let items = components?.queryItems ?? []
        if let link = items.first(where: { $0.name == "url" })?.value {
            await addSubscription(url: link, name: items.first(where: { $0.name == "name" })?.value)
        } else if LinkParser.supportedSchemes.contains(url.scheme?.lowercased() ?? "") {
            addLocal(text: url.absoluteString, name: nil)
        }
    }

    // MARK: - Launch at login

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                show("Автозапуск: \(error.localizedDescription)")
            }
            objectWillChange.send()
        }
    }

    func show(_ message: String) {
        withAnimation(.snappy) { toast = message }
        Task {
            try? await Task.sleep(nanoseconds: 2800 * NSEC_PER_MSEC)
            if toast == message {
                withAnimation(.snappy) { toast = nil }
            }
        }
    }
}

// MARK: - Latency helpers

/// "GET through the proxy" while disconnected: a throwaway sing-box (as the user, no TUN)
/// with only the outbounds and the Clash API.
enum OfflineLatency {
    static func test(
        servers: [ServerNode],
        url: String,
        timeoutMs: Int,
        concurrency: Int,
        onResult: @escaping @Sendable (String, Int) async -> Void
    ) async throws {
        guard !servers.isEmpty else { return }
        guard let binary = Bundle.main.url(forResource: "sing-box", withExtension: nil) else {
            throw BreezeError("В приложении нет sing-box")
        }
        let port = Int.random(in: 41000 ... 48999)
        let secret = UUID().uuidString
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("breeze-ping-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let configURL = dir.appendingPathComponent("config.json")
        try LatencyTesterConfig.build(servers: servers, port: port, secret: secret).write(to: configURL, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = binary
        process.arguments = ["run", "-c", configURL.path, "-D", dir.path, "--disable-color"]
        process.standardOutput = FileHandle.nullDevice
        let errorPipe = Pipe()
        process.standardError = errorPipe
        try process.run()
        defer {
            if process.isRunning { process.terminate() }
            try? FileManager.default.removeItem(at: dir)
        }
        let controller = ClashDelay(port: port, secret: secret, concurrency: concurrency, timeoutMs: timeoutMs)
        defer { controller.invalidate() }
        var up = false
        for _ in 0 ..< 60 {
            if !process.isRunning { break }
            if await controller.reachable() {
                up = true
                break
            }
            try? await Task.sleep(nanoseconds: 100 * NSEC_PER_MSEC)
        }
        guard up else {
            if process.isRunning { process.terminate() }
            let output = String(decoding: errorPipe.fileHandleForReading.availableData, as: UTF8.self)
            throw BreezeError(CoreController.lastErrorLine(output) ?? "тестовое ядро не запустилось")
        }
        await Concurrent.forEach(servers.map(\.name), limit: concurrency) { name in
            await controller.delay(name: name, url: url) ?? -1
        } onResult: { name, value in
            await onResult(name, value)
        }
    }
}

/// TCP handshake time to a server.
enum TCPPing {
    struct Endpoint: Sendable {
        var tag: String
        var host: String
        var port: Int
    }

    static func measure(host: String, port: Int, timeout: TimeInterval = 3) async -> Int {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return -1 }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let start = Date()
        return await withCheckedContinuation { continuation in
            let finished = OnceFlag()
            func finish(_ value: Int) {
                guard finished.set() else { return }
                connection.cancel()
                continuation.resume(returning: value)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(Int(Date().timeIntervalSince(start) * 1000))
                case .failed, .cancelled, .waiting: finish(-1)
                default: break
                }
            }
            connection.start(queue: .global(qos: .userInitiated))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish(-1) }
        }
    }
}

final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func set() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if value { return false }
        value = true
        return true
    }
}
