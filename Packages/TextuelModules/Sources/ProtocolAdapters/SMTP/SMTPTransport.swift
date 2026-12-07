import Foundation
import TextuelKit
import Sanitizer

public enum SMTPCredentials: Sendable {
    case password(user: String, password: String)
    case xoauth2(user: String, accessToken: String)
}

public typealias SMTPCredentialProvider = @Sendable () async throws -> SMTPCredentials

/// Client SMTP de soumission (TLS implicite, port 465). Texte brut uniquement.
public actor SMTPClient {
    private let stream: ByteStream
    private var extensions: Set<String> = []

    public init(stream: ByteStream) { self.stream = stream }

    struct Reply {
        var code: Int
        var lines: [String]
    }

    func readReply() async throws -> Reply {
        var lines: [String] = []
        while true {
            let raw = try await stream.readLine()
            let line = String(decoding: raw, as: UTF8.self)
            guard line.count >= 3, let code = Int(line.prefix(3)) else {
                throw TextuelError.reponseServeurInvalide("réponse SMTP mal formée")
            }
            lines.append(String(line.dropFirst(4)))
            if line.count == 3 || line[line.index(line.startIndex, offsetBy: 3)] != "-" {
                return Reply(code: code, lines: lines)
            }
            if lines.count > 500 { throw TextuelError.reponseServeurInvalide("réponse SMTP trop longue") }
        }
    }

    @discardableResult
    func command(_ cmd: String, logAs: String? = nil, expect: ClosedRange<Int>) async throws -> Reply {
        SecureLog.debug("SMTP > \(logAs ?? cmd)")
        try await stream.write(Data((cmd + "\r\n").utf8))
        let r = try await readReply()
        SecureLog.debug("SMTP < \(r.code)")
        guard expect.contains(r.code) else {
            if r.code == 535 || r.code == 534 || r.code == 530 { throw TextuelError.authentificationEchouee }
            if (400..<500).contains(r.code) { throw TextuelError.connexionImpossible("serveur SMTP (erreur temporaire \(r.code))") }
            throw TextuelError.commandeRefusee("SMTP \(r.code)")
        }
        return r
    }

    public func connect() async throws {
        try await stream.connect()
        let greet = try await readReply()
        guard greet.code == 220 else { throw TextuelError.reponseServeurInvalide("accueil SMTP \(greet.code)") }
        // EHLO avec un littéral d'adresse générique : ne révèle pas le nom de la machine.
        let r = try await command("EHLO [127.0.0.1]", expect: 250...250)
        extensions = Set(r.lines.dropFirst().map { $0.uppercased() })
    }

    public func authenticate(_ creds: SMTPCredentials) async throws {
        switch creds {
        case .password(let user, let password):
            let token = Data("\u{0}\(user)\u{0}\(password)".utf8).base64EncodedString()
            try await command("AUTH PLAIN \(token)", logAs: "AUTH PLAIN «masqué»", expect: 235...235)
        case .xoauth2(let user, let accessToken):
            let token = Data("user=\(user)\u{01}auth=Bearer \(accessToken)\u{01}\u{01}".utf8).base64EncodedString()
            SecureLog.debug("SMTP > AUTH XOAUTH2 «masqué»")
            try await stream.write(Data("AUTH XOAUTH2 \(token)\r\n".utf8))
            var r = try await readReply()
            if r.code == 334 {
                // Erreur détaillée encodée : réponse vide pour clore l'échange (RFC 7628).
                try await stream.write(Data("\r\n".utf8))
                r = try await readReply()
            }
            guard r.code == 235 else { throw TextuelError.authentificationEchouee }
        }
    }

    public func send(from: String, recipients: [String], data: Data) async throws {
        try await command("MAIL FROM:<\(from)>", expect: 250...250)
        for r in recipients {
            try await command("RCPT TO:<\(r)>", logAs: "RCPT TO:<…>", expect: 250...251)
        }
        try await command("DATA", expect: 354...354)
        try await stream.write(Self.dotStuff(data))
        try await command(".", logAs: "<fin des données>", expect: 250...250)
    }

    public func quit() async {
        _ = try? await command("QUIT", expect: 221...221)
        stream.close()
    }

    /// Transparence SMTP : double les points en début de ligne, normalise CRLF.
    static func dotStuff(_ data: Data) -> Data {
        var out = Data()
        out.reserveCapacity(data.count + 64)
        var atLineStart = true
        var prev: UInt8 = 0
        for b in data {
            if b == 10 && prev != 13 { out.append(13) }
            if atLineStart && b == 46 { out.append(46) }
            out.append(b)
            atLineStart = b == 10
            prev = b
        }
        if !(out.suffix(2) == Data([13, 10])) { out.append(contentsOf: [13, 10]) }
        return out
    }
}

/// Adaptateur SMTP derrière `MailTransport`.
public struct SMTPTransport: MailTransport {
    private let endpoint: ServerEndpoint
    private let credentials: SMTPCredentialProvider
    private let streamFactory: ByteStreamFactory

    public init(endpoint: ServerEndpoint, credentials: @escaping SMTPCredentialProvider,
                streamFactory: @escaping ByteStreamFactory = TLSByteStream.factory) {
        self.endpoint = endpoint
        self.credentials = credentials
        self.streamFactory = streamFactory
    }

    public func send(_ message: OutgoingMessage) async throws {
        // Le constructeur garantit : texte brut, un seul corps, aucune pièce jointe.
        let data = try PlainTextMessageBuilder.build(message)
        let client = SMTPClient(stream: streamFactory(endpoint))
        do {
            try await client.connect()
            try await client.authenticate(try await credentials())
            try await client.send(from: message.from.address, recipients: message.allRecipients.map(\.address), data: data)
            await client.quit()
        } catch {
            await client.quit()
            throw error
        }
    }

    public func close() async {}
}
