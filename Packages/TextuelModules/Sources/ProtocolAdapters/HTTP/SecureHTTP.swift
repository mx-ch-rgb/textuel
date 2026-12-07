import Foundation
import TextuelKit

/// Sessions HTTP durcies : éphémères, sans cookie, sans cache, TLS ≥ 1.2,
/// validation des certificats par le système (aucun délégué ne l'assouplit).
public enum SecureHTTP {
    public static func configuration(timeout: TimeInterval = 30) -> URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieAcceptPolicy = .never
        c.httpShouldSetCookies = false
        c.httpCookieStorage = nil
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        c.urlCredentialStorage = nil
        c.tlsMinimumSupportedProtocolVersion = .TLSv12
        c.timeoutIntervalForRequest = timeout
        c.timeoutIntervalForResource = timeout * 4
        c.waitsForConnectivity = false
        c.httpAdditionalHeaders = ["User-Agent": "Textuel"]
        return c
    }

    public static func session(timeout: TimeInterval = 30) -> URLSession {
        URLSession(configuration: configuration(timeout: timeout))
    }
}

/// Client JSON commun (JMAP, Graph, OAuth) avec gestion des quotas.
public struct HTTPClient: Sendable {
    public let session: URLSession
    public init(session: URLSession = SecureHTTP.session()) { self.session = session }

    public func send(_ request: URLRequest, retryOnThrottle: Bool = true) async throws -> (Data, HTTPURLResponse) {
        guard let scheme = request.url?.scheme?.lowercased(), scheme == "https" else {
            throw TextuelError.contenuRefuse("seules les connexions HTTPS sont autorisées")
        }
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch let e as URLError {
            switch e.code {
            case .timedOut: throw TextuelError.delaiDepasse
            case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
                 .serverCertificateHasUnknownRoot, .secureConnectionFailed, .clientCertificateRejected:
                throw TextuelError.tlsRefuse(request.url?.host ?? "?")
            case .cancelled: throw TextuelError.annule
            case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
                throw TextuelError.connexionImpossible(request.url?.host ?? "?")
            default: throw TextuelError.connexionPerdue
            }
        }
        guard let http = response as? HTTPURLResponse else { throw TextuelError.reponseServeurInvalide("réponse non HTTP") }
        if http.statusCode == 429 || http.statusCode == 503 {
            let retry = http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
            if retryOnThrottle, let retry, retry <= 30 {
                try await Task.sleep(nanoseconds: UInt64(retry * 1_000_000_000))
                return try await send(request, retryOnThrottle: false)
            }
            throw TextuelError.quotaDepasse(retryAfter: retry)
        }
        if http.statusCode == 401 { throw TextuelError.authentificationEchouee }
        return (data, http)
    }

    public func json(_ request: URLRequest) async throws -> [String: Any] {
        let (data, http) = try await send(request)
        guard (200..<300).contains(http.statusCode) else {
            throw TextuelError.commandeRefusee("HTTP \(http.statusCode)")
        }
        if data.isEmpty { return [:] }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TextuelError.reponseServeurInvalide("JSON invalide")
        }
        return obj
    }
}
