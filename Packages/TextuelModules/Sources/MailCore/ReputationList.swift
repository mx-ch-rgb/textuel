import Foundation
import TextuelKit

/// « Vérifier la réputation » : comparaison LOCALE avec une liste publique de domaines d'hameçonnage.
///
/// Confidentialité : aucune URL ni aucun domaine consulté n'est envoyé à un tiers. Textuel télécharge
/// la liste entière (au plus une fois par jour, seulement si l'option est activée) puis compare sur le Mac.
/// Le serveur qui héberge la liste voit seulement l'adresse IP qui la télécharge.
///
/// Source : Phishing.Database (licence MIT), domaines actifs.
public actor ReputationList {
    public static let sourceName = "Phishing.Database"
    public static let sourceURL = URL(string: "https://raw.githubusercontent.com/mitchellkrogza/Phishing.Database/master/phishing-domains-ACTIVE.txt")!
    public static let maxAge: TimeInterval = 24 * 3600
    /// En dessous, le fichier téléchargé est considéré comme invalide (page d'erreur, troncature…).
    static let minimumEntries = 1_000

    public struct Status: Sendable, Equatable {
        public var updatedAt: Date
        public var count: Int
    }

    public struct Verdict: Sendable, Equatable {
        /// Domaines vérifiés présents dans la liste (ou dont un domaine parent y figure).
        public var flagged: [String]
        public var checked: [String]
        /// Domaines vérifiés hébergés par un service partagé (raccourcisseur, hébergeur) :
        /// la liste ne peut pas les juger, seule la destination finale compte.
        public var shared: [String] = []
        public var status: Status
    }

    /// Services partagés : une entrée de la liste qui les désigne entièrement est ignorée,
    /// car elle signale un abus du service, pas le service lui-même (ex. « bit.ly » ou « sites.google.com »).
    static let sharedPlatforms: Set<String> = [
        // Raccourcisseurs
        "bit.ly", "t.co", "tinyurl.com", "goo.gl", "ow.ly", "is.gd", "buff.ly", "lnkd.in", "rb.gy", "cutt.ly",
        "rebrand.ly", "s.id", "t.ly", "shorturl.at", "tiny.cc", "v.gd", "bl.ink", "short.io", "qrco.de", "u.gy",
        "linktr.ee", "forms.gle", "1drv.ms", "t.me", "wa.me", "mailchi.mp",
        // Hébergeurs et plateformes de contenu partagées
        "google.com", "docs.google.com", "sites.google.com", "drive.google.com", "storage.googleapis.com",
        "firebasestorage.googleapis.com", "forms.office.com", "onedrive.live.com", "sharepoint.com",
        "dropbox.com", "dl.dropboxusercontent.com", "github.io", "github.com", "raw.githubusercontent.com",
        "gitlab.io", "vercel.app", "pages.dev", "workers.dev", "netlify.app", "firebaseapp.com", "web.app",
        "weebly.com", "weeblysite.com", "wixsite.com", "blogspot.com", "wordpress.com", "000webhostapp.com",
        "notion.site", "canva.site", "s3.amazonaws.com", "amazonaws.com", "cloudfront.net", "webflow.io",
        "framer.app", "framer.website", "glitch.me", "replit.app", "herokuapp.com", "azurewebsites.net",
        "trycloudflare.com", "ngrok.io", "ngrok-free.app", "ipfs.io", "dweb.link", "square.site",
        "godaddysites.com", "typeform.com", "jotform.com", "list-manage.com", "sendgrid.net",
    ]

    private let fileURL: URL
    private let fetch: @Sendable (URL) async throws -> Data
    private let now: @Sendable () -> Date
    private var domains: Set<String>?
    private var status: Status?

    public init(directory: URL,
                fetch: @escaping @Sendable (URL) async throws -> Data = ReputationList.download,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.fileURL = directory.appendingPathComponent("reputation-phishing.txt")
        self.fetch = fetch
        self.now = now
    }

    /// État de la liste locale (nil : jamais téléchargée).
    public func currentStatus() -> Status? {
        if let status { return status }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let date = attrs[.modificationDate] as? Date else { return nil }
        loadIfNeeded()
        return domains.map { Status(updatedAt: date, count: $0.count) }
    }

    /// Télécharge la liste et remplace la copie locale (écriture atomique).
    @discardableResult
    public func update() async throws -> Status {
        let data = try await fetch(Self.sourceURL)
        guard let text = String(data: data, encoding: .utf8) else { throw TextuelError.reponseServeurInvalide("liste de réputation illisible") }
        let parsed = Self.parse(text)
        guard parsed.count >= Self.minimumEntries else {
            throw TextuelError.reponseServeurInvalide("liste de réputation incomplète (\(parsed.count) entrées)")
        }
        try data.write(to: fileURL, options: .atomic)
        let date = now()
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: fileURL.path)
        domains = parsed
        let s = Status(updatedAt: date, count: parsed.count)
        status = s
        return s
    }

    /// Vérifie des domaines. Met la liste à jour si elle a plus d'un jour ;
    /// si le téléchargement échoue, la copie locale existante est utilisée.
    public func check(hosts: [String]) async throws -> Verdict {
        let current = currentStatus()
        if current == nil || now().timeIntervalSince(current!.updatedAt) > Self.maxAge {
            do { try await update() } catch { if current == nil { throw error } }
        }
        guard let domains, let s = currentStatus() else { throw TextuelError.reponseServeurInvalide("liste de réputation indisponible") }
        var seen: Set<String> = []
        let checked = hosts.map { $0.lowercased() }.filter { !$0.isEmpty && seen.insert($0).inserted }
        return Verdict(flagged: checked.filter { Self.matches($0, in: domains) }, checked: checked,
                       shared: checked.filter { Self.sharedPlatforms.contains($0) }, status: s)
    }

    private func loadIfNeeded() {
        guard domains == nil, let data = try? Data(contentsOf: fileURL), let text = String(data: data, encoding: .utf8) else { return }
        domains = Self.parse(text)
    }

    // MARK: Fonctions pures (testées)

    static func parse(_ text: String) -> Set<String> {
        var out: Set<String> = []
        out.reserveCapacity(400_000)
        for line in text.split(whereSeparator: \.isNewline) {
            let d = line.trimmingCharacters(in: .whitespaces).lowercased()
            guard !d.isEmpty, !d.hasPrefix("#"), d.contains("."), !d.contains(" ") else { continue }
            let entry = d.hasSuffix(".") ? String(d.dropLast()) : d
            if sharedPlatforms.contains(entry) { continue }
            out.insert(entry)
        }
        return out
    }

    /// Le domaine figure dans la liste, ou l'un de ses domaines parents (hors TLD seul).
    /// Un parent d'une entrée n'est PAS signalé : « x.hebergeur.com » listé ne marque pas « hebergeur.com ».
    static func matches(_ host: String, in domains: Set<String>) -> Bool {
        var labels = host.lowercased().split(separator: ".")
        if labels.last?.isEmpty == true { labels.removeLast() }
        while labels.count >= 2 {
            if domains.contains(labels.joined(separator: ".")) { return true }
            labels.removeFirst()
        }
        return false
    }

    /// Téléchargement : session éphémère, sans cookie ni cache, HTTPS uniquement.
    public static let download: @Sendable (URL) async throws -> Data = { url in
        guard url.scheme == "https" else { throw TextuelError.lienRefuse("seul HTTPS est accepté") }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 120
        cfg.tlsMinimumSupportedProtocolVersion = .TLSv12
        cfg.httpAdditionalHeaders = ["User-Agent": "Textuel"]
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw TextuelError.reponseServeurInvalide("liste de réputation : HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        return data
    }
}
