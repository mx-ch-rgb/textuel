import Foundation
import TextuelKit
import Crypto

/// Pièce jointe extraite (jamais ouverte). Les octets ne sont conservés que pour la quarantaine.
public struct ExtractedAttachment: Sendable {
    public var descriptor: AttachmentDescriptor
    public var data: Data?
}

/// Résultat de l'assainissement : uniquement du texte et des métadonnées.
public struct SanitizedMessage: Sendable {
    public var from: EmailAddress?
    public var to: [EmailAddress]
    public var cc: [EmailAddress]
    public var replyTo: [EmailAddress]
    public var subject: String
    public var date: Date?
    public var messageID: String?
    public var inReplyTo: String?
    public var references: [String]
    public var body: String
    public var report: TransformationReport
    public var links: [DetectedLink]
    public var pgp: PGPStatus
    public var fingerprint: String
    public var attachments: [ExtractedAttachment]

    public var snippet: String {
        let collapsed = body.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return String(collapsed.prefix(200))
    }
}

/// Moteur « texte brut absolu ».
/// - text/plain : affiché tel quel (après neutralisation des caractères invisibles).
/// - text/html : texte extrait par un analyseur lexical maison, jamais rendu.
/// - multipart/alternative : text/plain préféré.
/// - toute autre partie : pièce jointe, rejetée ou mise en quarantaine, jamais ouverte.
/// Aucun appel réseau, aucune exécution.
public enum MessageSanitizer {
    public static let dangerousExtensions: Set<String> = [
        "exe", "scr", "com", "pif", "bat", "cmd", "vbs", "vbe", "js", "jse", "wsf", "wsh", "hta", "msi",
        "jar", "app", "dmg", "pkg", "command", "sh", "zsh", "iso", "img", "lnk", "ps1", "reg", "scpt",
        "docm", "xlsm", "pptm", "dotm", "xlam", "html", "htm", "svg", "shtml", "xhtml", "mht", "url",
        "webloc", "terminal", "workflow", "cpl", "msc", "apk", "dll",
    ]

    public static func sanitize(_ raw: Data, policy: AttachmentPolicy, truncated: Bool = false) -> SanitizedMessage {
        let (root, warnings) = MIMEParser.parse(raw)
        var report = TransformationReport()
        report.parseWarnings = warnings
        report.truncated = truncated
        report.originalContentType = root.contentType.mimeType

        // En-têtes
        func header(_ n: String) -> String? { root.header(n).map { clean(EncodedWords.decode($0), &report) } }
        func addresses(_ n: String) -> [EmailAddress] {
            root.headers(named: n).flatMap { EmailAddress.parseList($0) }.map { a in
                var a = a
                a.name = a.name.map { clean(EncodedWords.decode($0), &report) }
                a.address = clean(a.address, &report)
                return a
            }
        }
        let from = addresses("From").first
        let to = addresses("To")
        let cc = addresses("Cc")
        let replyTo = addresses("Reply-To")
        let subject = header("Subject") ?? ""
        let date = header("Date").flatMap(RFC5322Date.parse)
        let messageID = root.header("Message-ID")?.trimmingCharacters(in: .whitespaces)
        let inReplyTo = root.header("In-Reply-To")?.trimmingCharacters(in: .whitespaces)
        let references = (root.header("References") ?? "").split(whereSeparator: { $0.isWhitespace }).map(String.init)

        // Corps
        var ctx = WalkContext(policy: policy)
        walk(root, &ctx)
        report.htmlConverted = ctx.htmlConverted
        report.usedPlainAlternative = ctx.usedPlainAlternative
        report.scriptsRemoved = ctx.scripts
        report.stylesRemoved = ctx.styles
        report.framesRemoved = ctx.frames
        report.embeddedObjectsRemoved = ctx.embedded
        report.eventHandlersRemoved = ctx.handlers
        report.remoteResourcesBlocked = ctx.remote
        report.attachments = ctx.attachments.map(\.descriptor)

        var body = ctx.bodies.joined(separator: "\n\n")
        if ctx.encryptedPlaceholder && body.isEmpty {
            body = "[Message chiffré PGP — le déchiffrement n’est pas disponible dans cette version de Textuel.]"
        }
        let (neutral, invisible) = TextNeutralizer.neutralize(body)
        body = neutral
        report.invisibleCharactersNeutralized += invisible

        let links = LinkAnalyzer.detect(in: body, anchors: ctx.anchors)
        report.linksNeutralized = links.count

        // PGP (détection seule)
        var pgp = PGPDetector.detect(rootContentType: root.contentType.mimeType,
                                     protocolParameter: root.contentType.parameters["protocol"], body: body)
        if pgp == .none && ctx.pgpSigned { pgp = .signedNotVerified }

        report.phishingWarnings = phishingWarnings(root: root, from: from, replyTo: replyTo, links: links)

        return SanitizedMessage(
            from: from, to: to, cc: cc, replyTo: replyTo, subject: subject, date: date,
            messageID: messageID, inReplyTo: inReplyTo, references: references, body: body,
            report: report, links: links, pgp: pgp, fingerprint: Fingerprint.formatted(raw),
            attachments: ctx.attachments)
    }

    private static func clean(_ s: String, _ report: inout TransformationReport) -> String {
        let (r, n) = TextNeutralizer.neutralize(s, keepNewlines: false)
        report.invisibleCharactersNeutralized += n
        return r
    }

    // MARK: - Parcours de l'arbre MIME

    struct WalkContext {
        var policy: AttachmentPolicy
        var bodies: [String] = []
        var anchors: [(text: String, href: String)] = []
        var attachments: [ExtractedAttachment] = []
        var htmlConverted = false
        var usedPlainAlternative = false
        var scripts = 0, styles = 0, frames = 0, embedded = 0, handlers = 0, remote = 0
        var pgpSigned = false
        var encryptedPlaceholder = false
    }

    static func walk(_ part: MIMEPart, _ ctx: inout WalkContext) {
        let ct = part.contentType
        if part.isMultipart {
            switch ct.subtype {
            case "alternative":
                let candidates = part.children.filter { !isAttachment($0) }
                if let plain = candidates.first(where: { containsBodyType($0, "plain") }) {
                    if candidates.contains(where: { containsBodyType($0, "html") }) { ctx.usedPlainAlternative = true }
                    walk(plain, &ctx)
                } else if let html = candidates.first(where: { containsBodyType($0, "html") }) {
                    walk(html, &ctx)
                } else if let first = part.children.first {
                    walk(first, &ctx)
                }
                // Les autres alternatives ne sont pas affichées (ni ouvertes).
            case "signed":
                ctx.pgpSigned = ct.parameters["protocol"]?.lowercased().contains("pgp") ?? false
                if let first = part.children.first { walk(first, &ctx) }
                // La seconde partie est la signature : ni affichée, ni comptée comme pièce jointe.
            case "encrypted":
                ctx.encryptedPlaceholder = true
            default:
                for child in part.children { walk(child, &ctx) }
            }
            return
        }

        if isAttachment(part) {
            if ct.mimeType == "application/pgp-signature" || ct.mimeType == "application/pgp-encrypted" { return }
            ctx.attachments.append(extractAttachment(part, policy: ctx.policy))
            return
        }

        switch ct.subtype {
        case "html":
            let extraction = HTMLTextExtractor.extract(part.decodedText)
            ctx.htmlConverted = true
            ctx.scripts += extraction.scriptsRemoved
            ctx.styles += extraction.stylesRemoved
            ctx.frames += extraction.framesRemoved
            ctx.embedded += extraction.embeddedObjectsRemoved
            ctx.handlers += extraction.eventHandlersRemoved
            ctx.remote += extraction.remoteResourcesBlocked
            ctx.anchors += extraction.anchors
            if !extraction.text.isEmpty { ctx.bodies.append(extraction.text) }
        default:
            var text = part.decodedText
            if ct.parameters["format"]?.lowercased() == "flowed" {
                text = unflow(text, delsp: ct.parameters["delsp"]?.lowercased() == "yes")
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { ctx.bodies.append(text.trimmingCharacters(in: .newlines)) }
        }
    }

    /// Une feuille est un corps lisible uniquement si : text/plain ou text/html,
    /// sans disposition « attachment » et sans nom de fichier. Tout le reste est une pièce jointe.
    public static func isAttachment(_ part: MIMEPart) -> Bool {
        if part.isMultipart { return false }
        let ct = part.contentType
        guard ct.type == "text", ct.subtype == "plain" || ct.subtype == "html" else { return true }
        if part.dispositionType == "attachment" { return true }
        if part.filename != nil { return true }
        return false
    }

    static func containsBodyType(_ part: MIMEPart, _ subtype: String) -> Bool {
        if part.isMultipart { return part.children.contains { containsBodyType($0, subtype) } }
        return !isAttachment(part) && part.contentType.subtype == subtype
    }

    static func extractAttachment(_ part: MIMEPart, policy: AttachmentPolicy) -> ExtractedAttachment {
        let data = part.decodedBody
        var warnings: [String] = []
        var filename = part.filename
        if let f = filename {
            let (clean, invisible) = TextNeutralizer.neutralize(f, keepNewlines: false)
            if invisible > 0 { warnings.append("Nom de fichier contenant des caractères invisibles ou d’inversion de sens") }
            filename = clean
            let comps = clean.lowercased().split(separator: ".")
            if comps.count >= 3, let last = comps.last, dangerousExtensions.contains(String(last)) {
                warnings.append("Double extension suspecte (.\(comps[comps.count - 2]).\(last))")
            } else if let last = comps.last, comps.count >= 2, dangerousExtensions.contains(String(last)) {
                warnings.append("Type de fichier exécutable ou actif (.\(last))")
            }
            if part.contentType.type == "text", let last = comps.last, comps.count >= 2,
               !["txt", "text", "csv", "md", "log", "asc", "html", "htm"].contains(String(last)) {
                warnings.append("Type déclaré « \(part.contentType.mimeType) » incohérent avec l’extension .\(last)")
            }
        }
        if let magic = MagicBytes.identify(data), !part.contentType.mimeType.contains(magic.hint) {
            warnings.append("Contenu réel détecté : \(magic.label) (type déclaré : \(part.contentType.mimeType))")
        }
        let descriptor = AttachmentDescriptor(
            filename: filename, declaredContentType: part.contentType.mimeType, size: data.count,
            sha256: Fingerprint.formatted(data),
            disposition: policy == .quarantine ? .quarantined : .rejected, warnings: warnings)
        return ExtractedAttachment(descriptor: descriptor, data: policy == .quarantine ? data : nil)
    }

    /// RFC 3676 : réassemble les lignes « format=flowed ».
    static func unflow(_ text: String, delsp: Bool) -> String {
        var out: [String] = []
        var current = ""
        var continuing = false
        for rawLine in text.components(separatedBy: "\n") {
            var line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            if line.hasPrefix(" ") { line.removeFirst() } // space-stuffing
            let isSig = line == "-- "
            if line.hasSuffix(" ") && !isSig {
                current += delsp ? String(line.dropLast()) : line
                continuing = true
            } else {
                current += line
                out.append(current)
                current = ""
                continuing = false
            }
        }
        if continuing { out.append(current) }
        return out.joined(separator: "\n")
    }

    // MARK: - Hameçonnage

    static func phishingWarnings(root: MIMEPart, from: EmailAddress?, replyTo: [EmailAddress], links: [DetectedLink]) -> [String] {
        var w: [String] = []
        if let from, let name = from.name {
            if let shown = name.range(of: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, options: .regularExpression) {
                let shownAddr = name[shown].lowercased()
                if shownAddr != from.address.lowercased() {
                    w.append("Le nom affiché contient l’adresse « \(shownAddr) » alors que l’expéditeur réel est « \(from.address) ».")
                }
            }
        }
        if let fromDomain = from?.address.split(separator: "@").last?.lowercased() {
            for r in replyTo {
                if let d = r.address.split(separator: "@").last?.lowercased(), d != fromDomain {
                    w.append("Les réponses seront envoyées à « \(r.address) », d’un autre domaine que l’expéditeur.")
                }
            }
        }
        // Seul le premier Authentication-Results (ajouté par le serveur de réception) est pris en compte.
        if let auth = root.header("Authentication-Results")?.lowercased() {
            if auth.contains("dmarc=fail") { w.append("Le serveur de réception signale un échec DMARC : l’expéditeur est peut-être usurpé.") }
            else if auth.contains("spf=fail") { w.append("Le serveur de réception signale un échec SPF.") }
            if auth.contains("dkim=fail") { w.append("Le serveur de réception signale une signature DKIM invalide.") }
        }
        for l in links where l.anchorText != nil {
            w += l.warnings.filter { $0.hasPrefix("Le texte du lien") }
        }
        return w
    }
}

/// Identification par signatures binaires (aucune ouverture : simple lecture des premiers octets).
enum MagicBytes {
    struct Match { let label: String; let hint: String }
    static func identify(_ d: Data) -> Match? {
        let b = [UInt8](d.prefix(8))
        guard b.count >= 4 else { return nil }
        if b.starts(with: [0x4D, 0x5A]) { return Match(label: "exécutable Windows", hint: "x-msdownload") }
        if b.starts(with: [0x25, 0x50, 0x44, 0x46]) { return Match(label: "PDF", hint: "pdf") }
        if b.starts(with: [0x50, 0x4B, 0x03, 0x04]) { return Match(label: "archive ZIP / document Office", hint: "zip") }
        if b.starts(with: [0xCF, 0xFA, 0xED, 0xFE]) || b.starts(with: [0xCA, 0xFE, 0xBA, 0xBE]) {
            return Match(label: "exécutable macOS", hint: "mach")
        }
        if b.starts(with: [0x7F, 0x45, 0x4C, 0x46]) { return Match(label: "exécutable ELF", hint: "elf") }
        if b.starts(with: [0x23, 0x21]) { return Match(label: "script", hint: "script") }
        return nil
    }
}

/// Analyse des dates RFC 5322.
public enum RFC5322Date {
    private static let formats = [
        "EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm Z",
        "EEE, d MMM yyyy HH:mm:ss zzz", "d MMM yyyy HH:mm Z", "EEE, d MMM yy HH:mm:ss Z",
    ]

    public static func parse(_ raw: String) -> Date? {
        var s = raw.trimmingCharacters(in: .whitespaces)
        if let paren = s.firstIndex(of: "(") { s = String(s[..<paren]).trimmingCharacters(in: .whitespaces) }
        s = s.replacingOccurrences(of: "  ", with: " ")
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        for format in formats {
            f.dateFormat = format
            if let d = f.date(from: s) { return d }
        }
        return nil
    }

    public static func format(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "EEE, d MMM yyyy HH:mm:ss Z"
        return f.string(from: date)
    }
}
