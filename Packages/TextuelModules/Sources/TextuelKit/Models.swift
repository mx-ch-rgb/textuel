import Foundation

// MARK: - Comptes

/// Protocole de messagerie d'un compte.
public enum AccountKind: String, Codable, Sendable, CaseIterable {
    case imapSMTP
    case jmap
    case microsoftGraph

    public var libelle: String {
        switch self {
        case .imapSMTP: return "IMAP + SMTP"
        case .jmap: return "JMAP"
        case .microsoftGraph: return "Microsoft 365 (Graph)"
        }
    }
}

/// Sécurité de connexion. Textuel n'accepte que le TLS implicite (RFC 8314) :
/// aucune connexion en clair, aucun STARTTLS susceptible d'être rétrogradé.
public enum ConnectionSecurity: String, Codable, Sendable {
    case implicitTLS
}

public struct ServerEndpoint: Codable, Sendable, Hashable {
    public var host: String
    public var port: Int
    public var security: ConnectionSecurity

    public init(host: String, port: Int, security: ConnectionSecurity = .implicitTLS) {
        self.host = host
        self.port = port
        self.security = security
    }
}

/// Méthode d'authentification. Le secret lui-même n'est JAMAIS stocké ici,
/// uniquement dans le Keychain (voir `SecretStore`).
public enum AuthMethod: Codable, Sendable, Hashable {
    /// Mot de passe d'application, stocké dans le Keychain.
    case appPassword
    /// OAuth2 (jetons stockés dans le Keychain).
    case oauth2(provider: OAuthProviderID)
    /// Jeton Bearer statique (JMAP), stocké dans le Keychain.
    case bearerToken
}

public enum OAuthProviderID: String, Codable, Sendable, CaseIterable {
    case google
    case microsoft
}

public struct Account: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var displayName: String
    public var emailAddress: String
    public var kind: AccountKind
    public var username: String
    public var auth: AuthMethod
    /// IMAP (entrant) — uniquement pour `.imapSMTP`.
    public var incoming: ServerEndpoint?
    /// SMTP (sortant) — uniquement pour `.imapSMTP`.
    public var outgoing: ServerEndpoint?
    /// URL de session JMAP (ou domaine pour la découverte `.well-known/jmap`).
    public var jmapSessionURL: URL?

    public init(id: UUID = UUID(), displayName: String, emailAddress: String, kind: AccountKind,
                username: String, auth: AuthMethod, incoming: ServerEndpoint? = nil,
                outgoing: ServerEndpoint? = nil, jmapSessionURL: URL? = nil) {
        self.id = id
        self.displayName = displayName
        self.emailAddress = emailAddress
        self.kind = kind
        self.username = username
        self.auth = auth
        self.incoming = incoming
        self.outgoing = outgoing
        self.jmapSessionURL = jmapSessionURL
    }
}

// MARK: - Dossiers

public enum MailboxRole: String, Codable, Sendable {
    case inbox, sent, drafts, trash, junk, archive, other
    /// Dossier virtuel qui agrège des messages déjà présents ailleurs
    /// (Gmail « Tous les messages », « Important », « Suivis »). Jamais relevé en arrière-plan
    /// et exclu des vues globales, pour ne pas dupliquer les messages.
    case all

    /// Rôle JMAP (RFC 8621) → rôle Textuel.
    public static func fromJMAP(_ role: String?) -> MailboxRole {
        guard let role else { return .other }
        if role == "important" || role == "flagged" { return .all }
        return MailboxRole(rawValue: role) ?? .other
    }
}

public struct Mailbox: Codable, Sendable, Identifiable, Hashable {
    /// Identifiant stable : `accountID/remoteID`.
    public var id: String { "\(accountID.uuidString)/\(remoteID)" }
    public var accountID: UUID
    /// Chemin IMAP (UTF-7 modifié décodé), id JMAP ou id Graph.
    public var remoteID: String
    public var name: String
    public var role: MailboxRole
    public var unreadCount: Int

    public init(accountID: UUID, remoteID: String, name: String, role: MailboxRole, unreadCount: Int = 0) {
        self.accountID = accountID
        self.remoteID = remoteID
        self.name = name
        self.role = role
        self.unreadCount = unreadCount
    }
}

// MARK: - Adresses

public struct EmailAddress: Codable, Sendable, Hashable {
    public var name: String?
    public var address: String

    public init(name: String? = nil, address: String) {
        self.name = name
        self.address = address
    }

    public var affichage: String {
        if let name, !name.isEmpty { return "\(name) <\(address)>" }
        return address
    }

    /// Validation volontairement stricte : aucun CR/LF, aucun caractère de contrôle,
    /// une seule arobase, domaine avec au moins un point.
    public var estValide: Bool {
        let a = address
        guard !a.isEmpty, a.count <= 254 else { return false }
        guard !a.unicodeScalars.contains(where: { $0.value < 0x21 || $0.value == 0x7F || "<>(),;:\"[]\\".unicodeScalars.contains($0) }) else { return false }
        let parts = a.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."),
              !parts[1].hasPrefix("."), !parts[1].hasSuffix(".") else { return false }
        if let name, name.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" || $0.value == 0 }) { return false }
        return true
    }

    /// Analyse « Nom <adresse> » ou « adresse ».
    public static func parse(_ raw: String) -> EmailAddress? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return nil }
        if let lt = s.lastIndex(of: "<"), let gt = s.lastIndex(of: ">"), lt < gt {
            var name = String(s[..<lt]).trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("\""), name.hasSuffix("\""), name.count >= 2 {
                name = String(name.dropFirst().dropLast())
            }
            let addr = String(s[s.index(after: lt)..<gt]).trimmingCharacters(in: .whitespaces)
            return EmailAddress(name: name.isEmpty ? nil : name, address: addr)
        }
        return EmailAddress(address: s)
    }

    /// Analyse une liste séparée par des virgules ou des points-virgules.
    public static func parseList(_ raw: String) -> [EmailAddress] {
        var result: [EmailAddress] = []
        var current = ""
        var inQuotes = false
        for ch in raw {
            if ch == "\"" { inQuotes.toggle() }
            if (ch == "," || ch == ";") && !inQuotes {
                if let a = parse(current) { result.append(a) }
                current = ""
            } else {
                current.append(ch)
            }
        }
        if let a = parse(current) { result.append(a) }
        return result
    }
}

// MARK: - Messages

public struct MessageFlags: Codable, Sendable, Hashable {
    public var seen: Bool
    public var flagged: Bool
    public var answered: Bool

    public init(seen: Bool = false, flagged: Bool = false, answered: Bool = false) {
        self.seen = seen
        self.flagged = flagged
        self.answered = answered
    }
}

/// Message brut tel que fourni par un adaptateur de protocole, avant assainissement.
public struct RemoteMessage: Sendable {
    public var remoteID: String
    public var mailboxRemoteID: String
    public var flags: MessageFlags
    public var rawSource: Data
    /// Vrai si la source a été tronquée (message trop volumineux).
    public var truncated: Bool
    public var receivedAt: Date?

    public init(remoteID: String, mailboxRemoteID: String, flags: MessageFlags, rawSource: Data,
                truncated: Bool = false, receivedAt: Date? = nil) {
        self.remoteID = remoteID
        self.mailboxRemoteID = mailboxRemoteID
        self.flags = flags
        self.rawSource = rawSource
        self.truncated = truncated
        self.receivedAt = receivedAt
    }
}

/// Message stocké et affiché : uniquement du texte.
public struct MailMessage: Codable, Sendable, Identifiable, Hashable {
    /// `accountID/mailboxRemoteID/remoteID`
    public var id: String
    public var accountID: UUID
    public var mailboxRemoteID: String
    public var remoteID: String
    public var from: EmailAddress?
    public var to: [EmailAddress]
    public var cc: [EmailAddress]
    public var replyTo: [EmailAddress]
    public var subject: String
    public var date: Date
    public var messageIDHeader: String?
    public var flags: MessageFlags
    /// Extrait (vide en mode bunker).
    public var snippet: String
    /// Corps en texte brut. `nil` si non conservé (mode bunker) ou pas encore récupéré.
    public var body: String?
    public var report: TransformationReport
    public var links: [DetectedLink]
    /// Empreinte SHA-256 de la source brute reçue.
    public var fingerprint: String
    public var pgp: PGPStatus

    public init(id: String, accountID: UUID, mailboxRemoteID: String, remoteID: String,
                from: EmailAddress?, to: [EmailAddress], cc: [EmailAddress], replyTo: [EmailAddress] = [],
                subject: String, date: Date, messageIDHeader: String?, flags: MessageFlags,
                snippet: String, body: String?, report: TransformationReport, links: [DetectedLink],
                fingerprint: String, pgp: PGPStatus) {
        self.id = id
        self.accountID = accountID
        self.mailboxRemoteID = mailboxRemoteID
        self.remoteID = remoteID
        self.from = from
        self.to = to
        self.cc = cc
        self.replyTo = replyTo
        self.subject = subject
        self.date = date
        self.messageIDHeader = messageIDHeader
        self.flags = flags
        self.snippet = snippet
        self.body = body
        self.report = report
        self.links = links
        self.fingerprint = fingerprint
        self.pgp = pgp
    }

    public static func makeID(accountID: UUID, mailbox: String, remoteID: String) -> String {
        "\(accountID.uuidString)/\(mailbox)/\(remoteID)"
    }
}

/// Message sortant. Volontairement AUCUN champ de pièce jointe : il est impossible,
/// même via l'API interne, d'en ajouter une.
public struct OutgoingMessage: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var accountID: UUID
    public var from: EmailAddress
    public var to: [EmailAddress]
    public var cc: [EmailAddress]
    public var bcc: [EmailAddress]
    public var subject: String
    public var body: String
    public var inReplyTo: String?
    public var references: [String]

    public init(id: UUID = UUID(), accountID: UUID, from: EmailAddress, to: [EmailAddress],
                cc: [EmailAddress] = [], bcc: [EmailAddress] = [], subject: String, body: String,
                inReplyTo: String? = nil, references: [String] = []) {
        self.id = id
        self.accountID = accountID
        self.from = from
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.body = body
        self.inReplyTo = inReplyTo
        self.references = references
    }

    public var allRecipients: [EmailAddress] { to + cc + bcc }
}

// MARK: - Rapport de transformation

/// Description d'une pièce jointe rejetée ou mise en quarantaine. Jamais ouverte.
public struct AttachmentDescriptor: Codable, Sendable, Hashable {
    public var filename: String?
    public var declaredContentType: String
    public var size: Int
    public var sha256: String
    public var disposition: AttachmentDisposition
    /// Identifiant de quarantaine, si conservée chiffrée.
    public var quarantineID: UUID?
    /// Signes de déguisement : double extension, type incohérent…
    public var warnings: [String]

    public init(filename: String?, declaredContentType: String, size: Int, sha256: String,
                disposition: AttachmentDisposition, quarantineID: UUID? = nil, warnings: [String] = []) {
        self.filename = filename
        self.declaredContentType = declaredContentType
        self.size = size
        self.sha256 = sha256
        self.disposition = disposition
        self.quarantineID = quarantineID
        self.warnings = warnings
    }
}

public enum AttachmentDisposition: String, Codable, Sendable {
    case rejected
    case quarantined
}

public enum AttachmentPolicy: String, Codable, Sendable, CaseIterable {
    case reject
    case quarantine

    public var libelle: String {
        switch self {
        case .reject: return "Rejeter (ne rien conserver)"
        case .quarantine: return "Quarantaine chiffrée (jamais ouverte)"
        }
    }
}

public struct TransformationReport: Codable, Sendable, Hashable {
    public var originalContentType: String = "text/plain"
    public var htmlConverted: Bool = false
    public var usedPlainAlternative: Bool = false
    public var linksNeutralized: Int = 0
    public var remoteResourcesBlocked: Int = 0
    public var scriptsRemoved: Int = 0
    public var stylesRemoved: Int = 0
    public var framesRemoved: Int = 0
    public var embeddedObjectsRemoved: Int = 0
    public var eventHandlersRemoved: Int = 0
    public var invisibleCharactersNeutralized: Int = 0
    public var attachments: [AttachmentDescriptor] = []
    public var truncated: Bool = false
    public var parseWarnings: [String] = []
    public var phishingWarnings: [String] = []

    public init() {}

    public var attachmentsRejected: Int { attachments.filter { $0.disposition == .rejected }.count }
    public var attachmentsQuarantined: Int { attachments.filter { $0.disposition == .quarantined }.count }

    /// Nombre total de transformations appliquées.
    public var transformationCount: Int {
        (htmlConverted ? 1 : 0) + linksNeutralized + remoteResourcesBlocked + scriptsRemoved
            + stylesRemoved + framesRemoved + embeddedObjectsRemoved + eventHandlersRemoved
            + invisibleCharactersNeutralized + attachments.count
    }

    /// Lignes lisibles, en français, pour le « contrat de lecture ».
    public var lignes: [String] {
        var l: [String] = []
        if htmlConverted { l.append("HTML converti en texte brut") }
        if usedPlainAlternative { l.append("Version texte préférée à la version HTML") }
        if scriptsRemoved > 0 { l.append("\(scriptsRemoved) script(s) supprimé(s)") }
        if stylesRemoved > 0 { l.append("\(stylesRemoved) feuille(s) de style supprimée(s)") }
        if framesRemoved > 0 { l.append("\(framesRemoved) iframe(s) supprimée(s)") }
        if embeddedObjectsRemoved > 0 { l.append("\(embeddedObjectsRemoved) contenu(s) embarqué(s) supprimé(s)") }
        if eventHandlersRemoved > 0 { l.append("\(eventHandlersRemoved) gestionnaire(s) d’événement supprimé(s)") }
        if remoteResourcesBlocked > 0 { l.append("\(remoteResourcesBlocked) ressource(s) distante(s) bloquée(s)") }
        if linksNeutralized > 0 { l.append("\(linksNeutralized) lien(s) neutralisé(s)") }
        if invisibleCharactersNeutralized > 0 { l.append("\(invisibleCharactersNeutralized) caractère(s) invisible(s) neutralisé(s)") }
        if attachmentsRejected > 0 { l.append("\(attachmentsRejected) pièce(s) jointe(s) rejetée(s)") }
        if attachmentsQuarantined > 0 { l.append("\(attachmentsQuarantined) pièce(s) jointe(s) en quarantaine") }
        if truncated { l.append("Message tronqué (trop volumineux)") }
        l.append("0 ressource distante chargée")
        return l
    }
}

// MARK: - Liens

public struct DetectedLink: Codable, Sendable, Hashable, Identifiable {
    public var id: String { url }
    /// URL telle qu'affichée (texte, jamais cliquable).
    public var url: String
    public var host: String?
    public var isShortener: Bool
    public var trackingParameters: [String]
    /// Avertissements : texte d'ancre trompeur, punycode, schéma inhabituel…
    public var warnings: [String]
    /// Texte de l'ancre HTML d'origine, le cas échéant.
    public var anchorText: String?

    public init(url: String, host: String?, isShortener: Bool, trackingParameters: [String],
                warnings: [String] = [], anchorText: String? = nil) {
        self.url = url
        self.host = host
        self.isShortener = isShortener
        self.trackingParameters = trackingParameters
        self.warnings = warnings
        self.anchorText = anchorText
    }
}

// MARK: - PGP

/// PGP est reporté dans cette version : Textuel détecte la présence de PGP
/// mais ne vérifie ni ne déchiffre. Il ne prétend jamais qu'un message est vérifié.
public enum PGPStatus: String, Codable, Sendable {
    case none
    case signedNotVerified
    case encryptedNotDecrypted

    public var libelle: String? {
        switch self {
        case .none: return nil
        case .signedNotVerified: return "Signé PGP — non vérifié"
        case .encryptedNotDecrypted: return "Chiffré PGP — non déchiffré"
        }
    }
}
