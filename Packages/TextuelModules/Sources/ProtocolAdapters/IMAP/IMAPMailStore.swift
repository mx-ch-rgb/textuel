import Foundation
import TextuelKit

/// Fournisseur d'identifiants (permet le rafraîchissement OAuth à chaque connexion).
public typealias IMAPCredentialProvider = @Sendable () async throws -> IMAPCredentials

/// Adaptateur IMAP derrière `MailStore`.
/// Synchronisation incrémentale : curseur « UIDVALIDITY:dernierUID ».
public actor IMAPMailStore: MailStore {
    private let endpoint: ServerEndpoint
    private let accountID: UUID
    private let credentials: IMAPCredentialProvider
    private let streamFactory: ByteStreamFactory
    private var client: IMAPClient?
    private var selected: String?
    /// Sérialise les opérations : l'acteur est réentrant, or une opération (SELECT puis FETCH…)
    /// dépend du dossier sélectionné et la connexion ne doit être ouverte qu'une fois.
    private let operationLock = AsyncSerialLock()
    /// Au-delà de cette taille, seul le début du message est récupéré.
    public var maxMessageSize = 25 * 1024 * 1024
    private let partialSize = 1024 * 1024
    private let batchSize = 25

    public init(accountID: UUID, endpoint: ServerEndpoint, credentials: @escaping IMAPCredentialProvider,
                streamFactory: @escaping ByteStreamFactory = TLSByteStream.factory) {
        self.accountID = accountID
        self.endpoint = endpoint
        self.credentials = credentials
        self.streamFactory = streamFactory
    }

    /// Connexion paresseuse ; une seule nouvelle tentative après une coupure.
    /// Toute l'opération s'exécute en exclusion mutuelle avec les autres opérations du compte.
    private func withClient<T: Sendable>(_ body: (IMAPClient) async throws -> T) async throws -> T {
        try await operationLock.withLock { try await withClientUnlocked(body) }
    }

    private func withClientUnlocked<T: Sendable>(_ body: (IMAPClient) async throws -> T) async throws -> T {
        for attempt in 0..<2 {
            do {
                let c = try await connectedClient()
                return try await body(c)
            } catch let e as TextuelError where e.estTransitoire && attempt == 0 {
                SecureLog.info("IMAP : connexion perdue, nouvelle tentative")
                await dropClient()
                continue
            } catch {
                if let e = error as? TextuelError, e.estTransitoire { await dropClient() }
                throw error
            }
        }
        throw TextuelError.connexionPerdue
    }

    private func connectedClient() async throws -> IMAPClient {
        if let client { return client }
        let c = IMAPClient(stream: streamFactory(endpoint))
        try await c.connect()
        try await c.authenticate(try await credentials())
        client = c
        selected = nil
        return c
    }

    private func dropClient() async {
        if let c = client { await c.logout() }
        client = nil
        selected = nil
    }

    private func select(_ c: IMAPClient, _ box: String) async throws -> IMAPMailboxInfo? {
        if selected == box { return nil }
        let info = try await c.select(box)
        selected = box
        return info
    }

    public func close() async { await operationLock.withLock { await dropClient() } }

    // MARK: MailStore

    public func listMailboxes() async throws -> [Mailbox] {
        let entries = try await withClient { try await $0.list() }
        return entries.compactMap { e in
            if e.attributes.contains("\\noselect") || e.attributes.contains("\\nonexistent") { return nil }
            let decoded = ModifiedUTF7.decode(e.name)
            let display = e.delimiter.flatMap { d in decoded.components(separatedBy: d).last } ?? decoded
            return Mailbox(accountID: accountID, remoteID: e.name,
                           name: e.name.uppercased() == "INBOX" ? "Boîte de réception" : display,
                           role: Self.role(name: decoded, attributes: e.attributes))
        }
    }

    static func role(name: String, attributes: Set<String>) -> MailboxRole {
        if name.uppercased() == "INBOX" { return .inbox }
        if attributes.contains("\\sent") { return .sent }
        if attributes.contains("\\drafts") { return .drafts }
        if attributes.contains("\\trash") { return .trash }
        if attributes.contains("\\junk") { return .junk }
        // RFC 6154 : dossiers virtuels (Gmail « Tous les messages », « Important », « Suivis »).
        if attributes.contains("\\all") || attributes.contains("\\flagged") || attributes.contains("\\important") { return .all }
        if attributes.contains("\\archive") { return .archive }
        let n = name.lowercased()
        if n.hasSuffix("sent") || n.contains("envoy") || n.contains("sent items") { return .sent }
        if n.contains("draft") || n.contains("brouillon") { return .drafts }
        if n.contains("trash") || n.contains("corbeille") || n.contains("deleted") { return .trash }
        if n.contains("junk") || n.contains("spam") || n.contains("indésirable") { return .junk }
        if n.contains("archive") { return .archive }
        return .other
    }

    public func sync(mailbox: Mailbox, since cursor: SyncCursor?, known: Set<String>, limit: Int) async throws -> SyncResult {
        try await withClient { c in
            // Re-sélection systématique : récupère UIDVALIDITY et l'état à jour.
            let info = try await c.select(mailbox.remoteID)
            selected = mailbox.remoteID
            let (previousValidity, lastUID) = Self.parseCursor(cursor)
            var result = SyncResult()
            var effectiveKnown = known
            var effectiveLast = lastUID
            if previousValidity != nil && previousValidity != info.uidValidity {
                result.resetRequired = true
                effectiveKnown = []
                effectiveLast = 0
            }

            let serverUIDs = info.exists == 0 ? [] : try await c.uidSearch("ALL")
            let serverSet = Set(serverUIDs.map(String.init))
            result.removedRemoteIDs = Array(effectiveKnown.subtracting(serverSet))

            // Nouveaux messages (les plus récents en premier lors de la première synchronisation).
            var newUIDs = serverUIDs.filter { $0 > effectiveLast && !effectiveKnown.contains(String($0)) }.sorted(by: >)
            if newUIDs.count > limit { newUIDs = Array(newUIDs.prefix(limit)) }

            for chunk in stride(from: 0, to: newUIDs.count, by: batchSize).map({ Array(newUIDs[$0..<min($0 + batchSize, newUIDs.count)]) }) {
                let set = UIDSet.string(chunk)
                let meta = try await c.uidFetch(set, items: "(UID RFC822.SIZE)")
                let small = meta.filter { ($0.size ?? 0) <= maxMessageSize }.map(\.uid)
                let large = meta.filter { ($0.size ?? 0) > maxMessageSize }.map(\.uid)
                if !small.isEmpty {
                    for m in try await c.uidFetch(UIDSet.string(small), items: "(UID FLAGS INTERNALDATE BODY.PEEK[])") {
                        result.newMessages.append(remote(m, mailbox: mailbox, truncated: false))
                    }
                }
                if !large.isEmpty {
                    for m in try await c.uidFetch(UIDSet.string(large), items: "(UID FLAGS INTERNALDATE BODY.PEEK[]<0.\(partialSize)>)") {
                        result.newMessages.append(remote(m, mailbox: mailbox, truncated: true))
                    }
                }
            }

            // Drapeaux des messages connus.
            let knownUIDs = effectiveKnown.compactMap(UInt32.init).filter { serverSet.contains(String($0)) }
            if let minKnown = knownUIDs.min() {
                for m in try await c.uidFetch("\(minKnown):*", items: "(UID FLAGS)") where effectiveKnown.contains(String(m.uid)) {
                    result.flagUpdates[String(m.uid)] = Self.flags(m.flags)
                }
            }
            let maxUID = max(effectiveLast, serverUIDs.max() ?? 0)
            result.cursor = SyncCursor("\(info.uidValidity):\(maxUID)")
            return result
        }
    }

    private func remote(_ m: IMAPFetchedMessage, mailbox: Mailbox, truncated: Bool) -> RemoteMessage {
        RemoteMessage(remoteID: String(m.uid), mailboxRemoteID: mailbox.remoteID, flags: Self.flags(m.flags),
                      rawSource: m.body ?? Data(), truncated: truncated, receivedAt: m.internalDate)
    }

    static func flags(_ f: [String]) -> MessageFlags {
        let l = Set(f.map { $0.lowercased() })
        return MessageFlags(seen: l.contains("\\seen"), flagged: l.contains("\\flagged"), answered: l.contains("\\answered"))
    }

    static func parseCursor(_ c: SyncCursor?) -> (UInt32?, UInt32) {
        guard let parts = c?.value.split(separator: ":"), parts.count == 2,
              let v = UInt32(parts[0]), let u = UInt32(parts[1]) else { return (nil, 0) }
        return (v, u)
    }

    private func uidSet(_ ids: [String]) -> String { UIDSet.string(ids.compactMap(UInt32.init)) }

    public func fetchMessage(remoteID: String, in mailbox: Mailbox) async throws -> RemoteMessage? {
        guard let uid = UInt32(remoteID) else { return nil }
        return try await withClient { c in
            _ = try await select(c, mailbox.remoteID)
            let meta = try await c.uidFetch("\(uid)", items: "(UID RFC822.SIZE)")
            guard let size = meta.first?.size else { return nil }
            let truncated = size > maxMessageSize
            let items = truncated ? "(UID FLAGS INTERNALDATE BODY.PEEK[]<0.\(partialSize)>)" : "(UID FLAGS INTERNALDATE BODY.PEEK[])"
            return try await c.uidFetch("\(uid)", items: items).first.map { remote($0, mailbox: mailbox, truncated: truncated) }
        }
    }

    public func setFlag(_ change: FlagChange, remoteIDs: [String], in mailbox: Mailbox) async throws {
        guard !remoteIDs.isEmpty else { return }
        try await withClient { c in
            _ = try await select(c, mailbox.remoteID)
            switch change {
            case .seen(let on): try await c.uidStore(uidSet(remoteIDs), add: on, flags: "\\Seen")
            case .flagged(let on): try await c.uidStore(uidSet(remoteIDs), add: on, flags: "\\Flagged")
            }
        }
    }

    public func move(remoteIDs: [String], from: Mailbox, to: Mailbox) async throws {
        guard !remoteIDs.isEmpty else { return }
        try await withClient { c in
            _ = try await select(c, from.remoteID)
            try await c.uidMove(uidSet(remoteIDs), to: to.remoteID)
        }
    }

    public func delete(remoteIDs: [String], in mailbox: Mailbox, trash: Mailbox?) async throws {
        guard !remoteIDs.isEmpty else { return }
        if let trash, trash.remoteID != mailbox.remoteID {
            try await move(remoteIDs: remoteIDs, from: mailbox, to: trash)
            return
        }
        try await withClient { c in
            _ = try await select(c, mailbox.remoteID)
            try await c.uidStore(uidSet(remoteIDs), add: true, flags: "\\Deleted")
            try await c.expunge(uidSet(remoteIDs))
        }
    }

    public func search(_ query: String, in mailbox: Mailbox) async throws -> [String] {
        try await withClient { c in
            _ = try await select(c, mailbox.remoteID)
            return try await c.uidSearchText(query).map(String.init)
        }
    }
}
