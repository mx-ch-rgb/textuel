import Foundation
import TextuelKit
import Crypto

/// Élément de la file d'envoi persistante.
public struct OutboxItem: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID { message.id }
    public var message: OutgoingMessage
    public var attempts: Int
    public var nextAttempt: Date
    public var lastError: String?

    public init(message: OutgoingMessage, attempts: Int = 0, nextAttempt: Date = Date(), lastError: String? = nil) {
        self.message = message
        self.attempts = attempts
        self.nextAttempt = nextAttempt
        self.lastError = lastError
    }
}

public struct QuarantineEntry: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var messageID: String
    public var messageSubject: String
    public var messageFrom: String
    public var descriptor: AttachmentDescriptor
    public var receivedAt: Date
}

/// Base locale. Les colonnes sensibles (adresses, objets, corps, dossiers, comptes, file d'envoi)
/// sont chiffrées en AES-256-GCM ; seules les métadonnées techniques (dates, drapeaux, UID) sont en clair.
public final class MailDatabase: @unchecked Sendable {
    private let conn: SQLiteConnection
    private let vault: SymmetricVault
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    /// Cache mémoire des en-têtes déchiffrés (recherche rapide).
    private var headerCache: [String: MailMessage] = [:]
    private let cacheLock = NSLock()

    public static let schemaVersion = 1

    public init(path: String, vault: SymmetricVault) throws {
        self.conn = try SQLiteConnection(path: path)
        self.vault = vault
        try migrate()
    }

    /// Base par défaut dans Application Support/Textuel.
    public static func openDefault(secrets: SecretStore) throws -> MailDatabase {
        let dir = try DataDirectory.url()
        let vault = try SymmetricVault.loadOrCreate(secretKey: SecretKey.databaseKey, in: secrets)
        return try MailDatabase(path: dir.appendingPathComponent("textuel.sqlite").path, vault: vault)
    }

    private func migrate() throws {
        try conn.execute("""
        CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value BLOB);
        CREATE TABLE IF NOT EXISTS accounts (id TEXT PRIMARY KEY, payload BLOB NOT NULL, position INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE IF NOT EXISTS mailboxes (
            id TEXT PRIMARY KEY, account_id TEXT NOT NULL, payload BLOB NOT NULL, cursor BLOB
        );
        CREATE TABLE IF NOT EXISTS messages (
            id TEXT PRIMARY KEY, account_id TEXT NOT NULL, mailbox TEXT NOT NULL, remote_id TEXT NOT NULL,
            date REAL NOT NULL, seen INTEGER NOT NULL, flagged INTEGER NOT NULL,
            header BLOB NOT NULL, body BLOB
        );
        CREATE INDEX IF NOT EXISTS idx_messages_box ON messages(account_id, mailbox, date DESC);
        CREATE TABLE IF NOT EXISTS outbox (
            id TEXT PRIMARY KEY, account_id TEXT NOT NULL, payload BLOB NOT NULL,
            attempts INTEGER NOT NULL, next_attempt REAL NOT NULL, last_error BLOB
        );
        CREATE TABLE IF NOT EXISTS quarantine (id TEXT PRIMARY KEY, message_id TEXT NOT NULL, payload BLOB NOT NULL);
        """)
        try conn.run("INSERT OR IGNORE INTO meta(key, value) VALUES('schema', ?)", [.text(String(Self.schemaVersion))])
    }

    private func seal<T: Encodable>(_ v: T) throws -> Data { try vault.seal(encoder.encode(v)) }
    private func open<T: Decodable>(_ d: Data, as: T.Type) throws -> T { try decoder.decode(T.self, from: vault.open(d)) }

    // MARK: Réglages

    public func loadSettings() -> AppSettings {
        var s = AppSettings()
        try? conn.query("SELECT value FROM meta WHERE key='settings'") { row in
            if let b = row.blob(0), let v = try? open(b, as: AppSettings.self) { s = v }
        }
        return s
    }

    public func saveSettings(_ s: AppSettings) throws {
        try conn.run("INSERT OR REPLACE INTO meta(key, value) VALUES('settings', ?)", [.blob(seal(s))])
    }

    // MARK: Comptes

    public func accounts() throws -> [Account] {
        var result: [Account] = []
        try conn.query("SELECT payload FROM accounts ORDER BY position, rowid") { row in
            if let b = row.blob(0) { result.append(try open(b, as: Account.self)) }
        }
        return result
    }

    public func saveAccount(_ a: Account) throws {
        try conn.run("INSERT OR REPLACE INTO accounts(id, payload) VALUES(?, ?)", [.text(a.id.uuidString), .blob(seal(a))])
    }

    /// Supprime un compte et toutes ses données locales.
    public func deleteAccount(_ id: UUID) throws {
        let key = SQLValue.text(id.uuidString)
        try conn.transaction {
            try conn.run("DELETE FROM accounts WHERE id=?", [key])
            try conn.run("DELETE FROM mailboxes WHERE account_id=?", [key])
            try conn.run("DELETE FROM messages WHERE account_id=?", [key])
            try conn.run("DELETE FROM outbox WHERE account_id=?", [key])
        }
        cacheLock.lock(); headerCache = headerCache.filter { $0.value.accountID != id }; cacheLock.unlock()
    }

    // MARK: Dossiers

    public func mailboxes(account: UUID) throws -> [Mailbox] {
        var result: [Mailbox] = []
        try conn.query("SELECT payload FROM mailboxes WHERE account_id=?", [.text(account.uuidString)]) { row in
            if let b = row.blob(0) { result.append(try open(b, as: Mailbox.self)) }
        }
        return result.sorted { sortKey($0) < sortKey($1) }
    }

    private func sortKey(_ m: Mailbox) -> String {
        let order: [MailboxRole: String] = [.inbox: "0", .drafts: "1", .sent: "2", .archive: "3", .junk: "4", .trash: "5", .other: "6", .all: "7"]
        return (order[m.role] ?? "9") + m.name.lowercased()
    }

    public func saveMailboxes(_ boxes: [Mailbox], account: UUID) throws {
        try conn.transaction {
            let ids = Set(boxes.map(\.id))
            var existing: [String] = []
            try conn.query("SELECT id FROM mailboxes WHERE account_id=?", [.text(account.uuidString)]) { row in
                if let id = row.text(0) { existing.append(id) }
            }
            for id in existing where !ids.contains(id) {
                try conn.run("DELETE FROM mailboxes WHERE id=?", [.text(id)])
            }
            for b in boxes {
                try conn.run("""
                INSERT INTO mailboxes(id, account_id, payload) VALUES(?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET payload=excluded.payload
                """, [.text(b.id), .text(account.uuidString), .blob(seal(b))])
            }
        }
    }

    public func cursor(mailboxID: String) throws -> SyncCursor? {
        var c: SyncCursor?
        try conn.query("SELECT cursor FROM mailboxes WHERE id=?", [.text(mailboxID)]) { row in
            if let b = row.blob(0), !b.isEmpty { c = try open(b, as: SyncCursor.self) }
        }
        return c
    }

    public func setCursor(_ c: SyncCursor?, mailboxID: String) throws {
        try conn.run("UPDATE mailboxes SET cursor=? WHERE id=?", [try c.map { .blob(try seal($0)) } ?? .null, .text(mailboxID)])
    }

    // MARK: Messages

    private struct StoredHeader: Codable {
        var message: MailMessage
    }

    /// Enregistre un message. `persistBody=false` (mode bunker) : le corps n'est jamais écrit sur disque.
    public func upsert(_ messages: [MailMessage], persistBody: Bool) throws {
        try conn.transaction {
            for m in messages {
                var header = m
                header.body = nil
                let body: SQLValue = try (persistBody ? m.body : nil).map { .blob(try vault.sealString($0)) } ?? .null
                try conn.run("""
                INSERT INTO messages(id, account_id, mailbox, remote_id, date, seen, flagged, header, body)
                VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET date=excluded.date, seen=excluded.seen, flagged=excluded.flagged,
                    header=excluded.header, body=COALESCE(excluded.body, messages.body)
                """, [.text(m.id), .text(m.accountID.uuidString), .text(m.mailboxRemoteID), .text(m.remoteID),
                      .real(m.date.timeIntervalSince1970), .int(m.flags.seen ? 1 : 0), .int(m.flags.flagged ? 1 : 0),
                      .blob(seal(StoredHeader(message: header))), body])
                cacheLock.lock(); headerCache[m.id] = header; cacheLock.unlock()
            }
        }
    }

    public func messages(account: UUID, mailbox: String, limit: Int = 10_000) throws -> [MailMessage] {
        var result: [MailMessage] = []
        try conn.query("""
        SELECT id, header, seen, flagged FROM messages WHERE account_id=? AND mailbox=? ORDER BY date DESC LIMIT ?
        """, [.text(account.uuidString), .text(mailbox), .int(Int64(limit))]) { row in
            guard let id = row.text(0), let b = row.blob(1) else { return }
            var m = try cachedHeader(id: id, blob: b)
            m.flags.seen = row.int(2) == 1
            m.flags.flagged = row.int(3) == 1
            result.append(m)
        }
        return result
    }

    /// Tous les messages (en-têtes) — filtres globaux et recherche.
    /// Les copies issues des dossiers virtuels (Gmail « Tous les messages »…) sont exclues :
    /// chaque message n'apparaît qu'une fois, dans son dossier réel.
    public func allMessages(account: UUID? = nil) throws -> [MailMessage] {
        let aggregates = try aggregateMailboxKeys(account: account)
        return try allMessagesIncludingAggregates(account: account).filter {
            !aggregates.contains("\($0.accountID.uuidString)/\($0.mailboxRemoteID)")
        }
    }

    /// Identifiants `accountID/remoteID` des dossiers virtuels.
    private func aggregateMailboxKeys(account: UUID?) throws -> Set<String> {
        var keys: Set<String> = []
        let sql = account == nil ? "SELECT payload FROM mailboxes" : "SELECT payload FROM mailboxes WHERE account_id=?"
        try conn.query(sql, account.map { [.text($0.uuidString)] } ?? []) { row in
            if let b = row.blob(0) {
                let m = try open(b, as: Mailbox.self)
                if m.role == .all { keys.insert(m.id) }
            }
        }
        return keys
    }

    private func allMessagesIncludingAggregates(account: UUID?) throws -> [MailMessage] {
        var result: [MailMessage] = []
        let sql = account == nil
            ? "SELECT id, header, seen, flagged FROM messages ORDER BY date DESC"
            : "SELECT id, header, seen, flagged FROM messages WHERE account_id=? ORDER BY date DESC"
        try conn.query(sql, account.map { [.text($0.uuidString)] } ?? []) { row in
            guard let id = row.text(0), let b = row.blob(1) else { return }
            var m = try cachedHeader(id: id, blob: b)
            m.flags.seen = row.int(2) == 1
            m.flags.flagged = row.int(3) == 1
            result.append(m)
        }
        return result
    }

    private func cachedHeader(id: String, blob: Data) throws -> MailMessage {
        cacheLock.lock()
        if let m = headerCache[id] { cacheLock.unlock(); return m }
        cacheLock.unlock()
        let m = try open(blob, as: StoredHeader.self).message
        cacheLock.lock(); headerCache[id] = m; cacheLock.unlock()
        return m
    }

    public func body(messageID: String) throws -> String? {
        var body: String?
        try conn.query("SELECT body FROM messages WHERE id=?", [.text(messageID)]) { row in
            if let b = row.blob(0), !b.isEmpty { body = try vault.openString(b) }
        }
        return body
    }

    public func remoteIDs(account: UUID, mailbox: String) throws -> Set<String> {
        var ids = Set<String>()
        try conn.query("SELECT remote_id FROM messages WHERE account_id=? AND mailbox=?",
                       [.text(account.uuidString), .text(mailbox)]) { row in
            if let r = row.text(0) { ids.insert(r) }
        }
        return ids
    }

    public func updateFlags(messageID: String, flags: MessageFlags) throws {
        try conn.run("UPDATE messages SET seen=?, flagged=? WHERE id=?",
                     [.int(flags.seen ? 1 : 0), .int(flags.flagged ? 1 : 0), .text(messageID)])
        cacheLock.lock(); headerCache[messageID]?.flags = flags; cacheLock.unlock()
    }

    public func deleteMessages(ids: [String]) throws {
        try conn.transaction {
            for id in ids { try conn.run("DELETE FROM messages WHERE id=?", [.text(id)]) }
        }
        cacheLock.lock(); ids.forEach { headerCache[$0] = nil }; cacheLock.unlock()
    }

    public func deleteMailboxMessages(account: UUID, mailbox: String) throws {
        let ids = try remoteIDs(account: account, mailbox: mailbox)
            .map { MailMessage.makeID(accountID: account, mailbox: mailbox, remoteID: $0) }
        try deleteMessages(ids: ids)
    }

    /// Efface tous les corps conservés (activation du mode bunker).
    public func purgeBodies() throws {
        try conn.run("UPDATE messages SET body=NULL")
        try conn.execute("VACUUM")
    }

    public func messageCount() throws -> Int {
        var n = 0
        try conn.query("SELECT COUNT(*) FROM messages") { n = Int($0.int(0)) }
        return n
    }

    /// Recherche locale sur les en-têtes, l'extrait et (si conservé) le corps.
    /// Insensible à la casse et aux accents.
    public func search(_ query: String, account: UUID? = nil, includeBodies: Bool = true,
                       includeAggregates: Bool = false) throws -> [MailMessage] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        let opts: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        var hits: [MailMessage] = []
        let pool = includeAggregates ? try allMessagesIncludingAggregates(account: account) : try allMessages(account: account)
        for m in pool {
            let hay = [m.subject, m.from?.affichage ?? "", m.to.map(\.affichage).joined(separator: " "), m.snippet]
            if hay.contains(where: { $0.range(of: q, options: opts) != nil }) {
                hits.append(m); continue
            }
            if includeBodies, let body = try body(messageID: m.id), body.range(of: q, options: opts) != nil {
                hits.append(m)
            }
        }
        return hits
    }

    // MARK: File d'envoi

    public func outbox() throws -> [OutboxItem] {
        var items: [OutboxItem] = []
        try conn.query("SELECT payload, attempts, next_attempt, last_error FROM outbox ORDER BY next_attempt") { row in
            guard let b = row.blob(0) else { return }
            let msg = try open(b, as: OutgoingMessage.self)
            let err = row.blob(3).flatMap { try? vault.openString($0) }
            items.append(OutboxItem(message: msg, attempts: Int(row.int(1)),
                                    nextAttempt: Date(timeIntervalSince1970: row.real(2)), lastError: err))
        }
        return items
    }

    public func saveOutbox(_ item: OutboxItem) throws {
        try conn.run("""
        INSERT OR REPLACE INTO outbox(id, account_id, payload, attempts, next_attempt, last_error) VALUES(?, ?, ?, ?, ?, ?)
        """, [.text(item.id.uuidString), .text(item.message.accountID.uuidString), .blob(seal(item.message)),
              .int(Int64(item.attempts)), .real(item.nextAttempt.timeIntervalSince1970),
              try item.lastError.map { .blob(try vault.sealString($0)) } ?? .null])
    }

    public func removeOutbox(_ id: UUID) throws {
        try conn.run("DELETE FROM outbox WHERE id=?", [.text(id.uuidString)])
    }

    // MARK: Quarantaine (métadonnées)

    public func quarantineEntries() throws -> [QuarantineEntry] {
        var r: [QuarantineEntry] = []
        try conn.query("SELECT payload FROM quarantine") { row in
            if let b = row.blob(0) { r.append(try open(b, as: QuarantineEntry.self)) }
        }
        return r.sorted { $0.receivedAt > $1.receivedAt }
    }

    public func saveQuarantine(_ e: QuarantineEntry) throws {
        try conn.run("INSERT OR REPLACE INTO quarantine(id, message_id, payload) VALUES(?, ?, ?)",
                     [.text(e.id.uuidString), .text(e.messageID), .blob(seal(e))])
    }

    public func removeQuarantine(_ id: UUID) throws {
        try conn.run("DELETE FROM quarantine WHERE id=?", [.text(id.uuidString)])
    }
}
