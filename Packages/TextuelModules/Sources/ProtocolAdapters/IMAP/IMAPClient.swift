import Foundation
import TextuelKit

public enum IMAPCredentials: Sendable {
    case password(user: String, password: String)
    case xoauth2(user: String, accessToken: String)
}

public struct IMAPMailboxInfo: Sendable {
    public var uidValidity: UInt32
    public var exists: Int
    public var uidNext: UInt32?
}

public struct IMAPFetchedMessage: Sendable {
    public var uid: UInt32
    public var flags: [String]
    public var size: Int?
    public var internalDate: Date?
    public var body: Data?
}

/// Client IMAP4rev1 minimal, sans dépendance. Une connexion par instance.
///
/// Concurrence : l'acteur est réentrant à chaque `await`. Chaque commande publique est donc
/// exécutée sous `commandLock` (FIFO), tenu de l'écriture jusqu'à la réponse taguée :
/// deux commandes ne s'entrelacent jamais sur la connexion. Les méthodes `…Unlocked`
/// supposent le verrou déjà tenu (il n'est pas réentrant).
public actor IMAPClient {
    private let stream: ByteStream
    private let commandLock = AsyncSerialLock()
    private var tagCounter = 0
    public private(set) var capabilities: Set<String> = []
    /// Taille maximale d'un littéral accepté (protection mémoire).
    private let maxLiteral = 64 * 1024 * 1024

    public init(stream: ByteStream) {
        self.stream = stream
    }

    // MARK: Connexion

    /// Exécute `body` avec la connexion pour soi seul.
    private func exclusive<T>(_ body: () async throws -> T) async throws -> T {
        try await commandLock.withLock(body)
    }

    public func connect() async throws {
        try await exclusive {
            try await stream.connect()
            let greeting = try await readResponse()
            guard greeting.isUntagged, let s = greeting.status, s == "OK" || s == "PREAUTH" else {
                throw TextuelError.reponseServeurInvalide("accueil IMAP inattendu")
            }
            try await refreshCapabilitiesUnlocked()
        }
    }

    public func refreshCapabilities() async throws {
        try await exclusive { try await refreshCapabilitiesUnlocked() }
    }

    private func refreshCapabilitiesUnlocked() async throws {
        let (untagged, _) = try await execute("CAPABILITY")
        var caps = Set<String>()
        for r in untagged where r.tokens.count > 1 && r.tokens[1].text?.uppercased() == "CAPABILITY" {
            r.tokens.dropFirst(2).compactMap(\.text).forEach { caps.insert($0.uppercased()) }
        }
        capabilities = caps
    }

    public func authenticate(_ creds: IMAPCredentials) async throws {
        try await exclusive { try await authenticateUnlocked(creds) }
    }

    private func authenticateUnlocked(_ creds: IMAPCredentials) async throws {
        switch creds {
        case .password(let user, let password):
            if capabilities.contains("LOGINDISABLED") {
                throw TextuelError.authentificationEchouee
            }
            let tag = nextTag()
            SecureLog.debug("IMAP > \(tag) LOGIN «masqué»")
            try await sendRaw(tag, parts: [.atom("LOGIN"), .string(user), .string(password)])
            let (_, done) = try await collect(tag: tag)
            guard done.status == "OK" else { throw TextuelError.authentificationEchouee }
        case .xoauth2(let user, let token):
            let sasl = Data("user=\(user)\u{01}auth=Bearer \(token)\u{01}\u{01}".utf8).base64EncodedString()
            let tag = nextTag()
            SecureLog.debug("IMAP > \(tag) AUTHENTICATE XOAUTH2 «masqué»")
            if capabilities.contains("SASL-IR") {
                try await stream.write(Data("\(tag) AUTHENTICATE XOAUTH2 \(sasl)\r\n".utf8))
            } else {
                try await stream.write(Data("\(tag) AUTHENTICATE XOAUTH2\r\n".utf8))
                let cont = try await readResponse()
                guard cont.isContinuation else { throw TextuelError.authentificationEchouee }
                try await stream.write(Data("\(sasl)\r\n".utf8))
            }
            while true {
                let r = try await readResponse()
                if r.isContinuation {
                    // Erreur SASL encodée : on répond par une ligne vide (RFC 7628).
                    try await stream.write(Data("\r\n".utf8))
                    continue
                }
                if r.tag == tag {
                    guard r.status == "OK" else { throw TextuelError.authentificationEchouee }
                    break
                }
            }
        }
        // Les capacités peuvent changer après authentification.
        try await refreshCapabilitiesUnlocked()
    }

    public func logout() async {
        await commandLock.withLock {
            _ = try? await execute("LOGOUT")
            stream.close()
        }
    }

    // MARK: Dossiers

    public struct ListEntry: Sendable {
        public var name: String
        public var attributes: Set<String>
        public var delimiter: String?
    }

    public func list() async throws -> [ListEntry] {
        let (untagged, _) = try await exclusive { try await execute("LIST \"\" \"*\"") }
        var result: [ListEntry] = []
        for r in untagged where r.tokens.count >= 5 && r.tokens[1].text?.uppercased() == "LIST" {
            let attrs = Set((r.tokens[2].list ?? []).compactMap { $0.text?.lowercased() })
            let delim = r.tokens[3].text
            guard let raw = r.tokens[4].text else { continue }
            result.append(ListEntry(name: raw, attributes: attrs, delimiter: delim))
        }
        return result
    }

    @discardableResult
    public func select(_ mailbox: String) async throws -> IMAPMailboxInfo {
        let (untagged, done) = try await exclusive {
            let tag = nextTag()
            SecureLog.debug("IMAP > \(tag) SELECT")
            try await sendRaw(tag, parts: [.atom("SELECT"), .string(mailbox)])
            return try await collect(tag: tag)
        }
        guard done.status == "OK" else { throw TextuelError.commandeRefusee("sélection du dossier") }
        var info = IMAPMailboxInfo(uidValidity: 0, exists: 0, uidNext: nil)
        for r in untagged {
            if r.tokens.count >= 3, r.tokens[2].text?.uppercased() == "EXISTS", let n = r.tokens[1].text.flatMap(Int.init) {
                info.exists = n
            }
            if let code = r.responseCode {
                let parts = code.split(separator: " ")
                if parts.first?.uppercased() == "UIDVALIDITY", parts.count > 1 { info.uidValidity = UInt32(parts[1]) ?? 0 }
                if parts.first?.uppercased() == "UIDNEXT", parts.count > 1 { info.uidNext = UInt32(parts[1]) }
            }
        }
        return info
    }

    // MARK: Messages

    public func uidSearch(_ criteria: String) async throws -> [UInt32] {
        let (untagged, done) = try await exclusive { try await execute("UID SEARCH \(criteria)") }
        guard done.status == "OK" else { throw TextuelError.commandeRefusee("recherche") }
        return parseSearch(untagged)
    }

    /// Recherche plein texte côté serveur (UTF-8 par littéral si nécessaire).
    public func uidSearchText(_ text: String) async throws -> [UInt32] {
        let ascii = text.unicodeScalars.allSatisfy { $0.value < 128 }
        var parts: [CommandPart] = [.atom("UID SEARCH")]
        if !ascii { parts.append(.atom("CHARSET UTF-8")) }
        parts += [.atom("TEXT"), .string(text)]
        let (untagged, done) = try await exclusive {
            let tag = nextTag()
            SecureLog.debug("IMAP > \(tag) UID SEARCH TEXT …")
            try await sendRaw(tag, parts: parts)
            return try await collect(tag: tag)
        }
        guard done.status == "OK" else { throw TextuelError.commandeRefusee("recherche") }
        return parseSearch(untagged)
    }

    private func parseSearch(_ untagged: [IMAPResponse]) -> [UInt32] {
        var uids: [UInt32] = []
        for r in untagged where r.tokens.count >= 2 && r.tokens[1].text?.uppercased() == "SEARCH" {
            uids += r.tokens.dropFirst(2).compactMap { $0.text.flatMap { UInt32($0) } }
        }
        return uids
    }

    /// Récupère des éléments pour un ensemble d'UID.
    /// `items` exemple : "(UID FLAGS RFC822.SIZE INTERNALDATE)" ou "(UID FLAGS BODY.PEEK[])".
    public func uidFetch(_ set: String, items: String) async throws -> [IMAPFetchedMessage] {
        let (untagged, done) = try await exclusive { try await execute("UID FETCH \(set) \(items)") }
        guard done.status == "OK" else { throw TextuelError.commandeRefusee("récupération des messages") }
        var result: [IMAPFetchedMessage] = []
        for r in untagged where r.tokens.count >= 4 && r.tokens[2].text?.uppercased() == "FETCH" {
            guard let attrs = r.tokens[3].list else { continue }
            var m = IMAPFetchedMessage(uid: 0, flags: [], size: nil, internalDate: nil, body: nil)
            var i = 0
            while i + 1 < attrs.count {
                let key = attrs[i].text?.uppercased() ?? ""
                let value = attrs[i + 1]
                switch key {
                case "UID": m.uid = value.text.flatMap { UInt32($0) } ?? 0
                case "FLAGS": m.flags = (value.list ?? []).compactMap(\.text)
                case "RFC822.SIZE": m.size = value.text.flatMap { Int($0) }
                case "INTERNALDATE": m.internalDate = value.text.flatMap(Self.parseInternalDate)
                default:
                    if key.hasPrefix("BODY[") { m.body = value.data }
                }
                i += 2
            }
            if m.uid != 0 { result.append(m) }
        }
        return result
    }

    public func uidStore(_ set: String, add: Bool, flags: String) async throws {
        try await exclusive { try await uidStoreUnlocked(set, add: add, flags: flags) }
    }

    private func uidStoreUnlocked(_ set: String, add: Bool, flags: String) async throws {
        let (_, done) = try await execute("UID STORE \(set) \(add ? "+" : "-")FLAGS.SILENT (\(flags))")
        guard done.status == "OK" else { throw TextuelError.commandeRefusee("modification des drapeaux") }
    }

    /// COPY + STORE + EXPUNGE (sans MOVE) forment une seule section exclusive.
    public func uidMove(_ set: String, to mailbox: String) async throws {
        try await exclusive { try await uidMoveUnlocked(set, to: mailbox) }
    }

    private func uidMoveUnlocked(_ set: String, to mailbox: String) async throws {
        let tag = nextTag()
        if capabilities.contains("MOVE") {
            try await sendRaw(tag, parts: [.atom("UID MOVE \(set)"), .string(mailbox)])
            let (_, done) = try await collect(tag: tag)
            guard done.status == "OK" else { throw TextuelError.commandeRefusee("déplacement") }
        } else {
            try await sendRaw(tag, parts: [.atom("UID COPY \(set)"), .string(mailbox)])
            let (_, done) = try await collect(tag: tag)
            guard done.status == "OK" else { throw TextuelError.commandeRefusee("copie") }
            try await uidStoreUnlocked(set, add: true, flags: "\\Deleted")
            try await expungeUnlocked(set)
        }
    }

    public func expunge(_ set: String) async throws {
        try await exclusive { try await expungeUnlocked(set) }
    }

    private func expungeUnlocked(_ set: String) async throws {
        let cmd = capabilities.contains("UIDPLUS") ? "UID EXPUNGE \(set)" : "EXPUNGE"
        let (_, done) = try await execute(cmd)
        guard done.status == "OK" else { throw TextuelError.commandeRefusee("suppression") }
    }

    public func noop() async throws {
        _ = try await exclusive { try await execute("NOOP") }
    }

    // MARK: Protocole bas niveau

    enum CommandPart {
        case atom(String)
        case string(String)
    }

    private func nextTag() -> String {
        tagCounter += 1
        return String(format: "T%04d", tagCounter)
    }

    /// Exécute une commande simple (sans chaîne utilisateur) et collecte la réponse.
    /// Suppose `commandLock` tenu.
    func execute(_ command: String) async throws -> ([IMAPResponse], IMAPResponse) {
        let tag = nextTag()
        SecureLog.debug("IMAP > \(tag) \(command)")
        try await stream.write(Data("\(tag) \(command)\r\n".utf8))
        return try await collect(tag: tag)
    }

    /// Envoie une commande dont certaines parties sont des chaînes : quotées si ASCII imprimable,
    /// sinon littéraux (avec attente de la continuation, ou LITERAL+).
    private func sendRaw(_ tag: String, parts: [CommandPart]) async throws {
        var line = Data("\(tag)".utf8)
        for p in parts {
            line.append(32)
            switch p {
            case .atom(let a):
                line.append(Data(a.utf8))
            case .string(let s):
                // Vérification sur les scalaires : en Swift, « \r\n » est UN seul Character.
                guard !s.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\0" }) else {
                    throw TextuelError.contenuRefuse("caractère interdit dans une commande IMAP")
                }
                let quotable = s.unicodeScalars.allSatisfy { $0.value >= 32 && $0.value < 127 }
                if quotable {
                    let escaped = s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                    line.append(Data("\"\(escaped)\"".utf8))
                } else {
                    let bytes = Data(s.utf8)
                    let nonSync = capabilities.contains("LITERAL+")
                    line.append(Data("{\(bytes.count)\(nonSync ? "+" : "")}\r\n".utf8))
                    try await stream.write(line)
                    line = Data()
                    if !nonSync {
                        let r = try await readResponse()
                        guard r.isContinuation else { throw TextuelError.commandeRefusee("littéral refusé") }
                    }
                    line.append(bytes)
                }
            }
        }
        line.append(Data("\r\n".utf8))
        try await stream.write(line)
    }

    private func collect(tag: String) async throws -> ([IMAPResponse], IMAPResponse) {
        var untagged: [IMAPResponse] = []
        while true {
            let r = try await readResponse()
            if r.tag == tag {
                SecureLog.debug("IMAP < \(tag) \(r.status ?? "?")")
                if r.status == "BAD" { throw TextuelError.commandeRefusee(r.humanText.prefix(120).description) }
                return (untagged, r)
            }
            if r.isUntagged, r.status == "BYE" { throw TextuelError.connexionPerdue }
            untagged.append(r)
        }
    }

    func readResponse() async throws -> IMAPResponse {
        var segments: [IMAPSegment] = []
        var first: String?
        while true {
            let line = try await stream.readLine()
            if first == nil { first = String(decoding: line.prefix(1024), as: UTF8.self) }
            segments.append(.line(line))
            if let n = IMAPParser.literalSize(line) {
                guard n <= maxLiteral else { throw TextuelError.reponseServeurInvalide("littéral trop volumineux") }
                segments.append(.literal(try await stream.read(count: n)))
                continue
            }
            break
        }
        return IMAPResponse(tokens: try IMAPParser.parse(segments), firstLine: first ?? "")
    }

    static func parseInternalDate(_ s: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "d-MMM-yyyy HH:mm:ss Z"
        return f.date(from: s.trimmingCharacters(in: .whitespaces))
    }
}

/// Utilitaire : ensemble d'UID compact « 1:5,8,10:12 ».
public enum UIDSet {
    public static func string(_ uids: [UInt32]) -> String {
        let sorted = Array(Set(uids)).sorted()
        guard var start = sorted.first else { return "" }
        var prev = start
        var parts: [String] = []
        for u in sorted.dropFirst() {
            if u == prev + 1 { prev = u; continue }
            parts.append(start == prev ? "\(start)" : "\(start):\(prev)")
            start = u; prev = u
        }
        parts.append(start == prev ? "\(start)" : "\(start):\(prev)")
        return parts.joined(separator: ",")
    }
}
