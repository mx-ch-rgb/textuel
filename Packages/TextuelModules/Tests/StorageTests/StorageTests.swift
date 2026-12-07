import XCTest
import CryptoKit
@testable import Storage
import Crypto
import TextuelKit

final class StorageTests: XCTestCase {
    var dir: URL!
    let key = SymmetricKey(size: .bits256)

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("textuel-tests-\(UUID().uuidString)")
        try DataDirectory.prepare(dir)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func openDB() throws -> MailDatabase {
        try MailDatabase(path: dir.appendingPathComponent("t.sqlite").path, vault: SymmetricVault(key: key))
    }

    static func message(_ i: Int, account: UUID, mailbox: String = "INBOX", body: String? = nil) -> MailMessage {
        MailMessage(id: MailMessage.makeID(accountID: account, mailbox: mailbox, remoteID: "\(i)"), accountID: account,
                    mailboxRemoteID: mailbox, remoteID: "\(i)", from: EmailAddress(name: "Expéditeur \(i)", address: "e\(i)@exemple.fr"),
                    to: [EmailAddress(address: "moi@exemple.fr")], cc: [], subject: "Objet confidentiel numéro \(i)",
                    date: Date(timeIntervalSince1970: Double(1_700_000_000 + i)), messageIDHeader: "<\(i)@x>",
                    flags: MessageFlags(), snippet: "Extrait \(i)", body: body ?? "Corps secret du message \(i) — mot-clé-\(i % 100)",
                    report: TransformationReport(), links: [], fingerprint: "AB", pgp: .none)
    }

    func testDataDirectoryIsNeverIndexed() {
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent(".metadata_never_index").path))
        let perms = (try? FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int) ?? 0
        XCTAssertEqual(perms & 0o077, 0, "Répertoire accessible uniquement par l'utilisateur")
    }

    func testSensitiveColumnsAreEncryptedOnDisk() throws {
        let db = try openDB()
        let acc = UUID()
        try db.saveAccount(Account(id: acc, displayName: "Marie", emailAddress: "marie.secrete@exemple.fr", kind: .imapSMTP,
                                   username: "marie", auth: .appPassword))
        try db.upsert([Self.message(1, account: acc)], persistBody: true)
        try db.saveSettings({ var s = AppSettings(); s.blockedDomains = ["domaine-bloque.example"]; return s }())
        // Lecture brute de tous les fichiers SQLite (base + WAL)
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        var all = Data()
        for f in files where f.lastPathComponent.hasPrefix("t.sqlite") { all.append(try Data(contentsOf: f)) }
        let raw = String(decoding: all, as: UTF8.self)
        for secret in ["Objet confidentiel", "Corps secret", "marie.secrete", "Expéditeur", "domaine-bloque"] {
            XCTAssertFalse(raw.contains(secret), "Donnée en clair sur disque : \(secret)")
        }
        XCTAssertEqual(try db.body(messageID: Self.message(1, account: acc).id), "Corps secret du message 1 — mot-clé-1")
    }

    func testBunkerModeNeverPersistsBodies() throws {
        let db = try openDB()
        let acc = UUID()
        try db.upsert([Self.message(1, account: acc)], persistBody: false)
        XCTAssertNil(try db.body(messageID: Self.message(1, account: acc).id))
        try db.upsert([Self.message(2, account: acc)], persistBody: true)
        try db.purgeBodies()
        XCTAssertNil(try db.body(messageID: Self.message(2, account: acc).id))
    }

    func testPersistenceAcrossRestart() throws {
        let acc = UUID()
        do {
            let db = try openDB()
            try db.saveAccount(Account(id: acc, displayName: "A", emailAddress: "a@b.fr", kind: .imapSMTP, username: "a", auth: .appPassword))
            try db.saveMailboxes([Mailbox(accountID: acc, remoteID: "INBOX", name: "Boîte", role: .inbox)], account: acc)
            try db.setCursor(SyncCursor("1:42"), mailboxID: Mailbox(accountID: acc, remoteID: "INBOX", name: "", role: .inbox).id)
            try db.upsert([Self.message(1, account: acc)], persistBody: true)
            let out = OutgoingMessage(accountID: acc, from: EmailAddress(address: "a@b.fr"), to: [EmailAddress(address: "c@d.fr")], subject: "s", body: "b")
            try db.saveOutbox(OutboxItem(message: out, attempts: 2, nextAttempt: Date(timeIntervalSince1970: 5), lastError: "x"))
        }
        let db = try openDB()
        XCTAssertEqual(try db.accounts().map(\.id), [acc])
        XCTAssertEqual(try db.mailboxes(account: acc).first?.role, .inbox)
        XCTAssertEqual(try db.cursor(mailboxID: "\(acc.uuidString)/INBOX")?.value, "1:42")
        XCTAssertEqual(try db.messages(account: acc, mailbox: "INBOX").count, 1)
        XCTAssertEqual(try db.outbox().first?.attempts, 2)
        XCTAssertEqual(try db.outbox().first?.lastError, "x")
    }

    func testAccountDeletionRemovesEverything() throws {
        let db = try openDB()
        let a = UUID(), b = UUID()
        for id in [a, b] {
            try db.saveAccount(Account(id: id, displayName: "", emailAddress: "\(id)@x.fr", kind: .imapSMTP, username: "", auth: .appPassword))
            try db.upsert([Self.message(1, account: id)], persistBody: true)
        }
        try db.deleteAccount(a)
        XCTAssertEqual(try db.accounts().map(\.id), [b])
        XCTAssertTrue(try db.allMessages(account: a).isEmpty)
        XCTAssertEqual(try db.allMessages(account: b).count, 1)
    }

    func testAggregateFolderCopiesAreExcludedFromGlobalViews() throws {
        let db = try openDB()
        let a = UUID()
        try db.saveMailboxes([Mailbox(accountID: a, remoteID: "INBOX", name: "Boîte de réception", role: .inbox),
                              Mailbox(accountID: a, remoteID: "[Gmail]/Tous les messages", name: "Tous les messages", role: .all)],
                             account: a)
        try db.upsert([Self.message(1, account: a, body: "rapport annuel"),
                       Self.message(1, account: a, mailbox: "[Gmail]/Tous les messages", body: "rapport annuel")],
                      persistBody: true)
        XCTAssertEqual(try db.allMessages().count, 1)
        XCTAssertEqual(try db.allMessages().first?.mailboxRemoteID, "INBOX")
        XCTAssertEqual(try db.search("rapport").count, 1)
        // Dans le dossier virtuel lui-même, ses messages restent visibles et cherchables.
        XCTAssertEqual(try db.messages(account: a, mailbox: "[Gmail]/Tous les messages").count, 1)
        XCTAssertEqual(try db.search("rapport", includeAggregates: true).count, 2)
    }

    func testQuarantineIsEncryptedAndDeletable() throws {
        let db = try openDB()
        let q = try QuarantineStore(directory: dir.appendingPathComponent("Q"), vault: SymmetricVault(key: SymmetricKey(size: .bits256)), database: db)
        let payload = Data("MZ-EXECUTABLE-PAYLOAD".utf8)
        let desc = AttachmentDescriptor(filename: "x.exe", declaredContentType: "application/octet-stream", size: payload.count,
                                        sha256: Fingerprint.formatted(payload), disposition: .quarantined)
        let id = try q.store(payload, descriptor: desc, messageID: "m", subject: "s", from: "f", receivedAt: Date())
        let file = dir.appendingPathComponent("Q/\(id.uuidString).tqz")
        let onDisk = try Data(contentsOf: file)
        XCTAssertNil(onDisk.range(of: Data("MZ-EXECUTABLE".utf8)), "Le fichier en quarantaine doit être chiffré")
        let entry = try XCTUnwrap(try q.entries().first)
        XCTAssertEqual(entry.descriptor.quarantineID, id)
        XCTAssertTrue(try q.verifyIntegrity(entry))
        try q.delete(id)
        XCTAssertFalse(q.fileExists(id))
        XCTAssertTrue(try q.entries().isEmpty)
    }

    func testInMemorySecretStore() throws {
        let s = InMemorySecretStore()
        try s.setString("pw", for: "k")
        XCTAssertEqual(try s.getString("k"), "pw")
        try s.remove("k")
        XCTAssertNil(try s.get("k"))
    }

    // MARK: Charge : 10 000 messages

    func testLoad10000MessagesSearchAndOpen() throws {
        let db = try openDB()
        let acc = UUID()
        let messages = (0..<10_000).map { Self.message($0, account: acc) }
        var t = Date()
        try db.upsert(messages, persistBody: true)
        let insert = Date().timeIntervalSince(t)
        XCTAssertEqual(try db.messageCount(), 10_000)

        // Liste (en-têtes déchiffrés, cache froid via nouvelle connexion)
        let cold = try openDB()
        t = Date()
        let list = try cold.messages(account: acc, mailbox: "INBOX")
        let listTime = Date().timeIntervalSince(t)
        XCTAssertEqual(list.count, 10_000)
        XCTAssertEqual(list.first?.remoteID, "9999", "Tri par date décroissante")

        // Recherche sur en-têtes
        t = Date()
        let hits = try cold.search("numéro 4242", account: acc, includeBodies: false)
        let headerSearch = Date().timeIntervalSince(t)
        XCTAssertEqual(hits.map(\.remoteID), ["4242"])

        // Recherche plein texte (corps déchiffrés), insensible aux accents
        t = Date()
        let bodyHits = try cold.search("MOT-CLE-42", account: acc)
        let bodySearch = Date().timeIntervalSince(t)
        XCTAssertEqual(bodyHits.count, 100)

        // Ouverture d'un message
        t = Date()
        _ = try cold.body(messageID: messages[5000].id)
        let open = Date().timeIntervalSince(t)

        print("Charge 10 000 : insertion \(insert)s, liste \(listTime)s, recherche en-têtes \(headerSearch)s, plein texte \(bodySearch)s, ouverture \(open)s")
        XCTAssertLessThan(insert, 20)
        XCTAssertLessThan(listTime, 5)
        XCTAssertLessThan(headerSearch, 2)
        XCTAssertLessThan(bodySearch, 10)
        XCTAssertLessThan(open, 0.1)
    }
}
