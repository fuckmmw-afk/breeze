import Darwin
import Foundation

/// Talks to the root helper over its Unix socket: one JSON request, one JSON response.
enum HelperClient {
    enum Failure: LocalizedError {
        case notRunning
        case transport(String)

        var errorDescription: String? {
            switch self {
            case .notRunning: return "Помощник не установлен или не запущен"
            case let .transport(message): return message
            }
        }
    }

    static func send(_ request: HelperProtocol.Request, timeout: Int = 20) async throws -> HelperProtocol.Response {
        try await Task.detached(priority: .userInitiated) {
            try sendBlocking(request, timeout: timeout)
        }.value
    }

    private static func sendBlocking(_ request: HelperProtocol.Request, timeout: Int) throws -> HelperProtocol.Response {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.transport("socket: \(errno)") }
        defer { close(fd) }
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: timeout, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(HelperProtocol.socketPath.utf8CString)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in pathBytes.prefix(buffer.count - 1).enumerated() {
                buffer[index] = UInt8(bitPattern: byte)
            }
        }
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { throw Failure.notRunning }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let payload = try encoder.encode(request)
        try payload.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if written <= 0 { throw Failure.transport("write: \(errno)") }
                offset += written
            }
        }
        shutdown(fd, SHUT_WR)

        var data = Data()
        let size = 65536
        var chunk = [UInt8](repeating: 0, count: size)
        while true {
            let count = read(fd, &chunk, size)
            if count < 0 { throw Failure.transport("Помощник не ответил вовремя") }
            if count == 0 { break }
            data.append(chunk, count: count)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        do {
            return try decoder.decode(HelperProtocol.Response.self, from: data)
        } catch {
            throw Failure.transport("Непонятный ответ помощника")
        }
    }

    // MARK: - Install

    /// Installs (or updates) the LaunchDaemon; macOS asks for the administrator password.
    static func install() async throws {
        let app = Bundle.main.bundlePath
        let helper = app + "/Contents/MacOS/breeze-helper"
        guard FileManager.default.isExecutableFile(atPath: helper) else {
            throw Failure.transport("В приложении нет breeze-helper")
        }
        let command = "\(shellQuote(helper)) --install \(shellQuote(app)) \(getuid())"
        try await runAsAdmin(command, prompt: "Breeze устанавливает помощника, который поднимает VPN-туннель.")
        // launchd needs a moment to start it
        for _ in 0 ..< 30 {
            if let response = try? await send(.init(command: .version), timeout: 2), response.ok { return }
            try? await Task.sleep(nanoseconds: 200 * NSEC_PER_MSEC)
        }
        throw Failure.transport("Помощник установлен, но не отвечает")
    }

    static func uninstall() async throws {
        let command = "\(shellQuote(HelperProtocol.helperPath)) --uninstall"
        try await runAsAdmin(command, prompt: "Breeze удаляет своего помощника.")
    }

    private static func runAsAdmin(_ command: String, prompt: String) async throws {
        let script = "do shell script \(appleScriptQuote(command)) with prompt \(appleScriptQuote(prompt)) with administrator privileges"
        // NSAppleScript belongs on the main thread; the password sheet is SecurityAgent's, the UI just waits
        let result: String? = await MainActor.run {
            var error: NSDictionary?
            let apple = NSAppleScript(source: script)
            _ = apple?.executeAndReturnError(&error)
            guard let error else { return nil }
            let code = error[NSAppleScript.errorNumber] as? Int ?? 0
            let message = error[NSAppleScript.errorMessage] as? String ?? "ошибка"
            return code == -128 ? "Отменено" : message
        }
        if let result { throw Failure.transport(result) }
    }

    static func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func appleScriptQuote(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
