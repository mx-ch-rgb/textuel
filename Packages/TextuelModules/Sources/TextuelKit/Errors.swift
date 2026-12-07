import Foundation

/// Erreurs Textuel. Messages en français. Ne contiennent JAMAIS de secret :
/// les réponses serveur sont filtrées par `SecureLog.redact` avant d'être incluses.
public enum TextuelError: Error, LocalizedError, Equatable, Sendable {
    case connexionImpossible(String)
    case connexionPerdue
    case delaiDepasse
    case tlsRefuse(String)
    case authentificationEchouee
    case reponseServeurInvalide(String)
    case commandeRefusee(String)
    case adresseInvalide(String)
    case enTeteInvalide(String)
    case pieceJointeInterdite
    case contenuRefuse(String)
    case secretIntrouvable
    case keychain(Int32)
    case baseDeDonnees(String)
    case chiffrement
    case oauthNonConfigure(String)
    case oauth(String)
    case lienRefuse(String)
    case domaineBloque(String)
    case tropDeRedirections(Int)
    case boucleDeRedirection(String)
    case quotaDepasse(retryAfter: Double?)
    case resynchronisationRequise
    case nonPrisEnCharge(String)
    case annule

    public var errorDescription: String? {
        switch self {
        case .connexionImpossible(let h): return "Connexion impossible à \(h)."
        case .connexionPerdue: return "La connexion a été interrompue."
        case .delaiDepasse: return "Le délai d’attente est dépassé."
        case .tlsRefuse(let d): return "Connexion TLS refusée : \(d)."
        case .authentificationEchouee: return "Authentification refusée par le serveur. Vérifiez l’identifiant et le mot de passe d’application."
        case .reponseServeurInvalide(let d): return "Réponse du serveur invalide : \(d)."
        case .commandeRefusee(let d): return "Le serveur a refusé la commande : \(d)."
        case .adresseInvalide(let a): return "Adresse e-mail invalide : \(a)."
        case .enTeteInvalide(let h): return "En-tête invalide (caractères interdits) : \(h)."
        case .pieceJointeInterdite: return "Textuel n’envoie jamais de pièce jointe."
        case .contenuRefuse(let d): return "Contenu refusé : \(d)."
        case .secretIntrouvable: return "Identifiants introuvables dans le trousseau."
        case .keychain(let s): return "Erreur du trousseau (code \(s))."
        case .baseDeDonnees(let d): return "Erreur de la base locale : \(d)."
        case .chiffrement: return "Erreur de chiffrement local."
        case .oauthNonConfigure(let p): return "OAuth n’est pas configuré pour \(p) : renseignez l’identifiant client et l’URI de redirection dans Réglages > Avancé, ou utilisez un mot de passe d’application."
        case .oauth(let d): return "Erreur OAuth : \(d)."
        case .lienRefuse(let d): return "Lien refusé : \(d)."
        case .domaineBloque(let d): return "Domaine bloqué : \(d)."
        case .tropDeRedirections(let n): return "Trop de redirections (plus de \(n))."
        case .boucleDeRedirection(let u): return "Boucle de redirection détectée (\(u))."
        case .quotaDepasse(let r):
            if let r { return "Quota du serveur dépassé. Nouvel essai dans \(Int(r)) s." }
            return "Quota du serveur dépassé."
        case .resynchronisationRequise: return "Une resynchronisation complète est nécessaire."
        case .nonPrisEnCharge(let d): return "Non pris en charge : \(d)."
        case .annule: return "Opération annulée."
        }
    }

    /// Erreur transitoire : la file d'envoi peut réessayer.
    public var estTransitoire: Bool {
        switch self {
        case .connexionImpossible, .connexionPerdue, .delaiDepasse, .quotaDepasse: return true
        default: return false
        }
    }
}
