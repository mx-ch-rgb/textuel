import Foundation
import Network
import TextuelKit

/// Flux d'octets bidirectionnel orienté lignes (IMAP, SMTP). Injectable pour les tests.
public protocol ByteStream: AnyObject, Sendable {
    func connect() async throws
    func write(_ data: Data) async throws
    /// Lit une ligne terminée par CRLF (ou LF). Renvoie la ligne SANS le terminateur.
    func readLine() async throws -> Data
    /// Lit exactement `count` octets.
    func read(count: Int) async throws -> Data
    func close()
}

/// Fabrique de flux (une connexion = un flux).
public typealias ByteStreamFactory = @Sendable (ServerEndpoint) -> ByteStream

/// Connexion TLS implicite via Network.framework.
/// - TLS 1.2 minimum ;
/// - validation système de la chaîne et du nom d'hôte (aucun contournement possible) ;
/// - délai d'attente sur chaque opération.
///
/// Concurrence : `connection`, `buffer` et `closed` ne sont lus ou modifiés que sous `state`
/// (verrou) ; les lectures (`readLine`, `read(count:)`) sont en plus sérialisées par `readLock`,
/// pour qu'un lecteur ne consomme jamais au milieu de la ligne d'un autre.
public final class TLSByteStream: ByteStream, @unchecked Sendable {
    private let endpoint: ServerEndpoint
    private let timeout: TimeInterval
    private let queue = DispatchQueue(label: "textuel.tls")
    private let state = NSLock()
    private let readLock = AsyncSerialLock()
    private var connection: NWConnection?
    private var buffer = Data()
    private var closed = false
    /// Taille maximale d'une ligne (protection contre un serveur hostile).
    private let maxLine = 1_048_576

    public init(endpoint: ServerEndpoint, timeout: TimeInterval = 30) {
        self.endpoint = endpoint
        self.timeout = timeout
    }

    public static let factory: ByteStreamFactory = { TLSByteStream(endpoint: $0) }

    public func connect() async throws {
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: endpoint.port)) else {
            throw TextuelError.connexionImpossible(endpoint.host)
        }
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, endpoint.host)
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = Int(timeout)
        tcp.enableKeepalive = true
        let params = NWParameters(tls: tls, tcp: tcp)
        let conn = NWConnection(host: NWEndpoint.Host(endpoint.host), port: port, using: params)
        state.withLock { self.connection = conn }
        let host = endpoint.host

        try await withTimeout(timeout, onTimeout: { [weak self] in self?.close() }) {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let resumed = ResumeOnce()
                conn.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        resumed.run { cont.resume() }
                    case .failed(let err), .waiting(let err):
                        resumed.run {
                            conn.cancel()
                            if case .tls = err { cont.resume(throwing: TextuelError.tlsRefuse("certificat invalide ou TLS non conforme pour \(host)")) }
                            else { cont.resume(throwing: TextuelError.connexionImpossible(host)) }
                        }
                    case .cancelled:
                        resumed.run { cont.resume(throwing: TextuelError.connexionPerdue) }
                    default: break
                    }
                }
                conn.start(queue: self.queue)
            }
        }
    }

    /// Connexion courante, si elle est ouverte.
    private func liveConnection() throws -> NWConnection {
        try state.withLock {
            guard let conn = connection, !closed else { throw TextuelError.connexionPerdue }
            return conn
        }
    }

    public func write(_ data: Data) async throws {
        let conn = try liveConnection()
        try await withTimeout(timeout, onTimeout: { [weak self] in self?.close() }) {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                conn.send(content: data, completion: .contentProcessed { err in
                    if err != nil { cont.resume(throwing: TextuelError.connexionPerdue) } else { cont.resume() }
                })
            }
        }
    }

    public func readLine() async throws -> Data {
        try await readLock.withLock {
            while true {
                let line: Data? = try state.withLock {
                    if let nl = buffer.firstIndex(of: 10) {
                        var line = buffer[buffer.startIndex..<nl]
                        if line.last == 13 { line = line.dropLast() }
                        buffer = Data(buffer[(nl + 1)...])
                        return Data(line)
                    }
                    if buffer.count > maxLine { throw TextuelError.reponseServeurInvalide("ligne trop longue") }
                    return nil
                }
                if let line { return line }
                try await fill()
            }
        }
    }

    public func read(count: Int) async throws -> Data {
        try await readLock.withLock {
            while state.withLock({ buffer.count < count }) { try await fill() }
            return state.withLock {
                let out = Data(buffer.prefix(count))
                buffer = Data(buffer.dropFirst(count))
                return out
            }
        }
    }

    /// Appelé uniquement sous `readLock`.
    private func fill() async throws {
        let conn = try liveConnection()
        let chunk: Data = try await withTimeout(timeout, onTimeout: { [weak self] in self?.close() }) {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
                conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                    if let data, !data.isEmpty { cont.resume(returning: data) }
                    else if error != nil || isComplete { cont.resume(throwing: TextuelError.connexionPerdue) }
                    else { cont.resume(returning: Data()) }
                }
            }
        }
        state.withLock { buffer.append(chunk) }
    }

    public func close() {
        let conn: NWConnection? = state.withLock {
            closed = true
            return connection
        }
        conn?.cancel()
    }
}

final class ResumeOnce: @unchecked Sendable {
    private var done = false
    private let lock = NSLock()
    func run(_ body: () -> Void) {
        lock.lock()
        let first = !done
        done = true
        lock.unlock()
        if first { body() }
    }
}

/// Exécute une opération avec délai maximal.
/// `onTimeout` doit débloquer l'opération en cours (ex. fermer la connexion), sinon le groupe attendrait.
func withTimeout<T: Sendable>(_ seconds: TimeInterval, onTimeout: @escaping @Sendable () -> Void = {},
                              _ op: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await op() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            onTimeout()
            throw TextuelError.delaiDepasse
        }
        guard let result = try await group.next() else { throw TextuelError.delaiDepasse }
        group.cancelAll()
        return result
    }
}
