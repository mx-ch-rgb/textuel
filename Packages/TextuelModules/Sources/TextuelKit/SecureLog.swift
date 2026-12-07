import Foundation
import os

/// Journalisation sans secret.
/// - Tous les messages passent par `redact` (mots de passe, jetons, en-têtes d'authentification).
/// - Les arguments dynamiques sont marqués `.private` dans le journal unifié.
/// - Un collecteur optionnel permet aux tests de vérifier qu'aucun secret n'est journalisé.
public enum SecureLog {
    private static let logger = Logger(subsystem: "app.textuel", category: "textuel")
    private static let lock = NSLock()
    nonisolated(unsafe) private static var sinks: [UUID: @Sendable (String) -> Void] = [:]

    public static func debug(_ message: String) { emit(message, level: .debug) }
    public static func info(_ message: String) { emit(message, level: .info) }
    public static func error(_ message: String) { emit(message, level: .error) }

    private static func emit(_ message: String, level: OSLogType) {
        let clean = redact(message)
        logger.log(level: level, "\(clean, privacy: .private)")
        lock.lock()
        let current = Array(sinks.values)
        lock.unlock()
        current.forEach { $0(clean) }
    }

    /// Ajoute un collecteur (tests). Renvoie un jeton pour le retirer.
    @discardableResult
    public static func addSink(_ sink: @escaping @Sendable (String) -> Void) -> UUID {
        let id = UUID()
        lock.lock(); sinks[id] = sink; lock.unlock()
        return id
    }

    public static func removeSink(_ id: UUID) {
        lock.lock(); sinks[id] = nil; lock.unlock()
    }

    /// Masque les secrets connus dans une chaîne (commandes IMAP/SMTP, en-têtes HTTP, URL).
    public static func redact(_ input: String) -> String {
        var s = input
        let patterns: [(String, String)] = [
            // IMAP : a1 LOGIN user "pass"  /  AUTHENTICATE XOAUTH2 <b64>
            (#"(?i)(\bLOGIN\s+)(\S+)\s+.*"#, "$1$2 «masqué»"),
            (#"(?i)(\bAUTHENTICATE\s+\S+\s+)(\S+)"#, "$1«masqué»"),
            // SMTP : AUTH PLAIN <b64> / AUTH XOAUTH2 <b64>
            (#"(?i)(\bAUTH\s+\S+\s+)(\S+)"#, "$1«masqué»"),
            // En-têtes HTTP
            (#"(?i)(authorization\s*[:=]\s*)(\S+(\s+\S+)?)"#, "$1«masqué»"),
            // Paramètres de jetons / mots de passe
            (#"(?i)((access_token|refresh_token|id_token|client_secret|password|passwd|code_verifier|code)\"?\s*[=:]\s*\"?)([^\s&\"]+)"#, "$1«masqué»"),
        ]
        for (pattern, template) in patterns {
            if let re = try? NSRegularExpression(pattern: pattern) {
                s = re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
            }
        }
        return s
    }
}
