import Foundation

enum CoreStatus: Equatable {
    case disconnected
    case connecting
    case connected
    case disconnecting

    var title: String {
        switch self {
        case .disconnected: return "Отключено"
        case .connecting: return "Подключение…"
        case .connected: return "Подключено"
        case .disconnecting: return "Отключение…"
        }
    }
}

enum HelperState: Equatable {
    case unknown
    case missing
    case outdated(Int)
    case ready

    var title: String {
        switch self {
        case .unknown: return "проверяю…"
        case .missing: return "не установлен"
        case let .outdated(version): return "устарел (v\(version), нужна v\(HelperProtocol.version))"
        case .ready: return "работает (v\(HelperProtocol.version))"
        }
    }
}

/// The sing-box core living in the root helper: start / stop / status.
@MainActor
final class CoreController: ObservableObject {
    @Published private(set) var status: CoreStatus = .disconnected
    @Published private(set) var helper: HelperState = .unknown
    @Published private(set) var connectedDate: Date?
    @Published var lastError: String?
    @Published private(set) var installing = false

    var isConnected: Bool { status == .connected }
    var isBusy: Bool { status == .connecting || status == .disconnecting || installing }

    private var pollTask: Task<Void, Never>?
    var api: () -> ClashAPI

    init(api: @escaping () -> ClashAPI) {
        self.api = api
    }

    func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(nanoseconds: 2 * NSEC_PER_SEC)
            }
        }
    }

    /// Picks up a core that is already running (the app was relaunched) or died on its own.
    func refresh() async {
        guard !isBusy else { return }
        do {
            let response = try await HelperClient.send(.init(command: .status), timeout: 3)
            guard !isBusy else { return }
            let version = response.version ?? 0
            helper = version == HelperProtocol.version ? .ready : .outdated(version)
            if response.running == true {
                if status != .connected {
                    status = .connected
                    connectedDate = response.since ?? .now
                }
            } else if status == .connected {
                status = .disconnected
                connectedDate = nil
                let log = (try? await HelperClient.send(.init(command: .log), timeout: 3))?.log ?? ""
                lastError = "Ядро остановилось" + (Self.lastErrorLine(log).map { ": \($0)" } ?? "")
            }
        } catch {
            if !isBusy {
                helper = .missing
                if status == .connected {
                    status = .disconnected
                    connectedDate = nil
                }
            }
        }
    }

    func installHelper() async -> Bool {
        installing = true
        defer { installing = false }
        do {
            try await HelperClient.install()
            helper = .ready
            lastError = nil
            return true
        } catch {
            lastError = "Помощник: \(error.localizedDescription)"
            return false
        }
    }

    func uninstallHelper() async {
        if isConnected { await stop() }
        installing = true
        defer { installing = false }
        do {
            try await HelperClient.uninstall()
            helper = .missing
        } catch {
            lastError = "Помощник: \(error.localizedDescription)"
        }
    }

    /// Makes sure a helper of this app's version answers; installs it (password prompt) if not.
    func ensureHelper() async -> Bool {
        if let response = try? await HelperClient.send(.init(command: .version), timeout: 3),
           response.version == HelperProtocol.version
        {
            helper = .ready
            return true
        }
        return await installHelper()
    }

    /// `config` is built after the helper is in place: it points at the helper's rule-set copy.
    func start(takeOverDNS: Bool, config: () -> String) async -> Bool {
        guard await ensureHelper() else { return false }
        status = .connecting
        lastError = nil
        do {
            let response = try await HelperClient.send(.init(command: .start, config: config(), takeOverDNS: takeOverDNS), timeout: 30)
            guard response.ok, response.running == true else {
                status = .disconnected
                lastError = Self.lastErrorLine(response.error ?? "") ?? response.error ?? "Не удалось запустить ядро"
                return false
            }
            let client = self.api()
            for _ in 0 ..< 40 {
                if await client.reachable() { break }
                try? await Task.sleep(nanoseconds: 150 * NSEC_PER_MSEC)
            }
            connectedDate = response.since ?? .now
            status = .connected
            return true
        } catch {
            status = .disconnected
            lastError = error.localizedDescription
            return false
        }
    }

    func stop() async {
        status = .disconnecting
        do {
            _ = try await HelperClient.send(.init(command: .stop), timeout: 15)
        } catch {
            lastError = error.localizedDescription
        }
        status = .disconnected
        connectedDate = nil
    }

    func log() async -> String {
        do {
            return try await HelperClient.send(.init(command: .log), timeout: 5).log ?? ""
        } catch {
            return error.localizedDescription
        }
    }

    /// The most telling line of a sing-box log: the last FATAL/ERROR one.
    nonisolated static func lastErrorLine(_ log: String) -> String? {
        let lines = log.split(separator: "\n").map(String.init)
        guard let line = lines.last(where: { $0.contains("FATAL") || $0.contains("ERROR") }) ?? lines.last else { return nil }
        if let range = line.range(of: "FATAL") ?? line.range(of: "ERROR") {
            let message = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
            return message.isEmpty ? line : message
        }
        return line
    }
}
