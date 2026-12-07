import Foundation

public enum AppearancePreference: String, Codable, Sendable, CaseIterable {
    case system, light, dark

    public var libelle: String {
        switch self {
        case .system: return "Automatique (système)"
        case .light: return "Clair"
        case .dark: return "Sombre"
        }
    }
}

/// Réglages de l'application. Aucun réglage ne permet d'activer le rendu HTML,
/// l'ouverture automatique des liens ou l'envoi de pièces jointes : ces règles
/// ne sont pas configurables.
public struct AppSettings: Codable, Sendable, Equatable {
    public var attachmentPolicy: AttachmentPolicy = .reject
    /// Mode bunker : pas d'aperçu, pas d'indexation, corps non conservés sur disque,
    /// exclusion de la sauvegarde, fenêtre exclue des captures d'écran logicielles.
    public var bunkerMode: Bool = false
    /// Contrat de lecture : afficher les transformations avant le corps du message.
    public var readingContract: Bool = true
    public var appearance: AppearancePreference = .system
    public var monospacedBody: Bool = true
    public var fontSize: Double = 13
    /// Domaines dont la résolution et l'ouverture sont refusées.
    public var blockedDomains: [String] = []
    /// « Vérifier la réputation » : désactivé par défaut. Aucun service n'est intégré.
    public var reputationCheckEnabled: Bool = false
    /// Délai maximal par requête de résolution de lien, en secondes.
    public var linkResolutionTimeout: Double = 5
    /// Identifiants clients OAuth (publics, non secrets) — à fournir par l'éditeur.
    public var googleOAuthClientID: String = ""
    public var microsoftOAuthClientID: String = ""
    /// URI de redirection enregistrées auprès des fournisseurs (schéma personnalisé de l'app).
    public var googleOAuthRedirectURI: String = ""
    public var microsoftOAuthRedirectURI: String = ""

    public init() {}

    /// Décodage tolérant : une clé absente (ancienne version) garde sa valeur par défaut.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings.defaults
        attachmentPolicy = try c.decodeIfPresent(AttachmentPolicy.self, forKey: .attachmentPolicy) ?? d.attachmentPolicy
        bunkerMode = try c.decodeIfPresent(Bool.self, forKey: .bunkerMode) ?? d.bunkerMode
        readingContract = try c.decodeIfPresent(Bool.self, forKey: .readingContract) ?? d.readingContract
        appearance = try c.decodeIfPresent(AppearancePreference.self, forKey: .appearance) ?? d.appearance
        monospacedBody = try c.decodeIfPresent(Bool.self, forKey: .monospacedBody) ?? d.monospacedBody
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? d.fontSize
        blockedDomains = try c.decodeIfPresent([String].self, forKey: .blockedDomains) ?? d.blockedDomains
        reputationCheckEnabled = try c.decodeIfPresent(Bool.self, forKey: .reputationCheckEnabled) ?? d.reputationCheckEnabled
        linkResolutionTimeout = try c.decodeIfPresent(Double.self, forKey: .linkResolutionTimeout) ?? d.linkResolutionTimeout
        googleOAuthClientID = try c.decodeIfPresent(String.self, forKey: .googleOAuthClientID) ?? d.googleOAuthClientID
        microsoftOAuthClientID = try c.decodeIfPresent(String.self, forKey: .microsoftOAuthClientID) ?? d.microsoftOAuthClientID
        googleOAuthRedirectURI = try c.decodeIfPresent(String.self, forKey: .googleOAuthRedirectURI) ?? d.googleOAuthRedirectURI
        microsoftOAuthRedirectURI = try c.decodeIfPresent(String.self, forKey: .microsoftOAuthRedirectURI) ?? d.microsoftOAuthRedirectURI
    }

    public static let defaults = AppSettings()

    public func isBlocked(host: String) -> Bool {
        let h = host.lowercased()
        return blockedDomains.contains { d in
            let d = d.lowercased().trimmingCharacters(in: .whitespaces)
            return !d.isEmpty && (h == d || h.hasSuffix("." + d))
        }
    }
}
