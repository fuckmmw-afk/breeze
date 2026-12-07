import Darwin
import Foundation
import SystemConfiguration

// Root helper of Breeze for macOS. Installed once (admin password) as a LaunchDaemon;
// runs the bundled sing-box with a TUN inbound on request of the user who installed it.
//
//   breeze-helper --install <Breeze.app> <uid>   (as root, from the app via osascript)
//   breeze-helper --uninstall                    (as root)
//   breeze-helper --daemon <uid>                 (launchd)

setvbuf(stdout, nil, _IOLBF, 0)

func log(_ message: String) {
    let stamp = ISO8601DateFormatter().string(from: Date())
    FileHandle.standardError.write("\(stamp) \(message)\n".data(using: .utf8)!)
}

@discardableResult
func run(_ path: String, _ arguments: [String]) -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    do {
        try process.run()
    } catch {
        return (-1, error.localizedDescription)
    }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
}

// MARK: - Install / uninstall

func install(app: String, uid: String) -> Int32 {
    guard getuid() == 0 else {
        print("must run as root")
        return 1
    }
    let fm = FileManager.default
    let helperSource = app + "/Contents/MacOS/breeze-helper"
    let coreSource = app + "/Contents/Resources/sing-box"
    let rulesSource = app + "/Contents/Resources/rules"
    for path in [helperSource, coreSource] where !fm.fileExists(atPath: path) {
        print("missing \(path)")
        return 1
    }
    run("/bin/launchctl", ["bootout", "system/\(HelperProtocol.label)"])
    for dir in [HelperProtocol.toolsDirectory, HelperProtocol.dataDirectory, HelperProtocol.workDirectory] {
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
    }
    func copy(_ source: String, _ destination: String, mode: Int) -> Bool {
        try? fm.removeItem(atPath: destination)
        do {
            try fm.copyItem(atPath: source, toPath: destination)
        } catch {
            print("copy \(source): \(error.localizedDescription)")
            return false
        }
        run("/usr/sbin/chown", ["-R", "root:wheel", destination])
        run("/bin/chmod", ["-R", String(mode, radix: 8), destination])
        run("/usr/bin/xattr", ["-cr", destination])
        return true
    }
    guard copy(helperSource, HelperProtocol.helperPath, mode: 0o755),
          copy(coreSource, HelperProtocol.coreBinaryPath, mode: 0o755)
    else { return 1 }
    if fm.fileExists(atPath: rulesSource) {
        _ = copy(rulesSource, HelperProtocol.rulesDirectory, mode: 0o755)
        // files readable, directory traversable
        run("/bin/chmod", ["644"] + ((try? fm.contentsOfDirectory(atPath: HelperProtocol.rulesDirectory)) ?? []).map { HelperProtocol.rulesDirectory + "/" + $0 })
    }
    let plist: [String: Any] = [
        "Label": HelperProtocol.label,
        "ProgramArguments": [HelperProtocol.helperPath, "--daemon", uid],
        "RunAtLoad": true,
        "KeepAlive": true,
        "StandardErrorPath": HelperProtocol.dataDirectory + "/helper.log",
    ]
    do {
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: URL(fileURLWithPath: HelperProtocol.plistPath))
    } catch {
        print("plist: \(error.localizedDescription)")
        return 1
    }
    run("/usr/sbin/chown", ["root:wheel", HelperProtocol.plistPath])
    run("/bin/chmod", ["644", HelperProtocol.plistPath])
    let result = run("/bin/launchctl", ["bootstrap", "system", HelperProtocol.plistPath])
    if result.status != 0 {
        // already loaded under an older definition: kickstart it instead
        let kick = run("/bin/launchctl", ["kickstart", "-k", "system/\(HelperProtocol.label)"])
        if kick.status != 0 {
            print("launchctl: \(result.output) \(kick.output)")
            return 1
        }
    }
    print("installed")
    return 0
}

func uninstall() -> Int32 {
    guard getuid() == 0 else {
        print("must run as root")
        return 1
    }
    run("/bin/launchctl", ["bootout", "system/\(HelperProtocol.label)"])
    DNSTakeover.restore()
    let fm = FileManager.default
    for path in [HelperProtocol.plistPath, HelperProtocol.helperPath, HelperProtocol.coreBinaryPath, HelperProtocol.dataDirectory, HelperProtocol.socketPath] {
        try? fm.removeItem(atPath: path)
    }
    print("uninstalled")
    return 0
}

// MARK: - System DNS

/// While the tunnel runs, every network service resolves through 172.19.0.2 (inside the TUN),
/// otherwise the system keeps asking the router directly over the LAN route and gets poisoned answers.
enum DNSTakeover {
    private static let networksetup = "/usr/sbin/networksetup"

    static func services() -> [String] {
        let output = run(networksetup, ["-listallnetworkservices"]).output
        return output.split(separator: "\n").dropFirst().map(String.init).filter { !$0.hasPrefix("*") && !$0.isEmpty }
    }

    static func apply() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: HelperProtocol.dnsBackupPath) {
            var backup: [String: [String]] = [:]
            for service in services() {
                let output = run(networksetup, ["-getdnsservers", service]).output
                let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                let servers = lines.filter { !$0.isEmpty && !$0.contains(" ") }
                backup[service] = servers.isEmpty ? ["Empty"] : servers
            }
            if let data = try? JSONEncoder().encode(backup) {
                try? data.write(to: URL(fileURLWithPath: HelperProtocol.dnsBackupPath))
            }
        }
        for service in services() {
            run(networksetup, ["-setdnsservers", service, HelperProtocol.tunDNS])
        }
        flush()
    }

    static func restore() {
        guard let data = FileManager.default.contents(atPath: HelperProtocol.dnsBackupPath),
              let backup = try? JSONDecoder().decode([String: [String]].self, from: data)
        else { return }
        for (service, servers) in backup {
            run(networksetup, ["-setdnsservers", service] + servers.filter { $0 != HelperProtocol.tunDNS }.ifEmpty(["Empty"]))
        }
        try? FileManager.default.removeItem(atPath: HelperProtocol.dnsBackupPath)
        flush()
    }

    static func flush() {
        run("/usr/bin/dscacheutil", ["-flushcache"])
        run("/usr/bin/killall", ["-HUP", "mDNSResponder"])
    }

    /// DNS servers the network actually gave us (DHCP), ignoring our own takeover address.
    static func upstreamServers() -> [String] {
        guard let store = SCDynamicStoreCreate(nil, "breeze-helper" as CFString, nil, nil) else { return [] }
        func servers(_ key: String) -> [String] {
            let value = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any]
            return (value?["ServerAddresses"] as? [String] ?? []).filter { $0 != HelperProtocol.tunDNS }
        }
        var result: [String] = []
        if let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
           let primary = global["PrimaryService"] as? String
        {
            result = servers("State:/Network/Service/\(primary)/DNS")
        }
        if result.isEmpty {
            result = servers("State:/Network/Global/DNS")
        }
        // IPv4 first: the tunnel runs IPv4-only by default
        return result.filter { $0.contains(".") } + result.filter { !$0.contains(".") }
    }
}

extension Array {
    func ifEmpty(_ fallback: [Element]) -> [Element] { isEmpty ? fallback : self }
}

// MARK: - Config hardening

/// The config comes from an unprivileged process but runs as root: drop everything that
/// would let it write files or listen beyond loopback.
func sanitize(_ text: String, takeOverDNS: Bool) throws -> Data {
    guard var root = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
        throw NSError(domain: "breeze", code: 1, userInfo: [NSLocalizedDescriptionKey: "config is not an object"])
    }
    if var log = root["log"] as? [String: Any] {
        log.removeValue(forKey: "output")
        root["log"] = log
    }
    root.removeValue(forKey: "certificate")
    if var experimental = root["experimental"] as? [String: Any] {
        experimental.removeValue(forKey: "cache_file")
        if var api = experimental["clash_api"] as? [String: Any] {
            for key in ["external_ui", "external_ui_download_url", "external_ui_download_detour"] {
                api.removeValue(forKey: key)
            }
            if let controller = api["external_controller"] as? String, let port = controller.split(separator: ":").last {
                api["external_controller"] = "127.0.0.1:\(port)"
            }
            experimental["clash_api"] = api
        }
        experimental.removeValue(forKey: "v2ray_api")
        root["experimental"] = experimental
    }
    if let inbounds = root["inbounds"] as? [[String: Any]] {
        root["inbounds"] = inbounds.compactMap { inbound -> [String: Any]? in
            guard let type = inbound["type"] as? String, ["tun", "mixed", "socks", "http"].contains(type) else { return nil }
            var inbound = inbound
            if type != "tun" { inbound["listen"] = "127.0.0.1" }
            return inbound
        }
    }
    if var route = root["route"] as? [String: Any], let sets = route["rule_set"] as? [[String: Any]] {
        route["rule_set"] = sets.filter { set in
            guard (set["type"] as? String) == "local" else { return true }
            let path = (set["path"] as? String).map { ($0 as NSString).standardizingPath } ?? ""
            return path.hasPrefix(HelperProtocol.rulesDirectory + "/")
        }
        root["route"] = route
    }
    if takeOverDNS, var dns = root["dns"] as? [String: Any], var servers = dns["servers"] as? [[String: Any]] {
        // with the system DNS pointed into the tunnel, a "local" server would ask itself
        let upstream = DNSTakeover.upstreamServers().first ?? "77.88.8.8"
        for index in servers.indices where (servers[index]["type"] as? String) == "local" {
            let tag = servers[index]["tag"] as? String ?? "dns-direct"
            servers[index] = ["type": "udp", "tag": tag, "server": upstream]
        }
        dns["servers"] = servers
        root["dns"] = dns
    }
    return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted])
}

// MARK: - Core process

final class Core {
    private let queue = DispatchQueue(label: "breeze.core")
    private var process: Process?
    private var since: Date?
    private var lastExit: Int32?
    private var stopping = false
    private var dnsTaken = false

    func handle(_ request: HelperProtocol.Request) -> HelperProtocol.Response {
        queue.sync {
            switch request.command {
            case .version:
                return HelperProtocol.Response(ok: true, version: HelperProtocol.version)
            case .status:
                return status(withLog: false)
            case .log:
                return status(withLog: true)
            case .stop:
                stopLocked()
                return status(withLog: false)
            case .start:
                guard let config = request.config else {
                    return HelperProtocol.Response(ok: false, error: "no config")
                }
                return startLocked(config: config, takeOverDNS: request.takeOverDNS ?? true)
            }
        }
    }

    private func status(withLog: Bool) -> HelperProtocol.Response {
        let running = process?.isRunning ?? false
        return HelperProtocol.Response(
            ok: true,
            version: HelperProtocol.version,
            running: running,
            pid: running ? process?.processIdentifier : nil,
            since: running ? since : nil,
            lastExit: lastExit,
            log: withLog ? Self.logTail(16000) : nil
        )
    }

    static func logTail(_ limit: Int) -> String {
        guard let handle = FileHandle(forReadingAtPath: HelperProtocol.logPath) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > UInt64(limit) ? size - UInt64(limit) : 0
        try? handle.seek(toOffset: start)
        let data = (try? handle.readToEnd()) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    private func startLocked(config: String, takeOverDNS: Bool) -> HelperProtocol.Response {
        stopLocked()
        let data: Data
        do {
            data = try sanitize(config, takeOverDNS: takeOverDNS)
        } catch {
            return HelperProtocol.Response(ok: false, error: "Конфиг не разобран: \(error.localizedDescription)")
        }
        let fm = FileManager.default
        try? fm.createDirectory(atPath: HelperProtocol.workDirectory, withIntermediateDirectories: true)
        fm.createFile(atPath: HelperProtocol.configPath, contents: data, attributes: [.posixPermissions: 0o600])
        fm.createFile(atPath: HelperProtocol.logPath, contents: nil, attributes: [.posixPermissions: 0o644])
        guard let logHandle = FileHandle(forWritingAtPath: HelperProtocol.logPath) else {
            return HelperProtocol.Response(ok: false, error: "не открыть \(HelperProtocol.logPath)")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: HelperProtocol.coreBinaryPath)
        process.arguments = ["run", "-c", HelperProtocol.configPath, "-D", HelperProtocol.workDirectory, "--disable-color"]
        process.currentDirectoryURL = URL(fileURLWithPath: HelperProtocol.workDirectory)
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": "/var/root"]
        process.standardOutput = logHandle
        process.standardError = logHandle
        process.terminationHandler = { [weak self] finished in
            guard let self else { return }
            self.queue.async {
                guard self.process === finished else { return }
                self.lastExit = finished.terminationStatus
                self.process = nil
                self.since = nil
                if !self.stopping {
                    log("core exited by itself: \(finished.terminationStatus)")
                    self.releaseDNS()
                }
            }
        }
        stopping = false
        do {
            try process.run()
        } catch {
            return HelperProtocol.Response(ok: false, error: "sing-box не запустился: \(error.localizedDescription)")
        }
        self.process = process
        since = Date()
        log("core started, pid \(process.processIdentifier)")
        // a bad config or a busy port makes sing-box quit within a second or two
        for _ in 0 ..< 25 {
            usleep(100_000)
            if !process.isRunning { break }
        }
        if !process.isRunning {
            process.waitUntilExit()
            self.process = nil
            since = nil
            lastExit = process.terminationStatus
            let tail = Self.logTail(3000).trimmingCharacters(in: .whitespacesAndNewlines)
            return HelperProtocol.Response(ok: false, error: tail.isEmpty ? "sing-box завершился (код \(process.terminationStatus))" : tail, running: false)
        }
        if takeOverDNS {
            DNSTakeover.apply()
            dnsTaken = true
        }
        return status(withLog: false)
    }

    private func releaseDNS() {
        if dnsTaken || FileManager.default.fileExists(atPath: HelperProtocol.dnsBackupPath) {
            DNSTakeover.restore()
            dnsTaken = false
        }
    }

    private func stopLocked() {
        releaseDNS()
        guard let process else { return }
        stopping = true
        if process.isRunning {
            process.terminate()
            for _ in 0 ..< 50 where process.isRunning {
                usleep(100_000)
            }
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
            }
        }
        lastExit = process.terminationStatus
        self.process = nil
        since = nil
        log("core stopped")
    }

    func shutdown() {
        queue.sync { stopLocked() }
    }
}

// MARK: - Socket server

func serve(allowedUID: uid_t) -> Never {
    // crash recovery: an earlier run may have left the system DNS pointed at the tunnel
    DNSTakeover.restore()
    let core = Core()

    signal(SIGTERM, SIG_IGN)
    signal(SIGINT, SIG_IGN)
    signal(SIGPIPE, SIG_IGN)
    var sources: [DispatchSourceSignal] = []
    for sig in [SIGTERM, SIGINT] {
        let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
        source.setEventHandler {
            core.shutdown()
            unlink(HelperProtocol.socketPath)
            exit(0)
        }
        source.resume()
        sources.append(source)
    }

    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else {
        log("socket: \(errno)")
        exit(1)
    }
    unlink(HelperProtocol.socketPath)
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(HelperProtocol.socketPath.utf8CString)
    withUnsafeMutableBytes(of: &address.sun_path) { buffer in
        for (index, byte) in pathBytes.prefix(buffer.count - 1).enumerated() {
            buffer[index] = UInt8(bitPattern: byte)
        }
    }
    let bound = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard bound == 0 else {
        log("bind: \(errno)")
        exit(1)
    }
    chmod(HelperProtocol.socketPath, 0o666)
    listen(fd, 16)
    log("helper v\(HelperProtocol.version) listening, uid \(allowedUID)")

    while true {
        let client = accept(fd, nil, nil)
        if client < 0 { continue }
        DispatchQueue.global().async {
            defer { close(client) }
            var uid: uid_t = 0, gid: gid_t = 0
            guard getpeereid(client, &uid, &gid) == 0, uid == allowedUID || uid == 0 else {
                respond(client, HelperProtocol.Response(ok: false, error: "not allowed"))
                return
            }
            var timeout = timeval(tv_sec: 10, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            var data = Data()
            let size = 65536
            var buffer = [UInt8](repeating: 0, count: size)
            while data.count < 32 * 1024 * 1024 {
                let count = read(client, &buffer, size)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            guard let request = try? decoder.decode(HelperProtocol.Request.self, from: data) else {
                respond(client, HelperProtocol.Response(ok: false, error: "bad request"))
                return
            }
            respond(client, core.handle(request))
        }
    }
}

func respond(_ fd: Int32, _ response: HelperProtocol.Response) {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .secondsSince1970
    guard let data = try? encoder.encode(response) else { return }
    data.withUnsafeBytes { buffer in
        var offset = 0
        while offset < buffer.count {
            let written = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
            if written <= 0 { break }
            offset += written
        }
    }
}

// MARK: - Entry

let arguments = CommandLine.arguments
switch arguments.dropFirst().first {
case "--install" where arguments.count >= 4:
    exit(install(app: arguments[2], uid: arguments[3]))
case "--uninstall":
    exit(uninstall())
case "--daemon" where arguments.count >= 3:
    guard let uid = UInt32(arguments[2]) else { exit(2) }
    serve(allowedUID: uid)
case "--version":
    print(HelperProtocol.version)
    exit(0)
default:
    print("usage: breeze-helper --install <app> <uid> | --uninstall | --daemon <uid>")
    exit(2)
}
