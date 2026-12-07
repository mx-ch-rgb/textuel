import Foundation
import TextuelKit
import Crypto

/// Source MIME brute affichée comme texte inerte : caractères de contrôle et d'inversion
/// rendus visibles, longues charges encodées tronquées. Aucune interprétation.
public enum NeutralizedSource {
    public static func render(_ raw: Data, maxBytes: Int = 512 * 1024) -> String {
        let slice = raw.prefix(maxBytes)
        let text = String(data: slice, encoding: .utf8) ?? String(data: slice, encoding: .isoLatin1) ?? ""
        var out = String.UnicodeScalarView()
        for u in text.unicodeScalars {
            switch u.value {
            case 0x0A, 0x09: out.append(u)
            case 0x0D: continue
            case 0x00..<0x20, 0x7F:
                out.append(contentsOf: "⟦\(String(format: "%02X", u.value))⟧".unicodeScalars)
            default:
                if TextNeutralizer.removed.contains(u.value) {
                    out.append(contentsOf: "⟦U+\(String(format: "%04X", u.value))⟧".unicodeScalars)
                } else {
                    out.append(u)
                }
            }
        }
        var result = String(out)
        if raw.count > maxBytes {
            result += "\n\n[… source tronquée : \(raw.count - maxBytes) octets non affichés]"
        }
        return result
    }
}

/// Construit un message RFC 5322 en texte brut UTF-8, et uniquement cela.
/// - un seul corps text/plain, jamais de multipart, jamais de pièce jointe ;
/// - en-têtes minimisés : aucun User-Agent, X-Mailer ni signature ;
/// - Date en UTC (ne révèle pas le fuseau horaire) ;
/// - refus de toute injection d'en-tête (CR/LF, caractères de contrôle).
public enum PlainTextMessageBuilder {
    public static func build(_ m: OutgoingMessage, date: Date = Date()) throws -> Data {
        guard !m.allRecipients.isEmpty else { throw TextuelError.adresseInvalide("aucun destinataire") }
        for a in [m.from] + m.allRecipients where !a.estValide {
            throw TextuelError.adresseInvalide(a.address)
        }
        try checkHeaderValue(m.subject, name: "Objet")
        if let r = m.inReplyTo { try checkHeaderValue(r, name: "In-Reply-To") }
        for r in m.references { try checkHeaderValue(r, name: "References") }
        try checkBody(m.body)

        let domain = m.from.address.split(separator: "@").last.map(String.init) ?? "localhost"
        let messageID = "<\(UUID().uuidString.lowercased())@\(domain)>"

        var h: [String] = []
        h.append("From: \(formatAddress(m.from))")
        if !m.to.isEmpty { h.append("To: \(m.to.map(formatAddress).joined(separator: ", "))") }
        if !m.cc.isEmpty { h.append("Cc: \(m.cc.map(formatAddress).joined(separator: ", "))") }
        // Bcc : jamais dans les en-têtes.
        h.append("Subject: \(EncodedWords.encodeIfNeeded(m.subject))")
        h.append("Date: \(RFC5322Date.format(date))")
        h.append("Message-ID: \(messageID)")
        if let r = m.inReplyTo { h.append("In-Reply-To: \(r)") }
        if !m.references.isEmpty { h.append("References: \(m.references.joined(separator: " "))") }
        h.append("MIME-Version: 1.0")
        h.append("Content-Type: text/plain; charset=utf-8")
        h.append("Content-Transfer-Encoding: quoted-printable")

        let body = quotedPrintable(normalizeNewlines(m.body))
        return Data((h.joined(separator: "\r\n") + "\r\n\r\n" + body).utf8)
    }

    public static func formatAddress(_ a: EmailAddress) -> String {
        guard let name = a.name, !name.isEmpty else { return a.address }
        let encoded: String
        if name.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value < 127 }) {
            encoded = "\"" + name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        } else {
            encoded = EncodedWords.encodeIfNeeded(name)
        }
        return "\(encoded) <\(a.address)>"
    }

    static func checkHeaderValue(_ v: String, name: String) throws {
        if v.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) {
            throw TextuelError.enTeteInvalide(name)
        }
        if v.count > 998 { throw TextuelError.enTeteInvalide(name) }
    }

    /// Le corps est du texte : on refuse les octets nuls et caractères de contrôle (hors tab/retours).
    static func checkBody(_ body: String) throws {
        if body.unicodeScalars.contains(where: { ($0.value < 32 && $0 != "\n" && $0 != "\r" && $0 != "\t") || $0.value == 127 }) {
            throw TextuelError.contenuRefuse("le corps contient des caractères de contrôle")
        }
    }

    static func normalizeNewlines(_ s: String) -> String {
        s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    /// Quoted-printable RFC 2045 (lignes ≤ 76), CRLF en sortie.
    /// Encode aussi un « . » ou « From  » en début de ligne pour la robustesse SMTP/mbox.
    public static func quotedPrintable(_ text: String) -> String {
        var lines: [String] = []
        for line in text.components(separatedBy: "\n") {
            var encoded = ""
            var current = ""
            let bytes = Array(line.utf8)
            for (idx, b) in bytes.enumerated() {
                var piece: String
                let isLast = idx == bytes.count - 1
                if (b >= 33 && b <= 126 && b != 61) || (b == 32 && !isLast) || (b == 9 && !isLast) {
                    piece = String(UnicodeScalar(b))
                } else {
                    piece = String(format: "=%02X", b)
                }
                if current.isEmpty && (b == 46 || (b == 70 && line.hasPrefix("From "))) {
                    piece = String(format: "=%02X", b)
                }
                if current.utf8.count + piece.utf8.count > 75 {
                    encoded += current + "=\r\n"
                    current = ""
                }
                current += piece
            }
            encoded += current
            lines.append(encoded)
        }
        return lines.joined(separator: "\r\n")
    }
}
