import Foundation
import TextuelKit
import Sanitizer

public enum JMAPAuth: Sendable {
    case basic(user: String, password: String)
    case bearer(String)
}

public typealias JMAPAuthProvider = @Sendable () async throws -> JMAPAuth

/// Session JMAP (RFC 8620 §2).
public struct JMAPSession: Sendable {
    public var apiURL: URL
    public var downloadURL: String
    public var uploadURL: String
    public var accountID: String
    public var username: String
}

/// Adaptateur JMAP (RFC 8620 / RFC 8621) derrière `MailStore` et `MailTransport`.
/// Chaque message est téléchargé sous forme brute (message/rfc822) puis passe par
/// le même moteur « texte brut absolu » que l'IMAP.
public actor JMAPMailStore: MailStore, MailTransport {
    static let using = ["urn:ietf:params:jmap:core", "urn:ietf:params:jmap:mail", "urn:ietf:params:jmap:submission"]

    private let accountUUID: UUID
    private let sessionURL: URL
    private let auth: JMAPAuthProvider
    private let http: HTTPClient
    private var session: JMAPSession?
    private var mailboxCache: [Mailbox] = []

    public init(accountID: UUID, sessionURL: URL, auth: @escaping JMAPAuthProvider, http: HTTPClient = HTTPClient()) {
        self.accountUUID = accountID
        self.sessionURL = Self.normalizeSessionURL(sessionURL)
        self.auth = auth
        self.http = http
    }

    /// « exemple.fr » → https://exemple.fr/.well-known/jmap
    static func normalizeSessionURL(_ url: URL) -> URL {
        if url.path.isEmpty || url.path == "/" {
            var c = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            c.scheme = "https"
            c.path = "/.well-known/jmap"
            return c.url!
        }
        return url
    }

    private func authorize(_ req: inout URLRequest) async throws {
        switch try await auth() {
        case .basic(let u, let p):
            req.setValue("Basic " + Data("\(u):\(p)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        case .bearer(let t):
            req.setValue("Bearer " + t, forHTTPHeaderField: "Authorization")
        }
    }

    public func discover() async throws -> JMAPSession {
        if let session { return session }
        var req = URLRequest(url: sessionURL)
        try await authorize(&req)
        let obj = try await http.json(req)
        guard let api = (obj["apiUrl"] as? String).flatMap(URL.init(string:)),
              let download = obj["downloadUrl"] as? String,
              let upload = obj["uploadUrl"] as? String,
              let primary = obj["primaryAccounts"] as? [String: String],
              let accountID = primary["urn:ietf:params:jmap:mail"] else {
            throw TextuelError.reponseServeurInvalide("session JMAP incomplète")
        }
        let s = JMAPSession(apiURL: api, downloadURL: download, uploadURL: upload, accountID: accountID,
                            username: obj["username"] as? String ?? "")
        session = s
        return s
    }

    /// Appel de méthodes JMAP. Renvoie les réponses dans l'ordre.
    func call(_ calls: [(String, [String: Any])]) async throws -> [(String, [String: Any])] {
        let s = try await discover()
        var req = URLRequest(url: s.apiURL)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        try await authorize(&req)
        let methodCalls: [[Any]] = calls.enumerated().map { i, c in
            var args = c.1
            if args["accountId"] == nil { args["accountId"] = s.accountID }
            return [c.0, args, "c\(i)"]
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: ["using": Self.using, "methodCalls": methodCalls])
        let obj = try await http.json(req)
        guard let responses = obj["methodResponses"] as? [[Any]] else {
            throw TextuelError.reponseServeurInvalide("methodResponses absent")
        }
        return try responses.map { r in
            guard r.count >= 2, let name = r[0] as? String, let args = r[1] as? [String: Any] else {
                throw TextuelError.reponseServeurInvalide("réponse JMAP mal formée")
            }
            if name == "error" {
                let type = args["type"] as? String ?? "inconnue"
                if type == "cannotCalculateChanges" { throw TextuelError.resynchronisationRequise }
                throw TextuelError.commandeRefusee("JMAP \(type)")
            }
            return (name, args)
        }
    }

    // MARK: MailStore

    public func listMailboxes() async throws -> [Mailbox] {
        let r = try await call([("Mailbox/get", ["ids": NSNull(), "properties": ["id", "name", "role", "unreadEmails"]])])
        let list = r.first?.1["list"] as? [[String: Any]] ?? []
        let boxes: [Mailbox] = list.compactMap { m in
            guard let id = m["id"] as? String, let name = m["name"] as? String else { return nil }
            let role = MailboxRole.fromJMAP(m["role"] as? String)
            return Mailbox(accountID: accountUUID, remoteID: id, name: role == .inbox ? "Boîte de réception" : name,
                           role: role, unreadCount: m["unreadEmails"] as? Int ?? 0)
        }
        mailboxCache = boxes
        return boxes
    }

    public func sync(mailbox: Mailbox, since cursor: SyncCursor?, known: Set<String>, limit: Int) async throws -> SyncResult {
        var result = SyncResult()
        let props = ["id", "blobId", "keywords", "mailboxIds", "receivedAt"]
        if let cursor {
            do {
                let r = try await call([("Email/changes", ["sinceState": cursor.value, "maxChanges": 500])])
                let args = r[0].1
                let created = args["created"] as? [String] ?? []
                let updated = args["updated"] as? [String] ?? []
                let destroyed = args["destroyed"] as? [String] ?? []
                result.removedRemoteIDs = destroyed.filter { known.contains($0) }
                let ids = created + updated
                if !ids.isEmpty {
                    let g = try await call([("Email/get", ["ids": ids, "properties": props])])
                    for e in g[0].1["list"] as? [[String: Any]] ?? [] {
                        guard let id = e["id"] as? String else { continue }
                        let inBox = (e["mailboxIds"] as? [String: Any])?[mailbox.remoteID] != nil
                        if !inBox {
                            if known.contains(id) { result.removedRemoteIDs.append(id) }
                        } else if known.contains(id) {
                            result.flagUpdates[id] = Self.flags(e["keywords"])
                        } else if result.newMessages.count < limit {
                            result.newMessages.append(try await download(e, mailbox: mailbox))
                        }
                    }
                }
                result.cursor = SyncCursor(args["newState"] as? String ?? cursor.value)
                return result
            } catch TextuelError.resynchronisationRequise {
                result.resetRequired = true
            }
        }
        // Synchronisation initiale (ou après réinitialisation).
        let r = try await call([
            ("Email/query", ["filter": ["inMailbox": mailbox.remoteID],
                             "sort": [["property": "receivedAt", "isAscending": false]], "limit": limit]),
            ("Email/get", ["#ids": ["resultOf": "c0", "name": "Email/query", "path": "/ids"], "properties": props]),
        ])
        let getArgs = r.count > 1 ? r[1].1 : [:]
        let list = getArgs["list"] as? [[String: Any]] ?? []
        let serverIDs = Set(list.compactMap { $0["id"] as? String })
        for e in list {
            guard let id = e["id"] as? String else { continue }
            if known.contains(id) && !result.resetRequired {
                result.flagUpdates[id] = Self.flags(e["keywords"])
            } else {
                result.newMessages.append(try await download(e, mailbox: mailbox))
            }
        }
        if !result.resetRequired {
            // Les messages connus absents de la fenêtre récente ne sont pas supprimés par prudence,
            // sauf s'ils ne figurent plus du tout dans le dossier.
            let missing = known.subtracting(serverIDs)
            if !missing.isEmpty {
                let check = try await call([("Email/get", ["ids": Array(missing), "properties": ["id", "mailboxIds"]])])
                let notFound = check[0].1["notFound"] as? [String] ?? []
                let moved = (check[0].1["list"] as? [[String: Any]] ?? []).filter {
                    ($0["mailboxIds"] as? [String: Any])?[mailbox.remoteID] == nil
                }.compactMap { $0["id"] as? String }
                result.removedRemoteIDs = notFound + moved
            }
        }
        result.cursor = (getArgs["state"] as? String).map(SyncCursor.init)
        return result
    }

    private func download(_ e: [String: Any], mailbox: Mailbox) async throws -> RemoteMessage {
        guard let id = e["id"] as? String, let blob = e["blobId"] as? String else {
            throw TextuelError.reponseServeurInvalide("e-mail sans blobId")
        }
        let s = try await discover()
        let urlString = s.downloadURL
            .replacingOccurrences(of: "{accountId}", with: s.accountID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "")
            .replacingOccurrences(of: "{blobId}", with: blob.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "")
            .replacingOccurrences(of: "{name}", with: "message.eml")
            .replacingOccurrences(of: "{type}", with: "message%2Frfc822")
        guard let url = URL(string: urlString) else { throw TextuelError.reponseServeurInvalide("downloadUrl") }
        var req = URLRequest(url: url)
        try await authorize(&req)
        let (data, http) = try await http.send(req)
        guard (200..<300).contains(http.statusCode) else { throw TextuelError.commandeRefusee("téléchargement HTTP \(http.statusCode)") }
        let date = (e["receivedAt"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
        return RemoteMessage(remoteID: id, mailboxRemoteID: mailbox.remoteID, flags: Self.flags(e["keywords"]),
                             rawSource: data, receivedAt: date)
    }

    static func flags(_ keywords: Any?) -> MessageFlags {
        let k = keywords as? [String: Any] ?? [:]
        return MessageFlags(seen: k["$seen"] != nil, flagged: k["$flagged"] != nil, answered: k["$answered"] != nil)
    }

    public func fetchMessage(remoteID: String, in mailbox: Mailbox) async throws -> RemoteMessage? {
        let r = try await call([("Email/get", ["ids": [remoteID], "properties": ["id", "blobId", "keywords", "mailboxIds", "receivedAt"]])])
        guard let e = (r.first?.1["list"] as? [[String: Any]])?.first else { return nil }
        return try await download(e, mailbox: mailbox)
    }

    public func setFlag(_ change: FlagChange, remoteIDs: [String], in mailbox: Mailbox) async throws {
        let (key, on): (String, Bool) = {
            switch change {
            case .seen(let v): return ("keywords/$seen", v)
            case .flagged(let v): return ("keywords/$flagged", v)
            }
        }()
        var update: [String: Any] = [:]
        for id in remoteIDs { update[id] = [key: on ? true as Any : NSNull()] }
        try checkSet(try await call([("Email/set", ["update": update])]))
    }

    public func move(remoteIDs: [String], from: Mailbox, to: Mailbox) async throws {
        var update: [String: Any] = [:]
        for id in remoteIDs { update[id] = ["mailboxIds/\(from.remoteID)": NSNull(), "mailboxIds/\(to.remoteID)": true] }
        try checkSet(try await call([("Email/set", ["update": update])]))
    }

    public func delete(remoteIDs: [String], in mailbox: Mailbox, trash: Mailbox?) async throws {
        if let trash, trash.remoteID != mailbox.remoteID {
            try await move(remoteIDs: remoteIDs, from: mailbox, to: trash)
        } else {
            try checkSet(try await call([("Email/set", ["destroy": remoteIDs])]))
        }
    }

    private func checkSet(_ r: [(String, [String: Any])]) throws {
        for (_, args) in r {
            for key in ["notUpdated", "notDestroyed", "notCreated"] {
                if let failed = args[key] as? [String: Any], !failed.isEmpty {
                    throw TextuelError.commandeRefusee("JMAP \(key)")
                }
            }
        }
    }

    public func search(_ query: String, in mailbox: Mailbox) async throws -> [String] {
        let r = try await call([("Email/query", ["filter": ["inMailbox": mailbox.remoteID, "text": query], "limit": 200])])
        return r.first?.1["ids"] as? [String] ?? []
    }

    public func close() async { session = nil }

    // MARK: MailTransport

    /// Envoi : le message RFC 5322 est construit par `PlainTextMessageBuilder` (texte brut seul),
    /// téléversé, importé dans Brouillons puis soumis via EmailSubmission/set.
    public func send(_ message: OutgoingMessage) async throws {
        let raw = try PlainTextMessageBuilder.build(message)
        let s = try await discover()
        if mailboxCache.isEmpty { _ = try await listMailboxes() }
        guard let drafts = mailboxCache.first(where: { $0.role == .drafts }) else {
            throw TextuelError.nonPrisEnCharge("dossier Brouillons introuvable sur le serveur JMAP")
        }
        let sent = mailboxCache.first { $0.role == .sent }

        // Téléversement
        guard let uploadURL = URL(string: s.uploadURL.replacingOccurrences(of: "{accountId}", with: s.accountID)) else {
            throw TextuelError.reponseServeurInvalide("uploadUrl")
        }
        var up = URLRequest(url: uploadURL)
        up.httpMethod = "POST"
        up.setValue("message/rfc822", forHTTPHeaderField: "Content-Type")
        up.httpBody = raw
        try await authorize(&up)
        let upObj = try await http.json(up)
        guard let blobId = upObj["blobId"] as? String else { throw TextuelError.reponseServeurInvalide("blobId absent") }

        // Identité
        let ids = try await call([("Identity/get", ["ids": NSNull()])])
        let identities = ids.first?.1["list"] as? [[String: Any]] ?? []
        guard let identity = identities.first(where: { ($0["email"] as? String)?.lowercased() == message.from.address.lowercased() })
                ?? identities.first, let identityId = identity["id"] as? String else {
            throw TextuelError.nonPrisEnCharge("aucune identité d’envoi JMAP")
        }

        var onSuccess: [String: Any] = ["keywords/$draft": NSNull()]
        if let sent {
            onSuccess["mailboxIds/\(drafts.remoteID)"] = NSNull()
            onSuccess["mailboxIds/\(sent.remoteID)"] = true
        }
        let r = try await call([
            ("Email/import", ["emails": ["m": ["blobId": blobId, "mailboxIds": [drafts.remoteID: true],
                                               "keywords": ["$draft": true, "$seen": true]]]]),
            ("EmailSubmission/set", [
                "create": ["s": [
                    "identityId": identityId, "emailId": "#m",
                    "envelope": ["mailFrom": ["email": message.from.address],
                                 "rcptTo": message.allRecipients.map { ["email": $0.address] }],
                ]],
                "onSuccessUpdateEmail": ["#s": onSuccess],
            ]),
        ])
        if let notCreated = r.first?.1["notCreated"] as? [String: Any], !notCreated.isEmpty {
            throw TextuelError.commandeRefusee("import JMAP")
        }
        if r.count > 1, let notCreated = r[1].1["notCreated"] as? [String: Any], !notCreated.isEmpty {
            throw TextuelError.commandeRefusee("soumission JMAP")
        }
    }
}
