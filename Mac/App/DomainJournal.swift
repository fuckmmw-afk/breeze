import Foundation

/// One host the core has seen, built from the Clash API connection list.
struct JournalHost: Codable, Hashable {
    var host: String
    var count: Int
    var firstSeen: Date
    var lastSeen: Date
    var via: RouteGroup
    /// App that opened the last connection (from the core's process lookup).
    var app: String?
}

/// Journal hosts folded by registrable domain, which is what the lists work with.
struct JournalDomain: Identifiable, Hashable {
    var base: String
    var hosts: [JournalHost]
    var count: Int
    var firstSeen: Date
    var lastSeen: Date
    var via: RouteGroup
    var apps: [String]
    /// The user list it is in (nil = none, follows the mode).
    var group: RouteGroup?
    var suggestion: RouteSuggestions.Reason?
    var isSystem: Bool

    var id: String { base }
}

@MainActor
final class DomainJournal: ObservableObject {
    @Published private(set) var hosts: [String: JournalHost] = [:]
    @Published private(set) var revision = 0

    private var seen: Set<String> = []
    private var dirty = false
    private static let limit = 4000

    func load(from url: URL) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let data = try? Data(contentsOf: url),
              let list = try? decoder.decode([JournalHost].self, from: data)
        else { return }
        hosts = Dictionary(list.map { ($0.host, $0) }, uniquingKeysWith: { a, _ in a })
        revision += 1
    }

    func save(to url: URL) {
        guard dirty else { return }
        dirty = false
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        if let data = try? encoder.encode(Array(hosts.values)) {
            try? data.write(to: url, options: .atomic)
        }
    }

    func clear(at url: URL) {
        hosts = [:]
        seen = []
        revision += 1
        try? FileManager.default.removeItem(at: url)
    }

    func ingest(_ connections: [ClashAPI.Connection]) {
        var changed = false
        let now = Date()
        var current: Set<String> = []
        for connection in connections {
            current.insert(connection.id)
            guard !seen.contains(connection.id) else { continue }
            let host = (connection.metadata.host?.isEmpty == false ? connection.metadata.host : connection.metadata.destinationIP) ?? ""
            guard !host.isEmpty, !DomainNames.isPrivate(host) else { continue }
            let key = host.lowercased()
            var entry = hosts[key] ?? JournalHost(host: key, count: 0, firstSeen: now, lastSeen: now, via: .vpn)
            entry.count += 1
            entry.lastSeen = now
            entry.via = Self.via(connection.chains ?? [])
            if let app = Self.appName(connection.metadata.processPath) { entry.app = app }
            hosts[key] = entry
            changed = true
        }
        // connection ids are unique per core run: only the live ones need remembering
        seen = current
        if changed {
            if hosts.count > Self.limit {
                let keep = hosts.values.sorted { $0.lastSeen > $1.lastSeen }.prefix(Self.limit)
                hosts = Dictionary(keep.map { ($0.host, $0) }, uniquingKeysWith: { a, _ in a })
            }
            dirty = true
            revision += 1
        }
    }

    static func via(_ chains: [String]) -> RouteGroup {
        if chains.contains(ConfigBuilder.russiaTag) { return .russia }
        if chains.first == ConfigBuilder.directTag || chains.last == ConfigBuilder.directTag { return .direct }
        return .vpn
    }

    /// "/Applications/Telegram.app/Contents/MacOS/Telegram" → "Telegram".
    static func appName(_ path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        let parts = path.split(separator: "/")
        if let bundle = parts.first(where: { $0.hasSuffix(".app") }) {
            return String(bundle.dropLast(4))
        }
        return parts.last.map(String.init)
    }

    private var cache: (routes: DomainRoutes, revision: Int, value: [JournalDomain])?

    func domains(routes: DomainRoutes) -> [JournalDomain] {
        if let cache, cache.routes == routes, cache.revision == revision {
            return cache.value
        }
        let matcher = RouteMatcher(routes)
        var byBase: [String: [JournalHost]] = [:]
        for entry in hosts.values {
            byBase[DomainNames.base(of: entry.host), default: []].append(entry)
        }
        let value = byBase.map { base, hosts -> JournalDomain in
            let sorted = hosts.sorted { $0.lastSeen > $1.lastSeen }
            let groups = Set(hosts.map { matcher.group(of: $0.host) })
            let group = matcher.group(of: base) ?? (groups.count == 1 ? groups.first! : nil)
            var apps: [String] = []
            for app in sorted.compactMap(\.app) where !apps.contains(app) { apps.append(app) }
            return JournalDomain(
                base: base,
                hosts: sorted,
                count: hosts.reduce(0) { $0 + $1.count },
                firstSeen: hosts.map(\.firstSeen).min() ?? .now,
                lastSeen: sorted.first?.lastSeen ?? .now,
                via: sorted.first?.via ?? .vpn,
                apps: apps,
                group: group,
                suggestion: RouteSuggestions.reason(for: base) ?? hosts.lazy.compactMap { RouteSuggestions.reason(for: $0.host) }.first,
                isSystem: RouteSuggestions.isSystem(base)
            )
        }
        .sorted { $0.lastSeen > $1.lastSeen }
        cache = (routes, revision, value)
        return value
    }
}
