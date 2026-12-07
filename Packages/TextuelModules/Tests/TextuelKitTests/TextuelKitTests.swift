import XCTest
@testable import TextuelKit

final class EmailAddressTests: XCTestCase {
    func testParseNameAndAddress() {
        let a = EmailAddress.parse("\"Dupont, Marie\" <marie@exemple.fr>")
        XCTAssertEqual(a?.name, "Dupont, Marie")
        XCTAssertEqual(a?.address, "marie@exemple.fr")
    }

    func testParseListRespectsQuotes() {
        let l = EmailAddress.parseList("\"A, B\" <a@x.fr>; c@y.fr , ")
        XCTAssertEqual(l.map(\.address), ["a@x.fr", "c@y.fr"])
    }

    func testValidationRejectsInjection() {
        XCTAssertTrue(EmailAddress(address: "a@b.fr").estValide)
        XCTAssertFalse(EmailAddress(address: "a@b.fr\r\nBcc: x@y.fr").estValide)
        XCTAssertFalse(EmailAddress(address: "a b@c.fr").estValide)
        XCTAssertFalse(EmailAddress(address: "pas-une-adresse").estValide)
        XCTAssertFalse(EmailAddress(name: "X\nBcc: y", address: "a@b.fr").estValide)
    }
}

final class SecureLogTests: XCTestCase {
    func testRedactsKnownSecrets() {
        XCTAssertFalse(SecureLog.redact("T0001 LOGIN marie \"S3cr3t pass\"").contains("S3cr3t"))
        XCTAssertFalse(SecureLog.redact("AUTH PLAIN AG1hcmllAFMzY3IzdA==").contains("AG1hcmllAFMzY3IzdA=="))
        XCTAssertFalse(SecureLog.redact("Authorization: Bearer eyJhbGciOi").contains("eyJhbGciOi"))
        XCTAssertFalse(SecureLog.redact("refresh_token=1//abcdef&x=1").contains("1//abcdef"))
        XCTAssertFalse(SecureLog.redact("{\"access_token\": \"ya29.zzz\"}").contains("ya29.zzz"))
    }

    func testSinkReceivesRedactedText() {
        let box = Box()
        let id = SecureLog.addSink { box.append($0) }
        defer { SecureLog.removeSink(id) }
        SecureLog.debug("IMAP > T1 LOGIN bob hunter2")
        XCTAssertTrue(box.lines.contains { $0.contains("LOGIN bob «masqué»") })
        XCTAssertFalse(box.lines.contains { $0.contains("hunter2") })
    }
}

final class SettingsTests: XCTestCase {
    func testDecodingOldSettingsKeepsDefaults() throws {
        let json = #"{"bunkerMode": true}"#
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        XCTAssertTrue(s.bunkerMode)
        XCTAssertEqual(s.attachmentPolicy, .reject)
        XCTAssertFalse(s.reputationCheckEnabled, "La vérification de réputation doit être désactivée par défaut")
    }

    func testBlockedDomainMatchesSubdomains() {
        var s = AppSettings()
        s.blockedDomains = ["evil.com"]
        XCTAssertTrue(s.isBlocked(host: "evil.com"))
        XCTAssertTrue(s.isBlocked(host: "a.b.evil.com"))
        XCTAssertFalse(s.isBlocked(host: "notevil.com"))
    }

    func testOutgoingMessageHasNoAttachmentField() {
        let m = OutgoingMessage(accountID: UUID(), from: EmailAddress(address: "a@b.fr"), to: [], subject: "", body: "")
        let labels = Mirror(reflecting: m).children.compactMap(\.label)
        XCTAssertFalse(labels.contains { $0.lowercased().contains("attach") || $0.lowercased().contains("file") || $0.lowercased().contains("joint") })
    }
}

final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var _lines: [String] = []
    func append(_ s: String) { lock.lock(); _lines.append(s); lock.unlock() }
    var lines: [String] { lock.lock(); defer { lock.unlock() }; return _lines }
}
