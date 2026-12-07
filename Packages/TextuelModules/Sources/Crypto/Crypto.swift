import Foundation
import CryptoKit
import TextuelKit

// MARK: - Empreintes

public enum Fingerprint {
    /// SHA-256 hexadécimal en majuscules.
    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02X", $0) }.joined()
    }

    /// SHA-256 groupé par 4 caractères : « 9F2C 41AB … ».
    public static func formatted(_ data: Data) -> String {
        group(sha256Hex(data))
    }

    public static func group(_ hex: String) -> String {
        var out = ""
        for (i, c) in hex.enumerated() {
            if i > 0 && i % 4 == 0 { out.append(" ") }
            out.append(c)
        }
        return out
    }

    /// Forme courte pour l'affichage : « 9F2C … 41AB ».
    public static func short(_ grouped: String) -> String {
        let groups = grouped.split(separator: " ")
        guard groups.count > 2, let first = groups.first, let last = groups.last else { return grouped }
        return "\(first) … \(last)"
    }
}

// MARK: - Coffre symétrique (AES-256-GCM)

/// Chiffrement authentifié des données locales (base, quarantaine).
/// La clé est générée une fois et conservée dans le Keychain.
public struct SymmetricVault: Sendable {
    private let key: SymmetricKey

    public init(key: SymmetricKey) { self.key = key }

    /// Charge la clé depuis le magasin de secrets ou en crée une nouvelle.
    public static func loadOrCreate(secretKey: String, in store: SecretStore) throws -> SymmetricVault {
        if let data = try store.get(secretKey), data.count == 32 {
            return SymmetricVault(key: SymmetricKey(data: data))
        }
        let key = SymmetricKey(size: .bits256)
        let raw = key.withUnsafeBytes { Data($0) }
        try store.set(raw, for: secretKey)
        return SymmetricVault(key: key)
    }

    public func seal(_ plaintext: Data) throws -> Data {
        do {
            guard let combined = try AES.GCM.seal(plaintext, using: key).combined else { throw TextuelError.chiffrement }
            return combined
        } catch { throw TextuelError.chiffrement }
    }

    public func open(_ ciphertext: Data) throws -> Data {
        do {
            return try AES.GCM.open(AES.GCM.SealedBox(combined: ciphertext), using: key)
        } catch { throw TextuelError.chiffrement }
    }

    public func sealString(_ s: String) throws -> Data { try seal(Data(s.utf8)) }
    public func openString(_ d: Data) throws -> String {
        guard let s = String(data: try open(d), encoding: .utf8) else { throw TextuelError.chiffrement }
        return s
    }
}

// MARK: - Mémoire sensible

public enum SecureMemory {
    /// Écrase le contenu d'un tampon. Best effort : Swift peut avoir copié la valeur ailleurs.
    public static func wipe(_ data: inout Data) {
        data.withUnsafeMutableBytes { buf in
            if let base = buf.baseAddress { memset_s(base, buf.count, 0, buf.count) }
        }
        data.removeAll()
    }
}

// MARK: - PCKE / aléa

public enum RandomBytes {
    public static func make(_ count: Int) -> Data {
        var d = Data(count: count)
        let status = d.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        precondition(status == errSecSuccess, "Générateur aléatoire indisponible")
        return d
    }

    public static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func sha256Base64URL(_ s: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(s.utf8))))
    }
}
