import Foundation

/// REST client for the running core's Clash API on localhost: groups, switching, mode, connections.
final class ClashAPI: @unchecked Sendable {
    struct Group: Equatable {
        var tag: String
        var type: String
        var now: String
        var all: [String]
    }

    struct Connection: Decodable {
        struct Metadata: Decodable {
            var network: String?
            var destinationIP: String?
            var destinationPort: String?
            var host: String?
            var processPath: String?
        }

        var id: String
        var metadata: Metadata
        var upload: Int64?
        var download: Int64?
        var chains: [String]?
        var rule: String?
    }

    struct Snapshot: Decodable {
        var downloadTotal: Int64
        var uploadTotal: Int64
        var connections: [Connection]?
    }

    let port: Int
    let secret: String
    private let session: URLSession

    init(port: Int, secret: String) {
        self.port = port
        self.secret = secret
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForRequest = 4
        session = URLSession(configuration: configuration)
    }

    private func request(_ path: String, method: String = "GET", body: [String: Any]? = nil) -> URLRequest {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        request.httpMethod = method
        if !secret.isEmpty {
            request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    static func escape(_ text: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    func reachable() async -> Bool {
        var request = request("/")
        request.timeoutInterval = 1
        guard let (_, response) = try? await session.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    func group(_ tag: String) async -> Group? {
        guard let (data, response) = try? await session.data(for: request("/proxies/\(Self.escape(tag))")),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return Group(
            tag: tag,
            type: json["type"] as? String ?? "",
            now: json["now"] as? String ?? "",
            all: json["all"] as? [String] ?? []
        )
    }

    /// Last measured delay of every proxy (0 = never tested).
    func delays() async -> [String: Int] {
        guard let (data, _) = try? await session.data(for: request("/proxies")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let proxies = json["proxies"] as? [String: [String: Any]]
        else { return [:] }
        var result: [String: Int] = [:]
        for (name, proxy) in proxies {
            if let history = proxy["history"] as? [[String: Any]], let last = history.last,
               let delay = (last["delay"] as? NSNumber)?.intValue, delay > 0
            {
                result[name] = delay
            }
        }
        return result
    }

    @discardableResult
    func select(group: String, name: String) async -> Bool {
        let request = request("/proxies/\(Self.escape(group))", method: "PUT", body: ["name": name])
        guard let (_, response) = try? await session.data(for: request) else { return false }
        return ((response as? HTTPURLResponse)?.statusCode ?? 500) < 300
    }

    @discardableResult
    func setMode(_ mode: String) async -> Bool {
        let request = request("/configs", method: "PATCH", body: ["mode": mode])
        guard let (_, response) = try? await session.data(for: request) else { return false }
        return ((response as? HTTPURLResponse)?.statusCode ?? 500) < 300
    }

    /// Makes a urltest group re-test its members now.
    func testGroup(_ tag: String, url: String, timeoutMs: Int) async {
        let path = "/group/\(Self.escape(tag))/delay?timeout=\(timeoutMs)&url=\(Self.escape(url))"
        _ = try? await session.data(for: request(path))
    }

    func snapshot() async -> Snapshot? {
        guard let (data, response) = try? await session.data(for: request("/connections")),
              (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        return try? JSONDecoder().decode(Snapshot.self, from: data)
    }

    func closeAllConnections() async {
        _ = try? await session.data(for: request("/connections", method: "DELETE"))
    }

    func invalidate() {
        session.invalidateAndCancel()
    }
}
