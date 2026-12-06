import BreezeKit
import Foundation

/// Journal hosts folded by registrable domain ("online.sberbank.ru" + "sberid.sber.ru"… →
/// "sberbank.ru", "sber.ru"), which is what the lists work with.
struct JournalDomain: Identifiable, Hashable {
    var base: String
    var hosts: [JournalEntry]
    var count: Int
    var firstSeen: Date
    var lastSeen: Date
    /// Where the last connection actually went.
    var via: RouteGroup
    /// The user list it is in (nil = none, follows the mode).
    var group: RouteGroup?
    var suggestion: RouteSuggestions.Reason?
    var isSystem: Bool

    var id: String { base }
    var isIP: Bool { DomainNames.isIPOrCIDR(base) }
}

@MainActor
final class DomainJournalModel: ObservableObject {
    static let shared = DomainJournalModel()

    @Published private(set) var entries: [JournalEntry] = []
    @Published private(set) var loadedAt: Date?
    @Published private(set) var refreshing = false
    /// Start of the current recording (survives the app being killed while the user is in another app).
    @Published var recordingStart: Date? {
        didSet {
            if let recordingStart {
                UserDefaults.standard.set(recordingStart.timeIntervalSince1970, forKey: Self.recordingKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.recordingKey)
            }
        }
    }

    private static let recordingKey = "journalRecordingStart"
    private var state: AppState { AppState.shared }

    init() {
        let stored = UserDefaults.standard.double(forKey: Self.recordingKey)
        recordingStart = stored > 0 ? Date(timeIntervalSince1970: stored) : nil
    }

    var available: Bool { state.sharedGroup != nil }

    /// Asks the tunnel to write what it has, then reads the file.
    func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        if state.tunnel.isConnected {
            _ = await state.tunnel.send(command: "journal-flush")
        }
        let group = state.sharedGroup
        let loaded = await Task.detached { JournalStore.read(group: group) }.value
        entries = loaded
        loadedAt = .now
    }

    func clear() async {
        if state.tunnel.isConnected {
            _ = await state.tunnel.send(command: "journal-clear")
        }
        // the tunnel may be down, or an older tunnel without the command: remove it ourselves too
        JournalStore.clear(group: state.sharedGroup)
        entries = []
        loadedAt = .now
    }

    private var cache: (routes: DomainRoutes, loadedAt: Date?, value: [JournalDomain])?

    /// Folded view with the current lists applied (cached until the lists or the journal change).
    func domains(routes: DomainRoutes) -> [JournalDomain] {
        if let cache, cache.routes == routes, cache.loadedAt == loadedAt {
            return cache.value
        }
        let value = fold(routes: routes)
        cache = (routes, loadedAt, value)
        return value
    }

    private func fold(routes: DomainRoutes) -> [JournalDomain] {
        let matcher = RouteMatcher(routes)
        var byBase: [String: [JournalEntry]] = [:]
        for entry in entries {
            byBase[DomainNames.base(of: entry.host), default: []].append(entry)
        }
        return byBase.map { base, hosts in
            let sorted = hosts.sorted { $0.lastSeen > $1.lastSeen }
            let groups = Set(hosts.map { matcher.group(of: $0.host) })
            let group = matcher.group(of: base) ?? (groups.count == 1 ? groups.first! : nil)
            return JournalDomain(
                base: base,
                hosts: sorted,
                count: hosts.reduce(0) { $0 + $1.count },
                firstSeen: Date(timeIntervalSince1970: hosts.map(\.firstSeen).min() ?? 0),
                lastSeen: Date(timeIntervalSince1970: sorted.first?.lastSeen ?? 0),
                via: sorted.first?.route ?? .vpn,
                group: group,
                suggestion: RouteSuggestions.reason(for: base) ?? hosts.lazy.compactMap { RouteSuggestions.reason(for: $0.host) }.first,
                isSystem: RouteSuggestions.isSystem(base)
            )
        }
        .sorted { $0.lastSeen > $1.lastSeen }
    }

    /// Domains not in any list yet (system ones left out).
    func newCount(routes: DomainRoutes) -> Int {
        domains(routes: routes).filter { $0.group == nil && !$0.isSystem }.count
    }

    // MARK: - Recording

    struct Candidate: Identifiable, Hashable {
        var domain: JournalDomain
        /// Never seen before the recording started.
        var isNew: Bool
        var id: String { domain.id }
    }

    /// Domains used during the recording window.
    func candidates(since start: Date, routes: DomainRoutes) -> [Candidate] {
        let threshold = start.addingTimeInterval(-3)
        return domains(routes: routes)
            .filter { $0.lastSeen >= threshold }
            .map { Candidate(domain: $0, isNew: $0.firstSeen >= threshold) }
            .sorted { a, b in
                if a.domain.isSystem != b.domain.isSystem { return !a.domain.isSystem }
                if a.isNew != b.isNew { return a.isNew }
                return a.domain.count > b.domain.count
            }
    }

    /// What gets ticked by default: new or Russian-looking, not system, not already sorted.
    static func preselected(_ candidate: Candidate) -> Bool {
        let domain = candidate.domain
        guard !domain.isSystem, domain.group == nil else { return false }
        return candidate.isNew || domain.suggestion != nil
    }
}
