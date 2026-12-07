import Foundation
import TextuelKit
import Sanitizer
import ProtocolAdapters

/// Une étape de redirection.
public struct RedirectHop: Sendable, Hashable, Identifiable {
    public var id: Int
    public var source: String
    public var target: String?
    public var statusCode: Int
}

public struct LinkResolution: Sendable {
    public var original: String
    public var hops: [RedirectHop]
    public var finalURL: String
    public var finalHost: String?
    public var trackingParameters: [String]
    /// Raison d'arrêt anticipé (boucle, trop de redirections, domaine bloqué, délai…).
    public var stopReason: TextuelError?
    public var warnings: [String]

    public var redirectCount: Int { hops.filter { $0.target != nil }.count }
}

/// Réponse minimale d'une sonde : code HTTP et en-têtes de redirection. JAMAIS le contenu.
public struct ProbeResponse: Sendable {
    public var statusCode: Int
    public var location: String?
    public var refresh: String?
    public init(statusCode: Int, location: String?, refresh: String? = nil) {
        self.statusCode = statusCode
        self.location = location
        self.refresh = refresh
    }
}

public protocol RedirectProbe: Sendable {
    func probe(_ url: URL, method: String, timeout: TimeInterval) async throws -> ProbeResponse
}

/// « Révéler la destination » : suit manuellement les redirections HTTP, sans jamais
/// télécharger ni afficher la page, sans exécuter de JavaScript, sans service tiers.
/// Attention (affiché à l'utilisateur) : la résolution contacte les serveurs de redirection,
/// qui peuvent ainsi savoir que le lien a été consulté.
public struct LinkResolver: Sendable {
    public static let maxRedirects = 5
    private let probe: RedirectProbe
    private let settings: AppSettings

    public init(probe: RedirectProbe = URLSessionRedirectProbe(), settings: AppSettings) {
        self.probe = probe
        self.settings = settings
    }

    public func resolve(_ link: String) async throws -> LinkResolution {
        guard let start = Self.validatedURL(link) else { throw TextuelError.lienRefuse("seuls les liens http et https sont acceptés") }
        if let host = start.host?.lowercased() {
            if settings.isBlocked(host: host) { throw TextuelError.domaineBloque(host) }
            if Self.isLocalOrPrivate(host) { throw TextuelError.lienRefuse("adresse locale ou privée") }
        }

        var hops: [RedirectHop] = []
        var current = start
        var visited: Set<String> = [Self.normalized(start)]
        var stop: TextuelError?
        var allTracking = Set(LinkAnalyzer.trackingParameters(in: start.absoluteString))

        while true {
            try Task.checkCancellation()
            let response: ProbeResponse
            do {
                response = try await probeOnce(current)
            } catch let e as TextuelError {
                stop = e
                break
            } catch is CancellationError {
                throw TextuelError.annule
            } catch {
                stop = .connexionPerdue
                break
            }
            let next = Self.redirectTarget(response, base: current)
            hops.append(RedirectHop(id: hops.count, source: current.absoluteString, target: next?.absoluteString,
                                    statusCode: response.statusCode))
            guard let next else { break }
            allTracking.formUnion(LinkAnalyzer.trackingParameters(in: next.absoluteString))

            // Au plus 5 redirections suivies : une 6e est affichée mais jamais suivie.
            if hops.count > Self.maxRedirects {
                stop = .tropDeRedirections(Self.maxRedirects)
                break
            }
            let key = Self.normalized(next)
            if visited.contains(key) {
                current = next
                stop = .boucleDeRedirection(next.host ?? next.absoluteString)
                break
            }
            if let host = next.host?.lowercased() {
                if settings.isBlocked(host: host) { current = next; stop = .domaineBloque(host); break }
                if Self.isLocalOrPrivate(host) { current = next; stop = .lienRefuse("redirection vers une adresse locale ou privée"); break }
            }
            guard next.scheme == "https" || next.scheme == "http" else {
                current = next
                stop = .lienRefuse("redirection vers un schéma non web (\(next.scheme ?? "?"))")
                break
            }
            visited.insert(key)
            current = next
        }

        var warnings = LinkAnalyzer.analyze(current.absoluteString).warnings
        if hops.last?.target == nil, let last = hops.last, (200..<300).contains(last.statusCode), hops.count == 1,
           LinkAnalyzer.isShortener(host: start.host) {
            warnings.append("Aucune redirection HTTP : la destination dépend peut-être de JavaScript, qui n’est jamais exécuté.")
        }
        return LinkResolution(original: link, hops: hops, finalURL: current.absoluteString,
                              finalHost: current.host?.lowercased(), trackingParameters: allTracking.sorted(),
                              stopReason: stop, warnings: warnings)
    }

    /// HEAD d'abord ; si refusé, GET limité (Range 0-0) interrompu dès réception des en-têtes.
    private func probeOnce(_ url: URL) async throws -> ProbeResponse {
        let head = try await probe.probe(url, method: "HEAD", timeout: settings.linkResolutionTimeout)
        if [400, 403, 405, 501].contains(head.statusCode) {
            return try await probe.probe(url, method: "GET", timeout: settings.linkResolutionTimeout)
        }
        return head
    }

    static func redirectTarget(_ r: ProbeResponse, base: URL) -> URL? {
        if [301, 302, 303, 307, 308].contains(r.statusCode), let loc = r.location {
            return URL(string: loc.trimmingCharacters(in: .whitespaces), relativeTo: base)?.absoluteURL
        }
        // En-tête Refresh: 0; url=…
        if let refresh = r.refresh, let range = refresh.range(of: "url=", options: .caseInsensitive) {
            let target = refresh[range.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " '\""))
            return URL(string: target, relativeTo: base)?.absoluteURL
        }
        return nil
    }

    public static func validatedURL(_ s: String) -> URL? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let full = t.lowercased().hasPrefix("www.") ? "https://" + t : t
        guard let url = URL(string: full), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host != nil else { return nil }
        return url
    }

    static func normalized(_ url: URL) -> String {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url.absoluteString }
        let host = c.host?.lowercased()
        let scheme = c.scheme?.lowercased()
        c.fragment = nil
        c.host = host
        c.scheme = scheme
        return c.string ?? url.absoluteString
    }

    /// Refuse de sonder le réseau local : localhost, .local, plages privées, lien-local.
    public static func isLocalOrPrivate(_ host: String) -> Bool {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if h == "localhost" || h.hasSuffix(".localhost") || h.hasSuffix(".local") || h.hasSuffix(".internal") { return true }
        if h.contains(":") {
            return h == "::1" || h.hasPrefix("fe80") || h.hasPrefix("fc") || h.hasPrefix("fd") || h == "::"
        }
        let p = h.split(separator: ".").compactMap { Int($0) }
        guard p.count == 4 else { return false }
        switch (p[0], p[1]) {
        case (10, _), (127, _), (0, _): return true
        case (172, 16...31), (192, 168), (169, 254), (100, 64...127): return true
        default: return false
        }
    }
}

/// Sonde réelle : session éphémère, aucune redirection automatique, aucun cookie,
/// tâche annulée dès réception des en-têtes (le corps de la page n'est jamais lu).
public final class URLSessionRedirectProbe: NSObject, RedirectProbe, URLSessionTaskDelegate, @unchecked Sendable {
    private let session: URLSession

    public override init() {
        let c = SecureHTTP.configuration(timeout: 10)
        c.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0", "Accept": "*/*"]
        c.httpMaximumConnectionsPerHost = 1
        self.session = URLSession(configuration: c)
        super.init()
    }

    public func probe(_ url: URL, method: String, timeout: TimeInterval) async throws -> ProbeResponse {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        req.httpMethod = method
        if method == "GET" { req.setValue("bytes=0-0", forHTTPHeaderField: "Range") }
        do {
            let (bytes, response) = try await session.bytes(for: req, delegate: self)
            // On n'itère jamais sur `bytes` : le contenu n'est pas lu.
            bytes.task.cancel()
            guard let http = response as? HTTPURLResponse else { throw TextuelError.reponseServeurInvalide("réponse non HTTP") }
            return ProbeResponse(statusCode: http.statusCode,
                                 location: http.value(forHTTPHeaderField: "Location"),
                                 refresh: http.value(forHTTPHeaderField: "Refresh"))
        } catch let e as URLError {
            switch e.code {
            case .timedOut: throw TextuelError.delaiDepasse
            case .cancelled: throw TextuelError.annule
            case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
                 .serverCertificateNotYetValid, .secureConnectionFailed:
                throw TextuelError.tlsRefuse(url.host ?? "?")
            default: throw TextuelError.connexionImpossible(url.host ?? "?")
            }
        }
    }

    /// Redirections jamais suivies automatiquement.
    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}
