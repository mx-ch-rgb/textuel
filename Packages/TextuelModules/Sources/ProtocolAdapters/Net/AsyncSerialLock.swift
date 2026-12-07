import Foundation

/// Verrou asynchrone FIFO, non réentrant.
///
/// Les acteurs Swift sont réentrants à chaque `await` : sans ce verrou, deux commandes
/// IMAP pouvaient s'entrelacer sur une même connexion (écriture de B avant la lecture
/// de la réponse de A), ce qui corrompait le tampon du flux.
/// Le verrou est tenu sur toute la séquence écriture + lecture de la réponse.
///
/// Non réentrant : une section protégée ne doit pas réacquérir le même verrou.
final class AsyncSerialLock: @unchecked Sendable {
    private let lock = NSLock()
    private var held = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init() {}

    func acquire() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let acquired: Bool = lock.withLock {
                if held { waiters.append(cont); return false }
                held = true
                return true
            }
            if acquired { cont.resume() }
            // Sinon, la propriété du verrou sera transmise par `release()`.
        }
    }

    func release() {
        let next: CheckedContinuation<Void, Never>? = lock.withLock {
            if waiters.isEmpty { held = false; return nil }
            return waiters.removeFirst()
        }
        next?.resume()
    }

    /// Exécute `body` en exclusion mutuelle, dans l'isolement de l'appelant.
    func withLock<T>(isolation: isolated (any Actor)? = #isolation,
                     _ body: () async throws -> T) async rethrows -> T {
        await acquire()
        defer { release() }
        return try await body()
    }
}
