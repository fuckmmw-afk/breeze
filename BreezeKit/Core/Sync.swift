#if canImport(Combine)
import Combine
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// iPhone ⇄ Mac sync through the owner's server (breeze-sync on fuckmmw.space).
// One JSON document per sync key with three independently stamped sections; on every sync
// the newer side of each section wins. Remote subscriptions travel without their server
// lists: each device fetches them itself.

public struct SyncSubscription: Codable, Equatable {
    public var id: UUID
    public var name: String
    public var kind: ProxySubscription.Kind
    public var url: String?
    public var content: String?

    public init(_ subscription: ProxySubscription) {
        id = subscription.id
        name = subscription.name
        kind = subscription.kind
        url = subscription.url
        content = subscription.kind == .local ? subscription.content : nil
    }
}

public struct SyncSubscriptions: Codable, Equatable {
    public var items: [SyncSubscription]
    public var active: UUID?

    public init(subscriptions: [ProxySubscription], active: UUID?) {
        items = subscriptions.map(SyncSubscription.init)
        self.active = active ?? subscriptions.first?.id
    }

    /// The local list rebuilt in the synced order. Known subscriptions keep their servers;
    /// new remote ones come back empty and are listed in `toFetch`.
    public func merge(into local: [ProxySubscription]) -> (subscriptions: [ProxySubscription], toFetch: [UUID]) {
        var result: [ProxySubscription] = []
        var toFetch: [UUID] = []
        for item in items {
            if var existing = local.first(where: { $0.id == item.id }) {
                existing.name = item.name
                if item.kind == .remote, existing.url != item.url {
                    existing.url = item.url
                    toFetch.append(item.id)
                }
                if item.kind == .local, existing.content != item.content {
                    existing.content = item.content
                    existing.servers = SubscriptionParser.parse(item.content ?? "")
                }
                result.append(existing)
            } else {
                var created = ProxySubscription(
                    name: item.name,
                    kind: item.kind,
                    url: item.url,
                    content: item.content,
                    servers: item.kind == .local ? SubscriptionParser.parse(item.content ?? "") : []
                )
                created.id = item.id
                result.append(created)
                if item.kind == .remote { toFetch.append(item.id) }
            }
        }
        return (result, toFetch)
    }
}

/// The user's own lists and the Russian servers.
public struct SyncRoutes: Codable, Equatable {
    public var routes: DomainRoutes
    public var russiaServers: RussiaServers

    public init(_ settings: AppSettings) {
        routes = settings.routes
        russiaServers = settings.russiaServers
    }

    public func apply(to settings: inout AppSettings) {
        settings.routes = routes
        settings.russiaServers = russiaServers
    }
}

/// Settings that mean the same on both devices (nothing about the iPhone or the Mac itself).
public struct SyncPreferences: Codable, Equatable {
    public var routingMode: RoutingMode?
    public var bypassRussia: Bool?
    public var blockAds: Bool?
    public var enableIPv6: Bool?
    public var dns: DNSPreset?
    public var urlTestURL: String?
    public var subscriptionUserAgent: String?
    public var autoUpdateSubscriptions: Bool?
    public var pingMethod: PingMethod?
    public var pingTimeout: Int?
    public var domainJournal: Bool?

    public init(_ settings: AppSettings) {
        routingMode = settings.routingMode
        bypassRussia = settings.bypassRussia
        blockAds = settings.blockAds
        enableIPv6 = settings.enableIPv6
        dns = settings.dns
        urlTestURL = settings.urlTestURL
        subscriptionUserAgent = settings.subscriptionUserAgent
        autoUpdateSubscriptions = settings.autoUpdateSubscriptions
        pingMethod = settings.pingMethod
        pingTimeout = settings.pingTimeout
        domainJournal = settings.domainJournal
    }

    public func apply(to settings: inout AppSettings) {
        if let routingMode { settings.routingMode = routingMode }
        if let bypassRussia { settings.bypassRussia = bypassRussia }
        if let blockAds { settings.blockAds = blockAds }
        if let enableIPv6 { settings.enableIPv6 = enableIPv6 }
        if let dns { settings.dns = dns }
        if let urlTestURL { settings.urlTestURL = urlTestURL }
        if let subscriptionUserAgent { settings.subscriptionUserAgent = subscriptionUserAgent }
        if let autoUpdateSubscriptions { settings.autoUpdateSubscriptions = autoUpdateSubscriptions }
        if let pingMethod { settings.pingMethod = pingMethod }
        if let pingTimeout { settings.pingTimeout = pingTimeout }
        if let domainJournal { settings.domainJournal = domainJournal }
    }
}

public struct SyncSnapshot {
    public var subscriptions: SyncSubscriptions
    public var routes: SyncRoutes
    public var preferences: SyncPreferences

    public init(subscriptions: [ProxySubscription], active: UUID?, settings: AppSettings) {
        self.subscriptions = SyncSubscriptions(subscriptions: subscriptions, active: active)
        routes = SyncRoutes(settings)
        preferences = SyncPreferences(settings)
    }
}

public struct SyncIncoming {
    public var subscriptions: SyncSubscriptions?
    public var routes: SyncRoutes?
    public var preferences: SyncPreferences?

    public var isEmpty: Bool { subscriptions == nil && routes == nil && preferences == nil }
}

@MainActor
public protocol SyncHost: AnyObject {
    var syncSnapshot: SyncSnapshot { get }
    func applySync(_ incoming: SyncIncoming)
}

private struct Stamped<Value: Codable>: Codable {
    var value: Value
    var updatedAt: Double
    var device: String
}

private struct KnownSection: Codable {
    var hash: String
    var updatedAt: Double
}

@MainActor
public final class SyncEngine: ObservableObject {
    public static let endpoint = URL(string: "https://fuckmmw.space/breeze/api/v1/sync")!

    @Published public private(set) var key: String?
    @Published public private(set) var syncing = false
    @Published public private(set) var lastSync: Date?
    @Published public private(set) var lastError: String?
    /// Device that wrote the last change this device received.
    @Published public private(set) var lastRemoteDevice: String?

    public weak var host: SyncHost?
    public let device: String

    private let defaults = UserDefaults.standard
    private var rev: Int
    private var known: [String: KnownSection]
    private var pushTask: Task<Void, Never>?
    /// A local change arrived while a sync was running: sync again right after it.
    private var pendingChange = false
    private let session: URLSession

    private enum Section: String, CaseIterable {
        case subscriptions, routes, preferences
    }

    public init(device: String) {
        self.device = device
        key = defaults.string(forKey: "syncKey")
        rev = defaults.integer(forKey: "syncRev")
        if let data = defaults.data(forKey: "syncKnown"),
           let decoded = try? JSONDecoder().decode([String: KnownSection].self, from: data)
        {
            known = decoded
        } else {
            known = [:]
        }
        let stamp = defaults.double(forKey: "syncLast")
        lastSync = stamp > 0 ? Date(timeIntervalSince1970: stamp) : nil
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        session = URLSession(configuration: configuration)
    }

    public var enabled: Bool { key != nil }

    /// breeze://sync?key=… — open on the other device (the iPhone camera reads the Mac's QR code).
    public var link: String? {
        key.map { "breeze://sync?key=\($0)" }
    }

    // MARK: - Pairing

    /// Starts a new sync group from this device's data.
    public func create() async {
        var bytes = [UInt8](repeating: 0, count: 16)
        for index in bytes.indices { bytes[index] = UInt8.random(in: 0 ... 255) }
        setKey(bytes.map { String(format: "%02x", $0) }.joined())
        await sync()
    }

    /// Joins an existing group: everything already on the server replaces this device's copy.
    @discardableResult
    public func join(_ raw: String) async -> Bool {
        guard let key = Self.normalize(raw) else {
            lastError = "Неверный ключ"
            return false
        }
        setKey(key)
        await sync()
        return lastError == nil
    }

    public func leave() {
        pushTask?.cancel()
        key = nil
        defaults.removeObject(forKey: "syncKey")
        resetState()
        lastError = nil
        lastRemoteDevice = nil
    }

    /// Accepts a bare key, a breeze://sync link, with spaces or dashes from manual typing.
    public static func normalize(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let components = URLComponents(string: text), let value = components.queryItems?.first(where: { $0.name == "key" })?.value {
            text = value
        }
        text = text.filter { $0.isLetter || $0.isNumber || $0 == "_" }
        guard (24 ... 128).contains(text.count), text.allSatisfy({ $0.isASCII }) else { return nil }
        return text
    }

    private func setKey(_ value: String) {
        key = value
        defaults.set(value, forKey: "syncKey")
        resetState()
    }

    private func resetState() {
        rev = 0
        known = [:]
        lastSync = nil
        defaults.removeObject(forKey: "syncRev")
        defaults.removeObject(forKey: "syncKnown")
        defaults.removeObject(forKey: "syncLast")
    }

    // MARK: - Local changes

    /// Call after every local save: stamps the sections that changed and pushes them shortly.
    public func noteLocalChange() {
        guard enabled else { return }
        if syncing {
            pendingChange = true
            return
        }
        if stampLocal() {
            schedulePush()
        }
    }

    private func schedulePush() {
        pushTask?.cancel()
        pushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1500 * NSEC_PER_MSEC)
            guard !Task.isCancelled else { return }
            await self?.sync()
        }
    }

    /// Sections never synced yet are left alone: on joining, the server copy must win.
    private func stampLocal() -> Bool {
        guard let snapshot = host?.syncSnapshot else { return false }
        var changed = false
        let now = Date().timeIntervalSince1970
        for section in Section.allCases {
            guard let entry = known[section.rawValue] else { continue }
            let hash = Self.hash(of: snapshot, section)
            if entry.hash != hash {
                known[section.rawValue] = KnownSection(hash: hash, updatedAt: now)
                changed = true
            }
        }
        if changed { persistKnown() }
        return changed
    }

    // MARK: - Sync

    public func sync() async {
        guard let key, !syncing, host != nil else { return }
        syncing = true
        pendingChange = false
        defer {
            syncing = false
            if pendingChange {
                pendingChange = false
                if stampLocal() { schedulePush() }
            }
        }
        _ = stampLocal()
        do {
            for _ in 0 ..< 4 {
                let remote = try await fetch(key: key)
                var doc = remote.doc
                var incoming = SyncIncoming()
                var push = false
                guard let snapshot = host?.syncSnapshot else { return }
                let now = Date().timeIntervalSince1970

                for section in Section.allCases {
                    let remoteStamp = Self.stamp(doc[section.rawValue], section)
                    let local = known[section.rawValue]
                    if let remoteStamp, local == nil || remoteStamp.updatedAt > local!.updatedAt {
                        if remoteStamp.hash != Self.hash(of: snapshot, section) {
                            Self.take(doc[section.rawValue], section, into: &incoming)
                            lastRemoteDevice = remoteStamp.device
                        }
                        known[section.rawValue] = KnownSection(hash: remoteStamp.hash, updatedAt: remoteStamp.updatedAt)
                    } else if local == nil || remoteStamp == nil || local!.updatedAt > remoteStamp!.updatedAt {
                        let stampTime = local?.updatedAt ?? now
                        known[section.rawValue] = KnownSection(hash: Self.hash(of: snapshot, section), updatedAt: stampTime)
                        doc[section.rawValue] = Self.encode(snapshot, section, updatedAt: stampTime, device: device)
                        push = true
                    }
                }
                persistKnown()
                if !incoming.isEmpty {
                    host?.applySync(incoming)
                }
                if push {
                    doc["format"] = .int(1)
                    switch try await put(key: key, baseRev: remote.rev, doc: doc) {
                    case let .stored(newRev):
                        rev = newRev
                    case .conflict:
                        continue
                    }
                } else {
                    rev = remote.rev
                }
                defaults.set(rev, forKey: "syncRev")
                lastSync = .now
                defaults.set(Date().timeIntervalSince1970, forKey: "syncLast")
                lastError = nil
                return
            }
            lastError = "Не удалось договориться с сервером, попробуйте ещё раз"
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - Sections

    private static func data(of snapshot: SyncSnapshot, _ section: Section) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        switch section {
        case .subscriptions: return (try? encoder.encode(snapshot.subscriptions)) ?? Data()
        case .routes: return (try? encoder.encode(snapshot.routes)) ?? Data()
        case .preferences: return (try? encoder.encode(snapshot.preferences)) ?? Data()
        }
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func hash(of snapshot: SyncSnapshot, _ section: Section) -> String {
        hash(data(of: snapshot, section))
    }

    private static func encode(_ snapshot: SyncSnapshot, _ section: Section, updatedAt: Double, device: String) -> JSONValue {
        func wrap<T: Codable>(_ value: T) -> JSONValue {
            let stamped = Stamped(value: value, updatedAt: updatedAt, device: device)
            guard let data = try? JSONEncoder().encode(stamped),
                  let json = try? JSONDecoder().decode(JSONValue.self, from: data)
            else { return .null }
            return json
        }
        switch section {
        case .subscriptions: return wrap(snapshot.subscriptions)
        case .routes: return wrap(snapshot.routes)
        case .preferences: return wrap(snapshot.preferences)
        }
    }

    private static func decode<T: Codable>(_ value: JSONValue?, as _: T.Type) -> Stamped<T>? {
        guard let value, value != .null, let data = try? JSONEncoder().encode(value) else { return nil }
        return try? JSONDecoder().decode(Stamped<T>.self, from: data)
    }

    /// Stamp and content hash of a remote section (nil if missing or unreadable).
    private static func stamp(_ value: JSONValue?, _ section: Section) -> (updatedAt: Double, hash: String, device: String)? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        switch section {
        case .subscriptions:
            guard let s = decode(value, as: SyncSubscriptions.self), let data = try? encoder.encode(s.value) else { return nil }
            return (s.updatedAt, hash(data), s.device)
        case .routes:
            guard let s = decode(value, as: SyncRoutes.self), let data = try? encoder.encode(s.value) else { return nil }
            return (s.updatedAt, hash(data), s.device)
        case .preferences:
            guard let s = decode(value, as: SyncPreferences.self), let data = try? encoder.encode(s.value) else { return nil }
            return (s.updatedAt, hash(data), s.device)
        }
    }

    private static func take(_ value: JSONValue?, _ section: Section, into incoming: inout SyncIncoming) {
        switch section {
        case .subscriptions: incoming.subscriptions = decode(value, as: SyncSubscriptions.self)?.value
        case .routes: incoming.routes = decode(value, as: SyncRoutes.self)?.value
        case .preferences: incoming.preferences = decode(value, as: SyncPreferences.self)?.value
        }
    }

    private func persistKnown() {
        if let data = try? JSONEncoder().encode(known) {
            defaults.set(data, forKey: "syncKnown")
        }
    }

    // MARK: - Transport

    private enum PutResult {
        case stored(Int)
        case conflict
    }

    private func request(key: String, method: String) -> URLRequest {
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = method
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }

    private func fetch(key: String) async throws -> (rev: Int, doc: [String: JSONValue]) {
        let (data, response) = try await session.data(for: request(key: key, method: "GET"))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return (0, [:]) }
        guard status == 200 else { throw BreezeError("Сервер синхронизации ответил \(status)") }
        struct Stored: Decodable {
            var rev: Int
            var doc: [String: JSONValue]
        }
        do {
            let stored = try JSONDecoder().decode(Stored.self, from: data)
            return (stored.rev, stored.doc)
        } catch {
            throw BreezeError("Непонятный ответ сервера синхронизации")
        }
    }

    private func put(key: String, baseRev: Int, doc: [String: JSONValue]) async throws -> PutResult {
        var request = request(key: key, method: "PUT")
        let body: JSONValue = .object(["baseRev": .int(baseRev), "doc": .object(doc)])
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 409 { return .conflict }
        guard status == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let newRev = (json["rev"] as? NSNumber)?.intValue
        else { throw BreezeError("Сервер синхронизации ответил \(status)") }
        return .stored(newRev)
    }
}
