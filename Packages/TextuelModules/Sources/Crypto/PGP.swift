import Foundation
import TextuelKit

/// PGP est REPORTÉ dans cette version (décision produit).
/// Ce fichier fournit uniquement :
/// - la détection honnête de contenu PGP (sans jamais prétendre l'avoir vérifié) ;
/// - l'interface `PGPEngine` que l'implémentation future devra respecter.
public enum PGPDetector {
    /// Détecte une signature ou un chiffrement PGP à partir du type MIME racine et du texte.
    public static func detect(rootContentType: String, protocolParameter: String?, body: String) -> PGPStatus {
        let ct = rootContentType.lowercased()
        let proto = protocolParameter?.lowercased() ?? ""
        if ct == "multipart/encrypted" && proto.contains("pgp-encrypted") { return .encryptedNotDecrypted }
        if body.contains("-----BEGIN PGP MESSAGE-----") { return .encryptedNotDecrypted }
        if ct == "multipart/signed" && proto.contains("pgp-signature") { return .signedNotVerified }
        if body.contains("-----BEGIN PGP SIGNED MESSAGE-----") { return .signedNotVerified }
        return .none
    }
}

/// Interface prévue pour le jalon PGP. Aucune implémentation fournie dans cette version.
public protocol PGPEngine: Sendable {
    func sign(_ text: String, keyFingerprint: String) async throws -> String
    func verify(_ signedText: String) async throws -> PGPVerification
    func encrypt(_ text: String, recipients: [String]) async throws -> String
    func decrypt(_ armored: String) async throws -> String
}

public struct PGPVerification: Sendable {
    public var valid: Bool
    public var signerFingerprint: String?
    public init(valid: Bool, signerFingerprint: String?) {
        self.valid = valid
        self.signerFingerprint = signerFingerprint
    }
}

/// Moteur par défaut : refuse toute opération, explicitement.
public struct UnavailablePGPEngine: PGPEngine {
    public init() {}
    private var err: TextuelError { .nonPrisEnCharge("PGP n’est pas disponible dans cette version de Textuel") }
    public func sign(_ text: String, keyFingerprint: String) async throws -> String { throw err }
    public func verify(_ signedText: String) async throws -> PGPVerification { throw err }
    public func encrypt(_ text: String, recipients: [String]) async throws -> String { throw err }
    public func decrypt(_ armored: String) async throws -> String { throw err }
}
