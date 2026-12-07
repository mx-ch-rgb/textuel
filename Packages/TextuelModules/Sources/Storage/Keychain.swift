import Foundation
import Security
import TextuelKit

/// Secrets dans le trousseau macOS : identifiants, jetons OAuth, clés locales.
/// - accessibles uniquement lorsque la session est déverrouillée, sur cet appareil ;
/// - jamais synchronisés (iCloud) ;
/// - trousseau « Data Protection » si l'application est signée avec une équipe, sinon trousseau classique.
public final class KeychainSecretStore: SecretStore, @unchecked Sendable {
    private let service: String

    public init(service: String = "app.textuel.secrets") {
        self.service = service
    }

    private func baseQuery(_ key: String, dataProtection: Bool) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecAttrSynchronizable as String: kCFBooleanFalse!,
        ]
        if dataProtection { q[kSecUseDataProtectionKeychain as String] = true }
        return q
    }

    public func set(_ secret: Data, for key: String) throws {
        for dp in [true, false] {
            var q = baseQuery(key, dataProtection: dp)
            SecItemDelete(q as CFDictionary)
            q[kSecValueData as String] = secret
            q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let status = SecItemAdd(q as CFDictionary, nil)
            if status == errSecSuccess { return }
            // -34018 : entitlement absent (build non signé avec équipe) → trousseau classique.
            if status == errSecMissingEntitlement && dp { continue }
            throw TextuelError.keychain(status)
        }
    }

    public func get(_ key: String) throws -> Data? {
        for dp in [true, false] {
            var q = baseQuery(key, dataProtection: dp)
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            var item: CFTypeRef?
            let status = SecItemCopyMatching(q as CFDictionary, &item)
            switch status {
            case errSecSuccess: return item as? Data
            case errSecItemNotFound, errSecMissingEntitlement: continue
            default: throw TextuelError.keychain(status)
            }
        }
        return nil
    }

    public func remove(_ key: String) throws {
        for dp in [true, false] {
            let status = SecItemDelete(baseQuery(key, dataProtection: dp) as CFDictionary)
            if status != errSecSuccess && status != errSecItemNotFound && status != errSecMissingEntitlement {
                throw TextuelError.keychain(status)
            }
        }
    }
}

/// Magasin en mémoire (tests, prévisualisations).
public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private var items: [String: Data] = [:]
    private let lock = NSLock()
    public init() {}
    public func set(_ secret: Data, for key: String) throws { lock.lock(); items[key] = secret; lock.unlock() }
    public func get(_ key: String) throws -> Data? { lock.lock(); defer { lock.unlock() }; return items[key] }
    public func remove(_ key: String) throws { lock.lock(); items[key] = nil; lock.unlock() }
    public var allKeys: [String] { lock.lock(); defer { lock.unlock() }; return Array(items.keys) }
}

/// Répertoire de données : Application Support/Textuel, jamais indexé par Spotlight.
public enum DataDirectory {
    public static func url(create: Bool = true) throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: create)
        let dir = base.appendingPathComponent("Textuel", isDirectory: true)
        if create { try prepare(dir) }
        return dir
    }

    /// Crée le répertoire avec des permissions 0700 et le marqueur anti-Spotlight.
    public static func prepare(_ dir: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let marker = dir.appendingPathComponent(".metadata_never_index")
        if !fm.fileExists(atPath: marker.path) {
            fm.createFile(atPath: marker.path, contents: Data())
        }
    }

    /// Exclut (ou réintègre) un fichier/dossier de la sauvegarde Time Machine.
    public static func setExcludedFromBackup(_ url: URL, _ excluded: Bool) {
        var u = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = excluded
        try? u.setResourceValues(values)
    }
}
