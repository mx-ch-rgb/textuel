import Foundation
import TextuelKit
import Sanitizer

public typealias BearerTokenProvider = @Sendable () async throws -> String

/// Adaptateur Microsoft Graph (Microsoft 365 / Outlook.com) derrière `MailStore` et `MailTransport`.
/// - lecture : MIME brut via `/messages/{id}/$value`, assaini comme tout autre message ;
/// - envoi : MIME texte brut via `/me/sendMail` (jamais de pièce jointe) ;
/// - synchronisation : requêtes delta (deltaLink conservé comme curseur).
public actor GraphMailStore: MailStore, MailTransport {
    public static let defaultBase = URL(string: "https://graph.microsoft.com/v1.0")!
    private let accountID: UUID
    private let token: BearerTokenProvider
    private let http: HTTPClient
    private let base: URL
    private var wellKnown: [String: MailboxRole] = [:]
    private var mailboxCache: [Mailbox] = []

    public init(accountID: UUID, token: @escaping BearerTokenProvider, http: HTTPClient = HTTPClient(),
                base: URL = GraphMailStore.defaultBase) {
        self.accountID = accountID
        self.token = token
        self.http = http
        self.base = base
    }

    private func request(_ url: URL, method: String = "GET", json: Any? = nil, body: Data? = nil,
                         contentType: String? = nil) async throws -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer " + (try await token()), forHTTPHeaderField: "Authorization")
        if let json {
            req.httpBody = try JSONSerialization.data(withJSONObject: json)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        } else if let body {
            req.httpBody = body
            req.setValue(contentType ?? "text/plain", forHTTPHeaderField: "Content-Type")
        }
        return req
    }

    private func url(_ path: String, query: [URLQueryItem] = []) -> URL {
        var c = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { c.queryItems = query }
        return c.url!
    }

    private func expectSuccess(_ req: URLRequest) async throws -> Data {
        let (data, http) = try await http.send(req)
        guard (200..<300).contains(http.statusCode) else { throw TextuelError.commandeRefusee("Graph HTTP \(http.statusCode)") }
        return data
    }

    // MARK: Dossiers

    public func listMailboxes() async throws -> [Mailbox] {
        if wellKnown.isEmpty {
            let names: [(String, MailboxRole)] = [("inbox", .inbox), ("sentitems", .sent), ("drafts", .drafts),
                                                  ("deleteditems", .trash), ("junkemail", .junk), ("archive", .archive)]
            for (name, role) in names {
                if let obj = try? await http.json(try await request(url("me/mailFolders/\(name)"))), let id = obj["id"] as? String {
                    wellKnown[id] = role
                }
            }
        }
        var boxes: [Mailbox] = []
        var next: URL? = url("me/mailFolders", query: [URLQueryItem(name: "$top", value: "100")])
        while let u = next {
            let obj = try await http.json(try await request(u))
            for f in obj["value"] as? [[String: Any]] ?? [] {
                guard let id = f["id"] as? String, let name = f["displayName"] as? String else { continue }
                let role = wellKnown[id] ?? .other
                boxes.append(Mailbox(accountID: accountID, remoteID: id, name: role == .inbox ? "Boîte de réception" : name,
                                     role: role, unreadCount: f["unreadItemCount"] as? Int ?? 0))
            }
            next = (obj["@odata.nextLink"] as? String).flatMap(URL.init(string:))
        }
        mailboxCache = boxes
        return boxes
    }

    // MARK: Synchronisation delta

    public func sync(mailbox: Mailbox, since cursor: SyncCursor?, known: Set<String>, limit: Int) async throws -> SyncResult {
        var result = SyncResult()
        var next: URL? = cursor.flatMap { URL(string: $0.value) }
            ?? url("me/mailFolders/\(mailbox.remoteID)/messages/delta",
                   query: [URLQueryItem(name: "$select", value: "id,isRead,flag,receivedDateTime")])
        var candidates: [(String, Date, MessageFlags)] = []
        var deltaLink: String?
        var pages = 0
        while let u = next, pages < 200 {
            pages += 1
            var req = try await request(u)
            req.setValue("odata.maxpagesize=100", forHTTPHeaderField: "Prefer")
            let obj: [String: Any]
            do {
                obj = try await http.json(req)
            } catch TextuelError.commandeRefusee(let d) where d.contains("410") {
                // deltaLink expiré : resynchronisation complète.
                result.resetRequired = true
                next = url("me/mailFolders/\(mailbox.remoteID)/messages/delta",
                           query: [URLQueryItem(name: "$select", value: "id,isRead,flag,receivedDateTime")])
                continue
            }
            for m in obj["value"] as? [[String: Any]] ?? [] {
                guard let id = m["id"] as? String else { continue }
                if m["@removed"] != nil {
                    if known.contains(id) { result.removedRemoteIDs.append(id) }
                    continue
                }
                let flags = Self.flags(m)
                if known.contains(id) && !result.resetRequired {
                    result.flagUpdates[id] = flags
                } else {
                    let date = (m["receivedDateTime"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) } ?? .distantPast
                    candidates.append((id, date, flags))
                }
            }
            if let n = obj["@odata.nextLink"] as? String { next = URL(string: n) } else {
                deltaLink = obj["@odata.deltaLink"] as? String
                next = nil
            }
        }
        for (id, date, flags) in candidates.sorted(by: { $0.1 > $1.1 }).prefix(limit) {
            let raw = try await expectSuccess(try await request(url("me/messages/\(id)/$value")))
            result.newMessages.append(RemoteMessage(remoteID: id, mailboxRemoteID: mailbox.remoteID, flags: flags,
                                                    rawSource: raw, receivedAt: date))
        }
        result.cursor = (deltaLink ?? cursor?.value).map(SyncCursor.init)
        return result
    }

    static func flags(_ m: [String: Any]) -> MessageFlags {
        let flagged = ((m["flag"] as? [String: Any])?["flagStatus"] as? String) == "flagged"
        return MessageFlags(seen: m["isRead"] as? Bool ?? false, flagged: flagged)
    }

    // MARK: Actions

    public func fetchMessage(remoteID: String, in mailbox: Mailbox) async throws -> RemoteMessage? {
        let raw = try await expectSuccess(try await request(url("me/messages/\(remoteID)/$value")))
        return RemoteMessage(remoteID: remoteID, mailboxRemoteID: mailbox.remoteID, flags: MessageFlags(seen: true), rawSource: raw)
    }

    public func setFlag(_ change: FlagChange, remoteIDs: [String], in mailbox: Mailbox) async throws {
        let patch: [String: Any]
        switch change {
        case .seen(let v): patch = ["isRead": v]
        case .flagged(let v): patch = ["flag": ["flagStatus": v ? "flagged" : "notFlagged"]]
        }
        for id in remoteIDs {
            _ = try await expectSuccess(try await request(url("me/messages/\(id)"), method: "PATCH", json: patch))
        }
    }

    public func move(remoteIDs: [String], from: Mailbox, to: Mailbox) async throws {
        for id in remoteIDs {
            _ = try await expectSuccess(try await request(url("me/messages/\(id)/move"), method: "POST",
                                                          json: ["destinationId": to.remoteID]))
        }
    }

    public func delete(remoteIDs: [String], in mailbox: Mailbox, trash: Mailbox?) async throws {
        if let trash, trash.remoteID != mailbox.remoteID {
            try await move(remoteIDs: remoteIDs, from: mailbox, to: trash)
            return
        }
        for id in remoteIDs {
            _ = try await expectSuccess(try await request(url("me/messages/\(id)"), method: "DELETE"))
        }
    }

    public func search(_ query: String, in mailbox: Mailbox) async throws -> [String] {
        let sanitized = query.replacingOccurrences(of: "\"", with: " ")
        let obj = try await http.json(try await request(url("me/mailFolders/\(mailbox.remoteID)/messages",
            query: [URLQueryItem(name: "$search", value: "\"\(sanitized)\""), URLQueryItem(name: "$select", value: "id"),
                    URLQueryItem(name: "$top", value: "100")])))
        return (obj["value"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
    }

    public func close() async {}

    // MARK: Envoi

    /// Envoi MIME (texte brut seul) : le corps de la requête est le message RFC 5322 encodé en base64.
    public func send(_ message: OutgoingMessage) async throws {
        let raw = try PlainTextMessageBuilder.build(message)
        let body = Data(raw.base64EncodedString().utf8)
        _ = try await expectSuccess(try await request(url("me/sendMail"), method: "POST", body: body, contentType: "text/plain"))
    }
}
