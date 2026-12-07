import Foundation

/// État de synchronisation opaque, propre à chaque protocole
/// (UIDVALIDITY/UID pour IMAP, state string pour JMAP, deltaLink pour Graph).
public struct SyncCursor: Codable, Sendable, Hashable {
    public var value: String
    public init(_ value: String) { self.value = value }
}

public struct SyncResult: Sendable {
    public var newMessages: [RemoteMessage]
    public var flagUpdates: [String: MessageFlags]
    /// Identifiants distants supprimés côté serveur.
    public var removedRemoteIDs: [String]
    public var cursor: SyncCursor?
    /// Si vrai, l'état local doit être purgé (ex. UIDVALIDITY changé).
    public var resetRequired: Bool

    public init(newMessages: [RemoteMessage] = [], flagUpdates: [String: MessageFlags] = [:],
                removedRemoteIDs: [String] = [], cursor: SyncCursor? = nil, resetRequired: Bool = false) {
        self.newMessages = newMessages
        self.flagUpdates = flagUpdates
        self.removedRemoteIDs = removedRemoteIDs
        self.cursor = cursor
        self.resetRequired = resetRequired
    }
}

public enum FlagChange: Sendable, Hashable {
    case seen(Bool)
    case flagged(Bool)
}

/// Lecture et gestion des messages côté serveur. Un adaptateur par protocole.
public protocol MailStore: Sendable {
    func listMailboxes() async throws -> [Mailbox]
    /// Synchronisation incrémentale d'un dossier à partir d'un curseur.
    /// `known` : identifiants distants déjà présents localement (détection des suppressions).
    func sync(mailbox: Mailbox, since cursor: SyncCursor?, known: Set<String>, limit: Int) async throws -> SyncResult
    /// Récupère un message brut (mode bunker : les corps ne sont pas conservés localement).
    func fetchMessage(remoteID: String, in mailbox: Mailbox) async throws -> RemoteMessage?
    func setFlag(_ change: FlagChange, remoteIDs: [String], in mailbox: Mailbox) async throws
    func move(remoteIDs: [String], from: Mailbox, to: Mailbox) async throws
    func delete(remoteIDs: [String], in mailbox: Mailbox, trash: Mailbox?) async throws
    /// Recherche côté serveur ; renvoie les identifiants distants.
    func search(_ query: String, in mailbox: Mailbox) async throws -> [String]
    func close() async
}

/// Envoi de messages. Texte brut uniquement.
public protocol MailTransport: Sendable {
    func send(_ message: OutgoingMessage) async throws
    func close() async
}

/// Accès aux secrets (Keychain en production, mémoire en test).
public protocol SecretStore: Sendable {
    func set(_ secret: Data, for key: String) throws
    func get(_ key: String) throws -> Data?
    func remove(_ key: String) throws
}

public extension SecretStore {
    func setString(_ s: String, for key: String) throws { try set(Data(s.utf8), for: key) }
    func getString(_ key: String) throws -> String? {
        try get(key).flatMap { String(data: $0, encoding: .utf8) }
    }
}

/// Clés de secrets normalisées par compte.
public enum SecretKey {
    public static func password(_ account: UUID) -> String { "account.\(account.uuidString).password" }
    public static func oauthTokens(_ account: UUID) -> String { "account.\(account.uuidString).oauth" }
    public static func bearer(_ account: UUID) -> String { "account.\(account.uuidString).bearer" }
    public static let databaseKey = "storage.database.key"
    public static let quarantineKey = "storage.quarantine.key"
}

/// Horloge injectable (tests de file d'envoi et de backoff).
public protocol Clock: Sendable {
    func now() -> Date
    func sleep(seconds: Double) async throws
}

public struct SystemClock: Clock {
    public init() {}
    public func now() -> Date { Date() }
    public func sleep(seconds: Double) async throws {
        try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
    }
}
