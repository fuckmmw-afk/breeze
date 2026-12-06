import Foundation

/// One proxy server: display name plus a ready sing-box outbound object (without tag).
public struct ServerNode: Codable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var type: String
    public var host: String
    public var port: Int
    public var outbound: [String: JSONValue]

    public init(name: String, type: String, host: String, port: Int, outbound: [String: JSONValue]) {
        self.name = name
        self.type = type
        self.host = host
        self.port = port
        self.outbound = outbound
        id = "\(type)|\(host)|\(port)|\(name)"
    }

    public var displayType: String {
        switch type {
        case "vless": return "VLESS"
        case "vmess": return "VMess"
        case "trojan": return "Trojan"
        case "shadowsocks": return "Shadowsocks"
        case "hysteria2": return "Hysteria2"
        case "hysteria": return "Hysteria"
        case "tuic": return "TUIC"
        case "anytls": return "AnyTLS"
        case "wireguard": return "WireGuard"
        case "socks": return "SOCKS"
        case "http": return "HTTP"
        case "shadowtls": return "ShadowTLS"
        case "ssh": return "SSH"
        default: return type.uppercased()
        }
    }

    public var transportLabel: String? {
        var parts: [String] = []
        if let transport = outbound["transport"]?["type"]?.stringValue {
            parts.append(transport.uppercased())
        }
        if outbound["tls"]?["reality"]?["enabled"]?.boolValue == true {
            parts.append("Reality")
        } else if outbound["tls"]?["enabled"]?.boolValue == true, !["hysteria2", "tuic", "anytls", "hysteria"].contains(type) {
            parts.append("TLS")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// First regional-indicator flag found near the start of the name, if any.
    public var flag: String? {
        let scalars = Array(name.unicodeScalars)
        guard scalars.count >= 2 else { return nil }
        func isIndicator(_ scalar: Unicode.Scalar) -> Bool {
            (0x1F1E6 ... 0x1F1FF).contains(scalar.value)
        }
        for index in 0 ..< min(scalars.count - 1, 8) where isIndicator(scalars[index]) && isIndicator(scalars[index + 1]) {
            var view = String.UnicodeScalarView()
            view.append(scalars[index])
            view.append(scalars[index + 1])
            return String(view)
        }
        return nil
    }

    /// Name without the leading flag.
    public var cleanName: String {
        guard let flag else { return name }
        let trimmed = name.replacingOccurrences(of: flag, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "|-_·")))
        return trimmed.isEmpty ? name : trimmed
    }
}

public struct SubscriptionTraffic: Codable, Hashable {
    public var upload: Int64
    public var download: Int64
    public var total: Int64
    public var expire: Date?

    public var used: Int64 { upload + download }

    public var fraction: Double {
        guard total > 0 else { return 0 }
        return min(1, Double(used) / Double(total))
    }
}

public struct ProxySubscription: Codable, Identifiable, Hashable {
    public enum Kind: String, Codable {
        case remote
        case local
    }

    public var id: UUID
    public var name: String
    public var kind: Kind
    public var url: String?
    public var content: String?
    public var servers: [ServerNode]
    public var traffic: SubscriptionTraffic?
    public var updatedAt: Date?
    public var updateInterval: TimeInterval?
    public var supportURL: String?

    public init(name: String, kind: Kind, url: String? = nil, content: String? = nil, servers: [ServerNode] = []) {
        id = UUID()
        self.name = name
        self.kind = kind
        self.url = url
        self.content = content
        self.servers = servers
    }
}

public enum RoutingMode: String, Codable, CaseIterable, Identifiable {
    case rule = "Rule"
    case global = "Global"
    case direct = "Direct"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .rule: return "Умный"
        case .global: return "Всё через VPN"
        case .direct: return "Напрямую"
        }
    }

    public var subtitle: String {
        switch self {
        case .rule: return "Российские сайты напрямую, остальное через VPN"
        case .global: return "Весь трафик идёт через сервер"
        case .direct: return "VPN включён, но трафик идёт напрямую"
        }
    }
}

public enum DNSPreset: String, Codable, CaseIterable, Identifiable {
    case cloudflare
    case google
    case quad9
    case adguard

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .cloudflare: return "Cloudflare"
        case .google: return "Google"
        case .quad9: return "Quad9"
        case .adguard: return "AdGuard"
        }
    }

    public var server: String {
        switch self {
        case .cloudflare: return "1.1.1.1"
        case .google: return "8.8.8.8"
        case .quad9: return "9.9.9.9"
        case .adguard: return "94.140.14.14"
        }
    }
}

public enum PingMethod: String, Codable, CaseIterable, Identifiable {
    case url
    case tcp

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .url: return "GET через прокси"
        case .tcp: return "TCP до сервера"
        }
    }

    public var subtitle: String {
        switch self {
        case .url: return "Настоящий запрос через сервер: показывает, работает ли прокси"
        case .tcp: return "Только время соединения с сервером, быстро, но не проверяет прокси"
        }
    }
}

/// Network the device currently uses for its default route.
public enum NetworkKind: String, Codable, CaseIterable, Identifiable {
    case wifi
    case cellular

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .wifi: return "Wi‑Fi"
        case .cellular: return "Сотовая сеть"
        }
    }
}

/// What an automation rule does when the device moves to a network.
public struct AutomationTarget: Codable, Equatable {
    public enum Kind: String, Codable, CaseIterable, Identifiable {
        case off
        case server
        case group

        public var id: String { rawValue }
    }

    public var kind: Kind = .off
    /// Server name for `.server`.
    public var server: String?
    /// `.group`: servers whose names contain any of these comma-separated words...
    public var keywords = ""
    /// ...plus servers picked by hand.
    public var servers: [String] = []

    public init() {}

    public var keywordList: [String] {
        keywords.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Tags of the subscription servers this rule points at, in subscription order.
    public func members(in nodes: [ServerNode]) -> [String] {
        switch kind {
        case .off:
            return []
        case .server:
            guard let server, nodes.contains(where: { $0.name == server }) else { return [] }
            return [server]
        case .group:
            let words = keywordList
            let picked = Set(servers)
            return nodes.filter { node in
                picked.contains(node.name) || words.contains { node.name.localizedCaseInsensitiveContains($0) }
            }.map(\.name)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = (try? c.decode(Kind.self, forKey: .kind)) ?? .off
        server = try? c.decode(String.self, forKey: .server)
        keywords = (try? c.decode(String.self, forKey: .keywords)) ?? ""
        servers = (try? c.decode([String].self, forKey: .servers)) ?? []
    }
}

/// "On Wi‑Fi use this, on cellular use that": applied by the tunnel on connect and on every network change.
public struct NetworkAutomation: Codable, Equatable {
    public var enabled = false
    public var wifi = AutomationTarget()
    public var cellular = AutomationTarget()

    public init() {}

    public subscript(kind: NetworkKind) -> AutomationTarget {
        get { kind == .wifi ? wifi : cellular }
        set {
            if kind == .wifi { wifi = newValue } else { cellular = newValue }
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? false
        wifi = (try? c.decode(AutomationTarget.self, forKey: .wifi)) ?? AutomationTarget()
        cellular = (try? c.decode(AutomationTarget.self, forKey: .cellular)) ?? AutomationTarget()
    }
}

public struct AppSettings: Codable, Equatable {
    public var routingMode: RoutingMode = .rule
    public var bypassRussia = true
    public var blockAds = false
    public var enableIPv6 = false
    public var dns: DNSPreset = .cloudflare
    public var directDNS = "77.88.8.8"
    public var urlTestURL = "https://www.gstatic.com/generate_204"
    public var subscriptionUserAgent = "v2rayN/7.10"
    public var autoUpdateSubscriptions = true
    public var logLevel = "warn"
    public var excludeAPNs = true
    public var pingMethod: PingMethod = .url
    public var pingTimeout = 5000
    public var pingOnOpen = false
    public var liveActivity = true
    public var connectOnDemand = false
    /// How many servers are probed at once; results stream in as each one finishes.
    public var pingConcurrency = 32
    public var automation = NetworkAutomation()
    /// The user's own domain lists (РФ-сервер / напрямую / блок / всегда VPN).
    public var routes = DomainRoutes()
    public var russiaServers = RussiaServers()
    /// The tunnel keeps a journal of the domains it sees, for sorting them into the lists.
    public var domainJournal = true

    public static let urlTestPresets: [(title: String, url: String)] = [
        ("Google", "https://www.gstatic.com/generate_204"),
        ("Cloudflare", "https://cp.cloudflare.com/generate_204"),
        ("Apple", "https://captive.apple.com/hotspot-detect.html"),
        ("Microsoft", "https://www.msftconnecttest.com/connecttest.txt"),
    ]

    public init() {}

    /// Only settings that end up in the sing-box config require a tunnel reload.
    public func needsReload(comparedTo other: AppSettings) -> Bool {
        bypassRussia != other.bypassRussia || blockAds != other.blockAds || enableIPv6 != other.enableIPv6
            || dns != other.dns || directDNS != other.directDNS || urlTestURL != other.urlTestURL
            || logLevel != other.logLevel || excludeAPNs != other.excludeAPNs
            || automation != other.automation || routes != other.routes || russiaServers != other.russiaServers
            || domainJournal != other.domainJournal
    }

    /// Only the domain lists changed: worth a longer debounce, people sort many domains in a row.
    public func onlyRoutesChanged(comparedTo other: AppSettings) -> Bool {
        var a = self, b = other
        a.routes = DomainRoutes()
        b.routes = DomainRoutes()
        return a == b && routes != other.routes
    }

    public init(from decoder: Decoder) throws {
        // tolerant decoding: new fields fall back to defaults
        let defaults = AppSettings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        routingMode = (try? c.decode(RoutingMode.self, forKey: .routingMode)) ?? defaults.routingMode
        bypassRussia = (try? c.decode(Bool.self, forKey: .bypassRussia)) ?? defaults.bypassRussia
        blockAds = (try? c.decode(Bool.self, forKey: .blockAds)) ?? defaults.blockAds
        enableIPv6 = (try? c.decode(Bool.self, forKey: .enableIPv6)) ?? defaults.enableIPv6
        dns = (try? c.decode(DNSPreset.self, forKey: .dns)) ?? defaults.dns
        directDNS = (try? c.decode(String.self, forKey: .directDNS)) ?? defaults.directDNS
        urlTestURL = (try? c.decode(String.self, forKey: .urlTestURL)) ?? defaults.urlTestURL
        subscriptionUserAgent = (try? c.decode(String.self, forKey: .subscriptionUserAgent)) ?? defaults.subscriptionUserAgent
        autoUpdateSubscriptions = (try? c.decode(Bool.self, forKey: .autoUpdateSubscriptions)) ?? defaults.autoUpdateSubscriptions
        logLevel = (try? c.decode(String.self, forKey: .logLevel)) ?? defaults.logLevel
        excludeAPNs = (try? c.decode(Bool.self, forKey: .excludeAPNs)) ?? defaults.excludeAPNs
        pingMethod = (try? c.decode(PingMethod.self, forKey: .pingMethod)) ?? defaults.pingMethod
        pingTimeout = (try? c.decode(Int.self, forKey: .pingTimeout)) ?? defaults.pingTimeout
        pingOnOpen = (try? c.decode(Bool.self, forKey: .pingOnOpen)) ?? defaults.pingOnOpen
        liveActivity = (try? c.decode(Bool.self, forKey: .liveActivity)) ?? defaults.liveActivity
        connectOnDemand = (try? c.decode(Bool.self, forKey: .connectOnDemand)) ?? defaults.connectOnDemand
        pingConcurrency = (try? c.decode(Int.self, forKey: .pingConcurrency)) ?? defaults.pingConcurrency
        automation = (try? c.decode(NetworkAutomation.self, forKey: .automation)) ?? defaults.automation
        routes = (try? c.decode(DomainRoutes.self, forKey: .routes)) ?? defaults.routes
        russiaServers = (try? c.decode(RussiaServers.self, forKey: .russiaServers)) ?? defaults.russiaServers
        domainJournal = (try? c.decode(Bool.self, forKey: .domainJournal)) ?? defaults.domainJournal
    }
}
