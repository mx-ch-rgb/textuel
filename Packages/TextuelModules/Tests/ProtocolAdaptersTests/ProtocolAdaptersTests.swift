import XCTest
@testable import ProtocolAdapters
import TextuelKit
import Sanitizer
import Crypto

final class LogCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    private var id: UUID?
    func start() { id = SecureLog.addSink { [weak self] l in self?.lock.lock(); self?.lines.append(l); self?.lock.unlock() } }
    func stop() { if let id { SecureLog.removeSink(id) } }
    var all: String { lock.lock(); defer { lock.unlock() }; return lines.joined(separator: "\n") }
}

final class IMAPTests: XCTestCase {
    let account = UUID()

    func makeStore(_ server: FakeIMAPServer = FakeIMAPServer(), password: String? = nil,
                   streams: @escaping () -> MockByteStream) -> IMAPMailStore {
        let pw = password ?? server.password
        return IMAPMailStore(accountID: account, endpoint: ServerEndpoint(host: "imap.test", port: 993),
                             credentials: { .password(user: "marie", password: pw) },
                             streamFactory: { _ in streams() })
    }

    func testParserHandlesLiteralsAndLists() throws {
        let segs: [IMAPSegment] = [.line(Data("* 1 FETCH (UID 5 FLAGS (\\Seen \\Flagged) BODY[] {5}".utf8)), .literal(Data("Hello".utf8)), .line(Data(")".utf8))]
        let v = try IMAPParser.parse(segs)
        XCTAssertEqual(v[2].text, "FETCH")
        let attrs = v[3].list!
        XCTAssertEqual(attrs[1].text, "5")
        XCTAssertEqual(attrs[3].list?.count, 2)
        XCTAssertEqual(attrs[5].data, Data("Hello".utf8))
    }

    func testModifiedUTF7() {
        XCTAssertEqual(ModifiedUTF7.decode("Envoy&AOk-s"), "Envoyés")
        XCTAssertEqual(ModifiedUTF7.encode("Envoyés"), "Envoy&AOk-s")
        XCTAssertEqual(ModifiedUTF7.decode("A&-B"), "A&B")
        XCTAssertEqual(ModifiedUTF7.encode("日本語"), "&ZeVnLIqe-")
        XCTAssertEqual(ModifiedUTF7.decode("&ZeVnLIqe-"), "日本語")
    }

    func testUIDSet() {
        XCTAssertEqual(UIDSet.string([5, 1, 2, 3, 8, 10, 11]), "1:3,5,8,10:11")
    }

    func testListSyncAndNoSecretInLogs() async throws {
        let logs = LogCollector()
        logs.start()
        defer { logs.stop() }
        let server = FakeIMAPServer()
        var last: MockByteStream?
        let store = makeStore(server) {
            let s = MockByteStream(greeting: "* OK IMAP prêt\r\n", handler: server.handler())
            last = s
            return s
        }
        let boxes = try await store.listMailboxes()
        XCTAssertEqual(boxes.map(\.name), ["Boîte de réception", "Envoyés", "Corbeille"], "\\Noselect ignoré, UTF-7 décodé, littéral lu")
        XCTAssertEqual(boxes.map(\.role), [.inbox, .sent, .trash])

        let inbox = boxes[0]
        let r = try await store.sync(mailbox: inbox, since: nil, known: [], limit: 50)
        XCTAssertEqual(Set(r.newMessages.map(\.remoteID)), ["1", "2"])
        XCTAssertEqual(r.cursor?.value, "7:2")
        XCTAssertTrue(r.newMessages.allSatisfy { $0.flags.seen })
        let html = r.newMessages.first { $0.remoteID == "2" }!
        XCTAssertTrue(MessageSanitizer.sanitize(html.rawSource, policy: .reject).report.htmlConverted)

        // Synchronisation incrémentale : rien de nouveau, drapeaux mis à jour, suppression détectée.
        let r2 = try await store.sync(mailbox: inbox, since: r.cursor, known: ["1", "2", "99"], limit: 50)
        XCTAssertTrue(r2.newMessages.isEmpty)
        XCTAssertEqual(r2.removedRemoteIDs, ["99"])
        XCTAssertEqual(r2.flagUpdates["1"]?.flagged, true)

        XCTAssertFalse(logs.all.contains(server.password), "Le mot de passe ne doit jamais être journalisé")
        XCTAssertTrue(last!.writtenText.contains("BODY.PEEK[]"), "Lecture sans marquer comme lu")
        await store.close()
    }

    func testUIDValidityChangeForcesReset() async throws {
        let server = FakeIMAPServer()
        let store = makeStore(server) { MockByteStream(greeting: "* OK\r\n", handler: server.handler()) }
        let inbox = Mailbox(accountID: account, remoteID: "INBOX", name: "", role: .inbox)
        let r = try await store.sync(mailbox: inbox, since: SyncCursor("3:2"), known: ["1", "2"], limit: 50)
        XCTAssertTrue(r.resetRequired)
        XCTAssertEqual(r.newMessages.count, 2)
    }

    func testWrongPasswordFails() async {
        let server = FakeIMAPServer()
        let store = makeStore(server, password: "faux") { MockByteStream(greeting: "* OK\r\n", handler: server.handler()) }
        do {
            _ = try await store.listMailboxes()
            XCTFail("doit échouer")
        } catch {
            XCTAssertEqual(error as? TextuelError, .authentificationEchouee)
        }
    }

    func testReconnectsAfterNetworkCut() async throws {
        let server = FakeIMAPServer()
        var count = 0
        let store = makeStore(server) {
            count += 1
            let s = MockByteStream(greeting: "* OK\r\n", handler: server.handler())
            if count == 1 { s.cutAfterLines = 2 } // CAPABILITY, LOGIN puis coupure
            return s
        }
        let boxes = try await store.listMailboxes()
        XCTAssertEqual(boxes.count, 3)
        XCTAssertEqual(count, 2, "Une nouvelle connexion a été ouverte après la coupure")
    }

    func testPersistentCutReportsLostConnection() async {
        let server = FakeIMAPServer()
        let store = makeStore(server) {
            let s = MockByteStream(greeting: "* OK\r\n", handler: server.handler())
            s.cutAfterLines = 1
            return s
        }
        do {
            _ = try await store.listMailboxes()
            XCTFail("doit échouer")
        } catch {
            XCTAssertEqual(error as? TextuelError, .connexionPerdue)
        }
    }

    func testCommandInjectionRefused() async throws {
        let server = FakeIMAPServer()
        let stream = MockByteStream(greeting: "* OK\r\n", handler: server.handler())
        let client = IMAPClient(stream: stream)
        try await client.connect()
        do {
            try await client.select("INBOX\r\nA1 DELETE INBOX")
            XCTFail("doit refuser")
        } catch {
            XCTAssertFalse(stream.writtenText.contains("DELETE"))
        }
    }
}

/// Régression du plantage « POINTER_BEING_FREED_WAS_NOT_ALLOCATED » (Textuel 1.0.4) :
/// deux commandes IMAP ne doivent jamais s'entrelacer sur une même connexion.
final class IMAPMailboxRoleTests: XCTestCase {
    func testGmailVirtualFoldersAreAggregates() {
        XCTAssertEqual(IMAPMailStore.role(name: "[Gmail]/Tous les messages", attributes: ["\\hasnochildren", "\\all"]), .all)
        XCTAssertEqual(IMAPMailStore.role(name: "[Gmail]/Important", attributes: ["\\important"]), .all)
        XCTAssertEqual(IMAPMailStore.role(name: "[Gmail]/Suivis", attributes: ["\\flagged"]), .all)
        XCTAssertEqual(IMAPMailStore.role(name: "Archives", attributes: ["\\archive"]), .archive)
        XCTAssertEqual(IMAPMailStore.role(name: "[Gmail]/Messages envoyés", attributes: ["\\sent"]), .sent)
    }

    func testJMAPVirtualRoles() {
        XCTAssertEqual(MailboxRole.fromJMAP("all"), .all)
        XCTAssertEqual(MailboxRole.fromJMAP("important"), .all)
        XCTAssertEqual(MailboxRole.fromJMAP("inbox"), .inbox)
        XCTAssertEqual(MailboxRole.fromJMAP("inconnu"), .other)
        XCTAssertEqual(MailboxRole.fromJMAP(nil), .other)
    }
}

final class IMAPConcurrencyTests: XCTestCase {
    func testConcurrentCommandsOnOneClientAreSerialized() async throws {
        let server = FakeIMAPServer()
        let probe = InterleavingProbeStream(MockByteStream(greeting: "* OK\r\n", handler: server.handler()))
        let client = IMAPClient(stream: probe)
        try await client.connect()
        try await client.authenticate(.password(user: "marie", password: server.password))
        try await client.select("INBOX")

        let ok = try await withThrowingTaskGroup(of: Bool.self) { group in
            for i in 0..<40 {
                group.addTask {
                    switch i % 5 {
                    case 0: return try await client.list().count == 4
                    case 1: return try await client.uidSearch("ALL") == [1, 2]
                    case 2: return try await client.uidFetch("1:2", items: "(UID FLAGS INTERNALDATE BODY.PEEK[])").count == 2
                    case 3: try await client.noop(); return true
                    default: try await client.uidMove("1", to: "Corbeille"); return true
                    }
                }
            }
            var all = true
            for try await r in group { all = all && r }
            return all
        }
        XCTAssertTrue(ok, "chaque commande reçoit sa propre réponse")
        XCTAssertGreaterThan(probe.commands, 40)
        XCTAssertEqual(probe.maxInFlight, 1, "une seule commande IMAP en vol à la fois")
        XCTAssertEqual(probe.maxConcurrentReads, 1, "aucune lecture concurrente du flux")
    }

    func testConcurrentStoreOperationsAreSerialized() async throws {
        let server = FakeIMAPServer()
        let probes = ProbeBox()
        let store = IMAPMailStore(accountID: UUID(), endpoint: ServerEndpoint(host: "imap.test", port: 993),
                                  credentials: { .password(user: "marie", password: server.password) },
                                  streamFactory: { _ in probes.make(server) })
        let inbox = Mailbox(accountID: UUID(), remoteID: "INBOX", name: "INBOX", role: .inbox)
        let sent = Mailbox(accountID: UUID(), remoteID: "Envoy&AOk-s", name: "Envoyés", role: .sent)

        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<30 {
                group.addTask {
                    switch i % 4 {
                    case 0:
                        let boxes = try await store.listMailboxes()
                        XCTAssertEqual(boxes.count, 3)
                    case 1:
                        let r = try await store.sync(mailbox: inbox, since: nil, known: [], limit: 50)
                        XCTAssertEqual(r.newMessages.count, 2)
                    case 2:
                        let m = try await store.fetchMessage(remoteID: "1", in: i % 8 == 2 ? inbox : sent)
                        XCTAssertNotNil(m)
                    default:
                        try await store.setFlag(.seen(true), remoteIDs: ["1"], in: inbox)
                    }
                }
            }
            try await group.waitForAll()
        }
        XCTAssertEqual(probes.count, 1, "une seule connexion ouverte malgré les appels concurrents")
        XCTAssertEqual(probes.maxInFlight, 1, "une seule commande IMAP en vol à la fois")
    }
}

final class ProbeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var streams: [InterleavingProbeStream] = []
    func make(_ server: FakeIMAPServer) -> ByteStream {
        let p = InterleavingProbeStream(MockByteStream(greeting: "* OK\r\n", handler: server.handler()))
        lock.withLock { streams.append(p) }
        return p
    }
    var count: Int { lock.withLock { streams.count } }
    var maxInFlight: Int { lock.withLock { streams.map(\.maxInFlight).max() ?? 0 } }
}

final class SMTPTests: XCTestCase {
    final class Recorder: @unchecked Sendable {
        var data = ""
        var inData = false
    }

    func smtpHandler(_ rec: Recorder, password: String = "pw") -> (String) -> String? {
        { line in
            if rec.inData {
                if line == "." { rec.inData = false; return "250 OK accepté\r\n" }
                rec.data += line + "\n"
                return nil
            }
            let u = line.uppercased()
            if u.hasPrefix("EHLO") { return "250-smtp.test\r\n250-AUTH PLAIN XOAUTH2\r\n250 8BITMIME\r\n" }
            if u.hasPrefix("AUTH PLAIN") {
                let b64 = String(line.dropFirst("AUTH PLAIN ".count))
                let decoded = String(decoding: Data(base64Encoded: b64) ?? Data(), as: UTF8.self)
                return decoded.hasSuffix("\u{0}\(password)") ? "235 OK\r\n" : "535 refusé\r\n"
            }
            if u.hasPrefix("MAIL FROM") { return "250 OK\r\n" }
            if u.hasPrefix("RCPT TO") { return "250 OK\r\n" }
            if u == "DATA" { rec.inData = true; return "354 go\r\n" }
            if u == "QUIT" { return "221 bye\r\n" }
            return "500 ?\r\n"
        }
    }

    func message() -> OutgoingMessage {
        OutgoingMessage(accountID: UUID(), from: EmailAddress(address: "marie@exemple.fr"),
                        to: [EmailAddress(address: "pierre@exemple.fr")], bcc: [EmailAddress(address: "cache@exemple.fr")],
                        subject: "Test", body: "Ligne 1\n.ligne qui commence par un point\nFin")
    }

    func testSendPlainTextWithDotStuffingAndNoSecretLogged() async throws {
        let logs = LogCollector()
        logs.start()
        defer { logs.stop() }
        let rec = Recorder()
        var stream: MockByteStream?
        let t = SMTPTransport(endpoint: ServerEndpoint(host: "smtp.test", port: 465),
                              credentials: { .password(user: "marie", password: "pw-ultra-secret") },
                              streamFactory: { _ in
                                  let s = MockByteStream(greeting: "220 smtp.test prêt\r\n", handler: self.smtpHandler(rec, password: "pw-ultra-secret"))
                                  stream = s
                                  return s
                              })
        try await t.send(message())
        XCTAssertTrue(rec.data.contains("Content-Type: text/plain; charset=utf-8"))
        XCTAssertTrue(rec.data.contains("\n=2Eligne qui commence"), "Le point initial est encodé (QP), donc jamais interprété comme fin de DATA")
        XCTAssertFalse(rec.data.lowercased().contains("multipart"))
        XCTAssertFalse(rec.data.contains("cache@exemple.fr"))
        XCTAssertTrue(stream!.writtenText.contains("RCPT TO:<cache@exemple.fr>"), "La Cci est livrée via l'enveloppe")
        XCTAssertTrue(stream!.writtenText.contains("EHLO [127.0.0.1]"), "Pas de nom de machine divulgué")
        XCTAssertFalse(logs.all.contains("pw-ultra-secret"))
        XCTAssertFalse(logs.all.contains(Data("\u{0}marie\u{0}pw-ultra-secret".utf8).base64EncodedString()))
    }

    func testDotStuffing() {
        let out = SMTPClient.dotStuff(Data("a\n.b\r\n..c".utf8))
        XCTAssertEqual(String(decoding: out, as: UTF8.self), "a\r\n..b\r\n...c\r\n")
    }

    func testAuthFailure() async {
        let rec = Recorder()
        let t = SMTPTransport(endpoint: ServerEndpoint(host: "smtp.test", port: 465),
                              credentials: { .password(user: "marie", password: "faux") },
                              streamFactory: { _ in MockByteStream(greeting: "220 ok\r\n", handler: self.smtpHandler(rec)) })
        do { try await t.send(message()); XCTFail() } catch {
            XCTAssertEqual(error as? TextuelError, .authentificationEchouee)
        }
    }

    func testNetworkCutIsTransient() async {
        let rec = Recorder()
        let t = SMTPTransport(endpoint: ServerEndpoint(host: "smtp.test", port: 465),
                              credentials: { .password(user: "marie", password: "pw") },
                              streamFactory: { _ in
                                  let s = MockByteStream(greeting: "220 ok\r\n", handler: self.smtpHandler(rec))
                                  s.cutAfterLines = 3
                                  return s
                              })
        do { try await t.send(message()); XCTFail() } catch {
            XCTAssertTrue((error as? TextuelError)?.estTransitoire ?? false)
        }
    }

    func testNoAttachmentPossibleEvenInternally() throws {
        // L'unique chemin d'envoi passe par PlainTextMessageBuilder : un seul corps text/plain.
        let data = try PlainTextMessageBuilder.build(message())
        let parsed = MIMEParser.parse(data).0
        XCTAssertFalse(parsed.isMultipart)
        XCTAssertEqual(parsed.contentType.mimeType, "text/plain")
        XCTAssertNil(parsed.header("Content-Disposition"))
    }
}

final class HTTPAdaptersTests: XCTestCase {
    override func setUp() { MockURLProtocol.requests = []; MockURLProtocol.handler = nil }

    func testRefusesPlainHTTP() async {
        let client = HTTPClient(session: MockURLProtocol.session())
        do { _ = try await client.send(URLRequest(url: URL(string: "http://exemple.fr")!)); XCTFail() } catch {
            XCTAssertNotNil(error as? TextuelError)
        }
    }

    // MARK: JMAP

    func jmapHandler(changes: Bool = false) -> (URLRequest) -> (Int, [String: String], Data) {
        { req in
            let url = req.url!.absoluteString
            if url.hasSuffix("/.well-known/jmap") {
                return MockURLProtocol.json(["apiUrl": "https://jmap.test/api", "downloadUrl": "https://jmap.test/dl/{accountId}/{blobId}/{name}?type={type}",
                                             "uploadUrl": "https://jmap.test/up/{accountId}", "username": "marie",
                                             "primaryAccounts": ["urn:ietf:params:jmap:mail": "A1"]])
            }
            if url.hasPrefix("https://jmap.test/dl/A1/blob1") {
                return (200, [:], Data("From: x@y.fr\r\nSubject: JMAP\r\n\r\nCorps JMAP".utf8))
            }
            if url == "https://jmap.test/api" {
                let body = try! JSONSerialization.jsonObject(with: req.httpBody!) as! [String: Any]
                let calls = body["methodCalls"] as! [[Any]]
                var responses: [[Any]] = []
                for c in calls {
                    let name = c[0] as! String, id = c[2] as! String
                    switch name {
                    case "Mailbox/get":
                        responses.append([name, ["list": [["id": "mb1", "name": "Inbox", "role": "inbox", "unreadEmails": 1],
                                                          ["id": "mb2", "name": "Sent", "role": "sent"]]], id])
                    case "Email/query":
                        responses.append([name, ["ids": ["e1"]], id])
                    case "Email/get":
                        responses.append([name, ["state": "s1", "list": [["id": "e1", "blobId": "blob1", "keywords": ["$seen": true],
                                                                         "mailboxIds": ["mb1": true], "receivedAt": "2026-12-01T10:00:00Z"]],
                                                 "notFound": []], id])
                    case "Email/changes":
                        if changes {
                            responses.append([name, ["oldState": "s1", "newState": "s2", "created": [], "updated": ["e1"], "destroyed": ["e0"]], id])
                        } else {
                            responses.append(["error", ["type": "cannotCalculateChanges"], id])
                        }
                    default:
                        responses.append([name, [:], id])
                    }
                }
                return MockURLProtocol.json(["methodResponses": responses, "sessionState": "x"])
            }
            return (404, [:], Data())
        }
    }

    func makeJMAP() -> JMAPMailStore {
        JMAPMailStore(accountID: UUID(), sessionURL: URL(string: "https://jmap.test")!,
                      auth: { .bearer("jeton-secret") }, http: HTTPClient(session: MockURLProtocol.session()))
    }

    func testJMAPDiscoveryMailboxesAndInitialSync() async throws {
        MockURLProtocol.handler = jmapHandler()
        let store = makeJMAP()
        let boxes = try await store.listMailboxes()
        XCTAssertEqual(boxes.map(\.role), [.inbox, .sent])
        XCTAssertEqual(boxes[0].unreadCount, 1)
        let r = try await store.sync(mailbox: boxes[0], since: nil, known: [], limit: 10)
        XCTAssertEqual(r.newMessages.count, 1)
        XCTAssertEqual(r.cursor?.value, "s1")
        XCTAssertEqual(MessageSanitizer.sanitize(r.newMessages[0].rawSource, policy: .reject).body, "Corps JMAP")
        XCTAssertTrue(MockURLProtocol.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer jeton-secret" })
    }

    func testJMAPIncrementalSync() async throws {
        MockURLProtocol.handler = jmapHandler(changes: true)
        let store = makeJMAP()
        let mb = Mailbox(accountID: UUID(), remoteID: "mb1", name: "", role: .inbox)
        let r = try await store.sync(mailbox: mb, since: SyncCursor("s1"), known: ["e0", "e1"], limit: 10)
        XCTAssertEqual(r.removedRemoteIDs, ["e0"])
        XCTAssertEqual(r.flagUpdates["e1"]?.seen, true)
        XCTAssertEqual(r.cursor?.value, "s2")
    }

    func testJMAPCannotCalculateChangesTriggersResync() async throws {
        MockURLProtocol.handler = jmapHandler(changes: false)
        let store = makeJMAP()
        let mb = Mailbox(accountID: UUID(), remoteID: "mb1", name: "", role: .inbox)
        let r = try await store.sync(mailbox: mb, since: SyncCursor("ancien"), known: ["e1"], limit: 10)
        XCTAssertTrue(r.resetRequired)
        XCTAssertEqual(r.newMessages.count, 1)
    }

    // MARK: Graph

    func testGraphMappingDeltaAndSend() async throws {
        MockURLProtocol.handler = { req in
            let u = req.url!
            let path = u.path
            if path.hasSuffix("/me/mailFolders/inbox") { return MockURLProtocol.json(["id": "F-IN"]) }
            if path.hasSuffix("/me/mailFolders/sentitems") { return MockURLProtocol.json(["id": "F-SENT"]) }
            if path.contains("/me/mailFolders/") && !path.hasSuffix("delta") && !path.contains("F-") { return (404, [:], Data()) }
            if path.hasSuffix("/me/mailFolders") {
                return MockURLProtocol.json(["value": [["id": "F-IN", "displayName": "Inbox", "unreadItemCount": 2],
                                                       ["id": "F-SENT", "displayName": "Sent Items"],
                                                       ["id": "F-X", "displayName": "Projets"]]])
            }
            if path.hasSuffix("/messages/delta") {
                return MockURLProtocol.json(["value": [
                    ["id": "M1", "isRead": false, "flag": ["flagStatus": "flagged"], "receivedDateTime": "2026-12-01T10:00:00Z"],
                    ["id": "M0", "@removed": ["reason": "deleted"]],
                ], "@odata.deltaLink": "https://graph.microsoft.com/v1.0/delta?token=abc"])
            }
            if path.hasSuffix("/me/messages/M1/$value") {
                return (200, [:], Data("From: boss@corp.fr\r\nSubject: Graph\r\nContent-Type: text/html\r\n\r\n<b>Gras</b>".utf8))
            }
            if path.hasSuffix("/me/sendMail") { return (202, [:], Data()) }
            if req.httpMethod == "PATCH" { return (200, [:], Data("{}".utf8)) }
            return (404, [:], Data())
        }
        let store = GraphMailStore(accountID: UUID(), token: { "tok" }, http: HTTPClient(session: MockURLProtocol.session()))
        let boxes = try await store.listMailboxes()
        XCTAssertEqual(boxes.map(\.role), [.inbox, .sent, .other])
        XCTAssertEqual(boxes[0].name, "Boîte de réception")

        let r = try await store.sync(mailbox: boxes[0], since: nil, known: ["M0"], limit: 10)
        XCTAssertEqual(r.newMessages.map(\.remoteID), ["M1"])
        XCTAssertEqual(r.newMessages[0].flags, MessageFlags(seen: false, flagged: true))
        XCTAssertEqual(r.removedRemoteIDs, ["M0"])
        XCTAssertEqual(r.cursor?.value, "https://graph.microsoft.com/v1.0/delta?token=abc")
        XCTAssertEqual(MessageSanitizer.sanitize(r.newMessages[0].rawSource, policy: .reject).body, "Gras")

        let msg = OutgoingMessage(accountID: UUID(), from: EmailAddress(address: "a@corp.fr"), to: [EmailAddress(address: "b@corp.fr")], subject: "S", body: "B")
        try await store.send(msg)
        let send = try XCTUnwrap(MockURLProtocol.requests.last { $0.url!.path.hasSuffix("sendMail") })
        XCTAssertEqual(send.value(forHTTPHeaderField: "Content-Type"), "text/plain")
        let mime = String(decoding: Data(base64Encoded: send.httpBody!)!, as: UTF8.self)
        XCTAssertTrue(mime.contains("Content-Type: text/plain; charset=utf-8"))
        XCTAssertFalse(mime.lowercased().contains("multipart"))
    }

    func testGraphThrottlingReported() async {
        MockURLProtocol.handler = { _ in (429, ["Retry-After": "120"], Data()) }
        let store = GraphMailStore(accountID: UUID(), token: { "tok" }, http: HTTPClient(session: MockURLProtocol.session()))
        do { _ = try await store.search("x", in: Mailbox(accountID: UUID(), remoteID: "F", name: "", role: .inbox)); XCTFail() } catch {
            XCTAssertEqual(error as? TextuelError, .quotaDepasse(retryAfter: 120))
        }
    }

    // MARK: OAuth

    final class FixedClock: Clock, @unchecked Sendable {
        var t: Date
        init(_ t: Date) { self.t = t }
        func now() -> Date { t }
        func sleep(seconds: Double) async throws { t = t.addingTimeInterval(seconds) }
    }

    final class MemSecrets: SecretStore, @unchecked Sendable {
        var d: [String: Data] = [:]
        func set(_ s: Data, for k: String) throws { d[k] = s }
        func get(_ k: String) throws -> Data? { d[k] }
        func remove(_ k: String) throws { d[k] = nil }
    }

    func testOAuthPKCEAndRefresh() async throws {
        let logs = LogCollector()
        logs.start()
        defer { logs.stop() }
        let config = OAuthConfiguration.microsoft(clientID: "client-123", redirectURI: "app.textuel:/oauth")
        let client = OAuth2Client(config: config, http: HTTPClient(session: MockURLProtocol.session()))
        let req = try client.authorizationRequest(loginHint: "a@b.fr")
        let items = URLComponents(url: req.url, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(items.first { $0.name == "code_challenge_method" }?.value, "S256")
        XCTAssertEqual(items.first { $0.name == "code_challenge" }?.value, RandomBytes.sha256Base64URL(req.verifier))
        XCTAssertThrowsError(try client.code(from: URL(string: "app.textuel:/oauth?code=c&state=MAUVAIS")!, expectedState: req.state))
        XCTAssertEqual(try client.code(from: URL(string: "app.textuel:/oauth?code=c&state=\(req.state)")!, expectedState: req.state), "c")

        MockURLProtocol.handler = { r in
            let body = String(decoding: r.httpBody ?? Data(), as: UTF8.self)
            XCTAssertTrue(body.contains("grant_type=refresh_token"))
            XCTAssertFalse(body.contains("client_secret"))
            return MockURLProtocol.json(["access_token": "nouveau-jeton", "expires_in": 3600])
        }
        let secrets = MemSecrets()
        let clock = FixedClock(Date(timeIntervalSince1970: 1_000_000))
        let id = UUID()
        let provider = OAuthTokenProvider(client: client, secrets: secrets, accountID: id, clock: clock)
        try await provider.store(OAuthTokens(accessToken: "ancien", refreshToken: "rt-secret", expiresAt: clock.t.addingTimeInterval(30)))
        let token = try await provider.validAccessToken()
        XCTAssertEqual(token, "nouveau-jeton")
        let stored = try JSONDecoder().decode(OAuthTokens.self, from: secrets.d[SecretKey.oauthTokens(id)]!)
        XCTAssertEqual(stored.refreshToken, "rt-secret", "Le refresh token est conservé s'il n'est pas renouvelé")
        XCTAssertEqual(stored.expiresAt, clock.t.addingTimeInterval(3600))
        // Jeton encore valide : aucun appel réseau
        let before = MockURLProtocol.requests.count
        _ = try await provider.validAccessToken()
        XCTAssertEqual(MockURLProtocol.requests.count, before)
        XCTAssertFalse(logs.all.contains("rt-secret"))
        XCTAssertFalse(logs.all.contains("nouveau-jeton"))
    }

    func testOAuthNotConfigured() {
        XCTAssertThrowsError(try OAuth2Client(config: .google(clientID: "", redirectURI: "")).authorizationRequest()) { e in
            XCTAssertEqual(e as? TextuelError, .oauthNonConfigure("google"))
        }
    }
}
