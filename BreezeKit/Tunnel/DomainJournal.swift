import Foundation
import Libbox

/// One host the tunnel has seen. Times are seconds since 1970 (connection creation time).
public struct JournalEntry: Codable, Hashable {
    public var host: String
    public var count: Int
    public var firstSeen: Double
    public var lastSeen: Double
    /// Outbound tag of the last connection: "breeze-ru", "direct" or a VPN server / group.
    public var via: String

    enum CodingKeys: String, CodingKey {
        case host = "h"
        case count = "n"
        case firstSeen = "f"
        case lastSeen = "l"
        case via = "v"
    }

    public var route: RouteGroup {
        switch via {
        case ConfigBuilder.russiaTag: return .russia
        case ConfigBuilder.directTag: return .direct
        default: return .vpn
        }
    }
}

/// The journal file in the shared group: written by the tunnel, read by the app.
public enum JournalStore {
    public static let fileName = "domain-journal.json"
    /// Hosts kept at most; the least recently seen go first.
    public static let capacity = 4000

    struct File: Codable {
        var version = 1
        var entries: [JournalEntry]
    }

    public static func url(group: String?) -> URL? {
        SharedGroup.container(group)?.appendingPathComponent(fileName)
    }

    public static func read(group: String?) -> [JournalEntry] {
        guard let url = url(group: group), let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data)
        else { return [] }
        return file.entries
    }

    static func write(_ entries: [JournalEntry], to url: URL) {
        guard let data = try? JSONEncoder().encode(File(entries: entries)) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// App side, when the tunnel is not running.
    public static func clear(group: String?) {
        guard let url = url(group: group) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

/// Tunnel side: watches the core's connection list (active + the last 1000 closed ones)
/// through a command client and folds it into per-host counters.
final class DomainJournalRecorder {
    private let queue = DispatchQueue(label: "breeze.journal")
    private let log: (String) -> Void
    private var url: URL?
    private var entries: [String: JournalEntry] = [:]
    /// Connections already counted: key → creation time.
    private var seen: [String: Double] = [:]
    private var dirty = false
    private var running = false
    private var client: LibboxCommandClient?
    private var handler: Handler?
    private var flushTimer: DispatchSourceTimer?
    private var rotateTimer: DispatchSourceTimer?
    private var generation = 0

    init(log: @escaping (String) -> Void) {
        self.log = log
    }

    func start(directory: URL?) {
        queue.async { [self] in
            guard let directory else {
                log("journal: no shared group, disabled")
                return
            }
            let url = directory.appendingPathComponent(JournalStore.fileName)
            if !running || self.url != url {
                self.url = url
                load()
            }
            running = true
            startTimers()
            reconnect(after: 2)
        }
    }

    func stop() {
        queue.async { [self] in
            guard running else { return }
            running = false
            flushTimer?.cancel()
            rotateTimer?.cancel()
            flushTimer = nil
            rotateTimer = nil
            disconnect()
            flush()
        }
    }

    /// After a config reload the core has a new connection tracker: reattach.
    func restart() {
        queue.async { [self] in
            guard running else { return }
            reconnect(after: 1)
        }
    }

    /// Writes pending changes now (the app is about to read the file).
    func flushNow() {
        queue.sync { flush() }
    }

    func clear() {
        queue.sync {
            entries = [:]
            dirty = false
            if let url { try? FileManager.default.removeItem(at: url) }
        }
    }

    // MARK: - Internals (on `queue`)

    private func load() {
        entries = [:]
        guard let url, let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(JournalStore.File.self, from: data)
        else { return }
        for entry in file.entries {
            entries[entry.host] = entry
        }
    }

    private func flush() {
        guard dirty, let url else { return }
        dirty = false
        JournalStore.write(Array(entries.values), to: url)
    }

    private func startTimers() {
        if flushTimer == nil {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 15, repeating: 15, leeway: .seconds(3))
            timer.setEventHandler { [weak self] in self?.flush() }
            timer.resume()
            flushTimer = timer
        }
        if rotateTimer == nil {
            // the core keeps a per-client map of every connection it ever sent: a fresh
            // client every few minutes keeps the tunnel's memory flat
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 300, repeating: 300, leeway: .seconds(10))
            timer.setEventHandler { [weak self] in self?.reconnect(after: 0) }
            timer.resume()
            rotateTimer = timer
        }
    }

    private func disconnect() {
        generation += 1
        if let client {
            try? client.disconnect()
        }
        client = nil
        handler = nil
    }

    private func reconnect(after delay: TimeInterval) {
        disconnect()
        let current = generation
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.connect(generation: current, attempt: 0)
        }
    }

    private func connect(generation current: Int, attempt: Int) {
        guard running, current == generation else { return }
        let options = LibboxCommandClientOptions()
        options.command = LibboxCommandConnections
        options.statusInterval = Int64(3 * NSEC_PER_SEC)
        let handler = Handler { [weak self] connections in
            self?.ingest(connections, generation: current)
        }
        guard let client = LibboxNewCommandClient(handler, options) else { return }
        do {
            try client.connect()
            self.client = client
            self.handler = handler
        } catch {
            if attempt < 8 {
                queue.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    self?.connect(generation: current, attempt: attempt + 1)
                }
            } else {
                log("journal: connect failed: \(error.localizedDescription)")
            }
        }
    }

    private struct Seen {
        var key: String
        var host: String
        var created: Double
        var via: String
    }

    /// Called on the command client's thread: copy what we need, then fold on our queue.
    private func ingest(_ connections: LibboxConnections, generation current: Int) {
        connections.filterState(0)
        guard let iterator = connections.iterator() else { return }
        var batch: [Seen] = []
        while iterator.hasNext() {
            guard let connection = iterator.next() else { continue }
            let via = connection.outbound
            guard !via.isEmpty else { continue }
            let destination = connection.destination
            let host = connection.domain.isEmpty ? Self.host(of: destination) : connection.domain.lowercased()
            guard !host.isEmpty, !destination.hasSuffix(":53"), !DomainNames.isPrivate(host) else { continue }
            let created = Double(connection.createdAt) / 1000
            batch.append(Seen(key: "\(connection.createdAt)|\(connection.source)|\(destination)", host: host, created: created, via: via))
        }
        queue.async { [self] in
            guard running, current == generation else { return }
            fold(batch)
        }
    }

    private func fold(_ batch: [Seen]) {
        var changed = false
        for item in batch where seen[item.key] == nil {
            seen[item.key] = item.created
            changed = true
            if var entry = entries[item.host] {
                entry.count += 1
                if item.created >= entry.lastSeen {
                    entry.lastSeen = item.created
                    entry.via = item.via
                }
                entry.firstSeen = min(entry.firstSeen, item.created)
                entries[item.host] = entry
            } else {
                entries[item.host] = JournalEntry(host: item.host, count: 1, firstSeen: item.created, lastSeen: item.created, via: item.via)
            }
        }
        guard changed else { return }
        dirty = true
        if seen.count > 6000 {
            let cutoff = Date().timeIntervalSince1970 - 2 * 3600
            seen = seen.filter { $0.value >= cutoff }
            if seen.count > 6000 {
                // a very busy device: keep the newest half
                let keep = seen.sorted { $0.value > $1.value }.prefix(3000)
                seen = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
            }
        }
        if entries.count > JournalStore.capacity {
            let drop = entries.values.sorted { $0.lastSeen < $1.lastSeen }.prefix(entries.count - JournalStore.capacity)
            for entry in drop { entries[entry.host] = nil }
        }
    }

    /// "1.2.3.4:443" → "1.2.3.4", "[2001:db8::1]:443" → "2001:db8::1".
    static func host(of destination: String) -> String {
        if destination.hasPrefix("["), let end = destination.firstIndex(of: "]") {
            return String(destination[destination.index(after: destination.startIndex) ..< end]).lowercased()
        }
        if let colon = destination.lastIndex(of: ":"), destination.filter({ $0 == ":" }).count == 1 {
            return String(destination[..<colon]).lowercased()
        }
        return destination.lowercased()
    }

    private final class Handler: NSObject, LibboxCommandClientHandlerProtocol {
        private let onConnections: (LibboxConnections) -> Void

        init(_ onConnections: @escaping (LibboxConnections) -> Void) {
            self.onConnections = onConnections
        }

        func connected() {}
        func disconnected(_: String?) {}
        func clearLogs() {}
        func writeLogs(_: (any LibboxStringIteratorProtocol)?) {}
        func writeStatus(_: LibboxStatusMessage?) {}
        func writeGroups(_: (any LibboxOutboundGroupIteratorProtocol)?) {}
        func initializeClashMode(_: (any LibboxStringIteratorProtocol)?, currentMode _: String?) {}
        func updateClashMode(_: String?) {}

        func write(_ message: LibboxConnections?) {
            guard let message else { return }
            onConnections(message)
        }
    }
}
