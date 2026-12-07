import Foundation
import TextuelKit
import Crypto

/// Quarantaine chiffrée des pièces jointes.
/// Les octets sont chiffrés (AES-256-GCM, clé distincte de la base) dès réception.
/// Textuel ne les déchiffre jamais pour les ouvrir, les prévisualiser ni les exécuter :
/// il n'existe aucune fonction d'ouverture. Seules la consultation des métadonnées
/// et la suppression définitive sont possibles.
public final class QuarantineStore: @unchecked Sendable {
    private let directory: URL
    private let vault: SymmetricVault
    private let database: MailDatabase

    public init(directory: URL, vault: SymmetricVault, database: MailDatabase) throws {
        self.directory = directory
        self.vault = vault
        self.database = database
        try DataDirectory.prepare(directory)
    }

    public static func openDefault(secrets: SecretStore, database: MailDatabase) throws -> QuarantineStore {
        let dir = try DataDirectory.url().appendingPathComponent("Quarantaine", isDirectory: true)
        let vault = try SymmetricVault.loadOrCreate(secretKey: SecretKey.quarantineKey, in: secrets)
        return try QuarantineStore(directory: dir, vault: vault, database: database)
    }

    /// Chiffre et range une pièce jointe. Renvoie l'identifiant de quarantaine.
    @discardableResult
    public func store(_ data: Data, descriptor: AttachmentDescriptor, messageID: String,
                      subject: String, from: String, receivedAt: Date) throws -> UUID {
        let id = UUID()
        let sealed = try vault.seal(data)
        let url = directory.appendingPathComponent(id.uuidString + ".tqz")
        try sealed.write(to: url, options: [.atomic, .completeFileProtection])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        var d = descriptor
        d.quarantineID = id
        try database.saveQuarantine(QuarantineEntry(id: id, messageID: messageID, messageSubject: subject,
                                                    messageFrom: from, descriptor: d, receivedAt: receivedAt))
        return id
    }

    public func entries() throws -> [QuarantineEntry] { try database.quarantineEntries() }

    /// Suppression définitive : le fichier chiffré est écrasé puis supprimé.
    public func delete(_ id: UUID) throws {
        let url = directory.appendingPathComponent(id.uuidString + ".tqz")
        if let handle = try? FileHandle(forWritingTo: url) {
            let size = (try? handle.seekToEnd()) ?? 0
            try? handle.seek(toOffset: 0)
            try? handle.write(contentsOf: Data(count: Int(size)))
            try? handle.close()
        }
        try? FileManager.default.removeItem(at: url)
        try database.removeQuarantine(id)
    }

    /// Vérifie l'intégrité d'un élément sans l'exposer : déchiffre en mémoire, compare le SHA-256, efface.
    public func verifyIntegrity(_ entry: QuarantineEntry) throws -> Bool {
        let url = directory.appendingPathComponent(entry.id.uuidString + ".tqz")
        var plain = try vault.open(Data(contentsOf: url))
        defer { SecureMemory.wipe(&plain) }
        return Fingerprint.formatted(plain) == entry.descriptor.sha256
    }

    public func fileExists(_ id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(id.uuidString + ".tqz").path)
    }
}
