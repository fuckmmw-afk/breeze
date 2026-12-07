import Foundation
import Libbox
import Network

/// Real "GET through the proxy" latency test while the VPN is off: spins up a
/// throwaway sing-box instance inside the app (no TUN, only outbounds and the
/// Clash API on localhost) and asks it for /proxies/{name}/delay.
public enum ProxyLatencyTester {
    public static func test(
        servers: [ServerNode],
        url: String,
        timeoutMs: Int,
        concurrency: Int = 32,
        onResult: @escaping @Sendable (String, Int) async -> Void
    ) async throws {
        guard !servers.isEmpty else { return }
        if let error = LibboxBootstrap.setup() {
            throw error
        }
        let port = Int.random(in: 41000 ... 48999)
        let config = testerConfig(servers: servers, port: port)
        var error: NSError?
        let platform = AppPlatformInterface()
        guard let service = LibboxNewService(config, platform, &error) else {
            throw BreezeError("Не удалось запустить тест: \(error?.localizedDescription ?? "?")")
        }
        try service.start()
        defer {
            try? service.close()
            platform.close()
        }
        // let the controller start listening
        try? await Task.sleep(nanoseconds: 150 * NSEC_PER_MSEC)

        let controller = ClashDelay(port: port, secret: nil, concurrency: concurrency, timeoutMs: timeoutMs)
        defer { controller.invalidate() }
        await Concurrent.forEach(servers.map(\.name), limit: concurrency) { name in
            await controller.delay(name: name, url: url) ?? -1
        } onResult: { name, value in
            await onResult(name, value)
        }
    }

    static func testerConfig(servers: [ServerNode], port: Int) -> String {
        LatencyTesterConfig.build(servers: servers, port: port)
    }
}

/// Minimal platform bridge for running sing-box inside the app process (no TUN).
final class AppPlatformInterface: NSObject, LibboxPlatformInterfaceProtocol {
    private var monitor: NWPathMonitor?

    func close() {
        monitor?.cancel()
        monitor = nil
    }

    func openTun(_: LibboxTunOptionsProtocol?, ret0_: UnsafeMutablePointer<Int32>?) throws {
        throw NSError(domain: "tun is not available in the app", code: 0)
    }

    func usePlatformAutoDetectControl() -> Bool {
        false
    }

    func autoDetectControl(_: Int32) throws {}

    func findConnectionOwner(_: Int32, sourceAddress _: String?, sourcePort _: Int32, destinationAddress _: String?, destinationPort _: Int32, ret0_ _: UnsafeMutablePointer<Int32>?) throws {
        throw NSError(domain: "not implemented", code: 0)
    }

    func packageName(byUid _: Int32, error _: NSErrorPointer) -> String {
        ""
    }

    func uid(byPackageName _: String?, ret0_ _: UnsafeMutablePointer<Int32>?) throws {
        throw NSError(domain: "not implemented", code: 0)
    }

    func useProcFS() -> Bool {
        false
    }

    func writeLog(_: String?) {}

    func startDefaultInterfaceMonitor(_ listener: LibboxInterfaceUpdateListenerProtocol?) throws {
        guard let listener else { return }
        let monitor = NWPathMonitor()
        self.monitor = monitor
        let semaphore = DispatchSemaphore(value: 0)
        monitor.pathUpdateHandler = { path in
            Self.update(listener, path)
            semaphore.signal()
            monitor.pathUpdateHandler = { path in
                Self.update(listener, path)
            }
        }
        monitor.start(queue: DispatchQueue.global())
        _ = semaphore.wait(timeout: .now() + 2)
    }

    private static func update(_ listener: LibboxInterfaceUpdateListenerProtocol, _ path: NWPath) {
        if path.status == .unsatisfied || path.availableInterfaces.isEmpty {
            listener.updateDefaultInterface("", interfaceIndex: -1, isExpensive: false, isConstrained: false)
        } else {
            let interface = path.availableInterfaces[0]
            listener.updateDefaultInterface(interface.name, interfaceIndex: Int32(interface.index), isExpensive: path.isExpensive, isConstrained: path.isConstrained)
        }
    }

    func closeDefaultInterfaceMonitor(_: LibboxInterfaceUpdateListenerProtocol?) throws {
        close()
    }

    func getInterfaces() throws -> LibboxNetworkInterfaceIteratorProtocol {
        var interfaces: [LibboxNetworkInterface] = []
        if let path = monitor?.currentPath, path.status != .unsatisfied {
            for item in path.availableInterfaces {
                let interface = LibboxNetworkInterface()
                interface.name = item.name
                interface.index = Int32(item.index)
                switch item.type {
                case .wifi: interface.type = LibboxInterfaceTypeWIFI
                case .cellular: interface.type = LibboxInterfaceTypeCellular
                case .wiredEthernet: interface.type = LibboxInterfaceTypeEthernet
                default: interface.type = LibboxInterfaceTypeOther
                }
                interfaces.append(interface)
            }
        }
        return InterfaceArray(interfaces)
    }

    private final class InterfaceArray: NSObject, LibboxNetworkInterfaceIteratorProtocol {
        private var iterator: IndexingIterator<[LibboxNetworkInterface]>
        private var nextValue: LibboxNetworkInterface?

        init(_ array: [LibboxNetworkInterface]) {
            iterator = array.makeIterator()
        }

        func hasNext() -> Bool {
            nextValue = iterator.next()
            return nextValue != nil
        }

        func next() -> LibboxNetworkInterface? {
            nextValue
        }
    }

    func underNetworkExtension() -> Bool {
        false
    }

    func includeAllNetworks() -> Bool {
        false
    }

    func clearDNSCache() {}

    func readWIFIState() -> LibboxWIFIState? {
        nil
    }

    func send(_: LibboxNotification?) throws {}

    func localDNSTransport() -> (any LibboxLocalDNSTransportProtocol)? {
        nil
    }

    func systemCertificates() -> (any LibboxStringIteratorProtocol)? {
        nil
    }
}
