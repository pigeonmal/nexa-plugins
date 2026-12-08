import Foundation
import Network

@MainActor
final class NetworkConnectivityObserver {
    static let shared = NetworkConnectivityObserver()

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "dev.nexa.music.network-monitor")
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var isConnected = false
    private(set) var isMetered = false

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isConnected = path.status == .satisfied
                self.isMetered = path.isExpensive || path.isConstrained
                guard self.isConnected else { return }
                let pending = self.waiters
                self.waiters.removeAll()
                pending.forEach { $0.resume() }
            }
        }
        monitor.start(queue: queue)
    }

    func waitUntilConnected() async {
        if isConnected { return }
        await withCheckedContinuation { waiters.append($0) }
    }
}
