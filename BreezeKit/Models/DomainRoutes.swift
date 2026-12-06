import Foundation

/// Where a domain from the user's own lists goes. Everything not listed follows the usual
/// mode (smart / everything via VPN).
public enum RouteGroup: String, Codable, CaseIterable, Identifiable {
    /// Through a server located in Russia: Russian apps see a Russian IP and no VPN.
    case russia
    case direct
    case block
    /// Always through the main VPN server, even if the smart mode would send it direct.
    case vpn

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .russia: return "Через РФ-сервер"
        case .direct: return "Напрямую"
        case .block: return "Блок"
        case .vpn: return "Всегда через VPN"
        }
    }

    public var shortTitle: String {
        switch self {
        case .russia: return "РФ"
        case .direct: return "Прямо"
        case .block: return "Блок"
        case .vpn: return "VPN"
        }
    }

    /// Order the rules are applied in: the first list that matches wins.
    public static let priority: [RouteGroup] = [.block, .russia, .direct, .vpn]
}

/// One line of a user list: a domain (with its subdomains), a keyword, or an IP / CIDR.
public enum RouteEntry: Equatable {
    case domain(String)
    case keyword(String)
    case ip(String)

    /// "sberbank.ru" → domain, "sber" (no dot) → keyword, "149.154.160.0/20" → ip.
    public init?(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for prefix in ["https://", "http://", "*."] where text.hasPrefix(prefix) {
            text.removeFirst(prefix.count)
        }
        if let slash = text.firstIndex(of: "/"), !DomainNames.isIPOrCIDR(text) {
            text = String(text[..<slash])
        }
        while text.hasPrefix(".") { text.removeFirst() }
        while text.hasSuffix(".") { text.removeLast() }
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        if DomainNames.isIPOrCIDR(text) {
            self = .ip(text)
        } else if text.contains(".") {
            self = .domain(text)
        } else {
            self = .keyword(text)
        }
    }

    public var text: String {
        switch self {
        case let .domain(value), let .keyword(value), let .ip(value): return value
        }
    }

    public func matches(_ host: String) -> Bool {
        let host = host.lowercased()
        switch self {
        case let .domain(domain):
            return host == domain || host.hasSuffix("." + domain)
        case let .keyword(word):
            return host.contains(word)
        case let .ip(value):
            return DomainNames.ip(host, isIn: value)
        }
    }
}

/// The user's own lists, built mostly from the domain journal.
public struct DomainRoutes: Codable, Equatable {
    public var russia: [String] = []
    public var direct: [String] = []
    public var block: [String] = []
    public var vpn: [String] = []

    public init() {}

    public subscript(group: RouteGroup) -> [String] {
        get {
            switch group {
            case .russia: return russia
            case .direct: return direct
            case .block: return block
            case .vpn: return vpn
            }
        }
        set {
            switch group {
            case .russia: russia = newValue
            case .direct: direct = newValue
            case .block: block = newValue
            case .vpn: vpn = newValue
            }
        }
    }

    public var isEmpty: Bool { RouteGroup.allCases.allSatisfy { self[$0].isEmpty } }

    /// The list a host falls into, in rule order.
    public func group(of host: String) -> RouteGroup? {
        RouteMatcher(self).group(of: host)
    }

    /// Puts entries into a list, taking them out of every other list first.
    public mutating func assign(_ entries: [String], to group: RouteGroup?) {
        let normalized = entries.compactMap { RouteEntry($0)?.text }
        guard !normalized.isEmpty else { return }
        let set = Set(normalized)
        for other in RouteGroup.allCases {
            self[other].removeAll { set.contains($0) }
        }
        if let group {
            var list = self[group]
            for entry in normalized where !list.contains(entry) {
                list.append(entry)
            }
            self[group] = list
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        russia = (try? c.decode([String].self, forKey: .russia)) ?? []
        direct = (try? c.decode([String].self, forKey: .direct)) ?? []
        block = (try? c.decode([String].self, forKey: .block)) ?? []
        vpn = (try? c.decode([String].self, forKey: .vpn)) ?? []
    }
}

/// Pre-parsed lists for matching many hosts at once (the journal has thousands).
public struct RouteMatcher {
    private var domains: [String: RouteGroup] = [:]
    private var keywords: [(String, RouteGroup)] = []
    private var ips: [(String, RouteGroup)] = []

    public init(_ routes: DomainRoutes) {
        // reversed priority so the stronger list overwrites a duplicate
        for group in RouteGroup.priority.reversed() {
            for entry in routes[group].compactMap(RouteEntry.init) {
                switch entry {
                case let .domain(value): domains[value] = group
                case let .keyword(value): keywords.append((value, group))
                case let .ip(value): ips.append((value, group))
                }
            }
        }
        let rank = Dictionary(uniqueKeysWithValues: RouteGroup.priority.enumerated().map { ($1, $0) })
        keywords.sort { rank[$0.1]! < rank[$1.1]! }
        ips.sort { rank[$0.1]! < rank[$1.1]! }
    }

    public func group(of host: String) -> RouteGroup? {
        let host = host.lowercased()
        var best: RouteGroup?
        func consider(_ group: RouteGroup) {
            if let current = best, RouteGroup.priority.firstIndex(of: current)! <= RouteGroup.priority.firstIndex(of: group)! { return }
            best = group
        }
        if DomainNames.isIPOrCIDR(host) {
            if let match = ips.first(where: { DomainNames.ip(host, isIn: $0.0) }) { consider(match.1) }
            return best
        }
        // the host itself and every parent domain
        var suffix = Substring(host)
        while true {
            if let group = domains[String(suffix)] { consider(group) }
            guard let dot = suffix.firstIndex(of: ".") else { break }
            suffix = suffix[suffix.index(after: dot)...]
        }
        if let match = keywords.first(where: { host.contains($0.0) }) { consider(match.1) }
        return best
    }
}

/// Which subscription servers count as "Russian" for the РФ group.
public struct RussiaServers: Codable, Equatable {
    /// Servers with the 🇷🇺 flag are included automatically.
    public var useFlag = true
    /// Plus servers whose names contain any of these comma-separated words...
    public var keywords = "Москва, Moscow, Питер, Петербург, Petersburg, SPB, Russia, Россия"
    /// ...plus servers picked by hand.
    public var servers: [String] = []
    /// Servers taken out by hand even though the flag / a word matches.
    public var excluded: [String] = []
    /// A fixed server instead of "the fastest of the group" (nil = fastest).
    public var fixed: String?

    public init() {}

    public var keywordList: [String] {
        keywords.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    public func matchesAutomatically(_ node: ServerNode) -> Bool {
        (useFlag && node.flag == "🇷🇺") || keywordList.contains { node.name.localizedCaseInsensitiveContains($0) }
    }

    /// Tags of the Russian servers, in subscription order.
    public func members(in nodes: [ServerNode]) -> [String] {
        let picked = Set(servers)
        let skipped = Set(excluded)
        return nodes.filter { node in
            !skipped.contains(node.name) && (picked.contains(node.name) || matchesAutomatically(node))
        }.map(\.name)
    }

    public init(from decoder: Decoder) throws {
        let defaults = RussiaServers()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        useFlag = (try? c.decode(Bool.self, forKey: .useFlag)) ?? defaults.useFlag
        keywords = (try? c.decode(String.self, forKey: .keywords)) ?? defaults.keywords
        servers = (try? c.decode([String].self, forKey: .servers)) ?? []
        excluded = (try? c.decode([String].self, forKey: .excluded)) ?? []
        fixed = try? c.decode(String.self, forKey: .fixed)
    }
}

/// Host name helpers shared by the journal, the suggestions and the config.
public enum DomainNames {
    /// Second-level zones where the registrable name has three labels.
    static let multiLabelZones: Set<String> = [
        "com.ru", "net.ru", "org.ru", "pp.ru", "msk.ru", "spb.ru", "com.ua", "co.uk", "org.uk",
        "com.au", "com.br", "co.jp", "com.tr", "co.kr", "com.cn", "com.kz", "co.il", "com.by",
        "com.tw", "com.hk", "co.in", "com.mx", "com.ar", "co.za",
    ]

    /// Shared hosting / CDN / big API zones: one customer's host must not pull in the whole zone.
    static let sharedZones: Set<String> = [
        "amazonaws.com", "cloudfront.net", "akamaized.net", "akamaihd.net", "akamai.net", "akadns.net",
        "edgekey.net", "edgesuite.net", "fastly.net", "fastly-edge.com", "cloudflare.net", "azureedge.net",
        "azurewebsites.net", "azurefd.net", "trafficmanager.net", "googleapis.com", "gstatic.com",
        "googleusercontent.com", "appspot.com", "firebaseio.com", "web.app", "firebaseapp.com",
        "herokuapp.com", "github.io", "vercel.app", "netlify.app", "workers.dev", "pages.dev", "r2.dev",
        "b-cdn.net", "cdn77.org", "yandexcloud.net", "digitaloceanspaces.com", "cdninstagram.com",
    ]

    public static func isIPOrCIDR(_ text: String) -> Bool {
        let address = text.split(separator: "/", maxSplits: 1).first.map(String.init) ?? text
        return isIPv4(address) || (address.contains(":") && address.allSatisfy { $0.isHexDigit || $0 == ":" || $0 == "." })
    }

    public static func isIPv4(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { part in
            !part.isEmpty && part.count <= 3 && part.allSatisfy(\.isNumber) && (Int(part) ?? 256) <= 255
        }
    }

    /// The name lists work with: "online.sberbank.ru" → "sberbank.ru", but a host on a
    /// shared zone ("d1.cloudfront.net") stays as it is. IPs stay as they are.
    public static func base(of host: String) -> String {
        let host = host.lowercased()
        if isIPOrCIDR(host) { return host }
        let labels = host.split(separator: ".").map(String.init)
        guard labels.count > 2 else { return host }
        for zone in sharedZones where host.hasSuffix("." + zone) {
            return host
        }
        let lastTwo = labels.suffix(2).joined(separator: ".")
        if multiLabelZones.contains(lastTwo) {
            return labels.suffix(3).joined(separator: ".")
        }
        return lastTwo
    }

    /// Value for sing-box ip_cidr: bare addresses get a host prefix.
    public static func cidr(_ value: String) -> String {
        if value.contains("/") { return value }
        return value.contains(":") ? "\(value)/128" : "\(value)/32"
    }

    static func ipv4Value(_ text: String) -> UInt32? {
        guard isIPv4(text) else { return nil }
        return text.split(separator: ".").reduce(UInt32(0)) { ($0 << 8) | UInt32($1)! }
    }

    /// IPv4 CIDR check; IPv6 only matches exactly.
    public static func ip(_ host: String, isIn range: String) -> Bool {
        let parts = range.split(separator: "/", maxSplits: 1).map(String.init)
        guard let network = ipv4Value(parts[0]), let address = ipv4Value(host) else {
            return host == parts[0]
        }
        let bits = parts.count > 1 ? min(32, max(0, Int(parts[1]) ?? 32)) : 32
        let mask: UInt32 = bits == 0 ? 0 : ~UInt32(0) << UInt32(32 - bits)
        return address & mask == network & mask
    }

    public static func isPrivate(_ host: String) -> Bool {
        if let value = ipv4Value(host) {
            let first = value >> 24, second = (value >> 16) & 0xFF
            return first == 10 || first == 127 || first == 0 || (first == 172 && (16 ... 31).contains(second))
                || (first == 192 && second == 168) || (first == 169 && second == 254) || (first == 100 && (64 ... 127).contains(second))
                || first >= 224
        }
        let lower = host.lowercased()
        return lower == "::1" || lower.hasPrefix("fe80:") || lower.hasPrefix("fd") || lower.hasPrefix("fc") || lower.hasPrefix("ff")
    }
}

/// "Probably belongs to the РФ group": Russian zones, well-known Russian services and the
/// trackers / IP checkers Russian apps use to notice a VPN.
public enum RouteSuggestions {
    public enum Reason: Hashable {
        case zone(String)
        case keyword(String)
        case tracker
        case ipCheck

        public var title: String {
            switch self {
            case let .zone(zone): return "зона .\(zone)"
            case let .keyword(word): return "«\(word)»"
            case .tracker: return "трекер РФ-приложений"
            case .ipCheck: return "проверка IP"
            }
        }
    }

    static let zones = ["ru", "su", "xn--p1ai", "xn--80adxhks", "moscow"]
    static let zoneTitles = ["xn--p1ai": "рф", "xn--80adxhks": "москва"]

    /// Matched anywhere in the host.
    static let longKeywords = [
        "sber", "tbank", "tinkoff", "gosuslugi", "nalog", "alfabank", "alfa-bank", "gazprombank",
        "pochtabank", "sovcombank", "rshb", "openbank", "psbank", "domrf", "raiffeisen.ru", "vtb",
        "ozon", "wildberries", "wbbasket", "wbstatic", "avito", "yandex", "vkontakte", "userapi",
        "mail.ru", "mycdn.me", "kaspersky", "kinopoisk", "rutube", "dzen", "megafon", "beeline", "tele2",
        "rostelecom", "domclick", "samokat", "kuper", "lamoda", "citilink", "dns-shop", "mvideo",
        "eldorado", "rzd", "aeroflot", "pobeda", "yoomoney", "cloudpayments", "nspk", "mirpay",
        "2gis", "cian", "headhunter", "dodopizza", "magnit", "perekrestok", "vkusvill", "x5.ru",
        "mytracker", "appmetrica", "okko", "premier.one", "start.ru", "ivi.",
    ]

    /// Matched as a whole label ("vk.com", "api.vk.ru", "t2.ru").
    static let shortKeywords = ["vk", "ok", "mts", "t2", "wb", "ya", "mos", "gpb", "rt", "x5", "mir", "sbp", "hh"]

    static let trackers = [
        "appsflyer.com", "appsflyersdk.com", "onelink.me", "adjust.com", "adjust.world", "adj.st",
        "branch.io", "app.link", "crashlytics.com", "app-measurement.com", "firebaseinstallations.googleapis.com",
        "firebaselogging-pa.googleapis.com", "firebase-settings.crashlytics.com", "sentry.io", "bugsnag.com",
        "amplitude.com", "mixpanel.com", "onesignal.com", "pushwoosh.com",
    ]

    static let ipCheckers = [
        "ipify.org", "ifconfig.me", "ifconfig.co", "ip-api.com", "ipinfo.io", "icanhazip.com",
        "checkip.amazonaws.com", "myip.com", "ipapi.co", "ipwho.is", "ipgeolocation.io", "2ip.ru",
        "whatismyipaddress.com", "api.myip.com", "ident.me", "wtfismyip.com", "ip.sb", "geojs.io",
    ]

    /// Background system traffic: never suggested, never ticked in a recording.
    static let system = [
        "apple.com", "icloud.com", "icloud-content.com", "mzstatic.com", "apple-dns.net", "aaplimg.com",
        "cdn-apple.com", "apple-cloudkit.com", "me.com", "apple.news", "apple-mapkit.com", "apple-livephotoskit.com",
        "push.apple.com", "itunes.com", "appattest.apple.com", "safebrowsing.apple",
    ]

    public static func isSystem(_ host: String) -> Bool {
        matchesAny(host, system)
    }

    public static func reason(for host: String) -> Reason? {
        let host = host.lowercased()
        if isSystem(host) || DomainNames.isIPOrCIDR(host) { return nil }
        if matchesAny(host, ipCheckers) { return .ipCheck }
        if matchesAny(host, trackers) { return .tracker }
        let labels = host.split(separator: ".").map(String.init)
        if let last = labels.last, zones.contains(last) {
            return .zone(zoneTitles[last] ?? last)
        }
        if let word = longKeywords.first(where: { host.contains($0) }) {
            return .keyword(word.trimmingCharacters(in: CharacterSet(charactersIn: ".")))
        }
        if let word = shortKeywords.first(where: { labels.dropLast().contains($0) }) {
            return .keyword(word)
        }
        return nil
    }

    static func matchesAny(_ host: String, _ domains: [String]) -> Bool {
        let host = host.lowercased()
        return domains.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}
