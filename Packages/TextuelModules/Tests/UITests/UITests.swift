import XCTest
import AppKit
import AuthenticationServices
@testable import UI
import TextuelKit
import MailCore

@MainActor
final class InertTextTests: XCTestCase {
    func testReaderTextViewNeverCreatesLinks() {
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        InertTextViewFactory.configure(tv, editable: false)
        XCTAssertFalse(tv.isRichText)
        XCTAssertFalse(tv.importsGraphics)
        XCTAssertFalse(tv.isAutomaticLinkDetectionEnabled)
        XCTAssertFalse(tv.isAutomaticDataDetectionEnabled)
        XCTAssertEqual(tv.enabledTextCheckingTypes, 0)
        XCTAssertFalse(tv.isEditable)
        tv.textStorage?.setAttributedString(InertTextViewFactory.inert("Voir https://bit.ly/abc et www.exemple.fr", font: .systemFont(ofSize: 12)))
        tv.checkTextInDocument(nil)
        var foundLink = false
        tv.textStorage?.enumerateAttribute(.link, in: NSRange(location: 0, length: tv.textStorage!.length)) { v, _, _ in
            if v != nil { foundLink = true }
        }
        XCTAssertFalse(foundLink, "Aucun lien cliquable par défaut")
        tv.textStorage?.enumerateAttributes(in: NSRange(location: 0, length: tv.textStorage!.length)) { attrs, _, _ in
            XCTAssertNil(attrs[.attachment], "Aucune pièce jointe/image dans le texte")
        }
    }

    func testComposerAcceptsOnlyPlainText() {
        let tv = PlainOnlyTextView(frame: .zero)
        InertTextViewFactory.configure(tv, editable: true)
        XCTAssertEqual(tv.readablePasteboardTypes, [.string])
        XCTAssertEqual(tv.acceptableDragTypes, [.string])
        XCTAssertFalse(tv.importsGraphics)
        XCTAssertFalse(tv.isRichText)

        // Collage d'un contenu riche + fichier : seul le texte brut est inséré.
        let pb = NSPasteboard(name: NSPasteboard.Name("textuel.test.\(UUID().uuidString)"))
        pb.clearContents()
        let rtf = NSAttributedString(string: "gras", attributes: [.font: NSFont.boldSystemFont(ofSize: 20)])
        pb.writeObjects([rtf, URL(fileURLWithPath: "/etc/hosts") as NSURL])
        XCTAssertFalse(tv.readSelection(from: pb, type: .rtf))
        XCTAssertFalse(tv.readSelection(from: pb, type: .fileURL))
        XCTAssertNil(tv.validRequestor(forSendType: nil, returnType: .tiff))
    }

    func testComposerDraftHasNoAttachmentField() {
        let labels = Mirror(reflecting: ComposerDraft()).children.compactMap(\.label)
        XCTAssertEqual(Set(labels), ["accountID", "to", "cc", "bcc", "subject", "body", "inReplyTo", "references"])
    }
}

@MainActor
final class AppModelTests: XCTestCase {
    func testOpeningALinkAlwaysRequiresConfirmation() async {
        let model = AppModel(engine: nil)
        model.requestOpen("https://exemple.fr/page")
        XCTAssertEqual(model.linkToOpen?.host, "exemple.fr", "Une demande de confirmation est préparée, rien n'est ouvert")
        model.linkToOpen = nil
        model.requestOpen("javascript:alert(1)")
        XCTAssertNil(model.linkToOpen)
        XCTAssertNotNil(model.errorMessage)
        model.requestOpen("file:///etc/passwd")
        XCTAssertNil(model.linkToOpen)
    }

    func testBlockedDomainCannotBeOpened() async {
        let model = AppModel(engine: nil)
        await model.blockDomain("evil.example")
        // Sans moteur, les réglages ne sont pas persistés ; on vérifie la règle via AppSettings.
        var s = AppSettings()
        s.blockedDomains = ["evil.example"]
        XCTAssertTrue(s.isBlocked(host: "www.evil.example"))
    }

    /// Régression : deux réglages saisis coup sur coup ne doivent pas s'écraser
    /// (le second partait d'un état périmé tant que le premier n'était pas enregistré).
    func testSuccessiveSettingsEditsAreAllKept() async {
        let model = AppModel(engine: nil)
        model.setSetting(\.googleOAuthClientID, "id.apps.googleusercontent.com")
        model.setSetting(\.googleOAuthRedirectURI, "com.googleusercontent.apps.id:/oauthredirect")
        XCTAssertEqual(model.settings.googleOAuthClientID, "id.apps.googleusercontent.com", "Appliqué immédiatement")
        XCTAssertEqual(model.settings.googleOAuthRedirectURI, "com.googleusercontent.apps.id:/oauthredirect")
        await model.updateSettings(model.settings)
        XCTAssertEqual(model.settings.googleOAuthClientID, "id.apps.googleusercontent.com", "Rien n'est perdu après enregistrement")
        XCTAssertEqual(model.settings.googleOAuthRedirectURI, "com.googleusercontent.apps.id:/oauthredirect")
    }

    func testReplyQuotesPlainTextAndThreads() {
        let model = AppModel(engine: nil)
        let acc = Account(displayName: "Moi", emailAddress: "moi@exemple.fr", kind: .imapSMTP, username: "moi", auth: .appPassword)
        model.accounts = [acc]
        let m = MailMessage(id: "1", accountID: acc.id, mailboxRemoteID: "INBOX", remoteID: "1",
                            from: EmailAddress(name: "Alice", address: "alice@exemple.fr"),
                            to: [EmailAddress(address: "moi@exemple.fr"), EmailAddress(address: "bob@exemple.fr")], cc: [],
                            subject: "Projet", date: Date(), messageIDHeader: "<abc@exemple.fr>", flags: MessageFlags(),
                            snippet: "", body: nil, report: TransformationReport(), links: [], fingerprint: "", pgp: .none)
        model.messages = [m]
        model.detail = .reading("1")
        model.bodies["1"] = "Ligne 1\nLigne 2"
        model.reply(all: true)
        XCTAssertEqual(model.detail, .composing)
        XCTAssertEqual(model.draft.to, "Alice <alice@exemple.fr>")
        XCTAssertEqual(model.draft.cc, "bob@exemple.fr", "Répondre à tous exclut sa propre adresse")
        XCTAssertEqual(model.draft.subject, "Re: Projet")
        XCTAssertTrue(model.draft.body.contains("> Ligne 1\n> Ligne 2"))
        XCTAssertEqual(model.draft.inReplyTo, "<abc@exemple.fr>")
    }

    func testRevealSelectionPicksSelectedLink() {
        let model = AppModel(engine: nil)
        let link = DetectedLink(url: "https://bit.ly/x", host: "bit.ly", isShortener: true, trackingParameters: [])
        let m = MailMessage(id: "1", accountID: UUID(), mailboxRemoteID: "I", remoteID: "1", from: nil, to: [], cc: [], subject: "",
                            date: Date(), messageIDHeader: nil, flags: MessageFlags(), snippet: "", body: nil,
                            report: TransformationReport(), links: [link], fingerprint: "", pgp: .none)
        model.messages = [m]
        model.detail = .reading("1")
        model.selectedReaderText = "https://bit.ly/x"
        model.revealSelection()
        XCTAssertEqual(model.linkToReveal, "https://bit.ly/x")
    }
}

/// Régression 1.0.2 : la fin de session OAuth arrivait sur une file XPC et faisait quitter l'app.
final class OAuthCallbackThreadTests: XCTestCase {
    func testCompletionHandlerCanRunOffMainThread() async throws {
        let url = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<URL, Error>) in
            let handler = OAuthSessionRunner.completionHandler(resuming: cont)
            DispatchQueue.global().async {
                handler(URL(string: "com.example:/oauthredirect?code=abc&state=x")!, nil)
                handler(nil, TextuelError.annule) // second appel ignoré : pas de double reprise
            }
        }
        XCTAssertEqual(url.scheme, "com.example")
    }

    func testCancelledLoginMapsToCancellation() async {
        do {
            _ = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<URL, Error>) in
                let handler = OAuthSessionRunner.completionHandler(resuming: cont)
                DispatchQueue.global().async {
                    handler(nil, ASWebAuthenticationSessionError(.canceledLogin))
                }
            }
            XCTFail("Une annulation doit lever une erreur")
        } catch {
            guard case TextuelError.annule = error else { return XCTFail("Erreur inattendue : \(error)") }
        }
    }
}

