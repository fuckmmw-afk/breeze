import Foundation

/// Builds a complete sing-box 1.12 configuration from servers and app settings.
public enum ConfigBuilder {
    public static let selectorTag = "proxy"
    public static let autoTag = "auto"
    public static let directTag = "direct"
    public static let wifiTag = "breeze-wifi"
    public static let cellularTag = "breeze-cellular"
    /// Outbound of the РФ group: the fastest Russian server (or a fixed one).
    public static let russiaTag = "breeze-ru"

    public static func automationTag(for kind: NetworkKind) -> String {
        kind == .wifi ? wifiTag : cellularTag
    }

    public static func networkKind(ofTag tag: String) -> NetworkKind? {
        switch tag {
        case wifiTag: return .wifi
        case cellularTag: return .cellular
        default: return nil
        }
    }

    /// Loopback Clash API of the tunnel core, used by the app to probe single servers.
    public struct Controller {
        public var port: Int
        public var secret: String

        public init(port: Int, secret: String) {
            self.port = port
            self.secret = secret
        }
    }

    /// An automation rule as it lands in the config.
    public struct AutomationGroup: Identifiable {
        public var kind: NetworkKind
        public var tag: String
        public var members: [String]

        public var id: String { tag }
    }

    /// Automation groups that make it into the config (rules without servers are skipped).
    public static func automationGroups(servers: [ServerNode], settings: AppSettings) -> [AutomationGroup] {
        guard settings.automation.enabled else { return [] }
        return NetworkKind.allCases.compactMap { kind in
            let members = settings.automation[kind].members(in: servers)
            return members.isEmpty ? nil : AutomationGroup(kind: kind, tag: automationTag(for: kind), members: members)
        }
    }

    /// Russian servers the РФ group uses (fixed server first if it is still in the subscription).
    public static func russiaMembers(servers: [ServerNode], settings: AppSettings) -> [String] {
        let members = settings.russiaServers.members(in: servers)
        if let fixed = settings.russiaServers.fixed, servers.contains(where: { $0.name == fixed }) {
            return [fixed]
        }
        return members
    }

    /// Rule-set files shipped inside BreezeKit.framework (downloaded at build time),
    /// so the tunnel never has to fetch anything before it starts.
    public static var bundledRuleSets: URL? {
        Bundle(for: BundleToken.self).url(forResource: "rules", withExtension: nil)
    }

    public static func build(servers: [ServerNode], selected: String?, settings: AppSettings, controller: Controller? = nil, ruleSetDirectory: URL? = bundledRuleSets) -> String {
        var outbounds: [JSONValue] = []
        let tags = servers.map(\.name)
        let automation = automationGroups(servers: servers, settings: settings)

        let defaultTag: String
        if let selected, automation.contains(where: { $0.tag == selected }) {
            defaultTag = selected
        } else if let selected, selected == autoTag, tags.count > 1 {
            defaultTag = autoTag
        } else if let selected, tags.contains(selected) {
            defaultTag = selected
        } else {
            defaultTag = tags.count > 1 ? autoTag : (tags.first ?? directTag)
        }
        // the urltest group probes every server periodically; only run it when it is actually used,
        // the tunnel extension has a tight memory budget
        let useAuto = defaultTag == autoTag

        var selectorItems = tags
        selectorItems.insert(contentsOf: automation.map(\.tag), at: 0)
        if useAuto {
            selectorItems.insert(autoTag, at: 0)
        }
        if selectorItems.isEmpty {
            selectorItems = [directTag]
        }
        outbounds.append(.object([
            "type": .string("selector"),
            "tag": .string(selectorTag),
            "outbounds": .array(selectorItems.map { .string($0) }),
            "default": .string(defaultTag),
            "interrupt_exist_connections": .bool(true),
        ]))
        if useAuto {
            outbounds.append(.object([
                "type": .string("urltest"),
                "tag": .string(autoTag),
                "outbounds": .array(tags.map { .string($0) }),
                "url": .string(settings.urlTestURL),
                "interval": .string("10m"),
                "tolerance": .int(80),
                "idle_timeout": .string("30m"),
                "interrupt_exist_connections": .bool(false),
            ]))
        }
        for group in automation {
            if group.members.count == 1 {
                // a fixed server: a one-item selector keeps the tag meaning "what Wi‑Fi/cellular uses"
                outbounds.append(.object([
                    "type": .string("selector"),
                    "tag": .string(group.tag),
                    "outbounds": .array([.string(group.members[0])]),
                    "default": .string(group.members[0]),
                ]))
            } else {
                // the tunnel re-tests this group right after switching networks and keeps the fastest
                outbounds.append(.object([
                    "type": .string("urltest"),
                    "tag": .string(group.tag),
                    "outbounds": .array(group.members.map { .string($0) }),
                    "url": .string(settings.urlTestURL),
                    "interval": .string("5m"),
                    "tolerance": .int(50),
                    "idle_timeout": .string("30m"),
                    "interrupt_exist_connections": .bool(false),
                ]))
            }
        }
        let russia = russiaMembers(servers: servers, settings: settings)
        let hasRussiaRules = !settings.routes.russia.isEmpty
        if hasRussiaRules, !russia.isEmpty {
            if russia.count == 1 {
                outbounds.append(.object([
                    "type": .string("selector"),
                    "tag": .string(russiaTag),
                    "outbounds": .array([.string(russia[0])]),
                    "default": .string(russia[0]),
                ]))
            } else {
                // a wide tolerance: every switch changes the IP Russian apps see, keep it rare
                outbounds.append(.object([
                    "type": .string("urltest"),
                    "tag": .string(russiaTag),
                    "outbounds": .array(russia.map { .string($0) }),
                    "url": .string(settings.urlTestURL),
                    "interval": .string("5m"),
                    "tolerance": .int(150),
                    "idle_timeout": .string("30m"),
                    "interrupt_exist_connections": .bool(false),
                ]))
            }
        }
        // no Russian server found: the РФ list goes direct, which is the closest thing
        let russiaOutbound = hasRussiaRules && !russia.isEmpty ? russiaTag : directTag

        for server in servers {
            var outbound = server.outbound
            outbound["tag"] = .string(server.name)
            outbounds.append(.object(outbound))
        }
        outbounds.append(.object(["type": .string("direct"), "tag": .string(directTag)]))

        let config: [String: JSONValue] = [
            "log": .object([
                "level": .string(settings.logLevel),
                "timestamp": .bool(true),
            ]),
            "dns": dns(settings, ruleSets: availableRuleSets(ruleSetDirectory)),
            "inbounds": .array([tun(settings)]),
            "outbounds": .array(outbounds),
            "route": route(settings, ruleSets: availableRuleSets(ruleSetDirectory), russiaOutbound: russiaOutbound),
            // no cache_file: it would restore an old selector choice over the one picked in the app
            "experimental": .object([
                "clash_api": clashAPI(settings, controller: controller),
            ]),
        ]
        return JSONOutput.string(.object(config), pretty: true)
    }

    private static func clashAPI(_ settings: AppSettings, controller: Controller?) -> JSONValue {
        var api: [String: JSONValue] = ["default_mode": .string(settings.routingMode.rawValue)]
        if let controller {
            api["external_controller"] = .string("127.0.0.1:\(controller.port)")
            api["secret"] = .string(controller.secret)
        }
        return .object(api)
    }

    private static func tun(_ settings: AppSettings) -> JSONValue {
        var addresses: [JSONValue] = [.string("172.19.0.1/30")]
        if settings.enableIPv6 {
            addresses.append(.string("fdfe:dcba:9876::1/126"))
        }
        return .object([
            "type": .string("tun"),
            "tag": .string("tun-in"),
            "address": .array(addresses),
            "mtu": .int(9000),
            "auto_route": .bool(true),
            "strict_route": .bool(true),
            "stack": .string("mixed"),
        ])
    }

    private static func availableRuleSets(_ directory: URL?) -> [String: String] {
        guard let directory else { return [:] }
        var result: [String: String] = [:]
        let names = ["geosite-category-ads-all", "geosite-category-ru", "geosite-yandex", "geosite-vk", "geoip-ru"]
        for name in names {
            let url = directory.appendingPathComponent("\(name).srs")
            if FileManager.default.fileExists(atPath: url.path) {
                result[name] = url.path
            }
        }
        return result
    }

    private static func dns(_ settings: AppSettings, ruleSets: [String: String]) -> JSONValue {
        var rules: [JSONValue] = [
            .object(["clash_mode": .string(RoutingMode.direct.rawValue), "server": .string("dns-direct")]),
        ]
        // the user's lists win over the mode: banks keep working in "everything via VPN" too
        for group in RouteGroup.priority {
            guard let match = domainMatch(settings.routes[group]) else { continue }
            var rule = match
            switch group {
            case .block: rule["action"] = .string("reject")
            case .russia, .direct: rule["server"] = .string("dns-direct")
            case .vpn: rule["server"] = .string("dns-remote")
            }
            rules.append(.object(rule))
        }
        rules.append(.object(["clash_mode": .string(RoutingMode.global.rawValue), "server": .string("dns-remote")]))
        if settings.blockAds, ruleSets["geosite-category-ads-all"] != nil {
            rules.append(.object([
                "rule_set": .array([.string("geosite-category-ads-all")]),
                "action": .string("reject"),
            ]))
        }
        if settings.bypassRussia {
            let sites = ["geosite-category-ru", "geosite-yandex", "geosite-vk"].filter { ruleSets[$0] != nil }
            if !sites.isEmpty {
                rules.append(.object([
                    "rule_set": .array(sites.map { .string($0) }),
                    "server": .string("dns-direct"),
                ]))
            }
            rules.append(.object([
                "domain_suffix": .array([".ru", ".su", ".xn--p1ai", ".by"]),
                "server": .string("dns-direct"),
            ]))
        }
        return .object([
            "servers": .array([
                .object([
                    "type": .string("https"),
                    "tag": .string("dns-remote"),
                    "server": .string(settings.dns.server),
                    "detour": .string(selectorTag),
                ]),
                // system resolver, like other clients: operators may answer differently than public DNS
                .object([
                    "type": .string("local"),
                    "tag": .string("dns-direct"),
                ]),
            ]),
            "rules": .array(rules),
            "final": .string("dns-remote"),
            "strategy": .string(settings.enableIPv6 ? "prefer_ipv4" : "ipv4_only"),
            "independent_cache": .bool(true),
        ])
    }

    /// domain_suffix / domain_keyword part of a user list (nil if it has no domains).
    static func domainMatch(_ list: [String]) -> [String: JSONValue]? {
        var suffixes: [String] = [], keywords: [String] = []
        for entry in list.compactMap(RouteEntry.init) {
            switch entry {
            case let .domain(value): suffixes.append(value)
            case let .keyword(value): keywords.append(value)
            case .ip: break
            }
        }
        var rule: [String: JSONValue] = [:]
        if !suffixes.isEmpty { rule["domain_suffix"] = .array(suffixes.map { .string($0) }) }
        if !keywords.isEmpty { rule["domain_keyword"] = .array(keywords.map { .string($0) }) }
        return rule.isEmpty ? nil : rule
    }

    /// ip_cidr part of a user list.
    static func ipMatch(_ list: [String]) -> [String: JSONValue]? {
        let cidrs = list.compactMap(RouteEntry.init).compactMap { entry -> String? in
            if case let .ip(value) = entry { return DomainNames.cidr(value) }
            return nil
        }
        return cidrs.isEmpty ? nil : ["ip_cidr": .array(cidrs.map { .string($0) })]
    }

    private static func route(_ settings: AppSettings, ruleSets available: [String: String], russiaOutbound: String) -> JSONValue {
        var rules: [JSONValue] = [
            .object(["action": .string("sniff")]),
            .object(["protocol": .string("dns"), "action": .string("hijack-dns")]),
            .object(["ip_is_private": .bool(true), "outbound": .string(directTag)]),
            .object(["clash_mode": .string(RoutingMode.direct.rawValue), "outbound": .string(directTag)]),
        ]
        // the user's lists, before the global mode so they hold in "everything via VPN" too
        for group in RouteGroup.priority {
            for match in [domainMatch(settings.routes[group]), ipMatch(settings.routes[group])].compactMap({ $0 }) {
                var rule = match
                switch group {
                case .block: rule["action"] = .string("reject")
                case .russia: rule["outbound"] = .string(russiaOutbound)
                case .direct: rule["outbound"] = .string(directTag)
                case .vpn: rule["outbound"] = .string(selectorTag)
                }
                rules.append(.object(rule))
            }
        }
        rules.append(.object(["clash_mode": .string(RoutingMode.global.rawValue), "outbound": .string(selectorTag)]))
        var used: [String] = []
        if settings.blockAds, available["geosite-category-ads-all"] != nil {
            rules.append(.object([
                "rule_set": .array([.string("geosite-category-ads-all")]),
                "action": .string("reject"),
            ]))
            used.append("geosite-category-ads-all")
        }
        if settings.bypassRussia {
            rules.append(.object([
                "domain_suffix": .array([".ru", ".su", ".xn--p1ai", ".by"]),
                "outbound": .string(directTag),
            ]))
            let russian = ["geosite-category-ru", "geosite-yandex", "geosite-vk", "geoip-ru"].filter { available[$0] != nil }
            if !russian.isEmpty {
                rules.append(.object([
                    "rule_set": .array(russian.map { .string($0) }),
                    "outbound": .string(directTag),
                ]))
                used.append(contentsOf: russian)
            }
        }
        let ruleSets: [JSONValue] = used.compactMap { tag in
            guard let path = available[tag] else { return nil }
            return .object([
                "type": .string("local"),
                "tag": .string(tag),
                "format": .string("binary"),
                "path": .string(path),
            ])
        }
        var route: [String: JSONValue] = [
            "rules": .array(rules),
            "final": .string(selectorTag),
            "auto_detect_interface": .bool(true),
            "default_domain_resolver": .object([
                "server": .string("dns-direct"),
                "strategy": .string("prefer_ipv4"),
            ]),
        ]
        if !ruleSets.isEmpty {
            route["rule_set"] = .array(ruleSets)
        }
        return .object(route)
    }

}

private final class BundleToken {}
