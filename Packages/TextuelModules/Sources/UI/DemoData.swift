import Foundation
import SwiftUI
import TextuelKit
import MailCore
import Storage
import Crypto
import CryptoKit

extension AppModel {
    /// Choisit le modèle selon les arguments de lancement.
    /// `--ui-tests` : base temporaire, secrets en mémoire, messages de démonstration ;
    /// ne touche jamais aux données ni au trousseau de l'utilisateur.
    public static func make(arguments: [String]) -> AppModel {
        arguments.contains("--ui-tests") ? demo() : production()
    }

    /// Modèle de démonstration (tests UI, captures) avec un compte fictif hors ligne.
    public static func demo() -> AppModel {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("textuel-demo-\(UUID().uuidString)")
        do {
            try DataDirectory.prepare(dir)
            let secrets = InMemorySecretStore()
            let db = try MailDatabase(path: dir.appendingPathComponent("demo.sqlite").path, vault: SymmetricVault(key: SymmetricKey(size: .bits256)))
            let quarantine = try QuarantineStore(directory: dir.appendingPathComponent("Q"), vault: SymmetricVault(key: SymmetricKey(size: .bits256)), database: db)
            let account = Account(displayName: "Démo", emailAddress: "demo@textuel.invalid", kind: .imapSMTP, username: "demo",
                                  auth: .appPassword, incoming: ServerEndpoint(host: "imap.textuel.invalid", port: 993),
                                  outgoing: ServerEndpoint(host: "smtp.textuel.invalid", port: 465))
            try db.saveAccount(account)
            try db.saveMailboxes([Mailbox(accountID: account.id, remoteID: "INBOX", name: "Boîte de réception", role: .inbox)], account: account.id)
            let factory = DefaultAdapterFactory(secrets: secrets, settings: { AppSettings() })
            let engine = MailEngine(database: db, quarantine: quarantine, secrets: secrets, factory: factory)
            let samples = DemoData.messages.enumerated().map { i, raw in
                RemoteMessage(remoteID: "\(i + 1)", mailboxRemoteID: "INBOX", flags: MessageFlags(seen: i > 0), rawSource: Data(raw.utf8))
            }
            let model = AppModel(engine: engine)
            model.reputation = ReputationList(directory: dir)
            model.offlineDemo = true
            model.demoSeed = (account.id, samples)
            return model
        } catch {
            return AppModel(engine: nil)
        }
    }
}

enum DemoData {
    static let messages: [String] = [
        """
        From: Rédaction <contact@exemple.fr>\r
        To: demo@textuel.invalid\r
        Subject: Rapport confidentiel\r
        Date: Tue, 1 Dec 2026 09:30:00 +0100\r
        Content-Type: multipart/mixed; boundary=B\r
        \r
        --B\r
        Content-Type: text/html; charset=utf-8\r
        \r
        <html><body><p>Bonjour,</p><p>Le rapport est disponible dans le corps du message.</p>\r
        <img src="https://track.example/pixel.gif" width=1 height=1><img src="https://track.example/p2.gif"><img src="https://track.example/p3.gif">\r
        <p><a href="https://bit.ly/3textuel">Lire le rapport</a> · <a href="https://exemple.fr/?utm_source=mail">Site</a></p>\r
        <script>alert('x')</script></body></html>\r
        --B\r
        Content-Type: application/pdf; name="rapport.pdf"\r
        Content-Disposition: attachment; filename="rapport.pdf"\r
        Content-Transfer-Encoding: base64\r
        \r
        JVBERi0xLjQK\r
        --B--\r
        """,
        """
        From: Alice <alice@exemple.fr>\r
        To: demo@textuel.invalid\r
        Subject: Rendez-vous\r
        Date: Mon, 30 Nov 2026 18:00:00 +0100\r
        Content-Type: text/plain; charset=utf-8\r
        \r
        Bonjour,\r
        \r
        Rendez-vous jeudi à 10 h. Rien d'autre que du texte.\r
        \r
        Alice\r
        """,
    ]
}

// MARK: - Prévisualisations SwiftUI

struct TextuelPreviews: PreviewProvider {
    static var sample: MailMessage {
        var report = TransformationReport()
        report.htmlConverted = true
        report.linksNeutralized = 2
        report.remoteResourcesBlocked = 3
        report.scriptsRemoved = 1
        report.attachments = [AttachmentDescriptor(filename: "rapport.pdf", declaredContentType: "application/pdf", size: 9,
                                                   sha256: "AB12 CD34", disposition: .rejected)]
        return MailMessage(id: "p1", accountID: UUID(), mailboxRemoteID: "INBOX", remoteID: "1",
                           from: EmailAddress(name: "Rédaction", address: "contact@exemple.fr"), to: [EmailAddress(address: "moi@exemple.fr")],
                           cc: [], subject: "Rapport confidentiel", date: Date(), messageIDHeader: nil, flags: MessageFlags(),
                           snippet: "Le rapport est disponible dans le corps du message.", body: "Bonjour,\n\nLe rapport est disponible.",
                           report: report,
                           links: [DetectedLink(url: "https://bit.ly/3textuel", host: "bit.ly", isShortener: true, trackingParameters: [])],
                           fingerprint: "9F2C 0000 0000 0000 0000 0000 0000 0000 0000 0000 0000 0000 0000 0000 0000 41AB", pgp: .signedNotVerified)
    }

    @MainActor static var model: AppModel {
        let m = AppModel(engine: nil)
        m.messages = [sample]
        m.bodies[sample.id] = sample.body
        m.detail = .reading(sample.id)
        return m
    }

    static var previews: some View {
        Group {
            MessageRow(message: sample, bunker: false).padding().previewDisplayName("Ligne de message")
            ReadingContractView(message: sample, onAccept: {}).frame(width: 600, height: 500).previewDisplayName("Contrat de lecture")
            HeaderBlock(message: sample).padding().previewDisplayName("En-têtes")
            PreferencesView(model: model).previewDisplayName("Préférences")
            ComposerView(model: model).frame(width: 640, height: 520).previewDisplayName("Rédaction")
        }
    }
}
