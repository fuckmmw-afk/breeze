import Foundation

/// Wire format between the app and the root helper (a LaunchDaemon that owns the sing-box core,
/// because a TUN interface on macOS needs root and NetworkExtension needs an Apple Developer ID).
enum HelperProtocol {
    /// Bump whenever the helper or the bundled sing-box changes: the app reinstalls on mismatch.
    static let version = 1

    static let label = "space.fuckmmw.breeze.helper"
    static let socketPath = "/var/run/space.fuckmmw.breeze.sock"
    static let toolsDirectory = "/Library/PrivilegedHelperTools"
    static let helperPath = toolsDirectory + "/space.fuckmmw.breeze.helper"
    static let coreBinaryPath = toolsDirectory + "/space.fuckmmw.breeze.sing-box"
    static let plistPath = "/Library/LaunchDaemons/space.fuckmmw.breeze.helper.plist"
    static let dataDirectory = "/Library/Application Support/Breeze"
    static let rulesDirectory = dataDirectory + "/rules"
    static let workDirectory = dataDirectory + "/work"
    static let configPath = dataDirectory + "/config.json"
    static let logPath = dataDirectory + "/core.log"
    static let dnsBackupPath = dataDirectory + "/dns-backup.json"
    /// Peer address of the TUN subnet 172.19.0.1/30: DNS sent here goes into the tunnel and is hijacked.
    static let tunDNS = "172.19.0.2"

    struct Request: Codable {
        enum Command: String, Codable {
            case version, status, start, stop, log
        }

        var command: Command
        var config: String?
        /// Point every network service's DNS at the tunnel while it runs.
        var takeOverDNS: Bool?
    }

    struct Response: Codable {
        var ok: Bool
        var error: String?
        var version: Int?
        var running: Bool?
        var pid: Int32?
        var since: Date?
        var lastExit: Int32?
        var log: String?
    }
}
