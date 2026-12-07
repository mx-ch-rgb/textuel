import XCTest
import CryptoKit
@testable import MailCore
import ProtocolAdapters
import Storage
import TextuelKit
import Sanitizer
import Crypto

// MARK: - Révéler la destination

final class ScriptedProbe: RedirectProbe, @unchecked Sendable {
    var routes: [String: ProbeResponse]
    var calls: [(String, String)] = []
    var delay: TimeInterval = 0
    init(_ routes: [String: ProbeResponse]) { self.routes = routes }
    func probe(_ url: URL, method: String, timeout: TimeInterval) async throws -> ProbeResponse {
        calls.append((method, url.absoluteString))
        if delay > timeout { throw TextuelError.delaiDepasse }
        guard let r = routes[url.absoluteString] else { return ProbeResponse(statusCode: 404, location: nil) }
        return r
    }
}

final class LinkResolverTests: XCTestCase {
    func resolver(_ probe: ScriptedProbe, blocked: [String] = []) -> LinkResolver {
        var s = AppSettings()
        s.blockedDomains = blocked
        return LinkResolver(probe: probe, settings: s)
    }

    func testSimpleRedirect() async throws {
        let p = ScriptedProbe([
            "https://bit.ly/abc": ProbeResponse(statusCode: 301, location: "https://exemple.fr/rapport?utm_source=mail&id=1"),
            "https://exemple.fr/rapport?utm_source=mail&id=1": ProbeResponse(statusCode: 200, location: nil),
        ])
        let r = try await resolver(p).resolve("https://bit.ly/abc")
        XCTAssertEqual(r.redirectCount, 1)
        XCTAssertEqual(r.finalHost, "exemple.fr")
        XCTAssertEqual(r.trackingParameters, ["utm_source"])
        XCTAssertNil(r.stopReason)
        XCTAssertEqual(r.hops.map(\.statusCode), [301, 200])
        XCTAssertTrue(p.calls.allSatisfy { $0.0 == "HEAD" }, "HEAD uniquement : aucun contenu de page téléchargé")
    }

    func testMultipleRelativeRedirectsAndGETFallback() async throws {
        let p = ScriptedProbe([
            "https://t.co/x": ProbeResponse(statusCode: 302, location: "https://lnkd.in/y"),
            "https://lnkd.in/y": ProbeResponse(statusCode: 307, location: "/z?fbclid=1"),
            "https://lnkd.in/z?fbclid=1": ProbeResponse(statusCode: 405, location: nil),
        ])
        let r = try await resolver(p).resolve("https://t.co/x")
        XCTAssertEqual(r.redirectCount, 2)
        XCTAssertEqual(r.finalURL, "https://lnkd.in/z?fbclid=1")
        XCTAssertEqual(r.trackingParameters, ["fbclid"])
        XCTAssertEqual(p.calls.last?.0, "GET", "Repli GET limité quand HEAD est refusé")
    }

    func testLoopDetected() async throws {
        let p = ScriptedProbe([
            "https://a.example/1": ProbeResponse(statusCode: 302, location: "https://b.example/2"),
            "https://b.example/2": ProbeResponse(statusCode: 302, location: "https://a.example/1"),
        ])
        let r = try await resolver(p).resolve("https://a.example/1")
        XCTAssertEqual(r.stopReason, .boucleDeRedirection("a.example"))
        XCTAssertEqual(p.calls.count, 2)
    }

    func testTooManyRedirects() async throws {
        var routes: [String: ProbeResponse] = [:]
        for i in 0..<10 { routes["https://r.example/\(i)"] = ProbeResponse(statusCode: 301, location: "https://r.example/\(i + 1)") }
        let p = ScriptedProbe(routes)
        let r = try await resolver(p).resolve("https://r.example/0")
        XCTAssertEqual(r.stopReason, .tropDeRedirections(5))
        XCTAssertEqual(p.calls.count, 6, "5 redirections suivies, la 6e n'est pas suivie")
    }

    func testTimeout() async throws {
        let p = ScriptedProbe(["https://lent.example/": ProbeResponse(statusCode: 200, location: nil)])
        p.delay = 60
        let r = try await resolver(p).resolve("https://lent.example/")
        XCTAssertEqual(r.stopReason, .delaiDepasse)
    }

    func testBlockedDomainNeverContacted() async throws {
        let p = ScriptedProbe(["https://bit.ly/x": ProbeResponse(statusCode: 301, location: "https://tracker.evil.example/p")])
        do {
            _ = try await resolver(p, blocked: ["bit.ly"]).resolve("https://bit.ly/x")
            XCTFail()
        } catch { XCTAssertEqual(error as? TextuelError, .domaineBloque("bit.ly")) }
        XCTAssertTrue(p.calls.isEmpty)

        let r = try await resolver(p, blocked: ["evil.example"]).resolve("https://bit.ly/x")
        XCTAssertEqual(r.stopReason, .domaineBloque("tracker.evil.example"))
        XCTAssertEqual(p.calls.map(\.1), ["https://bit.ly/x"], "Le domaine bloqué n'est jamais contacté")
    }

    func testNoThirdPartyContacted() async throws {
        let p = ScriptedProbe(["https://bit.ly/a": ProbeResponse(statusCode: 301, location: "https://exemple.fr/")])
        _ = try await resolver(p).resolve("https://bit.ly/a")
        let hosts = Set(p.calls.compactMap { URL(string: $0.1)?.host })
        XCTAssertEqual(hosts, ["bit.ly", "exemple.fr"], "Seuls les hôtes de la chaîne sont contactés, aucun service de réputation")
    }

    func testRefusesLocalAndNonWebTargets() async throws {
        let p = ScriptedProbe(["https://x.example/": ProbeResponse(statusCode: 302, location: "http://192.168.1.1/admin")])
        let r = try await resolver(p).resolve("https://x.example/")
        XCTAssertNotNil(r.stopReason)
        XCTAssertEqual(p.calls.count, 1)
        do { _ = try await resolver(p).resolve("javascript:alert(1)"); XCTFail() } catch {}
        do { _ = try await resolver(p).resolve("http://localhost:8080/"); XCTFail() } catch {}
        XCTAssertTrue(LinkResolver.isLocalOrPrivate("10.0.0.1"))
        XCTAssertTrue(LinkResolver.isLocalOrPrivate("172.20.1.1"))
        XCTAssertFalse(LinkResolver.isLocalOrPrivate("172.32.1.1"))
        XCTAssertFalse(LinkResolver.isLocalOrPrivate("exemple.fr"))
    }

    func testRealProbeNeverFollowsRedirects() async throws {
        // Délégué : la redirection automatique est refusée.
        let probe = URLSessionRedirectProbe()
        let req = URLRequest(url: URL(string: "https://exemple.fr")!)
        let resp = HTTPURLResponse(url: req.url!, statusCode: 301, httpVersion: nil, headerFields: ["Location": "https://ailleurs.fr"])!
        let next = await probe.urlSession(URLSession.shared, task: URLSession.shared.dataTask(with: req),
                                          willPerformHTTPRedirection: resp, newRequest: URLRequest(url: URL(string: "https://ailleurs.fr")!))
        XCTAssertNil(next)
    }
}

// MARK: - Moteur

final class MockStore: MailStore, @unchecked Sendable {
    var boxes: [Mailbox]
    var serverMessages: [String: [RemoteMessage]]
    var flagCalls: [(FlagChange, [String])] = []
    var failNext: TextuelError?
    init(account: UUID, messages: [RemoteMessage]) {
        boxes = [Mailbox(accountID: account, remoteID: "INBOX", name: "Boîte de réception", role: .inbox),
                 Mailbox(accountID: account, remoteID: "Trash", name: "Corbeille", role: .trash)]
        serverMessages = ["INBOX": messages]
    }
    func listMailboxes() async throws -> [Mailbox] {
        if let e = failNext { failNext = nil; throw e }
        return boxes
    }
    var syncOrder: [String] = []
    func sync(mailbox: Mailbox, since cursor: SyncCursor?, known: Set<String>, limit: Int) async throws -> SyncResult {
        syncOrder.append(mailbox.remoteID)
        let all = serverMessages[mailbox.remoteID] ?? []
        let ids = Set(all.map(\.remoteID))
        return SyncResult(newMessages: all.filter { !known.contains($0.remoteID) },
                          removedRemoteIDs: Array(known.subtracting(ids)), cursor: SyncCursor("c\(all.count)"))
    }
    func fetchMessage(remoteID: String, in mailbox: Mailbox) async throws -> RemoteMessage? {
        serverMessages[mailbox.remoteID]?.first { $0.remoteID == remoteID }
    }
    func setFlag(_ change: FlagChange, remoteIDs: [String], in mailbox: Mailbox) async throws { flagCalls.append((change, remoteIDs)) }
    func move(remoteIDs: [String], from: Mailbox, to: Mailbox) async throws {}
    func delete(remoteIDs: [String], in mailbox: Mailbox, trash: Mailbox?) async throws {}
    func search(_ query: String, in mailbox: Mailbox) async throws -> [String] { [] }
    func close() async {}
}

final class MockTransport: MailTransport, @unchecked Sendable {
    var errors: [TextuelError] = []
    var sent: [OutgoingMessage] = []
    func send(_ message: OutgoingMessage) async throws {
        if !errors.isEmpty { throw errors.removeFirst() }
        sent.append(message)
    }
    func close() async {}
}

final class MockFactory: AdapterFactory, @unchecked Sendable {
    var stores: [UUID: MockStore] = [:]
    let transport = MockTransport()
    func store(for account: Account) throws -> MailStore { stores[account.id]! }
    func transport(for account: Account) throws -> MailTransport { transport }
}

final class TestClock: Clock, @unchecked Sendable {
    var t = Date(timeIntervalSince1970: 1_800_000_000)
    func now() -> Date { t }
    func sleep(seconds: Double) async throws { t = t.addingTimeInterval(seconds) }
}

final class MailEngineTests: XCTestCase {
    var dir: URL!
    let dbKey = SymmetricKey(size: .bits256)

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("textuel-core-\(UUID().uuidString)")
        try DataDirectory.prepare(dir)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func raw(_ subject: String, body: String = "Bonjour", attachment: Bool = false) -> Data {
        var s = "From: Alice <alice@exemple.fr>\r\nTo: moi@exemple.fr\r\nSubject: \(subject)\r\nDate: Tue, 1 Dec 2026 10:00:00 +0000\r\n"
        if attachment {
            s += "Content-Type: multipart/mixed; boundary=B\r\n\r\n--B\r\nContent-Type: text/plain\r\n\r\n\(body)\r\n--B\r\nContent-Type: application/zip; name=\"x.zip\"\r\nContent-Transfer-Encoding: base64\r\n\r\nUEsDBBQ=\r\n--B--\r\n"
        } else {
            s += "\r\n\(body)"
        }
        return Data(s.utf8)
    }

    func makeEngine(factory: MockFactory, clock: TestClock = TestClock(), secrets: InMemorySecretStore = InMemorySecretStore()) throws -> MailEngine {
        let db = try MailDatabase(path: dir.appendingPathComponent("db.sqlite").path, vault: SymmetricVault(key: dbKey))
        let q = try QuarantineStore(directory: dir.appendingPathComponent("Q"), vault: SymmetricVault(key: SymmetricKey(size: .bits256)), database: db)
        return MailEngine(database: db, quarantine: q, secrets: secrets, factory: factory, clock: clock)
    }

    func account(_ name: String) -> Account {
        Account(displayName: name, emailAddress: "\(name)@exemple.fr", kind: .imapSMTP, username: name, auth: .appPassword,
                incoming: ServerEndpoint(host: "imap.x", port: 993), outgoing: ServerEndpoint(host: "smtp.x", port: 465))
    }

    func testAddAccountStoresSecretOnlyInSecretStoreAndSyncs() async throws {
        let f = MockFactory()
        let secrets = InMemorySecretStore()
        let engine = try makeEngine(factory: f, secrets: secrets)
        let a = account("marie")
        f.stores[a.id] = MockStore(account: a.id, messages: [RemoteMessage(remoteID: "1", mailboxRemoteID: "INBOX", flags: MessageFlags(), rawSource: raw("Salut"))])
        try await engine.addAccount(a, secret: "mot-de-passe")
        XCTAssertEqual(try secrets.getString(SecretKey.password(a.id)), "mot-de-passe")
        let n = try await engine.syncAll(a)
        XCTAssertEqual(n, 1)
        let msgs = try await engine.database.messages(account: a.id, mailbox: "INBOX")
        XCTAssertEqual(msgs.first?.subject, "Salut")
        XCTAssertFalse(msgs.first!.fingerprint.isEmpty)
        // Le mot de passe n'apparaît nulle part dans la base
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        for file in files where file.lastPathComponent.hasPrefix("db.sqlite") {
            XCTAssertNil(try Data(contentsOf: file).range(of: Data("mot-de-passe".utf8)))
        }
        // Suppression du compte : secrets effacés
        try await engine.removeAccount(a.id)
        XCTAssertNil(try secrets.get(SecretKey.password(a.id)))
    }

    /// La boîte de réception est relevée en premier, quel que soit l'ordre renvoyé par le serveur
    /// (Gmail liste de nombreux dossiers avant elle) ; corbeille et indésirables sont ignorés.
    func testSyncAllStartsWithInbox() async throws {
        let f = MockFactory()
        let engine = try makeEngine(factory: f)
        let a = account("lea")
        let store = MockStore(account: a.id, messages: [])
        store.boxes = [Mailbox(accountID: a.id, remoteID: "[Gmail]/Tous les messages", name: "Tous les messages", role: .all),
                       Mailbox(accountID: a.id, remoteID: "Projets", name: "Projets", role: .other),
                       Mailbox(accountID: a.id, remoteID: "[Gmail]/Messages envoyés", name: "Messages envoyés", role: .sent),
                       Mailbox(accountID: a.id, remoteID: "[Gmail]/Spam", name: "Spam", role: .junk),
                       Mailbox(accountID: a.id, remoteID: "INBOX", name: "Boîte de réception", role: .inbox)]
        f.stores[a.id] = store
        try await engine.addAccount(a, secret: "x")
        _ = try await engine.syncAll(a)
        XCTAssertEqual(store.syncOrder.first, "INBOX")
        XCTAssertEqual(store.syncOrder.dropFirst().first, "[Gmail]/Messages envoyés")
        XCTAssertFalse(store.syncOrder.contains("[Gmail]/Spam"))
        // Dossier virtuel : jamais relevé automatiquement (il dupliquerait tout le courrier).
        XCTAssertFalse(store.syncOrder.contains("[Gmail]/Tous les messages"))
        XCTAssertTrue(store.syncOrder.contains("Projets"))
    }

    func testFailedVerificationDoesNotKeepSecret() async throws {
        let f = MockFactory()
        let secrets = InMemorySecretStore()
        let engine = try makeEngine(factory: f, secrets: secrets)
        let a = account("x")
        let store = MockStore(account: a.id, messages: [])
        store.failNext = .authentificationEchouee
        f.stores[a.id] = store
        do { try await engine.addAccount(a, secret: "pw"); XCTFail() } catch {}
        XCTAssertTrue(secrets.allKeys.isEmpty)
        let _v1 = try await engine.accounts().isEmpty
        XCTAssertTrue(_v1)
    }

    func testAttachmentsQuarantinedOrRejected() async throws {
        let f = MockFactory()
        let engine = try makeEngine(factory: f)
        let a = account("q")
        f.stores[a.id] = MockStore(account: a.id, messages: [RemoteMessage(remoteID: "1", mailboxRemoteID: "INBOX", flags: MessageFlags(), rawSource: raw("PJ", attachment: true))])
        try await engine.addAccount(a, secret: "pw")
        var s = await engine.currentSettings()
        s.attachmentPolicy = .quarantine
        try await engine.updateSettings(s)
        _ = try await engine.syncAll(a)
        let _v2 = try await engine.database.messages(account: a.id, mailbox: "INBOX").first
        let m = try XCTUnwrap(_v2)
        XCTAssertEqual(m.report.attachmentsQuarantined, 1)
        XCTAssertNotNil(m.report.attachments.first?.quarantineID)
        let _v3 = try await engine.quarantineEntries().count
        XCTAssertEqual(_v3, 1)
        XCTAssertEqual(m.body, nil, "Le corps est chargé à la demande")
        let body = try await engine.body(for: m)
        XCTAssertEqual(body, "Bonjour")
    }

    func testBunkerModeKeepsBodiesOffDisk() async throws {
        let f = MockFactory()
        let engine = try makeEngine(factory: f)
        let a = account("b")
        f.stores[a.id] = MockStore(account: a.id, messages: [RemoteMessage(remoteID: "1", mailboxRemoteID: "INBOX", flags: MessageFlags(), rawSource: raw("Secret", body: "Contenu sensible"))])
        try await engine.addAccount(a, secret: "pw")
        var s = await engine.currentSettings()
        s.bunkerMode = true
        try await engine.updateSettings(s)
        _ = try await engine.syncAll(a)
        let _v4 = try await engine.database.messages(account: a.id, mailbox: "INBOX").first
        let m = try XCTUnwrap(_v4)
        XCTAssertEqual(m.snippet, "", "Aucun aperçu en mode bunker")
        let _v5 = try await engine.database.body(messageID: m.id)
        XCTAssertNil(_v5)
        let body1 = try await engine.body(for: m)
        XCTAssertEqual(body1, "Contenu sensible")
        await engine.wipeVolatile()
        let body2 = try await engine.body(for: m)
        XCTAssertEqual(body2, "Contenu sensible", "Récupéré à nouveau depuis le serveur")
        let _v6 = try await engine.database.body(messageID: m.id)
        XCTAssertNil(_v6)
    }

    func testOutboxRetriesWithBackoffThenSucceeds() async throws {
        let f = MockFactory()
        let clock = TestClock()
        let engine = try makeEngine(factory: f, clock: clock)
        let a = account("o")
        f.stores[a.id] = MockStore(account: a.id, messages: [])
        try await engine.addAccount(a, secret: "pw")
        f.transport.errors = [.connexionPerdue, .delaiDepasse]
        let msg = OutgoingMessage(accountID: a.id, from: EmailAddress(address: a.emailAddress), to: [EmailAddress(address: "x@y.fr")], subject: "S", body: "B")
        try await engine.enqueue(msg)
        var items = try await engine.outbox()
        XCTAssertEqual(items.first?.attempts, 1)
        XCTAssertEqual(items.first?.nextAttempt, clock.t.addingTimeInterval(5))
        // Trop tôt : pas de nouvelle tentative
        await engine.processOutbox()
        let _v7 = try await engine.outbox().first?.attempts
        XCTAssertEqual(_v7, 1)
        clock.t = clock.t.addingTimeInterval(6)
        await engine.processOutbox()
        items = try await engine.outbox()
        XCTAssertEqual(items.first?.attempts, 2)
        XCTAssertEqual(items.first?.nextAttempt, clock.t.addingTimeInterval(10))
        clock.t = clock.t.addingTimeInterval(11)
        await engine.processOutbox()
        let _v8 = try await engine.outbox().isEmpty
        XCTAssertTrue(_v8)
        XCTAssertEqual(f.transport.sent.count, 1)
        XCTAssertEqual(MailEngine.backoff(attempt: 20), 900)
    }

    func testOutboxSurvivesRestart() async throws {
        let f = MockFactory()
        let clock = TestClock()
        let a = account("r")
        f.stores[a.id] = MockStore(account: a.id, messages: [])
        do {
            let engine = try makeEngine(factory: f, clock: clock)
            try await engine.addAccount(a, secret: "pw")
            f.transport.errors = [.connexionImpossible("hors ligne")]
            try await engine.enqueue(OutgoingMessage(accountID: a.id, from: EmailAddress(address: a.emailAddress), to: [EmailAddress(address: "x@y.fr")], subject: "Persistant", body: "B"))
        }
        // « Redémarrage » : nouveau moteur sur la même base
        let engine2 = try makeEngine(factory: f, clock: clock)
        let _v9 = try await engine2.outbox().first?.message.subject
        XCTAssertEqual(_v9, "Persistant")
        clock.t = clock.t.addingTimeInterval(60)
        await engine2.processOutbox()
        let _v10 = try await engine2.outbox().isEmpty
        XCTAssertTrue(_v10)
        XCTAssertEqual(f.transport.sent.first?.subject, "Persistant")
    }

    func testPermanentErrorStopsRetries() async throws {
        let f = MockFactory()
        let clock = TestClock()
        let engine = try makeEngine(factory: f, clock: clock)
        let a = account("p")
        f.stores[a.id] = MockStore(account: a.id, messages: [])
        try await engine.addAccount(a, secret: "pw")
        f.transport.errors = [.authentificationEchouee]
        try await engine.enqueue(OutgoingMessage(accountID: a.id, from: EmailAddress(address: a.emailAddress), to: [EmailAddress(address: "x@y.fr")], subject: "S", body: "B"))
        let _v11 = try await engine.outbox().first
        let item = try XCTUnwrap(_v11)
        XCTAssertEqual(item.attempts, MailEngine.maxSendAttempts)
        XCTAssertNotNil(item.lastError)
        let _v12 = await engine.nextOutboxDeadline()
        XCTAssertNil(_v12)
        try await engine.retry(item.id)
        let _v13 = try await engine.outbox().isEmpty
        XCTAssertTrue(_v13)
    }

    func testInvalidMessageIsRefusedBeforeQueueing() async throws {
        let f = MockFactory()
        let engine = try makeEngine(factory: f)
        let a = account("i")
        f.stores[a.id] = MockStore(account: a.id, messages: [])
        try await engine.addAccount(a, secret: "pw")
        do {
            try await engine.enqueue(OutgoingMessage(accountID: a.id, from: EmailAddress(address: a.emailAddress), to: [EmailAddress(address: "x@y.fr")], subject: "a\r\nBcc: z@z.fr", body: "B"))
            XCTFail()
        } catch {}
        let _v14 = try await engine.outbox().isEmpty
        XCTAssertTrue(_v14)
    }

    func testAccountSwitchingIsolation() async throws {
        let f = MockFactory()
        let engine = try makeEngine(factory: f)
        let a = account("a"), b = account("b")
        f.stores[a.id] = MockStore(account: a.id, messages: [RemoteMessage(remoteID: "1", mailboxRemoteID: "INBOX", flags: MessageFlags(), rawSource: raw("Pour A"))])
        f.stores[b.id] = MockStore(account: b.id, messages: [RemoteMessage(remoteID: "1", mailboxRemoteID: "INBOX", flags: MessageFlags(), rawSource: raw("Pour B"))])
        try await engine.addAccount(a, secret: "pa")
        try await engine.addAccount(b, secret: "pb")
        _ = try await engine.syncAll(a)
        _ = try await engine.syncAll(b)
        let _v15 = try await engine.database.messages(account: a.id, mailbox: "INBOX").map(\.subject)
        XCTAssertEqual(_v15, ["Pour A"])
        let _v16 = try await engine.database.messages(account: b.id, mailbox: "INBOX").map(\.subject)
        XCTAssertEqual(_v16, ["Pour B"])
        let _v17 = try await engine.search("Pour", account: a.id).map(\.subject)
        XCTAssertEqual(_v17, ["Pour A"])
        let _v18 = try await engine.search("Pour").count
        XCTAssertEqual(_v18, 2)
        try await engine.removeAccount(a.id)
        let _v19 = try await engine.search("Pour").map(\.subject)
        XCTAssertEqual(_v19, ["Pour B"])
    }

    func testServerDeletionPropagates() async throws {
        let f = MockFactory()
        let engine = try makeEngine(factory: f)
        let a = account("d")
        let store = MockStore(account: a.id, messages: [RemoteMessage(remoteID: "1", mailboxRemoteID: "INBOX", flags: MessageFlags(), rawSource: raw("Un")),
                                                        RemoteMessage(remoteID: "2", mailboxRemoteID: "INBOX", flags: MessageFlags(), rawSource: raw("Deux"))])
        f.stores[a.id] = store
        try await engine.addAccount(a, secret: "pw")
        _ = try await engine.syncAll(a)
        store.serverMessages["INBOX"]!.removeFirst()
        _ = try await engine.syncAll(a)
        let _v20 = try await engine.database.messages(account: a.id, mailbox: "INBOX").map(\.subject)
        XCTAssertEqual(_v20, ["Deux"])
    }

    /// Reprise après perte réseau : la synchronisation échoue proprement, puis reprend.
    func testNetworkLossDuringSyncThenRecovery() async throws {
        let f = MockFactory()
        let engine = try makeEngine(factory: f)
        let a = account("n")
        let store = MockStore(account: a.id, messages: [RemoteMessage(remoteID: "1", mailboxRemoteID: "INBOX", flags: MessageFlags(), rawSource: raw("Un"))])
        f.stores[a.id] = store
        try await engine.addAccount(a, secret: "pw")
        store.failNext = .connexionPerdue
        do { _ = try await engine.refreshMailboxes(a); XCTFail() } catch { XCTAssertEqual(error as? TextuelError, .connexionPerdue) }
        let _v21 = try await engine.syncAll(a)
        XCTAssertEqual(_v21, 1)
    }
}

final class ReputationListTests: XCTestCase {
    private func sampleList(extra: [String] = []) -> Data {
        let filler = (0..<1_200).map { "leurre\($0).exemple-phish.test" }
        return (["# commentaire", "", "faux-banque.test", "x.hebergeur.test", "Majuscule.Test."] + extra + filler)
            .joined(separator: "\n").data(using: .utf8)!
    }

    private func tempDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    func testParseAndMatchHostAndParents() {
        let set = ReputationList.parse(String(data: sampleList(), encoding: .utf8)!)
        XCTAssertTrue(set.contains("majuscule.test"))
        XCTAssertFalse(set.contains("# commentaire"))
        XCTAssertTrue(ReputationList.matches("faux-banque.test", in: set))
        XCTAssertTrue(ReputationList.matches("login.faux-banque.test", in: set), "sous-domaine d'un domaine signalé")
        XCTAssertTrue(ReputationList.matches("x.hebergeur.test", in: set))
        XCTAssertFalse(ReputationList.matches("hebergeur.test", in: set), "le parent d'une entrée n'est pas signalé")
        XCTAssertFalse(ReputationList.matches("y.hebergeur.test", in: set))
        XCTAssertFalse(ReputationList.matches("test", in: set), "jamais un TLD seul")
    }

    func testSharedPlatformEntriesAreIgnored() async throws {
        let set = ReputationList.parse("bit.ly.\nsites.google.com\npiege.sites.google.com\n")
        XCTAssertFalse(ReputationList.matches("bit.ly", in: set), "un raccourcisseur n'est pas jugé en bloc")
        XCTAssertFalse(ReputationList.matches("sites.google.com", in: set))
        XCTAssertTrue(ReputationList.matches("piege.sites.google.com", in: set), "une entrée précise reste signalée")
        let list = ReputationList(directory: try tempDir(), fetch: { _ in self.sampleList(extra: ["bit.ly."]) })
        let v = try await list.check(hosts: ["bit.ly"])
        XCTAssertEqual(v.flagged, [])
        XCTAssertEqual(v.shared, ["bit.ly"])
    }

    func testCheckDownloadsOnceThenComparesLocally() async throws {
        let calls = Box(0)
        let data = sampleList()
        let list = ReputationList(directory: try tempDir(), fetch: { url in
            XCTAssertEqual(url, ReputationList.sourceURL)
            calls.value += 1
            return data
        })
        let v = try await list.check(hosts: ["login.FAUX-BANQUE.test", "exemple.fr", "exemple.fr"])
        XCTAssertEqual(v.flagged, ["login.faux-banque.test"])
        XCTAssertEqual(v.checked, ["login.faux-banque.test", "exemple.fr"])
        _ = try await list.check(hosts: ["exemple.fr"])
        XCTAssertEqual(calls.value, 1, "liste fraîche : pas de second téléchargement")
    }

    func testRejectsTruncatedListAndKeepsPreviousCopy() async throws {
        let dir = try tempDir()
        let good = sampleList()
        let clock = Box(Date(timeIntervalSince1970: 1_000_000))
        let serveGood = Box(true)
        let list = ReputationList(directory: dir, fetch: { _ in serveGood.value ? good : Data("404: Not Found".utf8) },
                                  now: { clock.value })
        try await list.update()
        serveGood.value = false
        do { try await list.update(); XCTFail("liste tronquée acceptée") } catch {}
        // Copie locale périmée + échec du téléchargement : la copie existante sert quand même.
        clock.value = clock.value.addingTimeInterval(3 * 24 * 3600)
        let v = try await list.check(hosts: ["faux-banque.test"])
        XCTAssertEqual(v.flagged, ["faux-banque.test"])
    }

    func testNoListAndNoNetworkThrows() async throws {
        let list = ReputationList(directory: try tempDir(), fetch: { _ in throw TextuelError.connexionPerdue })
        do { _ = try await list.check(hosts: ["exemple.fr"]); XCTFail() } catch {}
    }
}

final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T
    init(_ v: T) { _value = v }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); _value = newValue; lock.unlock() }
    }
}
