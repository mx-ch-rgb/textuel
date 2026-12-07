import Foundation
import TextuelKit
import Sanitizer
import Crypto
import Storage
import ProtocolAdapters

/// Logique métier : comptes, synchronisation, ingestion « texte brut absolu »,
/// quarantaine, actions sur les messages, recherche et file d'envoi.
public actor MailEngine {
    public nonisolated let database: MailDatabase
    private let quarantine: QuarantineStore?
    private let secrets: SecretStore
    private let factory: AdapterFactory
    private let clock: Clock
    private var settings: AppSettings
    private var stores: [UUID: MailStore] = [:]
    /// Corps conservés en mémoire seulement (mode bunker).
    private var volatileBodies: [String: String] = [:]
    private var processingOutbox = false

    /// Nombre de messages récupérés au maximum par dossier et par synchronisation.
    public var syncLimit = 200
    public static let maxSendAttempts = 8

    public init(database: MailDatabase, quarantine: QuarantineStore?, secrets: SecretStore,
                factory: AdapterFactory, clock: Clock = SystemClock()) {
        self.database = database
        self.quarantine = quarantine
        self.secrets = secrets
        self.factory = factory
        self.clock = clock
        self.settings = database.loadSettings()
    }

    // MARK: Réglages

    public func currentSettings() -> AppSettings { settings }

    public func updateSettings(_ new: AppSettings) throws {
        let enteringBunker = new.bunkerMode && !settings.bunkerMode
        settings = new
        try database.saveSettings(new)
        if enteringBunker {
            // Le mode bunker efface immédiatement les corps déjà conservés sur disque.
            try database.purgeBodies()
        }
        if let dir = try? DataDirectory.url(create: false) {
            DataDirectory.setExcludedFromBackup(dir, new.bunkerMode)
        }
    }

    // MARK: Comptes

    public func accounts() throws -> [Account] { try database.accounts() }

    /// Enregistre un compte et son secret (Keychain), puis vérifie la connexion.
    public func addAccount(_ account: Account, secret: String?, verify: Bool = true) async throws {
        if let secret {
            switch account.auth {
            case .appPassword: try secrets.setString(secret, for: SecretKey.password(account.id))
            case .bearerToken: try secrets.setString(secret, for: SecretKey.bearer(account.id))
            case .oauth2: break // jetons déjà stockés par le flux OAuth
            }
        }
        if verify {
            let store = try factory.store(for: account)
            do {
                let boxes = try await store.listMailboxes()
                await store.close()
                try database.saveAccount(account)
                try database.saveMailboxes(boxes, account: account.id)
            } catch {
                await store.close()
                try? removeSecrets(account.id)
                throw error
            }
        } else {
            try database.saveAccount(account)
        }
    }

    public func removeAccount(_ id: UUID) async throws {
        if let s = stores[id] { await s.close() }
        stores[id] = nil
        try database.deleteAccount(id)
        try removeSecrets(id)
    }

    private func removeSecrets(_ id: UUID) throws {
        try secrets.remove(SecretKey.password(id))
        try secrets.remove(SecretKey.bearer(id))
        try secrets.remove(SecretKey.oauthTokens(id))
    }

    private func store(_ account: Account) throws -> MailStore {
        if let s = stores[account.id] { return s }
        let s = try factory.store(for: account)
        stores[account.id] = s
        return s
    }

    public func mailboxes(_ account: UUID) throws -> [Mailbox] { try database.mailboxes(account: account) }

    // MARK: Synchronisation

    public func refreshMailboxes(_ account: Account) async throws -> [Mailbox] {
        let boxes = try await store(account).listMailboxes()
        try database.saveMailboxes(boxes, account: account.id)
        return try database.mailboxes(account: account.id)
    }

    /// Synchronise un dossier ; renvoie le nombre de nouveaux messages.
    @discardableResult
    public func sync(_ account: Account, mailbox: Mailbox) async throws -> Int {
        let s = try store(account)
        let cursor = try database.cursor(mailboxID: mailbox.id)
        let known = try database.remoteIDs(account: account.id, mailbox: mailbox.remoteID)
        let result = try await s.sync(mailbox: mailbox, since: cursor, known: known, limit: syncLimit)
        if result.resetRequired {
            SecureLog.info("Synchronisation : réinitialisation du dossier")
            try database.deleteMailboxMessages(account: account.id, mailbox: mailbox.remoteID)
        }
        if !result.removedRemoteIDs.isEmpty {
            try database.deleteMessages(ids: result.removedRemoteIDs.map {
                MailMessage.makeID(accountID: account.id, mailbox: mailbox.remoteID, remoteID: $0)
            })
        }
        for (rid, flags) in result.flagUpdates {
            try database.updateFlags(messageID: MailMessage.makeID(accountID: account.id, mailbox: mailbox.remoteID, remoteID: rid), flags: flags)
        }
        let ingested = try ingest(result.newMessages, account: account.id)
        try database.setCursor(result.cursor, mailboxID: mailbox.id)
        return ingested.count
    }

    /// Synchronise tous les dossiers d'un compte (boîte de réception d'abord).
    public func syncAll(_ account: Account) async throws -> Int {
        var boxes = try database.mailboxes(account: account.id)
        if boxes.isEmpty { boxes = try await refreshMailboxes(account) }
        // Boîte de réception d'abord, puis envoyés et brouillons, puis le reste.
        let order: [MailboxRole: Int] = [.inbox: 0, .sent: 1, .drafts: 2]
        boxes.sort { (order[$0.role] ?? 3) < (order[$1.role] ?? 3) }
        var total = 0
        // Indésirables, corbeille et dossiers virtuels (« Tous les messages »…) : pas de relève automatique.
        for b in boxes where b.role != .junk && b.role != .trash && b.role != .all {
            total += try await sync(account, mailbox: b)
        }
        return total
    }

    /// Passe chaque message brut par le moteur « texte brut absolu » et l'enregistre.
    public func ingest(_ remote: [RemoteMessage], account: UUID) throws -> [MailMessage] {
        let bunker = settings.bunkerMode
        var out: [MailMessage] = []
        for r in remote {
            let s = MessageSanitizer.sanitize(r.rawSource, policy: settings.attachmentPolicy, truncated: r.truncated)
            let id = MailMessage.makeID(accountID: account, mailbox: r.mailboxRemoteID, remoteID: r.remoteID)
            var report = s.report
            if settings.attachmentPolicy == .quarantine, let quarantine {
                for (i, a) in s.attachments.enumerated() {
                    guard let data = a.data else { continue }
                    do {
                        let qid = try quarantine.store(data, descriptor: a.descriptor, messageID: id, subject: s.subject,
                                                       from: s.from?.address ?? "", receivedAt: r.receivedAt ?? s.date ?? clock.now())
                        report.attachments[i].quarantineID = qid
                    } catch {
                        report.attachments[i].disposition = .rejected
                        report.parseWarnings.append("Mise en quarantaine impossible : pièce jointe rejetée")
                    }
                }
            }
            let m = MailMessage(
                id: id, accountID: account, mailboxRemoteID: r.mailboxRemoteID, remoteID: r.remoteID,
                from: s.from, to: s.to, cc: s.cc, replyTo: s.replyTo, subject: s.subject,
                date: s.date ?? r.receivedAt ?? clock.now(), messageIDHeader: s.messageID, flags: r.flags,
                snippet: bunker ? "" : s.snippet, body: s.body, report: report, links: s.links,
                fingerprint: s.fingerprint, pgp: s.pgp)
            if bunker { volatileBodies[id] = s.body }
            out.append(m)
        }
        try database.upsert(out, persistBody: !bunker)
        return out
    }

    /// Corps d'un message : base locale, mémoire (bunker) ou nouvelle récupération serveur.
    public func body(for message: MailMessage) async throws -> String {
        if let b = try database.body(messageID: message.id) { return b }
        if let b = volatileBodies[message.id] { return b }
        guard let account = try database.accounts().first(where: { $0.id == message.accountID }),
              let mailbox = try database.mailboxes(account: account.id).first(where: { $0.remoteID == message.mailboxRemoteID }),
              let remote = try await store(account).fetchMessage(remoteID: message.remoteID, in: mailbox) else {
            return ""
        }
        let s = MessageSanitizer.sanitize(remote.rawSource, policy: .reject, truncated: remote.truncated)
        if settings.bunkerMode {
            volatileBodies[message.id] = s.body
        } else {
            var m = message
            m.body = s.body
            try database.upsert([m], persistBody: true)
        }
        return s.body
    }

    /// Source MIME neutralisée (récupérée à la demande, jamais conservée).
    public func neutralizedSource(for message: MailMessage) async throws -> String {
        guard let account = try database.accounts().first(where: { $0.id == message.accountID }),
              let mailbox = try database.mailboxes(account: account.id).first(where: { $0.remoteID == message.mailboxRemoteID }),
              let remote = try await store(account).fetchMessage(remoteID: message.remoteID, in: mailbox) else {
            throw TextuelError.nonPrisEnCharge("source indisponible")
        }
        return NeutralizedSource.render(remote.rawSource)
    }

    /// Efface les corps gardés en mémoire (fermeture, verrouillage).
    public func wipeVolatile() { volatileBodies.removeAll() }

    // MARK: Actions

    private func context(_ m: MailMessage) throws -> (Account, Mailbox) {
        guard let a = try database.accounts().first(where: { $0.id == m.accountID }),
              let b = try database.mailboxes(account: a.id).first(where: { $0.remoteID == m.mailboxRemoteID }) else {
            throw TextuelError.nonPrisEnCharge("compte ou dossier introuvable")
        }
        return (a, b)
    }

    public func setSeen(_ m: MailMessage, _ seen: Bool) async throws {
        let (a, b) = try context(m)
        try await store(a).setFlag(.seen(seen), remoteIDs: [m.remoteID], in: b)
        var f = m.flags; f.seen = seen
        try database.updateFlags(messageID: m.id, flags: f)
    }

    public func setFlagged(_ m: MailMessage, _ flagged: Bool) async throws {
        let (a, b) = try context(m)
        try await store(a).setFlag(.flagged(flagged), remoteIDs: [m.remoteID], in: b)
        var f = m.flags; f.flagged = flagged
        try database.updateFlags(messageID: m.id, flags: f)
    }

    public func move(_ m: MailMessage, to dest: Mailbox) async throws {
        let (a, b) = try context(m)
        try await store(a).move(remoteIDs: [m.remoteID], from: b, to: dest)
        try database.deleteMessages(ids: [m.id])
        volatileBodies[m.id] = nil
    }

    public func delete(_ m: MailMessage) async throws {
        let (a, b) = try context(m)
        let trash = try database.mailboxes(account: a.id).first { $0.role == .trash }
        try await store(a).delete(remoteIDs: [m.remoteID], in: b, trash: trash)
        try database.deleteMessages(ids: [m.id])
        volatileBodies[m.id] = nil
    }

    // MARK: Recherche

    /// Recherche locale (en-têtes et corps déchiffrés), complétée par la recherche serveur
    /// si un dossier est précisé. Les résultats serveur non synchronisés ne sont pas affichés.
    public func search(_ query: String, account: UUID? = nil, mailbox: Mailbox? = nil, remote: Bool = false) async throws -> [MailMessage] {
        var hits = try database.search(query, account: account, includeAggregates: mailbox?.role == .all)
        if let mailbox { hits = hits.filter { $0.mailboxRemoteID == mailbox.remoteID && $0.accountID == mailbox.accountID } }
        if remote, let mailbox, let a = try database.accounts().first(where: { $0.id == mailbox.accountID }) {
            let ids = Set(try await store(a).search(query, in: mailbox))
            let present = Set(hits.map(\.id))
            let extra = try database.messages(account: a.id, mailbox: mailbox.remoteID)
                .filter { ids.contains($0.remoteID) && !present.contains($0.id) }
            hits += extra
        }
        return hits.sorted { $0.date > $1.date }
    }

    // MARK: File d'envoi

    /// Ajoute un message à la file d'envoi persistante puis tente l'envoi.
    /// Texte brut uniquement : le message est validé avant même d'être mis en file.
    public func enqueue(_ message: OutgoingMessage) async throws {
        _ = try PlainTextMessageBuilder.build(message)
        try database.saveOutbox(OutboxItem(message: message, nextAttempt: clock.now()))
        await processOutbox()
    }

    public func outbox() throws -> [OutboxItem] { try database.outbox() }

    public func removeFromOutbox(_ id: UUID) throws { try database.removeOutbox(id) }

    /// Remet un élément en échec définitif dans la file.
    public func retry(_ id: UUID) async throws {
        guard var item = try database.outbox().first(where: { $0.id == id }) else { return }
        item.attempts = 0
        item.nextAttempt = clock.now()
        item.lastError = nil
        try database.saveOutbox(item)
        await processOutbox()
    }

    /// Délai avant la tentative n : 5 s, 10 s, 20 s… plafonné à 15 min.
    public static func backoff(attempt: Int) -> Double {
        min(900, 5 * pow(2, Double(max(0, attempt - 1))))
    }

    /// Envoie les éléments arrivés à échéance. Les erreurs transitoires sont réessayées avec
    /// backoff exponentiel ; les autres (authentification, adresse refusée…) attendent l'utilisateur.
    public func processOutbox() async {
        guard !processingOutbox else { return }
        processingOutbox = true
        defer { processingOutbox = false }
        guard let items = try? database.outbox(), let accounts = try? database.accounts() else { return }
        for var item in items where item.nextAttempt <= clock.now() && item.attempts < Self.maxSendAttempts {
            guard let account = accounts.first(where: { $0.id == item.message.accountID }) else { continue }
            do {
                let transport = try factory.transport(for: account)
                try await transport.send(item.message)
                await transport.close()
                try database.removeOutbox(item.id)
                SecureLog.info("Message envoyé")
            } catch {
                item.attempts += 1
                let te = error as? TextuelError
                item.lastError = te?.errorDescription ?? "Erreur d’envoi"
                if te?.estTransitoire == true && item.attempts < Self.maxSendAttempts {
                    item.nextAttempt = clock.now().addingTimeInterval(Self.backoff(attempt: item.attempts))
                } else {
                    item.attempts = Self.maxSendAttempts // échec définitif : action de l'utilisateur requise
                }
                try? database.saveOutbox(item)
                SecureLog.error("Échec d’envoi (tentative \(item.attempts))")
            }
        }
    }

    /// Prochaine échéance de la file (pour planifier un réveil).
    public func nextOutboxDeadline() -> Date? {
        (try? database.outbox())?.filter { $0.attempts < Self.maxSendAttempts }.map(\.nextAttempt).min()
    }

    // MARK: Quarantaine

    public func quarantineEntries() throws -> [QuarantineEntry] { try quarantine?.entries() ?? [] }

    public func deleteQuarantined(_ id: UUID) throws { try quarantine?.delete(id) }

    public func closeAll() async {
        for s in stores.values { await s.close() }
        stores.removeAll()
        volatileBodies.removeAll()
    }
}
