import Foundation

/// Config of a throwaway sing-box used only for latency probes: outbounds and the Clash API, no inbounds.
public enum LatencyTesterConfig {
    public static func build(servers: [ServerNode], port: Int, secret: String? = nil) -> String {
        var outbounds: [JSONValue] = servers.map { server in
            var outbound = server.outbound
            outbound["tag"] = .string(server.name)
            return .object(outbound)
        }
        outbounds.append(["type": "direct", "tag": "direct"])
        var api: [String: JSONValue] = ["external_controller": .string("127.0.0.1:\(port)")]
        if let secret { api["secret"] = .string(secret) }
        let config: JSONValue = [
            "log": ["level": "error"],
            "dns": [
                "servers": [["type": "local", "tag": "local"]],
            ],
            "outbounds": .array(outbounds),
            "route": [
                "final": "direct",
                "default_domain_resolver": ["server": "local"],
            ],
            "experimental": [
                "clash_api": .object(api),
            ],
        ]
        return JSONOutput.string(config)
    }
}

/// `GET /proxies/{name}/delay` against a sing-box Clash API on localhost: the in-app
/// tester's or the running tunnel's.
public final class ClashDelay: @unchecked Sendable {
    private let port: Int
    private let secret: String?
    private let timeoutMs: Int
    private let session: URLSession

    public init(port: Int, secret: String?, concurrency: Int, timeoutMs: Int) {
        self.port = port
        self.secret = secret
        self.timeoutMs = timeoutMs
        session = URLSession(configuration: {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.connectionProxyDictionary = [:]
            configuration.timeoutIntervalForRequest = Double(timeoutMs) / 1000 + 3
            configuration.httpMaximumConnectionsPerHost = max(concurrency, 1)
            return configuration
        }())
    }

    public func invalidate() {
        session.invalidateAndCancel()
    }

    private func request(_ path: String) -> URLRequest? {
        guard let url = URL(string: "http://127.0.0.1:\(port)\(path)") else { return nil }
        var request = URLRequest(url: url)
        if let secret, !secret.isEmpty {
            request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    /// Whether the API answers at all (tunnels started with an older config have none).
    public func reachable() async -> Bool {
        guard var request = request("/") else { return false }
        request.timeoutInterval = 1.5
        guard let (_, response) = try? await session.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    /// Delay in ms, -1 when the server failed, nil when the API itself is unreachable.
    public func delay(name: String, url: String) async -> Int? {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        guard let escapedName = name.addingPercentEncoding(withAllowedCharacters: allowed),
              let escapedURL = url.addingPercentEncoding(withAllowedCharacters: allowed),
              let request = request("/proxies/\(escapedName)/delay?timeout=\(min(timeoutMs, 30000))&url=\(escapedURL)")
        else { return -1 }
        do {
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let delay = (json["delay"] as? NSNumber)?.intValue
            else { return -1 }
            return delay
        } catch let error as URLError where error.code == .cannotConnectToHost || error.code == .networkConnectionLost {
            return nil
        } catch {
            return -1
        }
    }
}

public enum Concurrent {
    /// Runs `work` over `items` keeping `limit` jobs in flight: a slow item never holds up
    /// the rest, and every result is reported the moment it is ready.
    public static func forEach<T: Sendable, R: Sendable>(
        _ items: [T],
        limit: Int,
        work: @escaping @Sendable (T) async -> R,
        onResult: (T, R) async -> Void
    ) async {
        await withTaskGroup(of: (T, R).self) { group in
            var iterator = items.makeIterator()
            for _ in 0 ..< max(limit, 1) {
                guard let item = iterator.next() else { break }
                group.addTask { (item, await work(item)) }
            }
            while let (item, result) = await group.next() {
                await onResult(item, result)
                if Task.isCancelled { continue }
                if let next = iterator.next() {
                    group.addTask { (next, await work(next)) }
                }
            }
        }
    }
}

