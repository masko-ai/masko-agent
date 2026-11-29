import Foundation
import Network

/// Watches network reachability. Event-driven via NWPathMonitor.
///
/// Paired states:
///   - `network::online`        / `network::cameOnline`      / `network::wentOffline`
///   - `network::isWiFi`        / `network::joinedWiFi`      / `network::leftWiFi`
///   - `network::isExpensive`   / `network::becameExpensive` / `network::becameCheap`
///   - `network::vpnActive`     / `network::vpnConnected`    / `network::vpnDisconnected`
@MainActor
final class NetworkObserver: EnvironmentObserver {
    var onInputChanged: ((String, ConditionValue) -> Void)?

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.masko.environment.network")

    private var lastOnline: Bool?
    private var lastWiFi: Bool?
    private var lastExpensive: Bool?
    private var lastVPN: Bool?

    func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in self?.handle(path: path) }
        }
        monitor.start(queue: queue)
    }

    func stop() {
        monitor.cancel()
    }

    private func handle(path: NWPath) {
        emitPaired(
            state: "network::online",
            entered: "network::cameOnline",
            exited: "network::wentOffline",
            value: path.status == .satisfied,
            last: &lastOnline
        )
        emitPaired(
            state: "network::isWiFi",
            entered: "network::joinedWiFi",
            exited: "network::leftWiFi",
            value: path.usesInterfaceType(.wifi),
            last: &lastWiFi
        )
        emitPaired(
            state: "network::isExpensive",
            entered: "network::becameExpensive",
            exited: "network::becameCheap",
            value: path.isExpensive,
            last: &lastExpensive
        )
        emitPaired(
            state: "network::vpnActive",
            entered: "network::vpnConnected",
            exited: "network::vpnDisconnected",
            value: detectVPN(),
            last: &lastVPN
        )
    }

    private func detectVPN() -> Bool {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return false }
        defer { freeifaddrs(ifaddr) }

        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            if let cname = cur.pointee.ifa_name {
                let name = String(cString: cname)
                if name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("ppp") {
                    return true
                }
            }
            p = cur.pointee.ifa_next
        }
        return false
    }
}
