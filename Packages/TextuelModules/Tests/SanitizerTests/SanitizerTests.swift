import XCTest
@testable import Sanitizer
import TextuelKit

func mail(_ s: String) -> Data { Data(s.replacingOccurrences(of: "\n", with: "\r\n").utf8) }

final class HTMLConversionTests: XCTestCase {
    let malicious = """
    From: Pirate <pirate@exemple.fr>
    To: moi@exemple.fr
    Subject: =?UTF-8?B?UmFwcG9ydCBjb25maWRlbnRpZWw=?=
    Date: Tue, 1 Dec 2026 10:00:00 +0100
    MIME-Version: 1.0
    Content-Type: text/html; charset=utf-8

    <html><head><title>T</title><style>body{background:url(https://track.example/bg.png)}</style>
    <script>alert('xss');document.location='https://evil.example'</script>
    <link rel="stylesheet" href="https://cdn.example/s.css"></head>
    <body onload="steal()">
    <p style="color:red">Bonjour <b>Marie</b>,</p>
    <iframe src="https://evil.example/frame"></iframe>
    <img src="https://track.example/pixel.gif" width="1" height="1">
    <img src="https://cdn.example/logo.png" alt="Logo">
    <a href="https://bit.ly/3abcde" onclick="x()">Le rapport</a>
    <a href="javascript:alert(1)">clic</a>
    <object data="https://evil.example/x.swf"></object><embed src="https://evil.example/e">
    <svg onload="alert(1)"><script>alert(2)</script></svg>
    <p>Fin &amp; signature &eacute;l&eacute;gante&nbsp;: &#x1F600; &lt;balise&gt;</p>
    </body></html>
    """

    func testMaliciousHTMLIsReducedToText() {
        let s = MessageSanitizer.sanitize(mail(malicious), policy: .reject)
        XCTAssertTrue(s.report.htmlConverted)
        XCTAssertEqual(s.subject, "Rapport confidentiel")
        let body = s.body
        for forbidden in ["<script", "alert(", "<iframe", "<img", "onload", "onclick", "steal", "javascript:", "<style", "background:url", "<svg", "<object", "<embed", "<html", "<p"] {
            XCTAssertFalse(body.localizedCaseInsensitiveContains(forbidden), "Contenu actif résiduel : \(forbidden)\n\(body)")
        }
        XCTAssertTrue(body.contains("Bonjour Marie,"))
        XCTAssertTrue(body.contains("[Image : Logo]"))
        XCTAssertTrue(body.contains("Le rapport ⟨https://bit.ly/3abcde⟩"))
        // Une entité &lt;…&gt; devient du TEXTE affiché, jamais une balise.
        XCTAssertTrue(body.contains("Fin & signature élégante : 😀 <balise>"), body)
        XCTAssertGreaterThanOrEqual(s.report.scriptsRemoved, 3)
        XCTAssertGreaterThanOrEqual(s.report.stylesRemoved, 2)
        XCTAssertEqual(s.report.framesRemoved, 1)
        XCTAssertGreaterThanOrEqual(s.report.embeddedObjectsRemoved, 2)
        XCTAssertGreaterThanOrEqual(s.report.eventHandlersRemoved, 2)
        XCTAssertGreaterThanOrEqual(s.report.remoteResourcesBlocked, 5)
        XCTAssertTrue(s.report.lignes.contains("0 ressource distante chargée"))
    }

    func testShortenerAndTrackingDetected() {
        let s = MessageSanitizer.sanitize(mail(malicious), policy: .reject)
        let link = s.links.first { $0.url == "https://bit.ly/3abcde" }
        XCTAssertNotNil(link)
        XCTAssertTrue(link!.isShortener)
        let l2 = LinkAnalyzer.analyze("https://exemple.fr/a?utm_source=x&fbclid=y&gclid=z&id=3")
        XCTAssertEqual(l2.trackingParameters, ["utm_source", "fbclid", "gclid"])
        XCTAssertEqual(LinkAnalyzer.strippingTracking("https://exemple.fr/a?utm_source=x&id=3"), "https://exemple.fr/a?id=3")
    }

    func testDeceptiveAnchorIsFlagged() {
        let raw = mail("""
        From: Banque <service@banque.fr>
        Content-Type: text/html

        <a href="https://banque-secure.evil.example/login">https://www.banque.fr/connexion</a>
        """)
        let s = MessageSanitizer.sanitize(raw, policy: .reject)
        XCTAssertTrue(s.report.phishingWarnings.contains { $0.contains("banque.fr") && $0.contains("evil.example") })
    }

    func testInvisibleAndBidiCharactersNeutralized() {
        let raw = mail("From: a@b.fr\nSubject: facture\u{202E}fdp.exe\nContent-Type: text/plain; charset=utf-8\n\nMot\u{200B}de\u{202E}passe")
        let s = MessageSanitizer.sanitize(raw, policy: .reject)
        XCTAssertEqual(s.subject, "facturefdp.exe")
        XCTAssertEqual(s.body, "Motdepasse")
        XCTAssertEqual(s.report.invisibleCharactersNeutralized, 3)
    }

    func testURLWithUserInfoWarns() {
        let l = LinkAnalyzer.analyze("https://paypal.com@evil.example/x")
        XCTAssertEqual(l.host, "evil.example")
        XCTAssertTrue(l.warnings.contains { $0.contains("@") })
        // Domaine homographe (« а » cyrillique) : signalé, qu'il soit vu en punycode ou en Unicode.
        XCTAssertTrue(LinkAnalyzer.analyze("https://xn--pple-43d.com").warnings.contains { $0.contains("punycode") || $0.contains("non latins") })
    }
}

final class MIMEStructureTests: XCTestCase {
    func testAlternativePrefersPlain() {
        let raw = mail("""
        From: a@b.fr
        Content-Type: multipart/alternative; boundary="ALT"

        --ALT
        Content-Type: text/plain; charset=utf-8
        Content-Transfer-Encoding: quoted-printable

        Version texte =C3=A9crite
        --ALT
        Content-Type: text/html

        <p>Version HTML</p><script>x</script>
        --ALT--
        """)
        let s = MessageSanitizer.sanitize(raw, policy: .reject)
        XCTAssertEqual(s.body, "Version texte écrite")
        XCTAssertTrue(s.report.usedPlainAlternative)
        XCTAssertFalse(s.report.htmlConverted)
        XCTAssertTrue(s.report.attachments.isEmpty)
    }

    func testMixedWithAttachmentRejected() {
        let raw = mail("""
        From: a@b.fr
        Content-Type: multipart/mixed; boundary=MIX

        --MIX
        Content-Type: text/plain

        Le rapport est en pièce jointe.
        --MIX
        Content-Type: application/pdf; name="rapport.pdf"
        Content-Disposition: attachment; filename="rapport.pdf"
        Content-Transfer-Encoding: base64

        JVBERi0xLjQKJcfsj6IK
        --MIX--
        """)
        let rejected = MessageSanitizer.sanitize(raw, policy: .reject)
        XCTAssertEqual(rejected.body, "Le rapport est en pièce jointe.")
        XCTAssertEqual(rejected.report.attachmentsRejected, 1)
        XCTAssertEqual(rejected.report.attachments.first?.filename, "rapport.pdf")
        XCTAssertNil(rejected.attachments.first?.data, "Politique « rejeter » : aucun octet conservé")

        let quarantined = MessageSanitizer.sanitize(raw, policy: .quarantine)
        XCTAssertEqual(quarantined.report.attachmentsQuarantined, 1)
        XCTAssertEqual(quarantined.attachments.first?.data?.prefix(4), Data("%PDF".utf8))
    }

    func testDisguisedAttachments() {
        let raw = mail("""
        From: a@b.fr
        Content-Type: multipart/mixed; boundary=X

        --X
        Content-Type: text/plain

        Corps
        --X
        Content-Type: text/plain; name="facture.pdf.exe"
        Content-Transfer-Encoding: base64

        TVqQAAMAAAAEAAAA
        --X
        Content-Type: text/html
        Content-Disposition: attachment

        <script>alert(1)</script>
        --X
        Content-Type: image/png
        Content-ID: <logo>

        iVBORw0KGgo=
        --X--
        """)
        let s = MessageSanitizer.sanitize(raw, policy: .reject)
        XCTAssertEqual(s.body, "Corps")
        XCTAssertEqual(s.report.attachments.count, 3)
        let exe = s.report.attachments.first { $0.filename == "facture.pdf.exe" }!
        XCTAssertTrue(exe.warnings.contains { $0.contains("Double extension") })
        XCTAssertTrue(exe.warnings.contains { $0.contains("exécutable Windows") })
        XCTAssertFalse(s.body.contains("alert"))
    }

    func testRFC2231FilenameAndEncodedWords() {
        let raw = mail("""
        From: =?ISO-8859-1?Q?Fran=E7ois?= <f@b.fr>
        Subject: =?UTF-8?Q?Caf=C3=A9?= =?UTF-8?Q?_cr=C3=A8me?=
        Content-Type: multipart/mixed; boundary=B

        --B
        Content-Type: application/octet-stream
        Content-Disposition: attachment; filename*=UTF-8''%C3%A9t%C3%A9.txt

        x
        --B--
        """)
        let s = MessageSanitizer.sanitize(raw, policy: .reject)
        XCTAssertEqual(s.from?.name, "François")
        XCTAssertEqual(s.subject, "Café crème")
        XCTAssertEqual(s.report.attachments.first?.filename, "été.txt")
    }

    func testDepthLimit() {
        var body = "Fond"
        for i in 0..<30 {
            body = "Content-Type: multipart/mixed; boundary=b\(i)\r\n\r\n--b\(i)\r\n\(body)\r\n--b\(i)--"
        }
        let s = MessageSanitizer.sanitize(Data(("From: a@b.fr\r\n" + body).utf8), policy: .reject)
        XCTAssertTrue(s.report.parseWarnings.contains { $0.contains("Imbrication") })
    }

    func testMalformedMessagesNeverCrash() {
        for raw in ["", "\r\n\r\n", "Content-Type: multipart/mixed\r\n\r\nx", "Content-Type: text/html\r\n\r\n<<<<>>>&&&#;<a href=", "Content-Transfer-Encoding: base64\r\n\r\n!!!@@@"] {
            _ = MessageSanitizer.sanitize(Data(raw.utf8), policy: .quarantine)
        }
    }

    func testFormatFlowed() {
        let raw = mail("From: a@b.fr\nContent-Type: text/plain; format=flowed\n\nUne ligne \ncoupée.\n-- \nSig")
        XCTAssertEqual(MessageSanitizer.sanitize(raw, policy: .reject).body, "Une ligne coupée.\n-- \nSig")
    }

    func testPGPSignedDetectedNotVerified() {
        let raw = mail("""
        From: a@b.fr
        Content-Type: multipart/signed; protocol="application/pgp-signature"; boundary=S

        --S
        Content-Type: text/plain

        Texte signé
        --S
        Content-Type: application/pgp-signature

        -----BEGIN PGP SIGNATURE-----
        --S--
        """)
        let s = MessageSanitizer.sanitize(raw, policy: .reject)
        XCTAssertEqual(s.pgp, .signedNotVerified)
        XCTAssertEqual(s.body, "Texte signé")
        XCTAssertTrue(s.report.attachments.isEmpty, "La signature n'est pas une pièce jointe")
    }

    func testFingerprintIsStable() {
        let raw = mail("From: a@b.fr\n\nx")
        XCTAssertEqual(MessageSanitizer.sanitize(raw, policy: .reject).fingerprint,
                       MessageSanitizer.sanitize(raw, policy: .reject).fingerprint)
    }

    func testNeutralizedSourceShowsControls() {
        let src = NeutralizedSource.render(Data("A\u{1B}[31mB\u{202E}C".utf8))
        XCTAssertEqual(src, "A⟦1B⟧[31mB⟦U+202E⟧C")
    }
}

/// Aucun appel réseau pendant la lecture.
final class NoNetworkTests: XCTestCase {
    final class Spy: URLProtocol {
        nonisolated(unsafe) static var count = 0
        override class func canInit(with request: URLRequest) -> Bool { count += 1; return false }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    }

    func testSanitizingMakesNoNetworkCall() {
        URLProtocol.registerClass(Spy.self)
        defer { URLProtocol.unregisterClass(Spy.self) }
        Spy.count = 0
        let html = mail("Content-Type: text/html\n\n<img src=\"https://track.example/p.gif\"><link href=\"https://x.example/a.css\" rel=stylesheet><iframe src=\"https://y.example\"></iframe><a href=\"https://bit.ly/x\">x</a>")
        let s = MessageSanitizer.sanitize(html, policy: .quarantine)
        XCTAssertEqual(Spy.count, 0)
        XCTAssertEqual(s.report.remoteResourcesBlocked, 3)
    }

    /// Règle d'architecture : aucun moteur de rendu HTML dans le code de l'application.
    func testNoHTMLRenderingAPIInSources() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let forbidden = ["import WebKit", "WKWebView", "WebView(", "DocumentType.html", ".html:", "NSHTMLTextDocumentType", "loadHTMLString", "documentType: .html"]
        let enumerator = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)!
        var scanned = 0
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            scanned += 1
            let text = try String(contentsOf: url, encoding: .utf8)
            for f in forbidden {
                XCTAssertFalse(text.contains(f), "\(url.lastPathComponent) contient « \(f) »")
            }
        }
        XCTAssertGreaterThan(scanned, 20)
    }
}

final class OutgoingBuilderTests: XCTestCase {
    func message(body: String = "Bonjour,\n.\nFrom here\nÀ bientôt", subject: String = "Réunion") -> OutgoingMessage {
        OutgoingMessage(accountID: UUID(), from: EmailAddress(name: "Marie Curie", address: "marie@exemple.fr"),
                        to: [EmailAddress(address: "pierre@exemple.fr")], cc: [],
                        bcc: [EmailAddress(address: "secret@exemple.fr")], subject: subject, body: body)
    }

    func testPlainTextOnlyNoAttachmentNoMetadata() throws {
        let data = try PlainTextMessageBuilder.build(message())
        let text = String(decoding: data, as: UTF8.self)
        let headers = text.components(separatedBy: "\r\n\r\n")[0]
        XCTAssertTrue(headers.contains("Content-Type: text/plain; charset=utf-8"))
        XCTAssertFalse(text.lowercased().contains("multipart"))
        XCTAssertFalse(text.lowercased().contains("content-disposition"))
        XCTAssertFalse(text.lowercased().contains("attachment"))
        XCTAssertFalse(headers.lowercased().contains("x-mailer"))
        XCTAssertFalse(headers.lowercased().contains("user-agent"))
        XCTAssertFalse(text.contains("secret@exemple.fr"), "Cci jamais dans les en-têtes")
        XCTAssertTrue(headers.contains("+0000"), "Date en UTC")
        // Relecture par notre propre analyseur
        let s = MessageSanitizer.sanitize(data, policy: .reject)
        XCTAssertEqual(s.body, "Bonjour,\n.\nFrom here\nÀ bientôt")
        XCTAssertEqual(s.subject, "Réunion")
        XCTAssertEqual(s.from?.name, "Marie Curie")
    }

    func testHeaderInjectionRefused() {
        XCTAssertThrowsError(try PlainTextMessageBuilder.build(message(subject: "x\r\nBcc: victime@exemple.fr")))
        var m = message()
        m.to = [EmailAddress(address: "a@b.fr>\r\nX: y")]
        XCTAssertThrowsError(try PlainTextMessageBuilder.build(m))
        XCTAssertThrowsError(try PlainTextMessageBuilder.build(message(body: "binaire\u{0}")))
    }

    func testLongLinesAreWrappedQP() throws {
        let data = try PlainTextMessageBuilder.build(message(body: String(repeating: "é", count: 300)))
        let body = String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n\r\n")[1]
        XCTAssertTrue(body.components(separatedBy: "\r\n").allSatisfy { $0.utf8.count <= 76 })
        XCTAssertEqual(MessageSanitizer.sanitize(data, policy: .reject).body, String(repeating: "é", count: 300))
    }
}
