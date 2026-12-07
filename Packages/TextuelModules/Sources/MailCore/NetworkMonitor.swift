import Foundation
import Network

/// Surveille la connectivité : la file d'envoi reprend dès le retour du réseau.
public final class NetworkMonitor: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "textuel.network")
    public private(set) var isOnline = true

    public init() {}

    public func start(onChange: @escaping @Sendable (Bool) -> Void) {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            self?.isOnline = online
            onChange(online)
        }
        monitor.start(queue: queue)
    }

    public func stop() { monitor.cancel() }
}
